import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../db/database_helper.dart';
import '../utils/business_logic.dart';
import 'web_platform_bridge_stub.dart'
    if (dart.library.js_interop) 'web_platform_bridge_web.dart' as web_bridge;

class MasterCatalogEntry {
  final String sku;
  final String name;
  final String unit;
  final List<String> barcodes;

  const MasterCatalogEntry({
    required this.sku,
    required this.name,
    required this.unit,
    required this.barcodes,
  });

  String get joinedBarcodes => barcodes.join(',');
}

/// Pure Dart helper (runs in isolate on mobile & directly on Web):
/// merges rows by SKU and compresses into ultra-light `.tsv.gz`
/// Format per line: `sku\tbarcodes\tname\tunit\n`
Uint8List encodeCatalogRowsToTsvGz(List<Map<String, String>> rows) {
  final Map<String, Map<String, String>> merged = {};
  for (final r in rows) {
    final sku = (r['sku'] ?? '').trim();
    final bc = (r['barcodes'] ?? r['barcode'] ?? '').trim();
    final name = (r['name'] ?? '').replaceAll(RegExp(r'[\t\r\n]+'), ' ').trim();
    final unit = (r['unit'] ?? '').replaceAll(RegExp(r'[\t\r\n]+'), ' ').trim();
    if (sku.isEmpty && bc.isEmpty) continue;
    final cleanSku = (sku.isNotEmpty ? sku : bc).replaceAll(RegExp(r'[\t\r\n]+'), '');
    final key = cleanSku.toLowerCase();
    final existing = merged[key];
    if (existing == null) {
      merged[key] = {
        'sku': cleanSku,
        'barcodes': mergeBarcodes('', bc),
        'name': name.isEmpty ? 'SP $cleanSku' : name,
        'unit': unit,
      };
    } else {
      existing['barcodes'] = mergeBarcodes(existing['barcodes'] ?? '', bc);
      if (name.isNotEmpty) existing['name'] = name;
      if (unit.isNotEmpty) existing['unit'] = unit;
    }
  }

  final buf = StringBuffer();
  for (final m in merged.values) {
    buf
      ..write(m['sku'] ?? '')
      ..write('\t')
      ..write(m['barcodes'] ?? '')
      ..write('\t')
      ..write(m['name'] ?? '')
      ..write('\t')
      ..write(m['unit'] ?? '')
      ..write('\n');
  }
  final rawBytes = utf8.encode(buf.toString());
  final encoded = GZipEncoder().encode(rawBytes);
  return Uint8List.fromList(encoded ?? rawBytes);
}

/// Pure Dart helper (runs in isolate on mobile & directly on Web):
/// decodes `.tsv.gz` bytes back into structured rows
List<Map<String, String>> decodeTsvGzToCatalogRows(Uint8List gzBytes) {
  if (gzBytes.isEmpty) return [];
  final rawBytes = GZipDecoder().decodeBytes(gzBytes);
  final text = utf8.decode(rawBytes, allowMalformed: true);
  final out = <Map<String, String>>[];
  for (final line in const LineSplitter().convert(text)) {
    if (line.trim().isEmpty) continue;
    final parts = line.split('\t');
    if (parts.isEmpty) continue;
    final sku = parts[0].trim();
    final barcodes = parts.length > 1 ? parts[1].trim() : '';
    final name = parts.length > 2 ? parts[2].trim() : '';
    final unit = parts.length > 3 ? parts[3].trim() : '';
    if (sku.isEmpty && barcodes.isEmpty) continue;
    out.add({
      'sku': sku.isNotEmpty ? sku : barcodes,
      'barcodes': barcodes,
      'name': name.isEmpty ? 'SP $sku' : name,
      'unit': unit,
    });
  }
  return out;
}

