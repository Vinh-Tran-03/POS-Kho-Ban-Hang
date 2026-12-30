import 'dart:convert';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import '../db/database_helper.dart';
import '../models/models.dart';
import '../utils/business_logic.dart';
import 'master_catalog_service.dart';

class BulkImportRow {
  final String barcode;
  final String sku;
  final String name;
  final String warehouseName;
  final double quantity;
  final double costPrice;
  final double sellPrice;
  final String unit;
  final String category;
  final String importDate;
  final String? mfgDate;
  final String? expDate;

  const BulkImportRow({
    required this.barcode,
    required this.sku,
    required this.name,
    required this.warehouseName,
    required this.quantity,
    required this.costPrice,
    required this.sellPrice,
    required this.unit,
    required this.category,
    required this.importDate,
    this.mfgDate,
    this.expDate,
  });
}

class BulkImportResult {
  final int importedRows;
  final int uniqueProductsCount;
  final double totalQty;
  final int warehousesAffected;
  final List<String> skippedReasons;

  const BulkImportResult({
    required this.importedRows,
    this.uniqueProductsCount = 0,
    required this.totalQty,
    required this.warehousesAffected,
    this.skippedReasons = const [],
  });
}

/// Bulk Import Service supporting both Excel (.xlsx) and CSV (.csv) files
/// on both Android and iOS. Heavy file parsing runs in a background isolate
/// via compute() so large 1,500+ row files never freeze the UI.
class BulkImportService {
  /// Pick ONE or MULTIPLE .xlsx/.csv files at once so the UI can process them sequentially (file by file)
  static Future<List<({String fileName, String ext, Uint8List bytes})>?> pickMultipleFilesRaw() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
    );
    if (files.isEmpty) return null;
    final out = <({String fileName, String ext, Uint8List bytes})>[];
    for (final picked in files) {
      final bytes = await picked.readAsBytes();
      if (bytes.isEmpty) continue;
      out.add((
        fileName: picked.name,
        ext: (picked.extension ?? '').toLowerCase(),
        bytes: bytes,
      ));
    }
    if (out.isEmpty) {
      throw Exception('Không đọc được nội dung các file đã chọn.');
    }
    return out;
  }

  static Future<List<BulkImportRow>> parseFileBytes({
    required String ext,
    required Uint8List bytes,
  }) async {
    return ext == 'csv'
        ? await compute(parseCsvBytes, bytes)
        : await compute(parseExcelBytes, bytes);
  }

  static Future<({String fileName, List<BulkImportRow> rows})?> pickAndParseFile() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
    );
    if (files.isEmpty) return null;
    final picked = files.first;
    final bytes = await picked.readAsBytes();
    if (bytes.isEmpty) {
      throw Exception('Không đọc được nội dung file đã chọn.');
    }

    final ext = (picked.extension ?? '').toLowerCase();
    final rows = await parseFileBytes(ext: ext, bytes: bytes);
    return (fileName: picked.name, rows: rows);
  }

  static List<BulkImportRow> parseExcelBytes(Uint8List bytes) {
    final excel = Excel.decodeBytes(bytes);
    final allRows = <BulkImportRow>[];
    for (final sheetName in excel.tables.keys) {
      final sheet = excel.tables[sheetName];
      if (sheet == null || sheet.rows.isEmpty) continue;
      final matrix = sheet.rows
          .map(
            (r) => r.map((cell) => _cellToString(cell?.value)).toList(),
          )
          .where((r) => r.any((c) => c.trim().isNotEmpty))
          .toList();
      if (matrix.length >= 2) {
        allRows.addAll(_parseMatrix(matrix));
      }
    }
    return allRows;
  }

  static List<BulkImportRow> parseCsvBytes(Uint8List bytes) {
    String text = utf8.decode(bytes, allowMalformed: true);
    // Strip UTF-8 BOM if present
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    final rawLines = text
        .split(RegExp(r'\r?\n'))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (rawLines.length < 2) return [];

    // Auto-detect delimiter (comma vs semicolon) from header row
    final header = rawLines.first;
    final sep = ';'.allMatches(header).length > ','.allMatches(header).length ? ';' : ',';

    final matrix = rawLines.map((line) => _splitCsvLine(line, sep)).toList();
    return _parseMatrix(matrix);
  }

  static List<String> _splitCsvLine(String line, String sep) {
    final result = <String>[];
    final buf = StringBuffer();
    bool inQuotes = false;
    for (int i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == sep && !inQuotes) {
        result.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    result.add(buf.toString().trim());
    return result;
  }

  static String _cellToString(CellValue? value) {
    if (value == null) return '';
    if (value is TextCellValue) return value.value.toString().trim();
    if (value is IntCellValue) return value.value.toString();
    if (value is DoubleCellValue) {
      final d = value.value;
      if ((d - d.roundToDouble()).abs() < 0.0001) return d.toStringAsFixed(0);
      return d.toString();
    }
    if (value is DateCellValue) {
      return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    }
    return value.toString().trim();
  }

  static String _normHeader(String h) {
    return h
        .toLowerCase()
        .replaceAll('ă', 'a')
        .replaceAll('â', 'a')
        .replaceAll('á', 'a')
        .replaceAll('à', 'a')
        .replaceAll('ả', 'a')
        .replaceAll('ã', 'a')
        .replaceAll('ạ', 'a')
        .replaceAll('ắ', 'a')
        .replaceAll('ằ', 'a')
        .replaceAll('ẳ', 'a')
        .replaceAll('ẵ', 'a')
        .replaceAll('ặ', 'a')
        .replaceAll('ấ', 'a')
        .replaceAll('ầ', 'a')
        .replaceAll('ẩ', 'a')
        .replaceAll('ẫ', 'a')
        .replaceAll('ậ', 'a')
        .replaceAll('đ', 'd')
        .replaceAll('ê', 'e')
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('ẻ', 'e')
        .replaceAll('ẽ', 'e')
        .replaceAll('ẹ', 'e')
        .replaceAll('ế', 'e')
        .replaceAll('ề', 'e')
        .replaceAll('ể', 'e')
        .replaceAll('ễ', 'e')
        .replaceAll('ệ', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ì', 'i')
        .replaceAll('ỉ', 'i')
        .replaceAll('ĩ', 'i')
        .replaceAll('ị', 'i')
        .replaceAll('ô', 'o')
        .replaceAll('ơ', 'o')
        .replaceAll('ó', 'o')
        .replaceAll('ò', 'o')
        .replaceAll('ỏ', 'o')
        .replaceAll('õ', 'o')
        .replaceAll('ọ', 'o')
        .replaceAll('ố', 'o')
        .replaceAll('ồ', 'o')
        .replaceAll('ổ', 'o')
        .replaceAll('ỗ', 'o')
        .replaceAll('ộ', 'o')
        .replaceAll('ớ', 'o')
        .replaceAll('ờ', 'o')
        .replaceAll('ở', 'o')
        .replaceAll('ỡ', 'o')
        .replaceAll('ợ', 'o')
        .replaceAll('ư', 'u')
        .replaceAll('ú', 'u')
        .replaceAll('ù', 'u')
        .replaceAll('ủ', 'u')
        .replaceAll('ũ', 'u')
        .replaceAll('ụ', 'u')
        .replaceAll('ứ', 'u')
        .replaceAll('ừ', 'u')
        .replaceAll('ử', 'u')
        .replaceAll('ữ', 'u')
        .replaceAll('ự', 'u')
        .replaceAll('ý', 'y')
        .replaceAll('ỳ', 'y')
        .replaceAll('ỷ', 'y')
        .replaceAll('ỹ', 'y')
        .replaceAll('ỵ', 'y')
        .replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  static String? _parseOptionalDate(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) return s;
    final dm = RegExp(r'^(\d{1,2})[/\-](\d{1,2})[/\-](\d{4})$').firstMatch(s);
    if (dm != null) {
      final d = dm.group(1)!.padLeft(2, '0');
      final m = dm.group(2)!.padLeft(2, '0');
      final y = dm.group(3)!;
      return '$y-$m-$d';
    }
    return null;
  }

  static List<BulkImportRow> _parseMatrix(List<List<String>> matrix) {
    // Auto-detect the real header row within the first 10 rows (handles title banners on row 1!)
    int headerRowIdx = 0;
    int bestScore = -1;
    const headerHints = [
      'mavach', 'barcode', 'ean',
      'mahang', 'sku', 'masp', 'masanpham', 'art', 'itemcode',
      'tenhang', 'tensanpham', 'tensp', 'name', 'product', 'description',
      'soluong', 'qty', 'quantity',
    ];
    final scanLimit = matrix.length < 10 ? matrix.length : 10;
    for (int i = 0; i < scanLimit; i++) {
      final normRow = matrix[i].map(_normHeader).toList();
      int score = 0;
      for (final cell in normRow) {
        if (cell.isEmpty) continue;
        for (final h in headerHints) {
          if (cell == h || cell.contains(h)) {
            score++;
            break;
          }
        }
      }
      if (score > bestScore) {
        bestScore = score;
        headerRowIdx = i;
      }
    }

    final headers = matrix[headerRowIdx].map(_normHeader).toList();

    int colIndex(List<String> keys) {
      for (int i = 0; i < headers.length; i++) {
        for (final k in keys) {
          if (headers[i] == k || headers[i].contains(k)) return i;
        }
      }
      return -1;
    }

    final idxBarcode = colIndex(['mavach', 'barcode', 'ean', 'upc']);
    final idxSku = colIndex(['mahang', 'sku', 'masp', 'masanpham', 'artno', 'itemcode', 'art']);
    final idxName = colIndex(['tenhang', 'tensanpham', 'tensp', 'name', 'product', 'description', 'mota']);
    final idxWh = colIndex(['tenkho', 'makho', 'kho', 'warehouse']);
    final idxQty = colIndex(['soluong', 'slnhap', 'qty', 'quantity', 'sl']);
    final idxCost = colIndex(['giagoc', 'gianhap', 'giavon', 'cost']);
    final idxSell = colIndex(['giaban', 'dongia', 'price']);
    final idxUnit = colIndex(['quycach', 'donvi', 'dvt', 'unit']);
    final idxCat = colIndex(['danhmuc', 'nganhhang', 'nhomhang', 'category']);
    final idxImpDate = colIndex(['ngaynhap', 'importdate']);
    final idxMfg = colIndex(['nsx', 'ngaysanxuat', 'mfg']);
    final idxExp = colIndex(['hsd', 'hansudung', 'exp']);

    String cell(List<String> row, int idx) =>
        (idx >= 0 && idx < row.length) ? row[idx].trim() : '';

    final today = toIsoDate();
    final rows = <BulkImportRow>[];

    for (int r = headerRowIdx + 1; r < matrix.length; r++) {
      final row = matrix[r];
      final barcode = cell(row, idxBarcode);
      final rawSku = cell(row, idxSku);
      final name = cell(row, idxName);
      final qty = parseQty(cell(row, idxQty)) ?? 0.0;

      if ((name.isEmpty && barcode.isEmpty && rawSku.isEmpty) || qty < 0) {
        continue;
      }

      final resolvedSku = rawSku.isNotEmpty
          ? rawSku
          : (barcode.isNotEmpty
              ? generateUniqueSkuFromBarcode(barcode)
              : 'MH${(100000 + r).toString()}');

      final cost = parseQty(cell(row, idxCost)) ?? 0.0;
      final sell = parseQty(cell(row, idxSell)) ?? cost;

      rows.add(
        BulkImportRow(
          barcode: barcode,
          sku: resolvedSku,
          name: name.isNotEmpty ? name : 'SP $resolvedSku',
          warehouseName: cell(row, idxWh),
          quantity: qty,
          costPrice: cost,
          sellPrice: sell,
          unit: cell(row, idxUnit),
          category: cell(row, idxCat).isEmpty ? 'Khác' : cell(row, idxCat),
          importDate: _parseOptionalDate(cell(row, idxImpDate)) ?? today,
          mfgDate: _parseOptionalDate(cell(row, idxMfg)),
          expDate: _parseOptionalDate(cell(row, idxExp)),
        ),
      );
    }
    return rows;
  }

  /// Auto-fill missing Barcode and Quy cách (unit) — and fallback Name — from Master Catalog
  /// (Admin's uploaded `.tsv.gz` file first, then bundled 207,861-row DS_Barcode) using SKU.
  static Future<List<BulkImportRow>> enrichRowsWithCatalog(
    List<BulkImportRow> rows, {
    Future<MasterCatalogEntry?> Function(String sku)? lookupFn,
  }) async {
    final lookup = lookupFn ?? MasterCatalogService.instance.lookupByCode;
    final cache = <String, MasterCatalogEntry?>{};
    final out = <BulkImportRow>[];

    for (final r in rows) {
      final needBarcode = r.barcode.trim().isEmpty;
      final needUnit = r.unit.trim().isEmpty;
      final needName = r.name.trim().isEmpty || r.name.trim() == 'SP ${r.sku}';

      if ((!needBarcode && !needUnit && !needName) || r.sku.trim().isEmpty) {
        out.add(r);
        continue;
      }

      final skuKey = r.sku.trim().toUpperCase();
      MasterCatalogEntry? hit;
      if (cache.containsKey(skuKey)) {
        hit = cache[skuKey];
      } else {
        try {
          hit = await lookup(r.sku.trim());
        } catch (_) {
          hit = null;
        }
        cache[skuKey] = hit;
      }

      if (hit == null) {
        out.add(r);
        continue;
      }

      out.add(
        BulkImportRow(
          barcode: needBarcode && hit.joinedBarcodes.isNotEmpty
              ? hit.joinedBarcodes
              : r.barcode,
          sku: r.sku,
          name: needName && hit.name.isNotEmpty ? hit.name : r.name,
          warehouseName: r.warehouseName,
          quantity: r.quantity,
          costPrice: r.costPrice,
          sellPrice: r.sellPrice,
          unit: needUnit && hit.unit.isNotEmpty ? hit.unit : r.unit,
          category: r.category,
          importDate: r.importDate,
          mfgDate: r.mfgDate,
          expDate: r.expDate,
        ),
      );
    }
    return out;
  }

  /// Commit parsed Excel/CSV rows into SQLite in auto-chunked 300-row batches + instant Firebase sync
  static Future<BulkImportResult> commitRows({
    required List<BulkImportRow> rows,
    required Warehouse? fallbackWarehouse,
    required AppUser actor,
    required String securityStaff,
    required String categoryStaff,
    required String lpStaff,
    required String fmOndutyStaff,
    required String note,
    bool forceLiquor = false,
    void Function(int processedRows, int totalRows, int currentBatch, int totalBatches)? onProgress,
  }) async {
    final enrichedRows = await enrichRowsWithCatalog(rows);
    final payload = enrichedRows
        .map(
          (r) => {
            'barcode': r.barcode,
            'sku': r.sku,
            'name': r.name,
            'warehouseName': r.warehouseName,
            'quantity': r.quantity,
            'costPrice': r.costPrice,
            'sellPrice': r.sellPrice,
            'unit': r.unit,
            'category': r.category,
            'importDate': r.importDate,
            'mfgDate': r.mfgDate,
            'expDate': r.expDate,
          },
        )
        .toList();

    final res = await DatabaseHelper.instance.bulkImportAtomic(
      rows: payload,
      fallbackWarehouse: fallbackWarehouse,
      actor: actor,
      securityStaff: securityStaff,
      categoryStaff: categoryStaff,
      lpStaff: lpStaff,
      fmOndutyStaff: fmOndutyStaff,
      note: note,
      forceLiquor: forceLiquor,
      onProgress: onProgress,
    );

    return BulkImportResult(
      importedRows: res.importedRows,
      uniqueProductsCount: res.uniqueProductsCount,
      totalQty: res.totalQty,
      warehousesAffected: res.warehousesAffected,
    );
  }

  /// Pick a .csv or .xlsx file containing a list of SKUs (Mã hàng) to bulk delete
  static Future<({String fileName, List<String> skus})?> pickAndParseDeleteSkusFile() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['csv', 'xlsx'],
    );
    if (files.isEmpty) return null;
    final picked = files.first;
    final bytes = await picked.readAsBytes();
    if (bytes.isEmpty) {
      throw Exception('Không đọc được nội dung file đã chọn.');
    }
    final ext = (picked.extension ?? '').toLowerCase();
    final skus = ext == 'csv'
        ? parseDeleteSkusCsvBytes(bytes)
        : parseDeleteSkusExcelBytes(bytes);
    return (fileName: picked.name, skus: skus);
  }

  static List<String> parseDeleteSkusCsvBytes(Uint8List bytes) {
    String text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    final rawLines = text
        .split(RegExp(r'\r?\n'))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (rawLines.isEmpty) return [];

    final header = rawLines.first;
    final sep = ';'.allMatches(header).length > ','.allMatches(header).length ? ';' : ',';
    final matrix = rawLines.map((line) => _splitCsvLine(line, sep)).toList();
    return _extractSkusFromMatrix(matrix);
  }

  static List<String> parseDeleteSkusExcelBytes(Uint8List bytes) {
    final excel = Excel.decodeBytes(bytes);
    for (final sheetName in excel.tables.keys) {
      final sheet = excel.tables[sheetName];
      if (sheet == null || sheet.rows.isEmpty) continue;
      final matrix = sheet.rows
          .map((r) => r.map((cell) => _cellToString(cell?.value)).toList())
          .where((r) => r.any((c) => c.trim().isNotEmpty))
          .toList();
      if (matrix.isNotEmpty) {
        return _extractSkusFromMatrix(matrix);
      }
    }
    return [];
  }

  static List<String> parseDeleteSkusFromText(String rawText) {
    final parts = rawText.split(RegExp(r'[\r\n,;]+'));
    final seen = <String>{};
    final result = <String>[];
    for (final p in parts) {
      final clean = p.trim();
      if (clean.isEmpty) continue;
      if (seen.add(clean.toLowerCase())) {
        result.add(clean);
      }
    }
    return result;
  }

  static List<String> _extractSkusFromMatrix(List<List<String>> matrix) {
    if (matrix.isEmpty) return [];
    final firstRowNorm = matrix.first.map(_normHeader).toList();
    int skuCol = -1;
    const skuKeys = ['mahang', 'sku', 'masp', 'masanpham', 'code'];
    for (int i = 0; i < firstRowNorm.length; i++) {
      for (final k in skuKeys) {
        if (firstRowNorm[i] == k || firstRowNorm[i].contains(k)) {
          skuCol = i;
          break;
        }
      }
      if (skuCol >= 0) break;
    }

    final startRow = skuCol >= 0 ? 1 : 0;
    final col = skuCol >= 0 ? skuCol : 0;
    final seen = <String>{};
    final result = <String>[];

    for (int r = startRow; r < matrix.length; r++) {
      final row = matrix[r];
      if (col >= row.length) continue;
      final val = row[col].trim();
      if (val.isEmpty) continue;
      if (seen.add(val.toLowerCase())) {
        result.add(val);
      }
    }
    return result;
  }
}
