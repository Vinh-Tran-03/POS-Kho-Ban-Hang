// =============================================================================
// CƠ SỞ DỮ LIỆU SQLITE CỤC BỘ (lib/db/database_helper.dart) — Schema v8 (10 bảng)
// - Quản lý: Tài khoản (users), Kho (warehouses), Sản phẩm đa barcode (products),
//   Tồn kho theo từng kho/lô (warehouse_stocks), Phiếu Nhập/Xuất/Chuyển kho,
//   Thông báo theo ngày (activity_notifications), Cấu hình (app_settings) & Tin nhắn (chat_messages).
// - Lưu ý quan trọng: luôn dùng nháy đơn '' cho chuỗi rỗng trong SQL để chạy tốt trên Web WASM.
// =============================================================================
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import '../models/models.dart';
import '../services/firebase_realtime_sync.dart';
import '../services/master_catalog_service.dart';
import '../utils/business_logic.dart';

class DatabaseHelper {
  DatabaseHelper._();
  static final DatabaseHelper instance = DatabaseHelper._();

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final fullPath = kIsWeb
        ? 'pos_flutter_production.db'
        : p.join(await getDatabasesPath(), 'pos_flutter_production.db');
    _db = await openDatabase(
      fullPath,
      version: 8,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    return _db!;
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS app_settings (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
      ''');
      try {
        await db.execute(
          'ALTER TABLE stock_transaction_items ADD COLUMN warehouse_id INTEGER',
        );
      } catch (_) {}
      try {
        await db.execute(
          'ALTER TABLE stock_transaction_items ADD COLUMN warehouse_name TEXT',
        );
      } catch (_) {}
    }
    if (oldVersion < 3) {
      try {
        await db.execute(
          'ALTER TABLE users ADD COLUMN is_locked INTEGER NOT NULL DEFAULT 0',
        );
      } catch (_) {}
    }
    if (oldVersion < 4) {
      try {
        await db.execute(
          'ALTER TABLE products ADD COLUMN is_liquor INTEGER NOT NULL DEFAULT 0',
        );
      } catch (_) {}
    }
    if (oldVersion < 5) {
      // Allow 1 Mã hàng (SKU) to store multiple comma-separated Barcodes
      try {
        await db.execute('DROP INDEX IF EXISTS idx_products_barcode');
      } catch (_) {}
      try {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_ws_product ON warehouse_stocks(product_id)');
        await db.execute('CREATE INDEX IF NOT EXISTS idx_ws_warehouse ON warehouse_stocks(warehouse_id)');
      } catch (_) {}
    }
    if (oldVersion < 6) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS master_catalog_custom (
          sku TEXT PRIMARY KEY,
          barcodes TEXT,
          name TEXT NOT NULL,
          unit TEXT,
          updated_at TEXT NOT NULL
        )
      ''');
    }
    if (oldVersion < 7) {
      // Clean accidental 63k-row DS_Barcode duplication (bundled SQLite already has all 207,861 rows!)
      try {
        final cntRes = await db.rawQuery('SELECT COUNT(*) AS cnt FROM master_catalog_custom');
        final cnt = (cntRes.first['cnt'] as num?)?.toInt() ?? 0;
        if (cnt > 5000) {
          await db.delete('master_catalog_custom');
        }
      } catch (_) {}
    }
    if (oldVersion < 8) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS chat_messages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          room_id TEXT NOT NULL,
          sender_username TEXT NOT NULL,
          sender_name TEXT NOT NULL,
          sender_role TEXT NOT NULL DEFAULT 'staff',
          recipient_username TEXT NOT NULL DEFAULT '',
          message_type TEXT NOT NULL DEFAULT 'text',
          content TEXT NOT NULL,
          created_at TEXT NOT NULL,
          is_read INTEGER NOT NULL DEFAULT 0
        )
      ''');
      try {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_chat_room ON chat_messages(room_id)');
      } catch (_) {}
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL UNIQUE,
        password TEXT NOT NULL,
        full_name TEXT NOT NULL,
        role TEXT NOT NULL DEFAULT 'staff',
        is_locked INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE warehouses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        code TEXT NOT NULL UNIQUE,
        name TEXT NOT NULL,
        description TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE products (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        barcode TEXT,
        sku TEXT,
        name TEXT NOT NULL,
        category TEXT,
        unit TEXT,
        cost_price REAL NOT NULL DEFAULT 0,
        sell_price REAL NOT NULL DEFAULT 0,
        discount_percent REAL NOT NULL DEFAULT 0,
        is_liquor INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute(
      "CREATE UNIQUE INDEX idx_products_sku ON products(sku) WHERE sku IS NOT NULL AND sku != ''",
    );

    await db.execute('''
      CREATE TABLE warehouse_stocks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        warehouse_id INTEGER NOT NULL,
        product_id INTEGER NOT NULL,
        quantity INTEGER NOT NULL DEFAULT 0,
        import_date TEXT,
        mfg_date TEXT,
        exp_date TEXT,
        updated_at TEXT NOT NULL,
        UNIQUE(warehouse_id, product_id)
      )
    ''');

    await db.execute('''
      CREATE TABLE stock_transactions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        invoice_no TEXT NOT NULL,
        warehouse_id INTEGER NOT NULL,
        tx_date TEXT NOT NULL,
        tx_time TEXT NOT NULL,
        total_qty INTEGER NOT NULL DEFAULT 0,
        total_amount REAL NOT NULL DEFAULT 0,
        note TEXT,
        security_staff TEXT,
        category_staff TEXT,
        lp_staff TEXT,
        fm_onduty_staff TEXT,
        created_by_user_id INTEGER,
        created_by_name TEXT,
        created_by_role TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE stock_transaction_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        transaction_id INTEGER NOT NULL,
        product_id INTEGER,
        warehouse_id INTEGER,
        warehouse_name TEXT,
        sku TEXT,
        product_name TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        unit_price REAL NOT NULL DEFAULT 0,
        import_date TEXT,
        mfg_date TEXT,
        exp_date TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE activity_notifications (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        body TEXT NOT NULL,
        type TEXT NOT NULL,
        warehouse_name TEXT,
        actor_name TEXT,
        actor_role TEXT,
        is_read INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE master_catalog_custom (
        sku TEXT PRIMARY KEY,
        barcodes TEXT,
        name TEXT NOT NULL,
        unit TEXT,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE chat_messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        room_id TEXT NOT NULL,
        sender_username TEXT NOT NULL,
        sender_name TEXT NOT NULL,
        sender_role TEXT NOT NULL DEFAULT 'staff',
        recipient_username TEXT NOT NULL DEFAULT '',
        message_type TEXT NOT NULL DEFAULT 'text',
        content TEXT NOT NULL,
        created_at TEXT NOT NULL,
        is_read INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('CREATE INDEX idx_chat_room ON chat_messages(room_id)');

    await _seedInitialData(db);
  }

  Future<void> _seedInitialData(Database db) async {
    final nowStr = toIsoDateTime();

    // Production database: keep ONLY the root Admin account.
    // All warehouses, products, stocks, staff accounts, and transactions come
    // strictly from real user input and real-time Firebase sync.
    await db.insert('users', {
      'username': 'Admin',
      'password': 'admin123',
      'full_name': 'Quản lý Hệ thống',
      'role': 'admin',
      'is_locked': 0,
      'created_at': nowStr,
    });
  }

  // ===========================================================================
  // AUTH & USERS
  // ===========================================================================

  Future<AppUser?> login(String username, String password) async {
    final db = await database;
    final rows = await db.query(
      'users',
      where: 'LOWER(username) = LOWER(?) AND password = ?',
      whereArgs: [username.trim(), password],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return AppUser.fromMap(rows.first);
  }

  Future<List<AppUser>> getUsers() async {
    final db = await database;
    final rows = await db.query('users', orderBy: 'role ASC, id ASC');
    return rows.map(AppUser.fromMap).toList();
  }

  Future<void> createUser({
    required String username,
    required String password,
    required String fullName,
    required String role,
  }) async {
    final db = await database;
    await db.insert('users', {
      'username': username.trim(),
      'password': password,
      'full_name': fullName.trim(),
      'role': role,
      'created_at': toIsoDateTime(),
    });
  }

  Future<AppUser?> getUserById(int userId) async {
    final db = await database;
    final rows = await db.query('users', where: 'id = ?', whereArgs: [userId], limit: 1);
    return rows.isEmpty ? null : AppUser.fromMap(rows.first);
  }

  Future<void> setUserLocked(int userId, bool locked) async {
    final db = await database;
    await db.update(
      'users',
      {'is_locked': locked ? 1 : 0},
      where: 'id = ? AND LOWER(username) != ?',
      whereArgs: [userId, 'admin'],
    );
    FirebaseRealtimeSync.instance.pushNow();
  }

  Future<void> deleteUser(int userId) async {
    final db = await database;
    await db.delete('users', where: 'id = ? AND LOWER(username) != ?', whereArgs: [userId, 'admin']);
    FirebaseRealtimeSync.instance.pushNow();
  }

  // ===========================================================================
  // WAREHOUSES
  // ===========================================================================

  Future<List<Warehouse>> getWarehouses() async {
    final db = await database;
    final rows = await db.query('warehouses', orderBy: 'id ASC');
    return rows.map(Warehouse.fromMap).toList();
  }

  Future<int> createWarehouse({
    required String code,
    required String name,
    String description = '',
  }) async {
    final db = await database;
    return db.insert('warehouses', {
      'code': code.trim().toUpperCase(),
      'name': name.trim(),
      'description': description.trim(),
      'created_at': toIsoDateTime(),
    });
  }

  Future<void> updateWarehouse(
    int id, {
    required String code,
    required String name,
    String description = '',
  }) async {
    final db = await database;
    await db.update(
      'warehouses',
      {
        'code': code.trim().toUpperCase(),
        'name': name.trim(),
        'description': description.trim(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> deleteWarehouse(int id) async {
    final db = await database;
    await db.delete('warehouse_stocks', where: 'warehouse_id = ?', whereArgs: [id]);
    await db.delete('warehouses', where: 'id = ?', whereArgs: [id]);
  }

  // ===========================================================================
  // PRODUCTS & PER-WAREHOUSE STOCKS
  // ===========================================================================

  Future<List<ProductItem>> getAllProducts() async {
    final db = await database;
    final rows = await db.query('products', orderBy: 'updated_at DESC, id DESC');
    return rows.map(ProductItem.fromMap).toList();
  }

  Future<ProductItem?> findProductByCode(String code) async {
    final db = await database;
    final c = code.trim();
    if (c.isEmpty) return null;
    final lowerC = c.toLowerCase();

    // 1. Exact case-insensitive SKU match OR exact token inside multi-barcode list (SINGLE QUOTES for SQLite!)
    final rows = await db.query(
      'products',
      where:
          "LOWER(TRIM(COALESCE(sku, ''))) = ? OR "
          "LOWER(TRIM(COALESCE(barcode, ''))) = ? OR "
          "',' || REPLACE(LOWER(COALESCE(barcode, '')), ' ', '') || ',' LIKE ?",
      whereArgs: [lowerC, lowerC, '%,$lowerC,%'],
      limit: 1,
    );
    if (rows.isNotEmpty) return ProductItem.fromMap(rows.first);

    // 2. Try leading-zero barcode variant (e.g., 0893... vs 893...) & deterministic SKU
    final strippedZero = lowerC.replaceFirst(RegExp(r'^0+'), '');
    final withLeadingZero = '0$lowerC';
    final autoSku = generateUniqueSkuFromBarcode(c).toLowerCase();
    final rows2 = await db.query(
      'products',
      where:
          "',' || REPLACE(LOWER(COALESCE(barcode, '')), ' ', '') || ',' LIKE ? OR "
          "',' || REPLACE(LOWER(COALESCE(barcode, '')), ' ', '') || ',' LIKE ? OR "
          "LOWER(TRIM(COALESCE(sku, ''))) = ?",
      whereArgs: ['%,$strippedZero,%', '%,$withLeadingZero,%', autoSku],
      limit: 1,
    );
    if (rows2.isNotEmpty) return ProductItem.fromMap(rows2.first);
    return null;
  }

  /// Checks whether a Mã hàng (SKU) is already used by any product (optionally excluding one productId)
  Future<bool> isSkuTaken(String sku, {int? excludeProductId}) async {
    final s = sku.trim();
    if (s.isEmpty) return false;
    final db = await database;
    final rows = await db.query(
      'products',
      columns: ['id'],
      where: excludeProductId != null
          ? "LOWER(TRIM(COALESCE(sku, ''))) = LOWER(?) AND id != ?"
          : "LOWER(TRIM(COALESCE(sku, ''))) = LOWER(?)",
      whereArgs: excludeProductId != null ? [s, excludeProductId] : [s],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Generates a 6-digit numeric Mã hàng from barcode guaranteed NOT to duplicate any existing SKU in DB
  Future<String> generateUnique6DigitSku(String barcode) async {
    for (int salt = 0; salt < 100; salt++) {
      final candidate = generate6DigitSkuFromBarcode(barcode, salt: salt);
      if (!await isSkuTaken(candidate)) {
        return candidate;
      }
    }
    return generate6DigitSkuFromBarcode(
      '${barcode}_${DateTime.now().millisecondsSinceEpoch}',
    );
  }

  Future<int> createProduct({
    required String barcode,
    required String sku,
    required String name,
    required String category,
    required String unit,
    required double costPrice,
    required double sellPrice,
    double discountPercent = 0,
    bool? isLiquor,
  }) async {
    final db = await database;
    final nowStr = toIsoDateTime();
    final resolvedLiquor = isLiquor ??
        isLikelyLiquorProduct(name: name, category: category);
    return db.insert('products', {
      'barcode': barcode.trim().isEmpty ? null : barcode.trim(),
      'sku': sku.trim().isEmpty ? null : sku.trim(),
      'name': name.trim(),
      'category': category.trim().isEmpty ? 'Khác' : category.trim(),
      'unit': unit.trim(),
      'cost_price': costPrice,
      'sell_price': sellPrice,
      'discount_percent': discountPercent,
      'is_liquor': resolvedLiquor ? 1 : 0,
      'created_at': nowStr,
      'updated_at': nowStr,
    });
  }

  Future<void> updateProduct(
    int id, {
    required String barcode,
    required String sku,
    required String name,
    required String category,
    required String unit,
    required double costPrice,
    required double sellPrice,
    double discountPercent = 0,
    bool? isLiquor,
  }) async {
    final db = await database;
    final data = <String, Object?>{
      'barcode': barcode.trim().isEmpty ? null : barcode.trim(),
      'sku': sku.trim().isEmpty ? null : sku.trim(),
      'name': name.trim(),
      'category': category.trim().isEmpty ? 'Khác' : category.trim(),
      'unit': unit.trim(),
      'cost_price': costPrice,
      'sell_price': sellPrice,
      'discount_percent': discountPercent,
      'updated_at': toIsoDateTime(),
    };
    if (isLiquor != null) {
      data['is_liquor'] = isLiquor ? 1 : 0;
    }
    await db.update(
      'products',
      data,
      where: 'id = ?',
      whereArgs: [id],
    );
    FirebaseRealtimeSync.instance.pushNow();
  }

  /// Create or add a Strong Liquor product into a specific warehouse and sync immediately
  Future<void> addOrUpdateLiquorStock({
    required int warehouseId,
    required String barcode,
    required String sku,
    required String name,
    required String unit,
    required double quantity,
    required double costPrice,
    required double sellPrice,
    String? mfgDate,
    String? expDate,
  }) async {
    final db = await database;
    final nowStr = toIsoDateTime();
    final today = toIsoDate();

    await db.transaction((txn) async {
      int? prodId;
      if (barcode.trim().isNotEmpty) {
        final r = await txn.query(
          'products',
          columns: ['id'],
          where: 'LOWER(TRIM(barcode)) = LOWER(TRIM(?))',
          whereArgs: [barcode.trim()],
          limit: 1,
        );
        if (r.isNotEmpty) prodId = r.first['id'] as int;
      }
      if (prodId == null && sku.trim().isNotEmpty) {
        final r = await txn.query(
          'products',
          columns: ['id'],
          where: 'LOWER(TRIM(sku)) = LOWER(TRIM(?))',
          whereArgs: [sku.trim()],
          limit: 1,
        );
        if (r.isNotEmpty) prodId = r.first['id'] as int;
      }

      if (prodId == null) {
        prodId = await txn.insert('products', {
          'barcode': barcode.trim().isEmpty ? null : barcode.trim(),
          'sku': sku.trim().isEmpty ? null : sku.trim(),
          'name': name.trim(),
          'category': 'Rượu mạnh',
          'unit': unit.trim(),
          'cost_price': costPrice,
          'sell_price': sellPrice,
          'discount_percent': 0,
          'is_liquor': 1,
          'created_at': nowStr,
          'updated_at': nowStr,
        });
      } else {
        await txn.update(
          'products',
          {
            'is_liquor': 1,
            'name': name.trim(),
            'unit': unit.trim(),
            'cost_price': costPrice,
            'sell_price': sellPrice,
            'updated_at': nowStr,
          },
          where: 'id = ?',
          whereArgs: [prodId],
        );
      }

      final existingStock = await txn.query(
        'warehouse_stocks',
        where: 'warehouse_id = ? AND product_id = ?',
        whereArgs: [warehouseId, prodId],
        limit: 1,
      );
      if (existingStock.isEmpty) {
        await txn.insert('warehouse_stocks', {
          'warehouse_id': warehouseId,
          'product_id': prodId,
          'quantity': quantity,
          'import_date': today,
          'mfg_date': (mfgDate ?? '').trim().isEmpty ? null : mfgDate!.trim(),
          'exp_date': (expDate ?? '').trim().isEmpty ? null : expDate!.trim(),
          'updated_at': nowStr,
        });
      } else {
        final curQty = (existingStock.first['quantity'] as num?)?.toDouble() ?? 0.0;
        await txn.update(
          'warehouse_stocks',
          {
            'quantity': curQty + quantity,
            'import_date': today,
            'mfg_date': (mfgDate ?? '').trim().isEmpty
                ? existingStock.first['mfg_date']
                : mfgDate!.trim(),
            'exp_date': (expDate ?? '').trim().isEmpty
                ? existingStock.first['exp_date']
                : expDate!.trim(),
            'updated_at': nowStr,
          },
          where: 'id = ?',
          whereArgs: [existingStock.first['id']],
        );
      }
    });
    FirebaseRealtimeSync.instance.pushNow();
  }

  /// Atomically transfer a list of products between two warehouses (fromWarehouse -> toWarehouse)
  Future<void> transferStockBetweenWarehouses({
    required Warehouse fromWarehouse,
    required Warehouse toWarehouse,
    required AppUser actor,
    required List<({int productId, String sku, String name, double quantity})> items,
    String note = '',
  }) async {
    if (items.isEmpty || fromWarehouse.id == toWarehouse.id) return;
    final db = await database;
    final nowStr = toIsoDateTime();
    final today = toIsoDate();
    double totalQty = 0;

    await db.transaction((txn) async {
      for (final item in items) {
        if (item.quantity <= 0) continue;
        totalQty += item.quantity;

        // 1. Deduct from source warehouse
        final srcRows = await txn.query(
          'warehouse_stocks',
          where: 'warehouse_id = ? AND product_id = ?',
          whereArgs: [fromWarehouse.id, item.productId],
          limit: 1,
        );
        String? srcMfg;
        String? srcExp;
        String? srcImp;
        if (srcRows.isNotEmpty) {
          final row = srcRows.first;
          final curQty = (row['quantity'] as num?)?.toDouble() ?? 0.0;
          srcMfg = row['mfg_date'] as String?;
          srcExp = row['exp_date'] as String?;
          srcImp = row['import_date'] as String?;
          await txn.update(
            'warehouse_stocks',
            {'quantity': curQty - item.quantity, 'updated_at': nowStr},
            where: 'id = ?',
            whereArgs: [row['id']],
          );
        } else {
          await txn.insert('warehouse_stocks', {
            'warehouse_id': fromWarehouse.id,
            'product_id': item.productId,
            'quantity': -item.quantity,
            'import_date': today,
            'updated_at': nowStr,
          });
        }

        // 2. Add to destination warehouse
        final dstRows = await txn.query(
          'warehouse_stocks',
          where: 'warehouse_id = ? AND product_id = ?',
          whereArgs: [toWarehouse.id, item.productId],
          limit: 1,
        );
        if (dstRows.isNotEmpty) {
          final row = dstRows.first;
          final curQty = (row['quantity'] as num?)?.toDouble() ?? 0.0;
          await txn.update(
            'warehouse_stocks',
            {
              'quantity': curQty + item.quantity,
              'import_date': srcImp ?? row['import_date'] ?? today,
              'mfg_date': row['mfg_date'] ?? srcMfg,
              'exp_date': row['exp_date'] ?? srcExp,
              'updated_at': nowStr,
            },
            where: 'id = ?',
            whereArgs: [row['id']],
          );
        } else {
          await txn.insert('warehouse_stocks', {
            'warehouse_id': toWarehouse.id,
            'product_id': item.productId,
            'quantity': item.quantity,
            'import_date': srcImp ?? today,
            'mfg_date': srcMfg,
            'exp_date': srcExp,
            'updated_at': nowStr,
          });
        }
      }

      // 2b. Record official Transfer transaction (type = 'transfer') for Báo cáo Chuyển kho & Excel export
      final now = DateTime.now();
      final timeStr = toTimeHm(now);
      final invNo = 'CK${today.replaceAll('-', '')}-${now.millisecondsSinceEpoch.toString().substring(9)}';
      final routeLabel = '${fromWarehouse.name} → ${toWarehouse.name}';
      final txId = await txn.insert('stock_transactions', {
        'type': 'transfer',
        'invoice_no': invNo,
        'warehouse_id': fromWarehouse.id,
        'tx_date': today,
        'tx_time': timeStr,
        'total_qty': totalQty,
        'total_amount': 0.0,
        'note': note.trim().isEmpty ? 'Chuyển kho: $routeLabel' : '${note.trim()} ($routeLabel)',
        'security_staff': actor.fullName,
        'category_staff': fromWarehouse.name,
        'lp_staff': toWarehouse.name,
        'fm_onduty_staff': '',
        'created_by_user_id': actor.id,
        'created_by_name': actor.fullName,
        'created_by_role': actor.role,
        'created_at': nowStr,
      });

      for (final item in items) {
        if (item.quantity <= 0) continue;
        await txn.insert('stock_transaction_items', {
          'transaction_id': txId,
          'product_id': item.productId,
          'warehouse_id': toWarehouse.id,
          'warehouse_name': routeLabel,
          'sku': item.sku,
          'product_name': item.name,
          'quantity': item.quantity,
          'unit_price': 0.0,
          'import_date': today,
          'mfg_date': null,
          'exp_date': null,
        });
      }

      // 3. Log activity notification for Manager
      final summary = items
          .map((e) => '${e.name} (${formatQty(e.quantity)})')
          .take(3)
          .join(', ');
      final extra = items.length > 3 ? ' +${items.length - 3} SP' : '';
      await txn.insert('activity_notifications', {
        'title': 'Chuyển kho $invNo: $routeLabel',
        'body':
            '${actor.fullName} đã chuyển ${formatQty(totalQty)} SP: $summary$extra${note.trim().isNotEmpty ? " • Ghi chú: ${note.trim()}" : ""}',
        'type': 'info',
        'warehouse_name': routeLabel,
        'actor_name': actor.fullName,
        'actor_role': actor.role,
        'is_read': 0,
        'created_at': nowStr,
      });
    });

    FirebaseRealtimeSync.instance.pushNow();
  }

  Future<void> deleteProductPermanently(int productId) async {
    FirebaseRealtimeSync.instance.beginLocalWrite();
    try {
      final db = await database;
      await db.transaction((txn) async {
        await txn.delete('warehouse_stocks', where: 'product_id = ?', whereArgs: [productId]);
        await txn.delete('products', where: 'id = ?', whereArgs: [productId]);
      });
    } finally {
      FirebaseRealtimeSync.instance.endLocalWrite();
    }
    await FirebaseRealtimeSync.instance.pushNow(force: true);
  }

  /// Bulk delete products (and all their warehouse_stocks) by a list of SKUs (Mã hàng) or Barcodes.
  /// Locks background pulls during deletion and awaits forced push to Firebase so deletions NEVER revert!
  Future<({int deletedCount, List<String> notFoundSkus})> deleteProductsBySkus(
    List<String> skus,
  ) async {
    final normalized = <String>[];
    final seen = <String>{};
    for (final s in skus) {
      final clean = s.trim();
      if (clean.isEmpty) continue;
      final key = clean.toLowerCase();
      if (seen.add(key)) {
        normalized.add(clean);
      }
    }
    if (normalized.isEmpty) {
      return (deletedCount: 0, notFoundSkus: <String>[]);
    }

    int deletedCount = 0;
    final notFound = <String>[];

    FirebaseRealtimeSync.instance.beginLocalWrite();
    try {
      final db = await database;
      await db.transaction((txn) async {
        for (final code in normalized) {
          final lowerCode = code.toLowerCase();
          final rows = await txn.query(
            'products',
            columns: ['id'],
            where:
                "LOWER(TRIM(COALESCE(sku, ''))) = ? OR "
                "LOWER(TRIM(COALESCE(barcode, ''))) = ? OR "
                "',' || REPLACE(LOWER(COALESCE(barcode, '')), ' ', '') || ',' LIKE ?",
            whereArgs: [lowerCode, lowerCode, '%,$lowerCode,%'],
          );
          if (rows.isEmpty) {
            notFound.add(code);
            continue;
          }
          for (final r in rows) {
            final pid = r['id'] as int;
            await txn.delete('warehouse_stocks', where: 'product_id = ?', whereArgs: [pid]);
            await txn.delete('products', where: 'id = ?', whereArgs: [pid]);
            deletedCount++;
          }
        }
      });
    } finally {
      FirebaseRealtimeSync.instance.endLocalWrite();
    }

    if (deletedCount > 0) {
      await FirebaseRealtimeSync.instance.pushNow(force: true);
    }
    return (deletedCount: deletedCount, notFoundSkus: notFound);
  }

  /// Returns separate per-warehouse stock rows (NEVER merges quantities across warehouses!)
  Future<List<WarehouseStockEntry>> getWarehouseStocks({
    int? warehouseId,
    String? searchQuery,
    bool liquorOnly = false,
  }) async {
    final db = await database;
    final whereParts = <String>[];
    final args = <dynamic>[];

    if (warehouseId != null) {
      whereParts.add('ws.warehouse_id = ?');
      args.add(warehouseId);
    }
    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      final like = '%${searchQuery.trim()}%';
      whereParts.add('(p.name LIKE ? OR p.sku LIKE ? OR p.barcode LIKE ? OR w.name LIKE ?)');
      args.addAll([like, like, like, like]);
    }

    final whereSql = whereParts.isEmpty ? '' : 'WHERE ${whereParts.join(' AND ')}';

    final rows = await db.rawQuery('''
      SELECT
        ws.id AS stock_id,
        ws.warehouse_id,
        w.code AS warehouse_code,
        w.name AS warehouse_name,
        p.id AS product_id,
        p.barcode,
        p.sku,
        p.name AS product_name,
        p.category,
        p.unit,
        p.cost_price,
        p.sell_price,
        p.discount_percent,
        p.is_liquor,
        ws.quantity,
        ws.import_date,
        ws.mfg_date,
        ws.exp_date,
        ws.updated_at
      FROM warehouse_stocks ws
      INNER JOIN warehouses w ON w.id = ws.warehouse_id
      INNER JOIN products p ON p.id = ws.product_id
      $whereSql
      ORDER BY w.id ASC, p.name COLLATE NOCASE ASC
    ''', args);

    final list = rows.map(WarehouseStockEntry.fromMap).toList();
    if (!liquorOnly) return list;
    return list
        .where(
          (e) => isLikelyLiquorProduct(
            name: e.productName,
            category: e.category,
            isLiquorFlag: e.isLiquor,
          ),
        )
        .toList();
  }

  /// Lookup all warehouses where a specific product exists (separate per warehouse, NEVER merged!)
  /// Matches ANY barcode linked to a SKU (1 Mã hàng -> nhiều Barcode), SKU, or Product Name!
  Future<List<WarehouseStockEntry>> lookupProductAcrossWarehouses(String query) async {
    final db = await database;
    final q = query.trim();
    if (q.isEmpty) return [];
    final lowerQ = q.toLowerCase();
    final strippedZero = lowerQ.replaceFirst(RegExp(r'^0+'), '');
    final withLeadingZero = '0$lowerQ';
    final like = '%$q%';
    final rows = await db.rawQuery('''
      SELECT
        ws.id AS stock_id,
        ws.warehouse_id,
        w.code AS warehouse_code,
        w.name AS warehouse_name,
        p.id AS product_id,
        p.barcode,
        p.sku,
        p.name AS product_name,
        p.category,
        p.unit,
        p.cost_price,
        p.sell_price,
        p.discount_percent,
        p.is_liquor,
        ws.quantity,
        ws.import_date,
        ws.mfg_date,
        ws.exp_date,
        ws.updated_at
      FROM warehouse_stocks ws
      INNER JOIN warehouses w ON w.id = ws.warehouse_id
      INNER JOIN products p ON p.id = ws.product_id
      WHERE LOWER(TRIM(COALESCE(p.sku, ''))) = ?
         OR LOWER(TRIM(COALESCE(p.barcode, ''))) = ?
         OR ',' || REPLACE(LOWER(COALESCE(p.barcode, '')), ' ', '') || ',' LIKE ?
         OR ',' || REPLACE(LOWER(COALESCE(p.barcode, '')), ' ', '') || ',' LIKE ?
         OR ',' || REPLACE(LOWER(COALESCE(p.barcode, '')), ' ', '') || ',' LIKE ?
         OR p.barcode LIKE ?
         OR p.name LIKE ?
      ORDER BY p.name COLLATE NOCASE ASC, w.id ASC
    ''', [
      lowerQ,
      lowerQ,
      '%,$lowerQ,%',
      '%,$strippedZero,%',
      '%,$withLeadingZero,%',
      like,
      like,
    ]);

    return rows.map(WarehouseStockEntry.fromMap).toList();
  }

  Future<double> getStockQuantityInWarehouse(int warehouseId, int productId) async {
    final db = await database;
    final rows = await db.query(
      'warehouse_stocks',
      columns: ['quantity'],
      where: 'warehouse_id = ? AND product_id = ?',
      whereArgs: [warehouseId, productId],
      limit: 1,
    );
    if (rows.isEmpty) return 0.0;
    return (rows.first['quantity'] as num?)?.toDouble() ?? 0.0;
  }

  /// Fast live stock lookup for a product in a specific warehouse by productId or SKU/any linked barcode
  Future<double> getStockQuantityByCode(
    int warehouseId, {
    int? productId,
    String? skuOrBarcode,
  }) async {
    if (productId != null) {
      return getStockQuantityInWarehouse(warehouseId, productId);
    }
    final code = (skuOrBarcode ?? '').trim();
    if (code.isEmpty) return 0.0;
    final lowerC = code.toLowerCase();
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT ws.quantity
      FROM warehouse_stocks ws
      INNER JOIN products p ON p.id = ws.product_id
      WHERE ws.warehouse_id = ?
        AND (
          LOWER(TRIM(COALESCE(p.sku, ''))) = ?
          OR LOWER(TRIM(COALESCE(p.barcode, ''))) = ?
          OR ',' || REPLACE(LOWER(COALESCE(p.barcode, '')), ' ', '') || ',' LIKE ?
        )
      LIMIT 1
    ''', [warehouseId, lowerC, lowerC, '%,$lowerC,%']);
    if (rows.isEmpty) return 0.0;
    return (rows.first['quantity'] as num?)?.toDouble() ?? 0.0;
  }

  // ===========================================================================
  // IMPORT & EXPORT TRANSACTIONS (WITH 5 STAFF/NOTE FIELDS + MANAGER ALERTS)
  // ===========================================================================

  Future<StockTransaction> recordImportTransaction({
    required Warehouse warehouse,
    required AppUser actor,
    required List<StockTransactionItem> items,
    required String note,
    required String securityStaff,
    required String categoryStaff,
    required String lpStaff,
    required String fmOndutyStaff,
    String? customInvoiceNo,
    String? txDate,
    String? txTime,
  }) async {
    final db = await database;
    final now = DateTime.now();
    final dateStr = txDate ?? toIsoDate(now);
    final timeStr = txTime ?? toTimeHm(now);
    final nowStr = toIsoDateTime(now);
    final invNo = (customInvoiceNo != null && customInvoiceNo.trim().isNotEmpty)
        ? customInvoiceNo.trim()
        : 'PN${dateStr.replaceAll('-', '')}-${now.millisecondsSinceEpoch.toString().substring(9)}';

    final totalQty = items.fold<double>(0, (s, i) => s + i.quantity);
    final totalAmt = items.fold<double>(0, (s, i) => s + (i.unitPrice * i.quantity));

    late int txId;
    await db.transaction((txn) async {
      txId = await txn.insert('stock_transactions', {
        'type': 'import',
        'invoice_no': invNo,
        'warehouse_id': warehouse.id,
        'tx_date': dateStr,
        'tx_time': timeStr,
        'total_qty': totalQty,
        'total_amount': totalAmt,
        'note': note.trim(),
        'security_staff': securityStaff.trim(),
        'category_staff': categoryStaff.trim(),
        'lp_staff': lpStaff.trim(),
        'fm_onduty_staff': fmOndutyStaff.trim(),
        'created_by_user_id': actor.id,
        'created_by_name': actor.fullName,
        'created_by_role': actor.role,
        'created_at': nowStr,
      });

      for (final item in items) {
        int? prodId = item.productId;
        if (prodId == null && item.sku.trim().isNotEmpty) {
          final found = await txn.query(
            'products',
            where: 'barcode = ? OR LOWER(sku) = LOWER(?)',
            whereArgs: [item.sku.trim(), item.sku.trim()],
            limit: 1,
          );
          if (found.isNotEmpty) {
            prodId = found.first['id'] as int;
          } else {
            prodId = await txn.insert('products', {
              'barcode': null,
              'sku': item.sku.trim(),
              'name': item.productName.trim(),
              'category': 'Khác',
              'unit': '',
              'cost_price': item.unitPrice,
              'sell_price': item.unitPrice,
              'discount_percent': 0,
              'created_at': nowStr,
              'updated_at': nowStr,
            });
          }
        }

        await txn.insert('stock_transaction_items', {
          'transaction_id': txId,
          'product_id': prodId,
          'warehouse_id': warehouse.id,
          'warehouse_name': warehouse.name,
          'sku': item.sku,
          'product_name': item.productName,
          'quantity': item.quantity,
          'unit_price': item.unitPrice,
          'import_date': item.importDate ?? dateStr,
          'mfg_date': item.mfgDate,
          'exp_date': item.expDate,
        });

        if (prodId != null) {
          final existingStock = await txn.query(
            'warehouse_stocks',
            where: 'warehouse_id = ? AND product_id = ?',
            whereArgs: [warehouse.id, prodId],
            limit: 1,
          );
          if (existingStock.isEmpty) {
            await txn.insert('warehouse_stocks', {
              'warehouse_id': warehouse.id,
              'product_id': prodId,
              'quantity': item.quantity,
              'import_date': item.importDate ?? dateStr,
              'mfg_date': item.mfgDate,
              'exp_date': item.expDate,
              'updated_at': nowStr,
            });
          } else {
            final curQty = (existingStock.first['quantity'] as num?)?.toDouble() ?? 0.0;
            await txn.update(
              'warehouse_stocks',
              {
                'quantity': curQty + item.quantity,
                'import_date': item.importDate ?? dateStr,
                if (item.mfgDate != null && item.mfgDate!.isNotEmpty) 'mfg_date': item.mfgDate,
                if (item.expDate != null && item.expDate!.isNotEmpty) 'exp_date': item.expDate,
                'updated_at': nowStr,
              },
              where: 'id = ?',
              whereArgs: [existingStock.first['id']],
            );
          }
        }
      }

      // Log activity notification for Manager
      await txn.insert('activity_notifications', {
        'title': '📦 NHẬP HÀNG: $invNo (${warehouse.name})',
        'body': '${actor.fullName} vừa nhập ${formatQty(totalQty)} SP • BV: $securityStaff • NH: $categoryStaff • LP: $lpStaff • FM: $fmOndutyStaff',
        'type': 'import',
        'warehouse_name': warehouse.name,
        'actor_name': actor.fullName,
        'actor_role': actor.role,
        'is_read': 0,
        'created_at': nowStr,
      });
    });

    // Real-time push to Firebase
    FirebaseRealtimeSync.instance.pushNow();

    return StockTransaction(
      id: txId,
      type: 'import',
      invoiceNo: invNo,
      warehouseId: warehouse.id,
      warehouseName: warehouse.name,
      txDate: dateStr,
      txTime: timeStr,
      totalQty: totalQty,
      totalAmount: totalAmt,
      note: note,
      securityStaff: securityStaff,
      categoryStaff: categoryStaff,
      lpStaff: lpStaff,
      fmOndutyStaff: fmOndutyStaff,
      createdByUserId: actor.id,
      createdByName: actor.fullName,
      createdByRole: actor.role,
      createdAt: nowStr,
      items: items,
    );
  }

  Future<StockTransaction> recordExportTransaction({
    required Warehouse warehouse,
    required AppUser actor,
    required List<StockTransactionItem> items,
    required String note,
    required String securityStaff,
    required String categoryStaff,
    required String lpStaff,
    required String fmOndutyStaff,
    String? customInvoiceNo,
    String? txDate,
    String? txTime,
  }) async {
    final db = await database;
    final now = DateTime.now();
    // Always ensure tx_date is valid YYYY-MM-DD so Reports query always finds it
    String dateStr = (txDate != null && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(txDate.trim()))
        ? txDate.trim()
        : toIsoDate(now);
    final timeStr = (txTime != null && txTime.trim().isNotEmpty) ? txTime.trim() : toTimeHm(now);
    final nowStr = toIsoDateTime(now);
    final invNo = (customInvoiceNo != null && customInvoiceNo.trim().isNotEmpty)
        ? customInvoiceNo.trim()
        : 'PX${dateStr.replaceAll('-', '')}-${now.millisecondsSinceEpoch.toString().substring(9)}';

    final primaryWhId = items.isNotEmpty ? (items.first.warehouseId ?? warehouse.id) : warehouse.id;
    final primaryWhName = items.isNotEmpty ? (items.first.warehouseName ?? warehouse.name) : warehouse.name;
    final totalQty = items.fold<double>(0, (s, i) => s + i.quantity);
    final totalAmt = items.fold<double>(0, (s, i) => s + (i.unitPrice * i.quantity));

    late int txId;
    await db.transaction((txn) async {
      txId = await txn.insert('stock_transactions', {
        'type': 'export',
        'invoice_no': invNo,
        'warehouse_id': primaryWhId,
        'tx_date': dateStr,
        'tx_time': timeStr,
        'total_qty': totalQty,
        'total_amount': totalAmt,
        'note': note.trim(),
        'security_staff': securityStaff.trim(),
        'category_staff': categoryStaff.trim(),
        'lp_staff': lpStaff.trim(),
        'fm_onduty_staff': fmOndutyStaff.trim(),
        'created_by_user_id': actor.id,
        'created_by_name': actor.fullName,
        'created_by_role': actor.role,
        'created_at': nowStr,
      });

      for (final item in items) {
        final targetWhId = item.warehouseId ?? primaryWhId;
        final targetWhName = item.warehouseName ?? primaryWhName;
        int? prodId = item.productId;
        if (prodId == null && item.sku.trim().isNotEmpty) {
          final found = await txn.query(
            'products',
            where: 'barcode = ? OR LOWER(sku) = LOWER(?)',
            whereArgs: [item.sku.trim(), item.sku.trim()],
            limit: 1,
          );
          if (found.isNotEmpty) {
            prodId = found.first['id'] as int;
          }
        }

        await txn.insert('stock_transaction_items', {
          'transaction_id': txId,
          'product_id': prodId,
          'warehouse_id': targetWhId,
          'warehouse_name': targetWhName,
          'sku': item.sku,
          'product_name': item.productName,
          'quantity': item.quantity,
          'unit_price': item.unitPrice,
          'import_date': item.importDate,
          'mfg_date': item.mfgDate,
          'exp_date': item.expDate,
        });

        if (prodId != null) {
          final existingStock = await txn.query(
            'warehouse_stocks',
            where: 'warehouse_id = ? AND product_id = ?',
            whereArgs: [targetWhId, prodId],
            limit: 1,
          );
          if (existingStock.isEmpty) {
            // Allow negative stock directly in this warehouse
            await txn.insert('warehouse_stocks', {
              'warehouse_id': targetWhId,
              'product_id': prodId,
              'quantity': -item.quantity,
              'updated_at': nowStr,
            });
          } else {
            final curQty = (existingStock.first['quantity'] as num?)?.toDouble() ?? 0.0;
            await txn.update(
              'warehouse_stocks',
              {
                'quantity': curQty - item.quantity,
                'updated_at': nowStr,
              },
              where: 'id = ?',
              whereArgs: [existingStock.first['id']],
            );
          }
        }
      }

      // Log activity notification for Manager
      await txn.insert('activity_notifications', {
        'title': '🚚 XUẤT HÀNG: $invNo ($primaryWhName)',
        'body': '${actor.fullName} vừa xuất ${formatQty(totalQty)} SP ($timeStr ${formatDateVn(dateStr)}) • BV: $securityStaff • NH: $categoryStaff • LP: $lpStaff • FM: $fmOndutyStaff',
        'type': 'export',
        'warehouse_name': primaryWhName,
        'actor_name': actor.fullName,
        'actor_role': actor.role,
        'is_read': 0,
        'created_at': nowStr,
      });
    });

    // Real-time push to Firebase
    FirebaseRealtimeSync.instance.pushNow();

    return StockTransaction(
      id: txId,
      type: 'export',
      invoiceNo: invNo,
      warehouseId: primaryWhId,
      warehouseName: primaryWhName,
      txDate: dateStr,
      txTime: timeStr,
      totalQty: totalQty,
      totalAmount: totalAmt,
      note: note,
      securityStaff: securityStaff,
      categoryStaff: categoryStaff,
      lpStaff: lpStaff,
      fmOndutyStaff: fmOndutyStaff,
      createdByUserId: actor.id,
      createdByName: actor.fullName,
      createdByRole: actor.role,
      createdAt: nowStr,
      items: items,
    );
  }

  /// Manager-only direct stock quantity adjustment when staff imported/exported wrong quantity
  Future<void> updateWarehouseStockQuantity({
    required int stockId,
    required double newQuantity,
  }) async {
    final db = await database;
    await db.update(
      'warehouse_stocks',
      {
        'quantity': newQuantity,
        'updated_at': toIsoDateTime(),
      },
      where: 'id = ?',
      whereArgs: [stockId],
    );
    FirebaseRealtimeSync.instance.pushNow();
  }

  // ===========================================================================
  // REPORTS & NOTIFICATIONS
  // ===========================================================================

  Future<List<StockTransaction>> getTransactions({
    String? type, // 'import' | 'export' | null
    int? warehouseId,
    String? startDate,
    String? endDate,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <dynamic>[];

    if (type != null) {
      where.add('t.type = ?');
      args.add(type);
    }
    if (warehouseId != null) {
      where.add(
        '(t.warehouse_id = ? OR EXISTS (SELECT 1 FROM stock_transaction_items si WHERE si.transaction_id = t.id AND si.warehouse_id = ?))',
      );
      args.addAll([warehouseId, warehouseId]);
    }
    if (startDate != null && endDate != null) {
      where.add('t.tx_date >= ? AND t.tx_date <= ?');
      args.addAll([startDate, endDate]);
    }

    final whereSql = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final rows = await db.rawQuery('''
      SELECT t.*, w.name AS warehouse_name
      FROM stock_transactions t
      LEFT JOIN warehouses w ON w.id = t.warehouse_id
      $whereSql
      ORDER BY t.tx_date DESC, t.tx_time DESC, t.id DESC
    ''', args);

    final result = <StockTransaction>[];
    for (final r in rows) {
      final itemRows = await db.query(
        'stock_transaction_items',
        where: 'transaction_id = ?',
        whereArgs: [r['id']],
        orderBy: 'id ASC',
      );
      result.add(
        StockTransaction.fromMap(
          r,
          items: itemRows.map(StockTransactionItem.fromMap).toList(),
        ),
      );
    }
    return result;
  }

  Future<List<ActivityNotificationItem>> getNotifications({
    int limit = 100,
    String? dateIso,
  }) async {
    final db = await database;
    final rows = await db.query(
      'activity_notifications',
      where: (dateIso != null && dateIso.trim().isNotEmpty)
          ? 'substr(created_at, 1, 10) = ?'
          : null,
      whereArgs: (dateIso != null && dateIso.trim().isNotEmpty)
          ? [dateIso.trim()]
          : null,
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.map(ActivityNotificationItem.fromMap).toList();
  }

  Future<void> markAllNotificationsRead() async {
    final db = await database;
    await db.update('activity_notifications', {'is_read': 1});
  }

  /// Fetch full stock detail (quantity + dates) for a product inside a specific warehouse
  Future<Map<String, dynamic>?> getWarehouseStockDetail(
    int warehouseId,
    int productId,
  ) async {
    final db = await database;
    final rows = await db.query(
      'warehouse_stocks',
      where: 'warehouse_id = ? AND product_id = ?',
      whereArgs: [warehouseId, productId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// Self-service profile & password update (for Admin's own account OR Staff's own account)
  Future<AppUser?> updateOwnProfile({
    required int userId,
    required String fullName,
    String? newPassword,
  }) async {
    final db = await database;
    final data = <String, dynamic>{
      'full_name': fullName.trim(),
    };
    if (newPassword != null && newPassword.trim().isNotEmpty) {
      data['password'] = newPassword.trim();
    }
    await db.update('users', data, where: 'id = ?', whereArgs: [userId]);
    FirebaseRealtimeSync.instance.pushNow();
    final rows = await db.query('users', where: 'id = ?', whereArgs: [userId], limit: 1);
    return rows.isEmpty ? null : AppUser.fromMap(rows.first);
  }

  /// Admin can ONLY change role ('admin' | 'staff') for other already-created accounts
  Future<void> updateUserRole(int userId, String role) async {
    final db = await database;
    await db.update(
      'users',
      {'role': role},
      where: 'id = ? AND LOWER(username) != ?',
      whereArgs: [userId, 'admin'],
    );
    FirebaseRealtimeSync.instance.pushNow();
  }

  // ===========================================================================
  // FIREBASE REALTIME SYNC CONFIG & SNAPSHOT MERGE
  // ===========================================================================

  static const _fbKey = 'firebase_realtime_config';

  Future<FirebaseSyncConfig> getFirebaseConfig() async {
    final db = await database;
    final rows = await db.query('app_settings', where: 'key = ?', whereArgs: [_fbKey], limit: 1);
    FirebaseSyncConfig buildEmpty({String? existingDeviceId}) => FirebaseSyncConfig(
          enabled: false,
          databaseUrl: '',
          projectId: '',
          apiKey: '',
          storeId: DefaultFirebaseConfig.storeId,
          deviceId: (existingDeviceId != null && existingDeviceId.trim().isNotEmpty)
              ? existingDeviceId
              : 'DEV-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}',
          lastSyncedAt: '',
          preferFirestore: false,
        );

    if (rows.isEmpty) {
      final def = buildEmpty();
      await saveFirebaseConfig(def);
      return def;
    }
    try {
      final parsed = FirebaseSyncConfig.fromJson(
        jsonDecode(rows.first['value'] as String) as Map<String, dynamic>,
      );
      // Automatically wipe the old dead hardcoded `manage-database-store` connection string
      final lowerUrl = parsed.databaseUrl.toLowerCase();
      final lowerProj = parsed.projectId.toLowerCase();
      if (lowerUrl.contains('manage-database-store') ||
          lowerProj == 'manage-database-store') {
        final cleaned = buildEmpty(existingDeviceId: parsed.deviceId);
        await saveFirebaseConfig(cleaned);
        return cleaned;
      }
      return parsed;
    } catch (_) {
      final def = buildEmpty();
      await saveFirebaseConfig(def);
      return def;
    }
  }

  Future<void> saveFirebaseConfig(FirebaseSyncConfig cfg) async {
    final db = await database;
    await db.insert(
      'app_settings',
      {'key': _fbKey, 'value': jsonEncode(cfg.toJson())},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Map<String, dynamic>> exportFullSnapshot() async {
    final db = await database;
    final res = await Future.wait([
      db.query('warehouses'),
      db.query('products'),
      db.query('warehouse_stocks'),
      db.query('stock_transactions'),
      db.query('stock_transaction_items'),
      db.query('users'),
      db.query('activity_notifications', orderBy: 'id DESC', limit: 60),
      db.query('chat_messages', orderBy: 'id DESC', limit: 200),
    ]);
    return {
      'hasFullSchema': true,
      'warehouses': res[0],
      'products': res[1],
      'warehouse_stocks': res[2],
      'stock_transactions': res[3],
      'stock_transaction_items': res[4],
      'users': res[5],
      'activity_notifications': res[6],
      'chat_messages': res[7],
    };
  }

  /// Full migration snapshot when Admin switches to a new Firebase database:
  /// Migrates ALL users, warehouses, products, stocks, transactions, and chat messages,
  /// while clearing ONLY activity_notifications.
  Future<Map<String, dynamic>> exportMigrationSnapshot() async {
    final db = await database;
    final users = await db.query('users');
    final warehouses = await db.query('warehouses');
    final allProducts = await db.query('products');
    final allStocks = await db.query('warehouse_stocks');
    final allTransactions = await db.query('stock_transactions');
    final allTransactionItems = await db.query('stock_transaction_items');
    final allChats = await db.query('chat_messages', orderBy: 'id DESC', limit: 200);
    return {
      'hasFullSchema': true,
      'warehouses': warehouses,
      'products': allProducts,
      'warehouse_stocks': allStocks,
      'stock_transactions': allTransactions,
      'stock_transaction_items': allTransactionItems,
      'users': users,
      'chat_messages': allChats,
      'activity_notifications': const <Map<String, dynamic>>[],
    };
  }

  /// Dedicated export/merge for Admin Master Catalog overrides (synced on its own separate Firebase node
  /// so it NEVER slows down or bloats real-time POS operational sync!).
  Future<List<Map<String, dynamic>>> exportMasterCatalogCustom() async {
    final db = await database;
    return db.query('master_catalog_custom');
  }

  Future<void> mergeMasterCatalogCustom(List<Map<String, dynamic>> rows) async {
    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      batch.delete('master_catalog_custom');
      for (final r in rows) {
        batch.insert(
          'master_catalog_custom',
          r,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Factory-reset ALL operational + imported file data back to brand-new state
  /// while KEEPING ALL CREATED USER ACCOUNTS intact by default!
  Future<void> resetDatabaseToCleanState({bool keepUsers = true}) async {
    final db = await database;
    final nowStr = toIsoDateTime();
    await db.transaction((txn) async {
      await txn.delete('stock_transaction_items');
      await txn.delete('stock_transactions');
      await txn.delete('warehouse_stocks');
      await txn.delete('products');
      await txn.delete('warehouses');
      await txn.delete('activity_notifications');
      await txn.delete('master_catalog_custom');
      if (!keepUsers) {
        await txn.delete('users', where: "LOWER(username) != 'admin'");
      }
      final adminRows = await txn.query(
        'users',
        where: "LOWER(username) = 'admin'",
        limit: 1,
      );
      if (adminRows.isEmpty) {
        await txn.insert('users', {
          'username': 'Admin',
          'password': 'admin123',
          'full_name': 'Quản lý Cửa hàng',
          'role': 'admin',
          'is_locked': 0,
          'created_at': nowStr,
        });
      }
    });
  }

  /// Live counts for every section of the database (used by Admin's "Xóa một phần cụ thể" dialog)
  Future<Map<String, int>> getDatabaseSectionCounts() async {
    final db = await database;
    Future<int> cnt(String sql, [List<Object?>? args]) async {
      final r = await db.rawQuery(sql, args);
      return (r.first.values.first as num?)?.toInt() ?? 0;
    }

    final legacyCatalogCnt = await cnt('SELECT COUNT(*) FROM master_catalog_custom');
    final fileCatalogStats = await MasterCatalogService.instance.getCustomCatalogStats();
    final catalogCount = fileCatalogStats.skuCount > legacyCatalogCnt
        ? fileCatalogStats.skuCount
        : legacyCatalogCnt;

    return {
      'products': await cnt('SELECT COUNT(*) FROM products'),
      'warehouses': await cnt('SELECT COUNT(*) FROM warehouses'),
      'imports': await cnt("SELECT COUNT(*) FROM stock_transactions WHERE type = 'import'"),
      'exports': await cnt("SELECT COUNT(*) FROM stock_transactions WHERE type = 'export'"),
      'transfers': await cnt("SELECT COUNT(*) FROM stock_transactions WHERE type = 'transfer'"),
      'notifications': await cnt('SELECT COUNT(*) FROM activity_notifications'),
      'master_catalog_custom': catalogCount,
      'staff_users': await cnt("SELECT COUNT(*) FROM users WHERE LOWER(username) != 'admin'"),
    };
  }

  /// Selective deletion of specific database sections chosen by Admin
  Future<void> deleteDatabaseSections(Set<String> sections) async {
    if (sections.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      if (sections.contains('products')) {
        await txn.delete('warehouse_stocks');
        await txn.delete('products');
      }
      if (sections.contains('warehouses')) {
        await txn.delete('warehouse_stocks');
        await txn.delete('warehouses');
      }
      for (final txType in [
        if (sections.contains('imports')) 'import',
        if (sections.contains('exports')) 'export',
        if (sections.contains('transfers')) 'transfer',
      ]) {
        await txn.rawDelete(
          'DELETE FROM stock_transaction_items WHERE transaction_id IN (SELECT id FROM stock_transactions WHERE type = ?)',
          [txType],
        );
        await txn.delete('stock_transactions', where: 'type = ?', whereArgs: [txType]);
      }
      if (sections.contains('notifications')) {
        await txn.delete('activity_notifications');
      }
      if (sections.contains('master_catalog_custom')) {
        await txn.delete('master_catalog_custom');
      }
      if (sections.contains('staff_users')) {
        await txn.delete('users', where: "LOWER(username) != 'admin'");
      }
    });
  }

  // ===========================================================================
  // MASTER BARCODE CATALOG OVERRIDES (Admin edits synced on separate node)
  // ===========================================================================

  Future<Map<String, String>?> findMasterCatalogOverride(String rawCode) async {
    final code = rawCode.trim();
    if (code.isEmpty) return null;
    final lower = code.toLowerCase();
    final strippedZero = lower.replaceFirst(RegExp(r'^0+'), '');
    final withLeadingZero = '0$lower';
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT sku, barcodes, name, unit
      FROM master_catalog_custom
      WHERE LOWER(TRIM(sku)) = ?
         OR LOWER(TRIM(COALESCE(barcodes, ''))) = ?
         OR ',' || REPLACE(LOWER(COALESCE(barcodes, '')), ' ', '') || ',' LIKE ?
         OR ',' || REPLACE(LOWER(COALESCE(barcodes, '')), ' ', '') || ',' LIKE ?
         OR ',' || REPLACE(LOWER(COALESCE(barcodes, '')), ' ', '') || ',' LIKE ?
      LIMIT 1
    ''', [
      lower,
      lower,
      '%,$lower,%',
      '%,$strippedZero,%',
      '%,$withLeadingZero,%',
    ]);
    if (rows.isEmpty) return null;
    final r = rows.first;
    return {
      'sku': (r['sku'] ?? '').toString(),
      'barcodes': (r['barcodes'] ?? '').toString(),
      'name': (r['name'] ?? '').toString(),
      'unit': (r['unit'] ?? '').toString(),
    };
  }

  Future<List<Map<String, dynamic>>> searchMasterCatalogOverrides(
    String query, {
    int limit = 40,
  }) async {
    final db = await database;
    final q = query.trim();
    if (q.isEmpty) {
      return db.query(
        'master_catalog_custom',
        orderBy: 'updated_at DESC',
        limit: limit,
      );
    }
    final like = '%$q%';
    return db.query(
      'master_catalog_custom',
      where: 'sku LIKE ? OR barcodes LIKE ? OR name LIKE ?',
      whereArgs: [like, like, like],
      orderBy: 'updated_at DESC',
      limit: limit,
    );
  }

  Future<int> countMasterCatalogOverrides() async {
    final db = await database;
    final res = await db.rawQuery('SELECT COUNT(*) AS cnt FROM master_catalog_custom');
    return (res.first['cnt'] as num?)?.toInt() ?? 0;
  }

  Future<void> upsertMasterCatalogOverride({
    required String sku,
    required String barcodes,
    required String name,
    required String unit,
  }) async {
    final cleanSku = sku.trim();
    if (cleanSku.isEmpty) return;
    final db = await database;
    final cleanBc = mergeBarcodes('', barcodes);
    await db.insert(
      'master_catalog_custom',
      {
        'sku': cleanSku,
        'barcodes': cleanBc,
        'name': name.trim().isEmpty ? 'SP $cleanSku' : name.trim(),
        'unit': unit.trim(),
        'updated_at': toIsoDateTime(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await FirebaseRealtimeSync.instance.pushMasterCatalogCustom();
  }

  Future<int> bulkUpsertMasterCatalogOverrides(
    List<Map<String, String>> rows, {
    bool syncNow = true,
  }) async {
    if (rows.isEmpty) return 0;
    final db = await database;
    final nowStr = toIsoDateTime();
    final Map<String, Map<String, String>> mergedBySku = {};
    for (final r in rows) {
      final sku = (r['sku'] ?? '').trim();
      final bc = (r['barcodes'] ?? r['barcode'] ?? '').trim();
      final name = (r['name'] ?? '').trim();
      final unit = (r['unit'] ?? '').trim();
      if (sku.isEmpty && bc.isEmpty) continue;
      final key = (sku.isNotEmpty ? sku : bc).toLowerCase();
      final existing = mergedBySku[key];
      if (existing == null) {
        mergedBySku[key] = {
          'sku': sku.isNotEmpty ? sku : bc,
          'barcodes': mergeBarcodes('', bc),
          'name': name.isEmpty ? 'SP ${sku.isNotEmpty ? sku : bc}' : name,
          'unit': unit,
        };
      } else {
        existing['barcodes'] = mergeBarcodes(existing['barcodes'] ?? '', bc);
        if (name.isNotEmpty) existing['name'] = name;
        if (unit.isNotEmpty) existing['unit'] = unit;
      }
    }
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final m in mergedBySku.values) {
        batch.insert(
          'master_catalog_custom',
          {
            'sku': m['sku'],
            'barcodes': m['barcodes'],
            'name': m['name'],
            'unit': m['unit'],
            'updated_at': nowStr,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
    if (syncNow) {
      await FirebaseRealtimeSync.instance.pushMasterCatalogCustom();
    }
    return mergedBySku.length;
  }

  Future<void> deleteMasterCatalogOverride(String sku) async {
    final db = await database;
    await db.delete(
      'master_catalog_custom',
      where: 'LOWER(sku) = LOWER(?)',
      whereArgs: [sku.trim()],
    );
    unawaited(FirebaseRealtimeSync.instance.pushMasterCatalogCustom());
  }

  List<Map<String, dynamic>> _extractTableRows(dynamic raw) {
    if (raw is List) {
      return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    if (raw is Map) {
      return raw.values.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    return [];
  }

  Future<void> mergeRemoteSnapshot(Map<String, dynamic> snap) async {
    final db = await database;
    final isFullSnapshot = snap['hasFullSchema'] == true ||
        snap.containsKey('users') ||
        snap.containsKey('warehouses');

    await db.transaction((txn) async {
      final batch = txn.batch();

      // Authoritative full-table sync for operational tables ONLY (master_catalog_custom is decoupled!).
      for (final table in [
        'warehouses',
        'products',
        'warehouse_stocks',
        'stock_transactions',
        'stock_transaction_items',
        'activity_notifications',
        'chat_messages',
      ]) {
        if (!snap.containsKey(table) && !isFullSnapshot) continue;
        final rows = snap.containsKey(table) ? _extractTableRows(snap[table]) : <Map<String, dynamic>>[];
        batch.delete(table);
        for (final clean in rows) {
          if (table == 'products') {
            final bc = (clean['barcode'] ?? '').toString().trim();
            final sk = (clean['sku'] ?? '').toString().trim();
            clean['barcode'] = bc.isEmpty ? null : bc;
            clean['sku'] = sk.isEmpty ? null : sk;
            if (!clean.containsKey('is_liquor')) {
              clean['is_liquor'] = 0;
            }
          }
          batch.insert(
            table,
            clean,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }

      // Users table: sync deletes for non-admin users while always keeping root Admin intact
      if (snap.containsKey('users')) {
        final rows = _extractTableRows(snap['users']);
        if (rows.isNotEmpty) {
          final remoteUsernames = rows
              .map((r) => (r['username'] ?? '').toString().toLowerCase())
              .where((u) => u.isNotEmpty)
              .toSet();
          if (remoteUsernames.isNotEmpty) {
            final localUsers = await txn.query('users', columns: ['id', 'username']);
            for (final lu in localUsers) {
              final uname = (lu['username'] ?? '').toString().toLowerCase();
              if (uname != 'admin' && !remoteUsernames.contains(uname)) {
                batch.delete('users', where: 'id = ?', whereArgs: [lu['id']]);
              }
            }
          }
          for (final clean in rows) {
            if (!clean.containsKey('is_locked')) {
              clean['is_locked'] = 0;
            }
            batch.insert(
              'users',
              clean,
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
      }

      await batch.commit(noResult: true);

      // Auto-heal orphaned warehouse_stocks whose product row was missing/dropped:
      // Reconstruct missing products from stock_transaction_items so NO stocked item is ever invisible!
      final orphans = await txn.rawQuery('''
        SELECT DISTINCT ws.product_id
        FROM warehouse_stocks ws
        LEFT JOIN products p ON p.id = ws.product_id
        WHERE p.id IS NULL AND ws.product_id IS NOT NULL
      ''');
      if (orphans.isNotEmpty) {
        final nowStr = toIsoDateTime();
        for (final o in orphans) {
          final pid = (o['product_id'] as num?)?.toInt();
          if (pid == null) continue;
          final itemRows = await txn.query(
            'stock_transaction_items',
            where: 'product_id = ?',
            whereArgs: [pid],
            orderBy: 'id DESC',
            limit: 1,
          );
          if (itemRows.isNotEmpty) {
            final it = itemRows.first;
            final sku = (it['sku'] ?? '').toString().trim();
            final name = (it['product_name'] ?? 'Sản phẩm #$pid').toString().trim();
            final price = (it['unit_price'] as num?)?.toDouble() ?? 0.0;
            // Check if sku is already used by another product to avoid unique index conflict
            String? safeSku = sku.isEmpty ? null : sku;
            if (safeSku != null) {
              final dup = await txn.query(
                'products',
                columns: ['id'],
                where: 'LOWER(sku) = LOWER(?)',
                whereArgs: [safeSku],
                limit: 1,
              );
              if (dup.isNotEmpty) safeSku = '${safeSku}_$pid';
            }
            await txn.insert(
              'products',
              {
                'id': pid,
                'barcode': null,
                'sku': safeSku,
                'name': name.isEmpty ? 'Sản phẩm #$pid' : name,
                'category': 'Khác',
                'unit': '',
                'cost_price': price,
                'sell_price': price,
                'discount_percent': 0,
                'is_liquor': 0,
                'created_at': nowStr,
                'updated_at': nowStr,
              },
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
        }
      }

      // Auto-heal products that exist in `products` (e.g. from previous partial bulk imports)
      // but have NO row in `warehouse_stocks` -> attach them to the first warehouse (qty = 0)
      // so EVERY product in Firebase is 100% visible and searchable on all screens!
      final unstocked = await txn.rawQuery('''
        SELECT p.id
        FROM products p
        LEFT JOIN warehouse_stocks ws ON ws.product_id = p.id
        WHERE ws.id IS NULL
      ''');
      if (unstocked.isNotEmpty) {
        final whRows = await txn.query('warehouses', columns: ['id'], orderBy: 'id ASC', limit: 1);
        if (whRows.isNotEmpty) {
          final firstWhId = whRows.first['id'] as int;
          final nowStr = toIsoDateTime();
          final today = toIsoDate();
          final healBatch = txn.batch();
          for (final u in unstocked) {
            healBatch.insert(
              'warehouse_stocks',
              {
                'warehouse_id': firstWhId,
                'product_id': u['id'],
                'quantity': 0.0,
                'import_date': today,
                'mfg_date': null,
                'exp_date': null,
                'updated_at': nowStr,
              },
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
          await healBatch.commit(noResult: true);
        }
      }
    });
  }

  /// Ultra-fast, auto-chunked bulk import (splits huge files into 300-row batches automatically).
  /// Reports live progress via [onProgress] so the UI can display a smooth waiting dialog,
  /// merges multiple Barcodes per SKU, and pushes once to Firebase when all batches finish.
  Future<({int importedRows, int uniqueProductsCount, double totalQty, int warehousesAffected})>
      bulkImportAtomic({
    required List<Map<String, dynamic>> rows,
    required Warehouse? fallbackWarehouse,
    required AppUser actor,
    required String securityStaff,
    required String categoryStaff,
    required String lpStaff,
    required String fmOndutyStaff,
    required String note,
    bool forceLiquor = false,
    int chunkSize = 300,
    void Function(int processedRows, int totalRows, int currentBatch, int totalBatches)? onProgress,
  }) async {
    if (rows.isEmpty) {
      return (importedRows: 0, uniqueProductsCount: 0, totalQty: 0.0, warehousesAffected: 0);
    }

    FirebaseRealtimeSync.instance.beginLocalWrite();
    try {
      final db = await database;
      final now = DateTime.now();
      final nowStr = toIsoDateTime(now);
      final today = toIsoDate(now);
      final timeStr = toTimeHm(now);

      final effectiveChunk = chunkSize < 50 ? 50 : chunkSize;
      final totalBatches = (rows.length / effectiveChunk).ceil();
      double totalQty = 0;
      final affectedWarehouseIds = <int>{};
      final uniqueProductIds = <int>{};
      int processedRows = 0;

      for (int batchIdx = 0; batchIdx < totalBatches; batchIdx++) {
        final start = batchIdx * effectiveChunk;
        final end = (start + effectiveChunk) > rows.length ? rows.length : (start + effectiveChunk);
        final chunkRows = rows.sublist(start, end);

        await db.transaction((txn) async {
          // 1. Load existing warehouses into memory map
          final whRows = await txn.query('warehouses', orderBy: 'id ASC');
          final warehouses = whRows.map(Warehouse.fromMap).toList();

          Future<Warehouse> resolveWarehouse(String nameOrCode) async {
            final key = nameOrCode.trim();
            if (key.isNotEmpty) {
              for (final w in warehouses) {
                if (w.name.toLowerCase() == key.toLowerCase() ||
                    w.code.toLowerCase() == key.toLowerCase()) {
                  return w;
                }
              }
              final code = 'KHO-${(warehouses.length + 1).toString().padLeft(2, '0')}';
              final newId = await txn.insert('warehouses', {
                'code': code,
                'name': key,
                'description': 'Tạo tự động khi nhập file',
                'created_at': nowStr,
              });
              final created = Warehouse(
                id: newId,
                code: code,
                name: key,
                description: 'Tạo tự động khi nhập file',
                createdAt: nowStr,
              );
              warehouses.add(created);
              return created;
            }
            if (fallbackWarehouse != null) {
              return warehouses.firstWhere(
                (w) => w.id == fallbackWarehouse.id,
                orElse: () => warehouses.isNotEmpty ? warehouses.first : fallbackWarehouse,
              );
            }
            if (warehouses.isNotEmpty) return warehouses.first;
            final newId = await txn.insert('warehouses', {
              'code': 'KHO-01',
              'name': 'Kho Chính',
              'description': 'Kho mặc định',
              'created_at': nowStr,
            });
            final created = Warehouse(
              id: newId,
              code: 'KHO-01',
              name: 'Kho Chính',
              description: 'Kho mặc định',
              createdAt: nowStr,
            );
            warehouses.add(created);
            return created;
          }

          // 2. Load existing products into fast O(1) lookup maps (by every individual barcode & by sku)
          final existingProds = await txn.query('products');
          final prodByBarcode = <String, Map<String, dynamic>>{};
          final prodBySku = <String, Map<String, dynamic>>{};
          final dirtyBarcodes = <int, String>{};
          for (final rawP in existingProds) {
            final p = Map<String, dynamic>.from(rawP);
            final sk = (p['sku'] ?? '').toString().trim().toLowerCase();
            if (sk.isNotEmpty) prodBySku[sk] = p;
            for (final bcToken in splitBarcodes((p['barcode'] ?? '').toString())) {
              prodByBarcode[bcToken.toLowerCase()] = p;
            }
          }

          // 3. Load existing warehouse_stocks into fast O(1) lookup map ("whId_prodId")
          final existingStocks = await txn.query('warehouse_stocks');
          final stockMap = <String, Map<String, dynamic>>{};
          for (final s in existingStocks) {
            stockMap['${s['warehouse_id']}_${s['product_id']}'] = Map<String, dynamic>.from(s);
          }

          // 4. Process chunk rows + insert new products / merge multiple barcodes per SKU
          final Map<int, Warehouse> whById = {};
          final Map<int, List<Map<String, dynamic>>> groupedItems = {};

          for (final r in chunkRows) {
            final wh = await resolveWarehouse((r['warehouseName'] ?? '').toString());
            whById[wh.id] = wh;
            affectedWarehouseIds.add(wh.id);

            final rawBarcode = (r['barcode'] ?? '').toString().trim();
            final barcode = mergeBarcodes('', rawBarcode);
            final incomingBarcodes = splitBarcodes(barcode);
            final sku = (r['sku'] ?? '').toString().trim();
            final name = (r['name'] ?? '').toString().trim();
            final qty = (r['quantity'] as num?)?.toDouble() ?? 0.0;
            final costPrice = (r['costPrice'] as num?)?.toDouble() ?? 0.0;
            final sellPrice = (r['sellPrice'] as num?)?.toDouble() ?? costPrice;
            final unit = (r['unit'] ?? '').toString().trim();
            final rawCat = (r['category'] ?? '').toString().trim();
            final category = forceLiquor && (rawCat.isEmpty || rawCat == 'Khác')
                ? 'Rượu mạnh'
                : (rawCat.isEmpty ? 'Khác' : rawCat);
            final importDate = (r['importDate'] ?? today).toString();
            final mfgDate = r['mfgDate'] as String?;
            final expDate = r['expDate'] as String?;

            // Match by SKU FIRST so multiple rows with same Mã hàng & different Barcodes merge into 1 SKU!
            Map<String, dynamic>? existing;
            if (sku.isNotEmpty) {
              existing = prodBySku[sku.toLowerCase()];
            }
            if (existing == null && incomingBarcodes.isNotEmpty) {
              for (final bc in incomingBarcodes) {
                existing = prodByBarcode[bc.toLowerCase()];
                if (existing != null) break;
              }
            }

            int prodId;
            String finalSku = sku;
            String finalName = name;

            if (existing == null) {
              final isLiq = forceLiquor ||
                  isLikelyLiquorProduct(name: name, category: category);
              final prodRecord = <String, Object?>{
                'barcode': barcode.isEmpty ? null : barcode,
                'sku': sku.isEmpty ? null : sku,
                'name': name.isEmpty ? 'SP $sku' : name,
                'category': category,
                'unit': unit,
                'cost_price': costPrice,
                'sell_price': sellPrice,
                'discount_percent': 0.0,
                'is_liquor': isLiq ? 1 : 0,
                'created_at': nowStr,
                'updated_at': nowStr,
              };
              int insertedId = await txn.insert(
                'products',
                prodRecord,
                conflictAlgorithm: ConflictAlgorithm.ignore,
              );
              if (insertedId <= 0) {
                List<Map<String, Object?>> dup = [];
                if (sku.isNotEmpty) {
                  dup = await txn.query(
                    'products',
                    where: 'LOWER(TRIM(sku)) = LOWER(TRIM(?))',
                    whereArgs: [sku],
                    limit: 1,
                  );
                }
                if (dup.isNotEmpty) {
                  insertedId = dup.first['id'] as int;
                  final curBc = (dup.first['barcode'] ?? '').toString();
                  final mergedBc = mergeBarcodes(curBc, barcode);
                  if (mergedBc != curBc) {
                    dirtyBarcodes[insertedId] = mergedBc;
                  }
                } else {
                  final safeRecord = Map<String, Object?>.from(prodRecord)
                    ..['sku'] = '${sku.isEmpty ? "SP" : sku}_${DateTime.now().microsecondsSinceEpoch % 100000}';
                  insertedId = await txn.insert(
                    'products',
                    safeRecord,
                    conflictAlgorithm: ConflictAlgorithm.ignore,
                  );
                }
              }
              if (insertedId <= 0) continue;
              prodId = insertedId;
              final cached = Map<String, dynamic>.from(prodRecord)..['id'] = prodId;
              for (final bc in incomingBarcodes) {
                prodByBarcode[bc.toLowerCase()] = cached;
              }
              if (sku.isNotEmpty) prodBySku[sku.toLowerCase()] = cached;
            } else {
              prodId = existing['id'] as int;
              finalSku = (existing['sku'] ?? '').toString().trim().isNotEmpty
                  ? existing['sku'].toString().trim()
                  : sku;
              finalName = (existing['name'] ?? '').toString().trim().isNotEmpty
                  ? existing['name'].toString().trim()
                  : name;

              if (barcode.isNotEmpty) {
                final curBc = (existing['barcode'] ?? '').toString();
                final mergedBc = mergeBarcodes(curBc, barcode);
                if (mergedBc != curBc) {
                  existing['barcode'] = mergedBc;
                  dirtyBarcodes[prodId] = mergedBc;
                  for (final bc in incomingBarcodes) {
                    prodByBarcode[bc.toLowerCase()] = existing;
                  }
                }
              }

              if (forceLiquor && ((existing['is_liquor'] as num?)?.toInt() ?? 0) != 1) {
                await txn.update(
                  'products',
                  {'is_liquor': 1, 'updated_at': nowStr},
                  where: 'id = ?',
                  whereArgs: [prodId],
                );
                existing['is_liquor'] = 1;
              }
            }

            uniqueProductIds.add(prodId);

            // Update in-memory stock accumulator & queue for batch write
            final sKey = '${wh.id}_$prodId';
            final curStock = stockMap[sKey];
            if (curStock == null) {
              stockMap[sKey] = {
                '_isNew': true,
                'warehouse_id': wh.id,
                'product_id': prodId,
                'quantity': qty,
                'import_date': importDate,
                'mfg_date': mfgDate,
                'exp_date': expDate,
                'updated_at': nowStr,
              };
            } else {
              curStock['_dirty'] = true;
              curStock['quantity'] = ((curStock['quantity'] as num?)?.toDouble() ?? 0.0) + qty;
              curStock['import_date'] = importDate;
              if (mfgDate != null && mfgDate.isNotEmpty) curStock['mfg_date'] = mfgDate;
              if (expDate != null && expDate.isNotEmpty) curStock['exp_date'] = expDate;
              curStock['updated_at'] = nowStr;
            }

            groupedItems.putIfAbsent(wh.id, () => []).add({
              'product_id': prodId,
              'warehouse_id': wh.id,
              'warehouse_name': wh.name,
              'sku': finalSku,
              'product_name': finalName,
              'quantity': qty,
              'unit_price': costPrice,
              'import_date': importDate,
              'mfg_date': mfgDate,
              'exp_date': expDate,
            });
            totalQty += qty;
          }

          // 4b. Flush merged multi-barcode updates in ONE batch
          if (dirtyBarcodes.isNotEmpty) {
            final bcBatch = txn.batch();
            for (final entry in dirtyBarcodes.entries) {
              bcBatch.update(
                'products',
                {'barcode': entry.value, 'updated_at': nowStr},
                where: 'id = ?',
                whereArgs: [entry.key],
              );
            }
            await bcBatch.commit(noResult: true);
          }

          // 5. Flush ALL warehouse_stocks changes in ONE batch
          final stockBatch = txn.batch();
          for (final s in stockMap.values) {
            if (s['_isNew'] == true) {
              stockBatch.insert(
                'warehouse_stocks',
                {
                  'warehouse_id': s['warehouse_id'],
                  'product_id': s['product_id'],
                  'quantity': s['quantity'],
                  'import_date': s['import_date'],
                  'mfg_date': s['mfg_date'],
                  'exp_date': s['exp_date'],
                  'updated_at': s['updated_at'],
                },
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
            } else if (s['_dirty'] == true) {
              stockBatch.update(
                'warehouse_stocks',
                {
                  'quantity': s['quantity'],
                  'import_date': s['import_date'],
                  'mfg_date': s['mfg_date'],
                  'exp_date': s['exp_date'],
                  'updated_at': s['updated_at'],
                },
                where: 'id = ?',
                whereArgs: [s['id']],
              );
            }
          }
          await stockBatch.commit(noResult: true);

          // 6. Record stock_transaction for this batch per warehouse
          int whIdx = 0;
          for (final entry in groupedItems.entries) {
            whIdx++;
            final wh = whById[entry.key]!;
            final whItems = entry.value;
            final whTotalQty = whItems.fold<double>(
              0,
              (s, e) => s + ((e['quantity'] as num?)?.toDouble() ?? 0.0),
            );
            final whTotalAmt = whItems.fold<double>(
              0,
              (s, e) =>
                  s +
                  (((e['quantity'] as num?)?.toDouble() ?? 0.0) *
                      ((e['unit_price'] as num?)?.toDouble() ?? 0.0)),
            );
            final invNo =
                'PN-${now.millisecondsSinceEpoch.toString().substring(7)}-B${batchIdx + 1}-$whIdx';
            final batchLabel = totalBatches > 1 ? ' [Lô ${batchIdx + 1}/$totalBatches]' : '';
            final txNote = (note.trim().isEmpty
                    ? (forceLiquor ? '[RƯỢU MẠNH] Nhập hàng loạt từ file' : 'Nhập hàng loạt từ file Excel/CSV')
                    : note.trim()) +
                batchLabel;

            final txId = await txn.insert('stock_transactions', {
              'type': 'import',
              'invoice_no': invNo,
              'warehouse_id': wh.id,
              'tx_date': today,
              'tx_time': timeStr,
              'total_qty': whTotalQty,
              'total_amount': whTotalAmt,
              'note': txNote,
              'security_staff': securityStaff.trim(),
              'category_staff': categoryStaff.trim(),
              'lp_staff': lpStaff.trim(),
              'fm_onduty_staff': fmOndutyStaff.trim(),
              'created_by_user_id': actor.id,
              'created_by_name': actor.fullName,
              'created_by_role': actor.role,
              'created_at': nowStr,
            });

            final itemBatch = txn.batch();
            for (final it in whItems) {
              itemBatch.insert('stock_transaction_items', {
                'transaction_id': txId,
                ...it,
              });
            }
            await itemBatch.commit(noResult: true);

            if (batchIdx == totalBatches - 1) {
              await txn.insert('activity_notifications', {
                'title': '📦 NHẬP HÀNG LOẠT: $invNo (${wh.name})',
                'body':
                    '${actor.fullName} vừa nhập hàng loạt ${rows.length} dòng (${uniqueProductIds.length} mã hàng, Tổng SL: ${formatQty(totalQty)})',
                'type': 'import',
                'warehouse_name': wh.name,
                'actor_name': actor.fullName,
                'actor_role': actor.role,
                'is_read': 0,
                'created_at': nowStr,
              });
            }
          }
        });

        processedRows = end;
        onProgress?.call(processedRows, rows.length, batchIdx + 1, totalBatches);
        // Yield 1 frame so the Progress Waiting Dialog repaints smoothly
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }

      return (
        importedRows: rows.length,
        uniqueProductsCount: uniqueProductIds.length,
        totalQty: totalQty,
        warehousesAffected: affectedWarehouseIds.length,
      );
    } finally {
      FirebaseRealtimeSync.instance.endLocalWrite();
      // Push complete snapshot to Firebase immediately in background (non-blocking for UI!)
      unawaited(FirebaseRealtimeSync.instance.pushNow(force: true));
    }
  }

  // ===========================================================================
  // GROUP CHAT, UPDATE REQUESTS & 1-ON-1 PRIVATE MESSAGING (v5.8.0)
  // ===========================================================================

  Future<void> sendChatMessage({
    required String roomId,
    required AppUser sender,
    String recipientUsername = '',
    String messageType = 'text',
    required String content,
  }) async {
    final trimmed = content.trim();
    if (trimmed.isEmpty) return;
    final db = await database;
    final nowStr = toIsoDateTime();
    FirebaseRealtimeSync.instance.beginLocalWrite();
    try {
      final insertedId = await db.insert('chat_messages', {
        'room_id': roomId,
        'sender_username': sender.username,
        'sender_name': sender.fullName,
        'sender_role': sender.role,
        'recipient_username': recipientUsername.trim(),
        'message_type': messageType,
        'content': trimmed,
        'created_at': nowStr,
        'is_read': 0,
      });

      // Mark own message as already seen for this user
      await db.rawInsert(
        'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)',
        ['chat_seen_${roomId}_${sender.username.toLowerCase()}', '$insertedId'],
      );

      // If this is an "Yêu cầu cập nhật" in group chat, also create an Admin notification!
      if (messageType == 'update_request') {
        await db.insert('activity_notifications', {
          'title': '📢 Yêu cầu cập nhật từ ${sender.fullName}',
          'body': trimmed,
          'type': 'system',
          'warehouse_name': 'Trò chuyện chung',
          'actor_name': sender.fullName,
          'actor_role': sender.role,
          'is_read': 0,
          'created_at': nowStr,
        });
      }
    } finally {
      FirebaseRealtimeSync.instance.endLocalWrite();
      unawaited(FirebaseRealtimeSync.instance.pushNow(force: true));
    }
  }

  Future<List<ChatMessage>> getChatMessages(String roomId, {int limit = 200}) async {
    final db = await database;
    final rows = await db.query(
      'chat_messages',
      where: 'room_id = ?',
      whereArgs: [roomId],
      orderBy: 'id ASC',
      limit: limit,
    );
    return rows.map(ChatMessage.fromMap).toList();
  }

  Future<ChatMessage?> getLatestMessageForRoom(String roomId) async {
    final db = await database;
    final rows = await db.query(
      'chat_messages',
      where: 'room_id = ?',
      whereArgs: [roomId],
      orderBy: 'id DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ChatMessage.fromMap(rows.first);
  }

  Future<int> _getLastSeenChatId(Database db, String roomId, String username) async {
    final key = 'chat_seen_${roomId}_${username.toLowerCase()}';
    final rows = await db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return int.tryParse((rows.first['value'] ?? '0').toString()) ?? 0;
  }

  Future<void> markChatRoomRead(String roomId, String currentUsername) async {
    final db = await database;
    final maxRow = await db.rawQuery(
      'SELECT COALESCE(MAX(id), 0) AS max_id FROM chat_messages WHERE room_id = ?',
      [roomId],
    );
    final maxId = (maxRow.first['max_id'] as num?)?.toInt() ?? 0;
    await db.rawInsert(
      'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)',
      ['chat_seen_${roomId}_${currentUsername.toLowerCase()}', '$maxId'],
    );
  }

  Future<int> getUnreadCountForRoom(String roomId, String currentUsername) async {
    final db = await database;
    final lastSeenId = await _getLastSeenChatId(db, roomId, currentUsername);
    final res = await db.rawQuery(
      "SELECT COUNT(*) AS cnt FROM chat_messages WHERE room_id = ? AND id > ? AND LOWER(sender_username) != LOWER(?)",
      [roomId, lastSeenId, currentUsername],
    );
    return (res.first['cnt'] as num?)?.toInt() ?? 0;
  }

  Future<List<ChatMessage>> getAllDmMessagesForUser(String currentUsername) async {
    final db = await database;
    final rows = await db.query(
      'chat_messages',
      where: "room_id LIKE 'dm:%' AND (LOWER(sender_username) = LOWER(?) OR LOWER(recipient_username) = LOWER(?))",
      whereArgs: [currentUsername, currentUsername],
      orderBy: 'id ASC',
      limit: 500,
    );
    return rows.map(ChatMessage.fromMap).toList();
  }

  Future<Map<String, int>> getChatLastSeenMap(String currentUsername) async {
    final db = await database;
    final suffix = '_${currentUsername.toLowerCase()}';
    final rows = await db.query(
      'app_settings',
      where: 'key LIKE ?',
      whereArgs: ['chat_seen_%$suffix'],
    );
    final out = <String, int>{};
    for (final r in rows) {
      final k = (r['key'] ?? '').toString();
      if (k.startsWith('chat_seen_') && k.endsWith(suffix)) {
        final roomId = k.substring('chat_seen_'.length, k.length - suffix.length);
        out[roomId] = int.tryParse((r['value'] ?? '0').toString()) ?? 0;
      }
    }
    return out;
  }

  Future<int> getUnreadChatCount(String currentUsername) async {
    final db = await database;
    final seenMap = await getChatLastSeenMap(currentUsername);
    final groupSeen = seenMap[ChatMessage.groupRoomId] ?? 0;
    final gRes = await db.rawQuery(
      "SELECT COUNT(*) AS cnt FROM chat_messages WHERE room_id = ? AND id > ? AND LOWER(sender_username) != LOWER(?)",
      [ChatMessage.groupRoomId, groupSeen, currentUsername],
    );
    int total = (gRes.first['cnt'] as num?)?.toInt() ?? 0;

    final dmMsgs = await getAllDmMessagesForUser(currentUsername);
    for (final m in dmMsgs) {
      if (m.senderUsername.toLowerCase() == currentUsername.toLowerCase()) continue;
      final seenId = seenMap[m.roomId] ?? 0;
      if (m.id > seenId) total++;
    }
    return total;
  }
}
