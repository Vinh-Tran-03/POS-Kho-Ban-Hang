// =============================================================================
// MÔ HÌNH DỮ LIỆU CHUNG (lib/models/models.dart)
// Chứa toàn bộ cấu trúc: Tài khoản (AppUser), Kho (Warehouse), Sản phẩm (Product),
// Tồn kho (WarehouseStockEntry), Phiếu Nhập/Xuất/Chuyển kho (StockTransaction),
// Thông báo (ActivityNotificationItem), Hóa đơn QR (ParsedReceiptQr) & Tin nhắn (ChatMessage).
// =============================================================================
class AppUser {
  final int id;
  final String username;
  final String password;
  final String fullName;
  final String role; // 'admin' or 'staff'
  final bool isLocked;
  final String createdAt;

  const AppUser({
    required this.id,
    required this.username,
    required this.password,
    required this.fullName,
    required this.role,
    this.isLocked = false,
    required this.createdAt,
  });

  bool get isAdmin => role == 'admin';
  bool get isStaff => role != 'admin';

  factory AppUser.fromMap(Map<String, dynamic> map) => AppUser(
        id: map['id'] as int,
        username: map['username'] as String,
        password: map['password'] as String,
        fullName: map['full_name'] as String,
        role: map['role'] as String,
        isLocked: ((map['is_locked'] as num?)?.toInt() ?? 0) == 1,
        createdAt: map['created_at'] as String? ?? '',
      );
}

class Warehouse {
  final int id;
  final String code;
  final String name;
  final String description;
  final String createdAt;

  const Warehouse({
    required this.id,
    required this.code,
    required this.name,
    required this.description,
    required this.createdAt,
  });

  factory Warehouse.fromMap(Map<String, dynamic> map) => Warehouse(
        id: map['id'] as int,
        code: map['code'] as String,
        name: map['name'] as String,
        description: map['description'] as String? ?? '',
        createdAt: map['created_at'] as String? ?? '',
      );
}

class ProductItem {
  final int id;
  final String barcode;
  final String sku;
  final String name;
  final String category;
  final String unit;
  final double costPrice;
  final double sellPrice;
  final double discountPercent;
  final bool isLiquor;
  final String createdAt;
  final String updatedAt;

  const ProductItem({
    required this.id,
    required this.barcode,
    required this.sku,
    required this.name,
    required this.category,
    required this.unit,
    required this.costPrice,
    required this.sellPrice,
    required this.discountPercent,
    this.isLiquor = false,
    required this.createdAt,
    required this.updatedAt,
  });

  double get finalPrice =>
      (sellPrice * (1 - (discountPercent.clamp(0, 100) / 100))).roundToDouble();

  List<String> get barcodeList => barcode
      .split(RegExp(r'[,;|\r\n]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  factory ProductItem.fromMap(Map<String, dynamic> map) => ProductItem(
        id: map['id'] as int,
        barcode: map['barcode'] as String? ?? '',
        sku: map['sku'] as String? ?? '',
        name: map['name'] as String,
        category: map['category'] as String? ?? 'Khác',
        unit: map['unit'] as String? ?? '',
        costPrice: (map['cost_price'] as num?)?.toDouble() ?? 0,
        sellPrice: (map['sell_price'] as num?)?.toDouble() ?? 0,
        discountPercent: (map['discount_percent'] as num?)?.toDouble() ?? 0,
        isLiquor: ((map['is_liquor'] as num?)?.toInt() ?? 0) == 1,
        createdAt: map['created_at'] as String? ?? '',
        updatedAt: map['updated_at'] as String? ?? '',
      );
}

class WarehouseStockEntry {
  final int stockId;
  final int warehouseId;
  final String warehouseCode;
  final String warehouseName;
  final int productId;
  final String barcode;
  final String sku;
  final String productName;
  final String category;
  final String unit;
  final double costPrice;
  final double sellPrice;
  final double discountPercent;
  final bool isLiquor;
  final double quantity; // Can be positive, 0, negative, or decimal (kg)
  final String? importDate;
  final String? mfgDate;
  final String? expDate;
  final String updatedAt;

  const WarehouseStockEntry({
    required this.stockId,
    required this.warehouseId,
    required this.warehouseCode,
    required this.warehouseName,
    required this.productId,
    required this.barcode,
    required this.sku,
    required this.productName,
    required this.category,
    required this.unit,
    required this.costPrice,
    required this.sellPrice,
    required this.discountPercent,
    this.isLiquor = false,
    required this.quantity,
    this.importDate,
    this.mfgDate,
    this.expDate,
    required this.updatedAt,
  });

  double get finalPrice =>
      (sellPrice * (1 - (discountPercent.clamp(0, 100) / 100))).roundToDouble();