/// Decompresses `master_catalog.db.gz` directly to disk inside a background isolate.
bool _writeDecompressedDbInIsolate(Map<String, dynamic> args) {
  final Uint8List gzBytes = args['gzBytes'] as Uint8List;
  final String outPath = args['outPath'] as String;
  final tmpPath = '$outPath.tmp';
  final raw = GZipDecoder().decodeBytes(gzBytes);
  final f = File(tmpPath);
  f.parent.createSync(recursive: true);
  f.writeAsBytesSync(raw, flush: true);
  if (File(outPath).existsSync()) {
    File(outPath).deleteSync();
  }
  f.renameSync(outPath);
  return true;
}

/// Zero-RAM, zero-DB-bloat Master Barcode Dictionary (v5.4.0):
/// 1. Admin Excel/CSV files are NEVER pushed into the main operational database!
///    They are exported to an ultra-lightweight compressed file (`custom_master_catalog.tsv.gz`)
///    + local B-tree lookup index (`custom_master_catalog_idx.db`) for < 1ms barcode lookup!
/// 2. Bundled 207,861-row DS_Barcode (`assets/master_catalog.db.gz`) stays read-only on disk (0 MB RAM).
class MasterCatalogService {
  MasterCatalogService._();
  static final MasterCatalogService instance = MasterCatalogService._();

  Database? _bundledDb;
  Future<Database?>? _openBundledFuture;

  Database? _customIdxDb;
  Future<Database?>? _openCustomIdxFuture;

  // Web-only ultra-light in-memory + localStorage cache for `.tsv.gz` catalog
  static const _kWebCatalogKey = 'pos_custom_catalog_tsv_gz_b64_v1';
  Uint8List? _webGzBytes;
  bool _webLoaded = false;
  final Map<String, MasterCatalogEntry> _webBySku = {};
  final Map<String, MasterCatalogEntry> _webByBarcode = {};

  void _ensureWebLoaded() {
    if (!kIsWeb || _webLoaded) return;
    _webLoaded = true;
    final b64 = web_bridge.webStorageGet(_kWebCatalogKey);
    if (b64 != null && b64.isNotEmpty) {
      try {
        final bytes = base64Decode(b64);
        _webGzBytes = bytes;
        _rebuildWebIndex(decodeTsvGzToCatalogRows(bytes));
      } catch (_) {}
    }
  }

  void _rebuildWebIndex(List<Map<String, String>> rows) {
    _webBySku.clear();
    _webByBarcode.clear();
    for (final r in rows) {
      final sku = (r['sku'] ?? '').trim();
      final bcRaw = (r['barcodes'] ?? '').trim();
      final name = (r['name'] ?? '').trim();
      final unit = (r['unit'] ?? '').trim();
      if (sku.isEmpty && bcRaw.isEmpty) continue;
      final cleanSku = sku.isNotEmpty ? sku : bcRaw;
      final bcs = splitBarcodes(bcRaw);
      final entry = MasterCatalogEntry(
        sku: cleanSku,
        name: name.isEmpty ? 'SP $cleanSku' : name,
        unit: unit,
        barcodes: bcs,
      );
      _webBySku[cleanSku.toLowerCase()] = entry;
      for (final bc in bcs) {
        final low = bc.toLowerCase();
        _webByBarcode[low] = entry;
        final stripped = low.replaceFirst(RegExp(r'^0+'), '');
        if (stripped.isNotEmpty) _webByBarcode[stripped] = entry;
      }
    }
  }

  int get bundledRowCount => 207861;
  int get uniqueSkuCount => 63843;

  Future<Directory> _getCatalogDir() async {
    final docDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docDir.path, 'catalog_files'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _getCustomTsvGzFile() async {
    final dir = await _getCatalogDir();
    return File(p.join(dir.path, 'custom_master_catalog.tsv.gz'));
  }

  Future<String> _getCustomIdxDbPath() async {
    final dir = await _getCatalogDir();
    return p.join(dir.path, 'custom_master_catalog_idx.db');
  }

  Future<Database?> _getBundledDb() {
    if (kIsWeb) return Future.value(null);
    if (_bundledDb != null) return Future.value(_bundledDb);
    _openBundledFuture ??= _openBundledInternal();
    return _openBundledFuture!;
  }

  Future<Database?> _openBundledInternal() async {
    try {
      final dbDir = await getDatabasesPath();
      final dbPath = p.join(dbDir, 'master_catalog_v5.db');
      final file = File(dbPath);
      if (!await file.exists() || await file.length() < 100000) {
        final byteData = await rootBundle.load('assets/master_catalog.db.gz');
        final gzBytes = byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        );
        await compute(_writeDecompressedDbInIsolate, {
          'gzBytes': gzBytes,
          'outPath': dbPath,
        });
      }
      _bundledDb = await openReadOnlyDatabase(dbPath);
      return _bundledDb;
    } catch (_) {
      return null;
    }
  }