  List<String> get barcodeList => barcode
      .split(RegExp(r'[,;|\r\n]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  factory WarehouseStockEntry.fromMap(Map<String, dynamic> map) =>
      WarehouseStockEntry(
        stockId: map['stock_id'] as int,
        warehouseId: map['warehouse_id'] as int,
        warehouseCode: map['warehouse_code'] as String? ?? '',
        warehouseName: map['warehouse_name'] as String? ?? '',
        productId: map['product_id'] as int,
        barcode: map['barcode'] as String? ?? '',
        sku: map['sku'] as String? ?? '',
        productName: map['product_name'] as String? ?? '',
        category: map['category'] as String? ?? 'Khác',
        unit: map['unit'] as String? ?? '',
        costPrice: (map['cost_price'] as num?)?.toDouble() ?? 0,
        sellPrice: (map['sell_price'] as num?)?.toDouble() ?? 0,
        discountPercent: (map['discount_percent'] as num?)?.toDouble() ?? 0,
        isLiquor: ((map['is_liquor'] as num?)?.toInt() ?? 0) == 1,
        quantity: (map['quantity'] as num?)?.toDouble() ?? 0,
        importDate: map['import_date'] as String?,
        mfgDate: map['mfg_date'] as String?,
        expDate: map['exp_date'] as String?,
        updatedAt: map['updated_at'] as String? ?? '',
      );
}

class StockTransactionItem {
  final int? id;
  final int? transactionId;
  final int? productId;
  final int? warehouseId;
  final String? warehouseName;
  final String sku;
  final String productName;
  final double quantity;
  final double unitPrice;
  final String? importDate;
  final String? mfgDate;
  final String? expDate;

  const StockTransactionItem({
    this.id,
    this.transactionId,
    this.productId,
    this.warehouseId,
    this.warehouseName,
    required this.sku,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    this.importDate,
    this.mfgDate,
    this.expDate,
  });

  StockTransactionItem copyWith({
    int? warehouseId,
    String? warehouseName,
    double? quantity,
    double? unitPrice,
  }) =>
      StockTransactionItem(
        id: id,
        transactionId: transactionId,
        productId: productId,
        warehouseId: warehouseId ?? this.warehouseId,
        warehouseName: warehouseName ?? this.warehouseName,
        sku: sku,
        productName: productName,
        quantity: quantity ?? this.quantity,
        unitPrice: unitPrice ?? this.unitPrice,
        importDate: importDate,
        mfgDate: mfgDate,
        expDate: expDate,
      );

  factory StockTransactionItem.fromMap(Map<String, dynamic> map) =>
      StockTransactionItem(
        id: map['id'] as int?,
        transactionId: map['transaction_id'] as int?,
        productId: map['product_id'] as int?,
        warehouseId: (map['warehouse_id'] as num?)?.toInt(),
        warehouseName: map['warehouse_name'] as String?,
        sku: map['sku'] as String? ?? '',
        productName: map['product_name'] as String? ?? '',
        quantity: (map['quantity'] as num?)?.toDouble() ?? 0,
        unitPrice: (map['unit_price'] as num?)?.toDouble() ?? 0,
        importDate: map['import_date'] as String?,
        mfgDate: map['mfg_date'] as String?,
        expDate: map['exp_date'] as String?,
      );
}

class StockTransaction {
  final int id;
  final String type; // 'import' or 'export'
  final String invoiceNo;
  final int warehouseId;
  final String warehouseName;
  final String txDate; // YYYY-MM-DD
  final String txTime; // HH:mm
  final double totalQty;
  final double totalAmount;
  final String note;
  final String securityStaff;
  final String categoryStaff;
  final String lpStaff;
  final String fmOndutyStaff;
  final int createdByUserId;
  final String createdByName;
  final String createdByRole;
  final String createdAt;
  final List<StockTransactionItem> items;

  const StockTransaction({
    required this.id,
    required this.type,
    required this.invoiceNo,
    required this.warehouseId,
    required this.warehouseName,
    required this.txDate,
    required this.txTime,
    required this.totalQty,
    required this.totalAmount,
    required this.note,
    required this.securityStaff,
    required this.categoryStaff,
    required this.lpStaff,
    required this.fmOndutyStaff,
    required this.createdByUserId,
    required this.createdByName,
    required this.createdByRole,
    required this.createdAt,
    this.items = const [],
  });

  factory StockTransaction.fromMap(
    Map<String, dynamic> map, {
    List<StockTransactionItem> items = const [],
  }) =>
      StockTransaction(
        id: map['id'] as int,
        type: map['type'] as String,
        invoiceNo: map['invoice_no'] as String? ?? '',
        warehouseId: map['warehouse_id'] as int,
        warehouseName: map['warehouse_name'] as String? ?? '',
        txDate: map['tx_date'] as String? ?? '',
        txTime: map['tx_time'] as String? ?? '',
        totalQty: (map['total_qty'] as num?)?.toDouble() ?? 0,
        totalAmount: (map['total_amount'] as num?)?.toDouble() ?? 0,
        note: map['note'] as String? ?? '',
        securityStaff: map['security_staff'] as String? ?? '',
        categoryStaff: map['category_staff'] as String? ?? '',
        lpStaff: map['lp_staff'] as String? ?? '',
        fmOndutyStaff: map['fm_onduty_staff'] as String? ?? '',
        createdByUserId: (map['created_by_user_id'] as num?)?.toInt() ?? 0,
        createdByName: map['created_by_name'] as String? ?? '',
        createdByRole: map['created_by_role'] as String? ?? 'staff',
        createdAt: map['created_at'] as String? ?? '',
        items: items,
      );
}

class ActivityNotificationItem {
  final int id;
  final String title;
  final String body;
  final String type; // 'import' | 'export' | 'expiry' | 'system'
  final String warehouseName;
  final String actorName;
  final String actorRole;
  final bool isRead;
  final String createdAt;

  const ActivityNotificationItem({
    required this.id,
    required this.title,
    required this.body,
    required this.type,
    required this.warehouseName,
    required this.actorName,
    required this.actorRole,
    required this.isRead,
    required this.createdAt,
  });

  factory ActivityNotificationItem.fromMap(Map<String, dynamic> map) =>
      ActivityNotificationItem(
        id: map['id'] as int,
        title: map['title'] as String? ?? '',
        body: map['body'] as String? ?? '',
        type: map['type'] as String? ?? 'system',
        warehouseName: map['warehouse_name'] as String? ?? '',
        actorName: map['actor_name'] as String? ?? '',
        actorRole: map['actor_role'] as String? ?? '',
        isRead: ((map['is_read'] as num?)?.toInt() ?? 0) == 1,
        createdAt: map['created_at'] as String? ?? '',
      );
}

class ParsedReceiptItem {
  final String sku;
  final String name;
  final double quantity;
  final double unitPrice;

  const ParsedReceiptItem({
    required this.sku,
    required this.name,
    required this.quantity,
    this.unitPrice = 0,
  });
}

class ParsedReceiptQr {
  final String invoiceNo;
  final String exportDate; // YYYY-MM-DD
  final String exportTime; // HH:mm
  final String rawContent;
  final List<ParsedReceiptItem> items;

  const ParsedReceiptQr({
    required this.invoiceNo,
    required this.exportDate,
    required this.exportTime,
    required this.rawContent,
    required this.items,
  });
}

class ChatMessage {
  static const String groupRoomId = 'group_all';

  final int id;
  final String roomId; // 'group_all' or 'dm:<userA>__<userB>'
  final String senderUsername;
  final String senderName;
  final String senderRole;
  final String recipientUsername; // '' for group, target username for DM
  final String messageType; // 'text' | 'update_request'
  final String content;
  final String createdAt;
  final bool isRead;

  const ChatMessage({
    required this.id,
    required this.roomId,
    required this.senderUsername,
    required this.senderName,
    required this.senderRole,
    required this.recipientUsername,
    required this.messageType,
    required this.content,
    required this.createdAt,
    required this.isRead,
  });

  bool get isGroup => roomId == groupRoomId;
  bool get isUpdateRequest => messageType == 'update_request';

  /// Deterministic private room ID shared by two users regardless of who starts the chat.
  static String dmRoomId(String userA, String userB) {
    final a = userA.trim().toLowerCase();
    final b = userB.trim().toLowerCase();
    final pair = [a, b]..sort();
    return 'dm:${pair[0]}__${pair[1]}';
  }

  factory ChatMessage.fromMap(Map<String, dynamic> map) => ChatMessage(
        id: (map['id'] as num?)?.toInt() ?? 0,
        roomId: (map['room_id'] ?? groupRoomId).toString(),
        senderUsername: (map['sender_username'] ?? '').toString(),
        senderName: (map['sender_name'] ?? '').toString(),
        senderRole: (map['sender_role'] ?? 'staff').toString(),
        recipientUsername: (map['recipient_username'] ?? '').toString(),
        messageType: (map['message_type'] ?? 'text').toString(),
        content: (map['content'] ?? '').toString(),
        createdAt: (map['created_at'] ?? '').toString(),
        isRead: ((map['is_read'] as num?)?.toInt() ?? 0) == 1,
      );
}