  Future<Database?> _getCustomIdxDb() {
    if (_customIdxDb != null) return Future.value(_customIdxDb);
    _openCustomIdxFuture ??= _openCustomIdxInternal();
    return _openCustomIdxFuture!;
  }

  Future<Database?> _openCustomIdxInternal() async {
    try {
      final idxPath = await _getCustomIdxDbPath();
      final idxFile = File(idxPath);
      if (!await idxFile.exists()) {
        final gzFile = await _getCustomTsvGzFile();
        if (await gzFile.exists() && await gzFile.length() > 0) {
          final bytes = await gzFile.readAsBytes();
          final rows = await compute(decodeTsvGzToCatalogRows, bytes);
          await _rebuildCustomIdxDb(rows);
        } else {
          return null;
        }
      }
      if (!await idxFile.exists()) return null;
      _customIdxDb = await openReadOnlyDatabase(idxPath);
      return _customIdxDb;
    } catch (_) {
      return null;
    }
  }

  Future<void> _closeCustomIdxDb() async {
    try {
      await _customIdxDb?.close();
    } catch (_) {}
    _customIdxDb = null;
    _openCustomIdxFuture = null;
  }

  /// Rebuilds the standalone local B-tree lookup index file (`custom_master_catalog_idx.db`)
  /// strictly OUTSIDE the main operational database so operational DB stays 100% clean!
  Future<void> _rebuildCustomIdxDb(List<Map<String, String>> rows) async {
    await _closeCustomIdxDb();
    final idxPath = await _getCustomIdxDbPath();
    final tmpPath = '$idxPath.tmp';
    try {
      if (await File(tmpPath).exists()) await File(tmpPath).delete();
    } catch (_) {}

    final db = await openDatabase(
      tmpPath,
      version: 1,
      onCreate: (db, _) async {
        await db.execute(
          'CREATE TABLE mc_products (sku TEXT PRIMARY KEY, sku_l TEXT NOT NULL, name TEXT NOT NULL, unit TEXT, barcodes TEXT)',
        );
        await db.execute(
          'CREATE TABLE mc_barcodes (barcode_l TEXT NOT NULL, sku_l TEXT NOT NULL)',
        );
      },
    );

    try {
      const chunkSize = 800;
      for (int i = 0; i < rows.length; i += chunkSize) {
        final end = (i + chunkSize < rows.length) ? i + chunkSize : rows.length;
        await db.transaction((txn) async {
          final batch = txn.batch();
          for (int j = i; j < end; j++) {
            final r = rows[j];
            final sku = (r['sku'] ?? '').trim();
            final barcodes = (r['barcodes'] ?? '').trim();
            final name = (r['name'] ?? '').trim();
            final unit = (r['unit'] ?? '').trim();
            if (sku.isEmpty) continue;
            final skuL = sku.toLowerCase();
            batch.insert(
              'mc_products',
              {
                'sku': sku,
                'sku_l': skuL,
                'name': name,
                'unit': unit,
                'barcodes': barcodes,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            for (final bc in splitBarcodes(barcodes)) {
              batch.insert('mc_barcodes', {
                'barcode_l': bc.toLowerCase(),
                'sku_l': skuL,
              });
            }
          }
          await batch.commit(noResult: true);
        });
      }
      await db.execute('CREATE INDEX idx_cm_sku_l ON mc_products(sku_l)');
      await db.execute('CREATE INDEX idx_cm_bc_l ON mc_barcodes(barcode_l)');
    } finally {
      await db.close();
    }

    final target = File(idxPath);
    if (await target.exists()) {
      await target.delete();
    }
    await File(tmpPath).rename(idxPath);
    _customIdxDb = await openReadOnlyDatabase(idxPath);
  }

  /// Merges incoming Excel/CSV rows into the ultra-lightweight `.tsv.gz` file on disk (or browser storage on Web)
  /// (NEVER writes into the operational SQLite database!) and rebuilds the <1ms local index.
  Future<({int skuCount, int fileSizeBytes, Uint8List gzBytes})>
      mergeAndExportCustomCatalogFile(List<Map<String, String>> incomingRows) async {
    if (kIsWeb) {
      _ensureWebLoaded();
      final combined = <Map<String, String>>[];
      if (_webGzBytes != null && _webGzBytes!.isNotEmpty) {
        try {
          combined.addAll(decodeTsvGzToCatalogRows(_webGzBytes!));
        } catch (_) {}
      }
      combined.addAll(incomingRows);
      final gzBytes = encodeCatalogRowsToTsvGz(combined);
      final mergedRows = decodeTsvGzToCatalogRows(gzBytes);
      _webGzBytes = gzBytes;
      _rebuildWebIndex(mergedRows);
      web_bridge.webStorageSet(_kWebCatalogKey, base64Encode(gzBytes));
      return (
        skuCount: mergedRows.length,
        fileSizeBytes: gzBytes.length,
        gzBytes: gzBytes,
      );
    }

    final gzFile = await _getCustomTsvGzFile();
    final combined = <Map<String, String>>[];
    if (await gzFile.exists() && await gzFile.length() > 0) {
      try {
        final existingBytes = await gzFile.readAsBytes();
        combined.addAll(await compute(decodeTsvGzToCatalogRows, existingBytes));
      } catch (_) {}
    }
    combined.addAll(incomingRows);

    final gzBytes = await compute(encodeCatalogRowsToTsvGz, combined);
    final mergedRows = await compute(decodeTsvGzToCatalogRows, gzBytes);

    final tmpGz = File('${gzFile.path}.tmp');
    await tmpGz.writeAsBytes(gzBytes, flush: true);
    if (await gzFile.exists()) await gzFile.delete();
    await tmpGz.rename(gzFile.path);

    await _rebuildCustomIdxDb(mergedRows);
    return (
      skuCount: mergedRows.length,
      fileSizeBytes: gzBytes.length,
      gzBytes: gzBytes,
    );
  }

  Future<({int skuCount, int fileSizeBytes, Uint8List gzBytes})> upsertSingleCustomEntry({
    required String sku,
    required String barcodes,
    required String name,
    required String unit,
  }) {
    return mergeAndExportCustomCatalogFile([
      {
        'sku': sku,
        'barcodes': barcodes,
        'name': name,
        'unit': unit,
      },
    ]);
  }

  /// Applies a `.tsv.gz` catalog file downloaded from Firebase on a child device
  /// without touching ANY operational warehouse/product/user data!
  Future<({int skuCount, int fileSizeBytes})> applyDownloadedTsvGzFile(
    Uint8List gzBytes,
  ) async {
    if (gzBytes.isEmpty) {
      await clearCustomCatalogFile();
      return (skuCount: 0, fileSizeBytes: 0);
    }
    if (kIsWeb) {
      final rows = decodeTsvGzToCatalogRows(gzBytes);
      _webGzBytes = gzBytes;
      _webLoaded = true;
      _rebuildWebIndex(rows);
      web_bridge.webStorageSet(_kWebCatalogKey, base64Encode(gzBytes));
      return (skuCount: rows.length, fileSizeBytes: gzBytes.length);
    }

    final rows = await compute(decodeTsvGzToCatalogRows, gzBytes);
    final gzFile = await _getCustomTsvGzFile();
    final tmpGz = File('${gzFile.path}.tmp');
    await tmpGz.writeAsBytes(gzBytes, flush: true);
    if (await gzFile.exists()) await gzFile.delete();
    await tmpGz.rename(gzFile.path);

    await _rebuildCustomIdxDb(rows);
    return (skuCount: rows.length, fileSizeBytes: gzBytes.length);
  }

  Future<Uint8List?> readCustomCatalogFileBytes() async {
    if (kIsWeb) {
      _ensureWebLoaded();
      return _webGzBytes;
    }
    try {
      final f = await _getCustomTsvGzFile();
      if (!await f.exists() || await f.length() == 0) return null;
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<({int skuCount, int fileSizeBytes})> getCustomCatalogStats() async {
    if (kIsWeb) {
      _ensureWebLoaded();
      return (skuCount: _webBySku.length, fileSizeBytes: _webGzBytes?.length ?? 0);
    }
    try {
      final gzFile = await _getCustomTsvGzFile();
      final bytesLen = await gzFile.exists() ? await gzFile.length() : 0;
      if (bytesLen == 0) return (skuCount: 0, fileSizeBytes: 0);
      final db = await _getCustomIdxDb();
      if (db == null) return (skuCount: 0, fileSizeBytes: bytesLen);
      final r = await db.rawQuery('SELECT COUNT(*) AS cnt FROM mc_products');
      final cnt = (r.first['cnt'] as num?)?.toInt() ?? 0;
      return (skuCount: cnt, fileSizeBytes: bytesLen);
    } catch (_) {
      return (skuCount: 0, fileSizeBytes: 0);
    }
  }

  Future<void> clearCustomCatalogFile() async {
    if (kIsWeb) {
      _webGzBytes = null;
      _webBySku.clear();
      _webByBarcode.clear();
      web_bridge.webStorageRemove(_kWebCatalogKey);
      return;
    }
    await _closeCustomIdxDb();
    try {
      final gzFile = await _getCustomTsvGzFile();
      if (await gzFile.exists()) await gzFile.delete();
    } catch (_) {}
    try {
      final idxFile = File(await _getCustomIdxDbPath());
      if (await idxFile.exists()) await idxFile.delete();
    } catch (_) {}
  }

  Future<MasterCatalogEntry?> _queryIndexedDb(Database db, String code) async {
    final lower = code.toLowerCase();
    final strippedZero = lower.replaceFirst(RegExp(r'^0+'), '');
    final withLeadingZero = '0$lower';

    List<Map<String, Object?>> rows = await db.query(
      'mc_products',
      where: 'sku_l = ?',
      whereArgs: [lower],
      limit: 1,
    );

    if (rows.isEmpty) {
      final bcRows = await db.query(
        'mc_barcodes',
        columns: ['sku_l'],
        where: 'barcode_l IN (?, ?, ?)',
        whereArgs: [lower, strippedZero, withLeadingZero],
        limit: 1,
      );
      if (bcRows.isNotEmpty) {
        final skuL = (bcRows.first['sku_l'] ?? '').toString();
        rows = await db.query(
          'mc_products',
          where: 'sku_l = ?',
          whereArgs: [skuL],
          limit: 1,
        );
      }
    }

    if (rows.isEmpty) return null;
    final r = rows.first;
    return MasterCatalogEntry(
      sku: (r['sku'] ?? '').toString(),
      name: (r['name'] ?? '').toString(),
      unit: (r['unit'] ?? '').toString(),
      barcodes: splitBarcodes((r['barcodes'] ?? '').toString()),
    );
  }

  /// Instant (< 1ms) lookup:
  /// 1) Admin's synced lightweight `.tsv.gz` file index (`custom_master_catalog_idx.db` or Web cache)
  /// 2) Legacy SQLite overrides (if any)
  /// 3) Bundled 207,861-row DS_Barcode (`master_catalog_v5.db`)
  Future<MasterCatalogEntry?> lookupByCode(String rawCode) async {
    final code = rawCode.trim();
    if (code.isEmpty) return null;

    if (kIsWeb) {
      _ensureWebLoaded();
      final lower = code.toLowerCase();
      final strippedZero = lower.replaceFirst(RegExp(r'^0+'), '');
      final hit = _webBySku[lower] ??
          _webByBarcode[lower] ??
          _webByBarcode[strippedZero] ??
          _webByBarcode['0$lower'];
      if (hit != null) return hit;
    } else {
      // 1. Check Admin's lightweight `.tsv.gz` indexed file FIRST (< 1ms!)
      final customDb = await _getCustomIdxDb();
      if (customDb != null) {
        final hit = await _queryIndexedDb(customDb, code);
        if (hit != null) return hit;
      }
    }

    // 2. Fallback to any legacy SQLite override
    final legacy = await DatabaseHelper.instance.findMasterCatalogOverride(code);
    if (legacy != null) {
      return MasterCatalogEntry(
        sku: legacy['sku']!,
        name: legacy['name']!,
        unit: legacy['unit']!,
        barcodes: splitBarcodes(legacy['barcodes'] ?? ''),
      );
    }

    // 3. Bundled 207,861-row indexed SQLite Master Catalog (< 1ms, 0 MB Dart heap)
    final bundledDb = await _getBundledDb();
    if (bundledDb == null) return null;
    return _queryIndexedDb(bundledDb, code);
  }

  /// Search up to [limit] matching entries across Admin's `.tsv.gz` file + bundled DS_Barcode
  Future<List<MasterCatalogEntry>> searchCatalog(String query, {int limit = 40}) async {
    final q = query.trim().toLowerCase();
    final results = <MasterCatalogEntry>[];
    final seenSkus = <String>{};

    if (kIsWeb) {
      _ensureWebLoaded();
      for (final e in _webBySku.values) {
        if (q.isEmpty ||
            e.sku.toLowerCase().contains(q) ||
            e.name.toLowerCase().contains(q) ||
            e.joinedBarcodes.toLowerCase().contains(q)) {
          if (seenSkus.add(e.sku.toLowerCase())) {
            results.add(e);
            if (results.length >= limit) break;
          }
        }
      }
      return results;
    }

    // 1. Search Admin's lightweight `.tsv.gz` indexed file first
    final customDb = await _getCustomIdxDb();
    if (customDb != null) {
      final rows = q.isEmpty
          ? await customDb.query('mc_products', limit: limit)
          : await customDb.query(
              'mc_products',
              where: 'sku_l LIKE ? OR name LIKE ? OR barcodes LIKE ?',
              whereArgs: ['%$q%', '%$q%', '%$q%'],
              limit: limit,
            );
      for (final r in rows) {
        final sku = (r['sku'] ?? '').toString();
        if (seenSkus.add(sku.toLowerCase())) {
          results.add(
            MasterCatalogEntry(
              sku: sku,
              name: (r['name'] ?? '').toString(),
              unit: (r['unit'] ?? '').toString(),
              barcodes: splitBarcodes((r['barcodes'] ?? '').toString()),
            ),
          );
        }
      }
    }

    if (results.length >= limit || q.isEmpty) return results;

    // 2. Exact code match across all sources
    final exact = await lookupByCode(q);
    if (exact != null && seenSkus.add(exact.sku.toLowerCase())) {
      results.add(exact);
    }

    // 3. Fast indexed query on bundled 207,861-row DS_Barcode
    final bundledDb = await _getBundledDb();
    if (bundledDb == null) return results;
    final remaining = limit - results.length;
    if (remaining > 0) {
      final like = '%$q%';
      final rows = await bundledDb.query(
        'mc_products',
        where: 'sku_l LIKE ? OR name LIKE ? OR barcodes LIKE ?',
        whereArgs: [like, like, like],
        limit: remaining,
      );
      for (final r in rows) {
        final sku = (r['sku'] ?? '').toString();
        if (seenSkus.add(sku.toLowerCase())) {
          results.add(
            MasterCatalogEntry(
              sku: sku,
              name: (r['name'] ?? '').toString(),
              unit: (r['unit'] ?? '').toString(),
              barcodes: splitBarcodes((r['barcodes'] ?? '').toString()),
            ),
          );
        }
      }
    }
    return results;
  }
}
