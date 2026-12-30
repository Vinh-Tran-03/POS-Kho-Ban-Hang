import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/models.dart';
import '../services/bulk_import_service.dart';
import '../services/invoice_qr_parser.dart';
import '../services/master_catalog_service.dart';
import '../services/notification_service.dart';
import '../utils/business_logic.dart';
import '../widgets/barcode_scanner_modal.dart';
import '../widgets/inline_scanner_box.dart';
import '../widgets/receipt_web_extractor_modal.dart';

class OperationsScreen extends StatefulWidget {
  final AppUser currentUser;
  final int refreshTrigger;
  final VoidCallback onTransactionCompleted;

  const OperationsScreen({
    super.key,
    required this.currentUser,
    required this.refreshTrigger,
    required this.onTransactionCompleted,
  });

  @override
  State<OperationsScreen> createState() => _OperationsScreenState();
}

class _OperationsScreenState extends State<OperationsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  List<Warehouse> _warehouses = [];
  Warehouse? _selectedWarehouse;

  // Shared 5 extra fields for BOTH Import & Export
  final _noteCtrl = TextEditingController();
  late final TextEditingController _securityStaffCtrl;
  final _categoryStaffCtrl = TextEditingController();
  final _lpStaffCtrl = TextEditingController();
  final _fmOndutyCtrl = TextEditingController();

  // IMPORT STATE: Separate Barcode & Locked Auto-Generated SKU + Inline Camera
  final _impBarcodeCtrl = TextEditingController();
  final _impSkuLockedCtrl = TextEditingController();
  final _impNameCtrl = TextEditingController();
  final _impQtyCtrl = TextEditingController(text: '1');
  final _impPriceCtrl = TextEditingController(text: '0');
  ProductItem? _impMatchedProduct;
  double _impCurrentWarehouseStock = 0;
  String _impDate = toIsoDate();
  String _impMfgDate = '';
  String _impExpDate = '';
  bool _impCameraActive = true;
  bool _impAutoSkuMode = false; // false = Tự nhập (mặc định), true = Random 6 số từ Barcode
  final List<StockTransactionItem> _importCart = [];

  // EXPORT STATE (POS + Receipt QR URL WebView + Multi-Warehouse per item + Inline Camera)
  final _expSearchCtrl = TextEditingController();
  final _expInvoiceNoCtrl = TextEditingController();
  String _expDate = toIsoDate();
  String _expTime = toTimeHm();
  bool _expCameraActive = false;
  bool _expQrCameraActive = false;
  final List<StockTransactionItem> _exportCart = [];
  final Map<String, double> _exportStockCache = {};

  // TRANSFER STATE (Chuyển kho: chuyển số lượng hàng hóa giữa 2 kho)
  Warehouse? _trFromWarehouse;
  Warehouse? _trToWarehouse;
  final _trSearchCtrl = TextEditingController();
  final _trQtyCtrl = TextEditingController(text: '1');
  final _trNoteCtrl = TextEditingController();
  ProductItem? _trMatchedProduct;
  double _trFromStock = 0;
  double _trToStock = 0;
  bool _trCameraActive = false;
  final List<({int productId, String sku, String name, double quantity})> _transferCart = [];

  bool _submitting = false;

  String _exportStockKey(int whId, StockTransactionItem item) =>
      '${whId}_${item.productId ?? item.sku.trim().toLowerCase()}';

  Future<void> _refreshExportStockCache() async {
    if (_exportCart.isEmpty) return;
    final updated = <String, double>{};
    for (final item in _exportCart) {
      final whId = item.warehouseId ?? _selectedWarehouse?.id;
      if (whId == null) continue;
      final qty = await DatabaseHelper.instance.getStockQuantityByCode(
        whId,
        productId: item.productId,
        skuOrBarcode: item.sku,
      );
      updated[_exportStockKey(whId, item)] = qty;
    }
    if (!mounted) return;
    setState(() {
      _exportStockCache.addAll(updated);
    });
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (!mounted) return;
      final idx = _tabController.index;
      // Immediately disable any camera on inactive tabs so hardware releases cleanly
      if (idx != 0 && _impCameraActive) {
        setState(() => _impCameraActive = false);
      }
      if (idx != 1 && (_expCameraActive || _expQrCameraActive)) {
        setState(() {
          _expCameraActive = false;
          _expQrCameraActive = false;
        });
      }
      if (idx != 2 && _trCameraActive) {
        setState(() => _trCameraActive = false);
      }
    });
    _securityStaffCtrl = TextEditingController(text: widget.currentUser.fullName);
    _loadWarehouses();
  }

  @override
  void didUpdateWidget(covariant OperationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentUser.fullName != widget.currentUser.fullName) {
      _securityStaffCtrl.text = widget.currentUser.fullName;
    }
    if (oldWidget.refreshTrigger != widget.refreshTrigger) {
      _loadWarehouses();
      _refreshMatchedProductForWarehouse();
      _refreshExportStockCache();
      _refreshTransferStocks();
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _noteCtrl.dispose();
    _securityStaffCtrl.dispose();
    _categoryStaffCtrl.dispose();
    _lpStaffCtrl.dispose();
    _fmOndutyCtrl.dispose();
    _impBarcodeCtrl.dispose();
    _impSkuLockedCtrl.dispose();
    _impNameCtrl.dispose();
    _impQtyCtrl.dispose();
    _impPriceCtrl.dispose();
    _expSearchCtrl.dispose();
    _expInvoiceNoCtrl.dispose();
    _trSearchCtrl.dispose();
    _trQtyCtrl.dispose();
    _trNoteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadWarehouses() async {
    final list = await DatabaseHelper.instance.getWarehouses();
    if (!mounted) return;
    setState(() {
      _warehouses = list;
      if (_selectedWarehouse == null && list.isNotEmpty) {
        _selectedWarehouse = list.first;
      } else if (_selectedWarehouse != null && list.isNotEmpty) {
        _selectedWarehouse = list.firstWhere(
          (w) => w.id == _selectedWarehouse!.id,
          orElse: () => list.first,
        );
      }
      if (list.isNotEmpty) {
        _trFromWarehouse = _trFromWarehouse == null
            ? list.first
            : list.firstWhere((w) => w.id == _trFromWarehouse!.id, orElse: () => list.first);
        if (list.length >= 2) {
          _trToWarehouse = _trToWarehouse == null || _trToWarehouse!.id == _trFromWarehouse!.id
              ? list.firstWhere((w) => w.id != _trFromWarehouse!.id, orElse: () => list.last)
              : list.firstWhere((w) => w.id == _trToWarehouse!.id, orElse: () => list.last);
        } else {
          _trToWarehouse = list.first;
        }
      }
    });
  }

  /// Immediately refresh stock & dates when user switches Import warehouse!
  Future<void> _refreshMatchedProductForWarehouse() async {
    final prod = _impMatchedProduct;
    final wh = _selectedWarehouse;
    if (prod == null || wh == null) return;
    final detail = await DatabaseHelper.instance
        .getWarehouseStockDetail(wh.id, prod.id);
    if (!mounted) return;
    setState(() {
      _impCurrentWarehouseStock = (detail?['quantity'] as num?)?.toDouble() ?? 0.0;
      _impMfgDate = (detail?['mfg_date'] as String?) ?? '';
      _impExpDate = (detail?['exp_date'] as String?) ?? '';
      if ((detail?['import_date'] as String?)?.isNotEmpty == true) {
        _impDate = detail!['import_date'] as String;
      }
    });
  }

  /// Searches DB by BOTH Barcode AND Mã hàng (SKU) even when typed into the Barcode field.
  /// If new barcode -> deterministically generates 1 unique locked Mã hàng (MHxxxxxx).
  Future<void> _lookupImportCode(String rawInput) async {
    final c = rawInput.trim();
    if (c.isEmpty) {
      setState(() {
        _impMatchedProduct = null;
        _impSkuLockedCtrl.clear();
        _impCurrentWarehouseStock = 0;
      });
      return;
    }

    final found = await DatabaseHelper.instance.findProductByCode(c);
    if (!mounted) return;
    if (found != null) {
      final wh = _selectedWarehouse;
      final detail = wh != null
          ? await DatabaseHelper.instance
              .getWarehouseStockDetail(wh.id, found.id)
          : null;
      if (!mounted) return;
      final uniqueSku = found.sku.isNotEmpty
          ? found.sku
          : generateUniqueSkuFromBarcode(found.barcode.isNotEmpty ? found.barcode : c);
      setState(() {
        _impMatchedProduct = found;
        _impBarcodeCtrl.text = found.barcode.isNotEmpty ? found.barcode : c;
        _impSkuLockedCtrl.text = uniqueSku;
        _impNameCtrl.text = found.name;
        _impPriceCtrl.text = found.costPrice.round().toString();
        _impCurrentWarehouseStock = (detail?['quantity'] as num?)?.toDouble() ?? 0.0;
        _impMfgDate = (detail?['mfg_date'] as String?) ?? '';
        _impExpDate = (detail?['exp_date'] as String?) ?? '';
      });
      NotificationService.instance.pushToIsland(
        IslandEvent(
          id: DateTime.now().millisecondsSinceEpoch,
          title: 'Tìm thấy: $uniqueSku',
          body: '${found.name} • Tồn tại ${wh?.name ?? "kho"}: ${formatQty(_impCurrentWarehouseStock)}',
          type: 'info',
        ),
      );
    } else {
      // Not in Active DB yet -> instant (< 1ms) lookup in 207,861-row DS_Barcode Master Catalog!
      final master = await MasterCatalogService.instance.lookupByCode(c);
      if (!mounted) return;
      if (master != null) {
        setState(() {
          _impMatchedProduct = null;
          _impBarcodeCtrl.text =
              master.joinedBarcodes.isNotEmpty ? master.joinedBarcodes : c;
          _impSkuLockedCtrl.text = master.sku;
          _impNameCtrl.text = master.name;
          _impCurrentWarehouseStock = 0;
        });
        NotificationService.instance.pushToIsland(
          IslandEvent(
            id: DateTime.now().millisecondsSinceEpoch,
            title: 'Danh mục Master: ${master.sku}',
            body:
                '${master.name}${master.unit.isNotEmpty ? " (${master.unit})" : ""} • Chưa có trong DB, lưu sẽ thêm vào kho',
            type: 'info',
          ),
        );
        return;
      }

      // Brand-new product not in DB or Master Catalog:
      final autoSku = _impAutoSkuMode
          ? await DatabaseHelper.instance.generateUnique6DigitSku(c)
          : '';
      if (!mounted) return;
      setState(() {
        _impMatchedProduct = null;
        if (_impAutoSkuMode) {
          _impSkuLockedCtrl.text = autoSku;
        }
        _impCurrentWarehouseStock = 0;
      });
    }
  }

  Future<void> _pickDate(String current, void Function(String iso) onPicked) async {
    final initial = parseIsoDate(current) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked != null) {
      onPicked(toIsoDate(picked));
    }
  }

  Future<void> _addToImportCart() async {
    final barcode = _impBarcodeCtrl.text.trim();
    String sku = _impSkuLockedCtrl.text.trim();
    final name = _impNameCtrl.text.trim();
    final parsedQty = parseQty(_impQtyCtrl.text.trim());
    final qty = parsedQty ?? -1.0;
    final price = double.tryParse(_impPriceCtrl.text.trim()) ?? 0;

    if (sku.isEmpty && _impAutoSkuMode) {
      sku = await DatabaseHelper.instance.generateUnique6DigitSku(barcode);
      if (mounted) _impSkuLockedCtrl.text = sku;
    }

    if (sku.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Vui lòng tự nhập Mã hàng hoặc chọn chế độ "Random 6 số".'),
          ),
        );
      }
      return;
    }

    if (name.isEmpty || parsedQty == null || qty < 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Vui lòng nhập Tên hàng và SL nhập hợp lệ (cho phép >= 0).')),
        );
      }
      return;
    }

    // Guarantee Mã hàng (SKU) is NEVER duplicated across different products!
    if (_impMatchedProduct == null) {
      final takenInDb = await DatabaseHelper.instance.isSkuTaken(sku);
      final takenInCart = _importCart.any(
        (i) => i.sku.trim().toLowerCase() == sku.toLowerCase() && i.productName.trim().toLowerCase() != name.toLowerCase(),
      );
      if (takenInDb || takenInCart) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: Colors.red.shade700,
              content: Text(
                'Mã hàng "$sku" đã tồn tại cho sản phẩm khác! Vui lòng nhập mã khác hoặc bấm "Random 6 số".',
              ),
            ),
          );
        }
        return;
      }
    }

    final eval = evaluateImportShelfLife(_impMfgDate, _impExpDate, _impDate);
    if (eval.isComplete && !eval.valid) {
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('CẢNH BÁO: Hàng cận date (> 60% HSD)'),
          content: Text('${eval.label}\n\nBạn vẫn muốn thêm lô hàng này vào phiếu nhập?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
              onPressed: () async {
                Navigator.pop(ctx);
                await _commitAddToImportCart(barcode, sku, name, qty, price);
              },
              child: const Text('Vẫn thêm'),
            ),
          ],
        ),
      );
      return;
    }

    await _commitAddToImportCart(barcode, sku, name, qty, price);
  }

  Future<void> _commitAddToImportCart(
    String barcode,
    String sku,
    String name,
    double qty,
    double price,
  ) async {
    int? prodId = _impMatchedProduct?.id;
    // If brand new product, ensure it's created with BOTH its unique barcode AND its locked SKU
    if (prodId == null && (barcode.isNotEmpty || sku.isNotEmpty)) {
      try {
        prodId = await DatabaseHelper.instance.createProduct(
          barcode: barcode,
          sku: sku,
          name: name,
          category: 'Khác',
          unit: '',
          costPrice: price,
          sellPrice: price,
        );
      } catch (_) {
        final existing = await DatabaseHelper.instance.findProductByCode(
          barcode.isNotEmpty ? barcode : sku,
        );
        prodId = existing?.id;
      }
    }

    if (!mounted) return;
    setState(() {
      _importCart.add(
        StockTransactionItem(
          productId: prodId,
          warehouseId: _selectedWarehouse?.id,
          warehouseName: _selectedWarehouse?.name,
          sku: sku,
          productName: name,
          quantity: qty,
          unitPrice: price,
          importDate: _impDate,
          mfgDate: _impMfgDate.isEmpty ? null : _impMfgDate,
          expDate: _impExpDate.isEmpty ? null : _impExpDate,
        ),
      );
      _impBarcodeCtrl.clear();
      _impSkuLockedCtrl.clear();
      _impNameCtrl.clear();
      _impQtyCtrl.text = '1';
      _impMatchedProduct = null;
      _impCurrentWarehouseStock = 0;
      _impMfgDate = '';
      _impExpDate = '';
    });
  }

  void _cancelImport() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hủy phiếu nhập hàng?'),
        content: const Text('Toàn bộ sản phẩm đang nhập và thông tin đã điền sẽ được xóa trống.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Quay lại')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () {
              setState(() {
                _importCart.clear();
                _impBarcodeCtrl.clear();
                _impSkuLockedCtrl.clear();
                _impNameCtrl.clear();
                _impQtyCtrl.text = '1';
                _impPriceCtrl.text = '0';
                _impMatchedProduct = null;
                _impCurrentWarehouseStock = 0;
                _impDate = toIsoDate();
                _impMfgDate = '';
                _impExpDate = '';
                _noteCtrl.clear();
              });
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Đã hủy phiếu nhập hàng.')),
              );
            },
            child: const Text('Xác nhận hủy'),
          ),
        ],
      ),
    );
  }

  void _cancelExport() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hủy phiếu xuất hàng?'),
        content: const Text('Toàn bộ sản phẩm trong phiếu xuất và thông tin hóa đơn đang chọn sẽ bị hủy.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Quay lại')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () {
              setState(() {
                _exportCart.clear();
                _expSearchCtrl.clear();
                _expInvoiceNoCtrl.clear();
                _expDate = toIsoDate();
                _expTime = toTimeHm();
                _noteCtrl.clear();
              });
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Đã hủy phiếu xuất hàng.')),
              );
            },
            child: const Text('Xác nhận hủy'),
          ),
        ],
      ),
    );
  }

  Future<void> _submitImport() async {
    if (_selectedWarehouse == null) return;
    if (_importCart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa có sản phẩm nào trong phiếu nhập.')),
      );
      return;
    }
    setState(() => _submitting = true);
    try {
      final tx = await DatabaseHelper.instance.recordImportTransaction(
        warehouse: _selectedWarehouse!,
        actor: widget.currentUser,
        items: List.from(_importCart),
        note: _noteCtrl.text,
        securityStaff: _securityStaffCtrl.text,
        categoryStaff: _categoryStaffCtrl.text,
        lpStaff: _lpStaffCtrl.text,
        fmOndutyStaff: _fmOndutyCtrl.text,
      );

      setState(() {
        _importCart.clear();
        _noteCtrl.clear();
      });
      widget.onTransactionCompleted();

      await NotificationService.instance.sendExternalAndIslandAlert(
        title: '📦 NHẬP HÀNG: ${tx.invoiceNo} (${_selectedWarehouse!.name})',
        body:
            '${widget.currentUser.fullName} vừa nhập ${formatQty(tx.totalQty)} SP • BV: ${tx.securityStaff} • NH: ${tx.categoryStaff}',
        type: 'import',
        actionLabel: 'Xem báo cáo',
        targetTab: 'reports',
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // ==================== EXPORT (POS + QR URL WEBVIEW 'CHI TIẾT' + MULTI-WAREHOUSE) ====================

  void _toggleReceiptQrCamera() {
    setState(() {
      _expQrCameraActive = !_expQrCameraActive;
      if (_expQrCameraActive) {
        _expCameraActive = false;
        _impCameraActive = false;
      }
    });
  }

  Future<void> _handleScannedReceiptQr(String raw) async {
    if (!mounted) return;
    setState(() => _expQrCameraActive = false);
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    ParsedReceiptQr? parsed;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      parsed = await ReceiptWebExtractorModal.extractFromUrl(context, trimmed);
    } else {
      parsed = await InvoiceQrParser.parse(trimmed);
    }
    if (parsed != null && mounted) {
      _applyParsedReceipt(parsed);
    }
  }

  void _applyParsedReceipt(ParsedReceiptQr parsed) {
    final defaultWh = _selectedWarehouse ?? (_warehouses.isNotEmpty ? _warehouses.first : null);
    final safeInvoiceNo = InvoiceQrParser.sanitizeInvoiceNo(parsed.invoiceNo);
    final safeTime = InvoiceQrParser.sanitizeTime(parsed.exportTime, toTimeHm());
    // Default export date to TODAY (actual warehouse release date) so it always appears in Today's Report;
    // user can still tap the Date button if they need to backdate.
    final todayIso = toIsoDate();
    setState(() {
      _expInvoiceNoCtrl.text = safeInvoiceNo;
      _expDate = todayIso;
      _expTime = safeTime;
      for (final item in parsed.items) {
        _exportCart.add(
          StockTransactionItem(
            warehouseId: defaultWh?.id,
            warehouseName: defaultWh?.name,
            sku: item.sku,
            productName: item.name,
            quantity: item.quantity,
            unitPrice: item.unitPrice,
          ),
        );
      }
    });
    _refreshExportStockCache();

    NotificationService.instance.pushToIsland(
      IslandEvent(
        id: DateTime.now().millisecondsSinceEpoch,
        title: 'Đã đọc hóa đơn QR: $safeInvoiceNo',
        body:
            '$safeTime ${formatDateVn(todayIso)} • ${parsed.items.length} dòng SP (chọn kho & sửa SL nếu cần)',
        type: 'export',
      ),
    );
  }

  Future<void> _addProductToExportByCode(String code) async {
    final c = code.trim();
    if (c.isEmpty) return;
    final found = await DatabaseHelper.instance.findProductByCode(c);
    if (!mounted) return;
    if (found == null) {
      NotificationService.instance.pushToIsland(
        IslandEvent(
          id: DateTime.now().millisecondsSinceEpoch,
          title: 'Không tìm thấy mã hàng',
          body: c,
          type: 'error',
        ),
      );
      return;
    }

    final defaultWh = _selectedWarehouse ?? (_warehouses.isNotEmpty ? _warehouses.first : null);
    setState(() {
      final idx = _exportCart.indexWhere(
        (i) => i.productId == found.id && i.warehouseId == defaultWh?.id,
      );
      if (idx >= 0) {
        final old = _exportCart[idx];
        _exportCart[idx] = old.copyWith(quantity: old.quantity + 1.0);
      } else {
        _exportCart.insert(
          0,
          StockTransactionItem(
            productId: found.id,
            warehouseId: defaultWh?.id,
            warehouseName: defaultWh?.name,
            sku: found.sku.isNotEmpty ? found.sku : found.barcode,
            productName: found.name,
            quantity: 1.0,
            unitPrice: found.finalPrice,
          ),
        );
      }
      _expSearchCtrl.clear();
    });
    await _refreshExportStockCache();
  }

  void _editExportItemQtyDialog(int idx) {
    final item = _exportCart[idx];
    final ctrl = TextEditingController(text: formatQty(item.quantity));
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Sửa số lượng: ${item.productName}', style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Nhập số lượng xuất (hỗ trợ số lẻ kg, VD: 1.5)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          ElevatedButton(
            onPressed: () {
              final next = parseQty(ctrl.text.trim()) ?? item.quantity;
              setState(() {
                if (next <= 0) {
                  _exportCart.removeAt(idx);
                } else {
                  _exportCart[idx] = item.copyWith(quantity: next);
                }
              });
              Navigator.pop(ctx);
            },
            child: const Text('Cập nhật SL'),
          ),
        ],
      ),
    );
  }

  Future<void> _submitExport() async {
    if (_selectedWarehouse == null) return;
    if (_exportCart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa có sản phẩm nào trong phiếu xuất.')),
      );
      return;
    }
    setState(() => _submitting = true);
    try {
      final cleanInvoiceNo = InvoiceQrParser.sanitizeInvoiceNo(_expInvoiceNoCtrl.text);
      final cleanTime = InvoiceQrParser.sanitizeTime(_expTime, toTimeHm());
      final tx = await DatabaseHelper.instance.recordExportTransaction(
        warehouse: _selectedWarehouse!,
        actor: widget.currentUser,
        items: List.from(_exportCart),
        note: _noteCtrl.text,
        securityStaff: _securityStaffCtrl.text,
        categoryStaff: _categoryStaffCtrl.text,
        lpStaff: _lpStaffCtrl.text,
        fmOndutyStaff: _fmOndutyCtrl.text,
        customInvoiceNo: cleanInvoiceNo,
        txDate: _expDate,
        txTime: cleanTime,
      );

      setState(() {
        _exportCart.clear();
        _expInvoiceNoCtrl.clear();
        _noteCtrl.clear();
        _expDate = toIsoDate();
        _expTime = toTimeHm();
      });
      widget.onTransactionCompleted();

      await NotificationService.instance.sendExternalAndIslandAlert(
        title: '🚚 XUẤT HÀNG: ${tx.invoiceNo}',
        body:
            '${widget.currentUser.fullName} vừa xuất ${formatQty(tx.totalQty)} SP (${tx.txTime} ${formatDateVn(tx.txDate)}) • BV: ${tx.securityStaff}',
        type: 'export',
        actionLabel: 'Xem báo cáo',
        targetTab: 'reports',
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildWarehousePicker({required String label, required bool isImport}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFCCFBF1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF0F766E)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warehouse_outlined, color: Color(0xFF0F766E), size: 20),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: Color(0xFF115E59)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: DropdownButtonHideUnderline(
              child: DropdownButton<int>(
                isExpanded: true,
                value: _selectedWarehouse?.id,
                items: _warehouses
                    .map(
                      (w) => DropdownMenuItem(
                        value: w.id,
                        child: Text(
                          '${w.name} (${w.code})',
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (val) async {
                  if (val == null) return;
                  setState(() {
                    _selectedWarehouse = _warehouses.firstWhere((w) => w.id == val);
                  });
                  // Immediately update stock & dates if a product was already scanned!
                  if (isImport) {
                    await _refreshMatchedProductForWarehouse();
                  }
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFiveStaffFieldsCard() {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Thông tin nhân sự bàn giao & Ghi chú (5 mục)',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Color(0xFF0F172A)),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _securityStaffCtrl,
              decoration: InputDecoration(
                labelText: '1. Tên NV Bảo vệ (tự lấy từ tài khoản đăng nhập)',
                prefixIcon: const Icon(Icons.security, size: 18),
                isDense: true,
                filled: true,
                fillColor: const Color(0xFFF0FDF4),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _categoryStaffCtrl,
                    decoration: InputDecoration(
                      labelText: '2. Tên NV Ngành hàng',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _lpStaffCtrl,
                    decoration: InputDecoration(
                      labelText: '3. Tên NV LP',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _fmOndutyCtrl,
                    decoration: InputDecoration(
                      labelText: '4. Tên NV FM / Onduty',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _noteCtrl,
                    decoration: InputDecoration(
                      labelText: '5. Ghi chú',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          color: Colors.white,
          child: TabBar(
            controller: _tabController,
            labelColor: const Color(0xFF0F766E),
            unselectedLabelColor: const Color(0xFF64748B),
            indicatorColor: const Color(0xFF0F766E),
            indicatorWeight: 3,
            labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
            tabs: const [
              Tab(icon: Icon(Icons.move_to_inbox_rounded, size: 19), text: 'NHẬP HÀNG'),
              Tab(icon: Icon(Icons.outbox_rounded, size: 19), text: 'XUẤT HÀNG'),
              Tab(icon: Icon(Icons.compare_arrows_rounded, size: 19), text: 'CHUYỂN KHO'),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              _buildImportTab(),
              _buildExportTab(),
              _buildTransferTab(),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _bulkImportFromFile() async {
    try {
      final selectedFiles = await BulkImportService.pickMultipleFilesRaw();
      if (selectedFiles == null || selectedFiles.isEmpty || !mounted) return;

      final fileNamesPreview = selectedFiles.map((f) => '• ${f.fileName}').take(6).join('\n') +
          (selectedFiles.length > 6 ? '\n... (+${selectedFiles.length - 6} file nữa)' : '');

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            selectedFiles.length > 1
                ? 'Xác nhận nhập ${selectedFiles.length} file tuần tự'
                : 'Xác nhận nhập hàng loạt',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Đã chọn ${selectedFiles.length} file:',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(fileNamesPreview, style: const TextStyle(fontSize: 12.5)),
              const SizedBox(height: 8),
              Text(
                '• Kho mặc định (nếu file không ghi cột Kho): ${_selectedWarehouse?.name ?? "Tự tạo Kho Chính"}',
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 6),
              const Text(
                'Hệ thống sẽ tự động xử lý và nhập từng file (xong file này tự động qua file kế tiếp), sau đó đồng bộ ngay lên Firebase.',
                style: TextStyle(fontSize: 12, color: Color(0xFF475569)),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF15803D),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(selectedFiles.length > 1 ? 'Nhập lần lượt ${selectedFiles.length} file' : 'Nhập ngay'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      setState(() => _submitting = true);
      final progressNotifier = ValueNotifier<
          ({int fileIdx, int totalFiles, String fileName, String phase, int done, int total, int batch, int batches})>((
        fileIdx: 1,
        totalFiles: selectedFiles.length,
        fileName: selectedFiles.first.fileName,
        phase: 'Đang đọc file...',
        done: 0,
        total: 0,
        batch: 1,
        batches: 1,
      ));

      bool dialogOpen = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: ValueListenableBuilder(
            valueListenable: progressNotifier,
            builder: (_, p, __) {
              final pct = p.total > 0 ? (p.done / p.total).clamp(0.0, 1.0) : null;
              return AlertDialog(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                title: Row(
                  children: [
                    const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.8, color: Color(0xFF0F766E)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Đang nhập File ${p.fileIdx}/${p.totalFiles}...',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.fileName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF0F766E)),
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: pct,
                        minHeight: 10,
                        backgroundColor: const Color(0xFFE2E8F0),
                        valueColor: const AlwaysStoppedAnimation(Color(0xFF0F766E)),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      p.total > 0
                          ? 'Đợt ${p.batch}/${p.batches} • ${p.done} / ${p.total} dòng (${((pct ?? 0) * 100).round()}%)'
                          : p.phase,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Xong file này sẽ tự động chuyển qua file tiếp theo và tự đóng khi hoàn tất...',
                      style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ).then((_) => dialogOpen = false);

      int grandRows = 0;
      int grandUniqueSkus = 0;
      double grandQty = 0;
      int filesImported = 0;

      try {
        for (int i = 0; i < selectedFiles.length; i++) {
          final f = selectedFiles[i];
          progressNotifier.value = (
            fileIdx: i + 1,
            totalFiles: selectedFiles.length,
            fileName: f.fileName,
            phase: 'Đang phân tích dữ liệu file...',
            done: 0,
            total: 0,
            batch: 1,
            batches: 1,
          );
          final parsedRows = await BulkImportService.parseFileBytes(
            ext: f.ext,
            bytes: f.bytes,
          );
          if (parsedRows.isEmpty) continue;

          final res = await BulkImportService.commitRows(
            rows: parsedRows,
            fallbackWarehouse: _selectedWarehouse,
            actor: widget.currentUser,
            securityStaff: _securityStaffCtrl.text,
            categoryStaff: _categoryStaffCtrl.text,
            lpStaff: _lpStaffCtrl.text,
            fmOndutyStaff: _fmOndutyCtrl.text,
            note: _noteCtrl.text.trim().isEmpty
                ? 'Nhập hàng loạt từ file ${f.fileName}'
                : _noteCtrl.text.trim(),
            onProgress: (done, total, batch, batches) {
              progressNotifier.value = (
                fileIdx: i + 1,
                totalFiles: selectedFiles.length,
                fileName: f.fileName,
                phase: 'Đang nhập kho...',
                done: done,
                total: total,
                batch: batch,
                batches: batches,
              );
            },
          );
          grandRows += res.importedRows;
          grandUniqueSkus += res.uniqueProductsCount;
          grandQty += res.totalQty;
          filesImported++;
        }
      } finally {
        if (dialogOpen && mounted) {
          Navigator.of(context, rootNavigator: true).pop();
        }
        progressNotifier.dispose();
      }

      await _loadWarehouses();
      widget.onTransactionCompleted();
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF0F766E),
          duration: const Duration(seconds: 5),
          content: Text(
            'Hoàn tất nhập $filesImported/${selectedFiles.length} file: $grandRows dòng ($grandUniqueSkus lượt Mã hàng • Tổng SL: ${formatQty(grandQty)})!',
          ),
        ),
      );

      await NotificationService.instance.sendExternalAndIslandAlert(
        title: '📥 NHẬP XONG $filesImported FILE HÀNG LOẠT',
        body: 'Đã nhập $grandRows dòng (Tổng SL: ${formatQty(grandQty)}) & đồng bộ Firebase!',
        type: 'import',
        actionLabel: 'Xem báo cáo',
        targetTab: 'reports',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi nhập file Excel/CSV: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildImportTab() {
    final eval = evaluateImportShelfLife(_impMfgDate, _impExpDate, _impDate);
    final isLocked = _impMatchedProduct != null;
    final impQty = parseQty(_impQtyCtrl.text.trim()) ?? 0.0;

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (_warehouses.isEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF3C7),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFF59E0B)),
            ),
            child: const Text(
              'Chưa có kho hàng nào. Quản trị viên hãy vào mục "Kho hàng" → "QL Kho" để tạo kho, hoặc nhập file Excel/CSV có cột "Tên kho".',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF92400E)),
            ),
          )
        else
          _buildWarehousePicker(label: 'Kho nhập:', isImport: true),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Camera quét mã vạch nhập hàng',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: Color(0xFF0F172A)),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                backgroundColor: _impCameraActive
                    ? const Color(0xFFCCFBF1)
                    : const Color(0xFFE2E8F0),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              ),
              onPressed: () => setState(() {
                _impCameraActive = !_impCameraActive;
                if (_impCameraActive) _expCameraActive = false;
              }),
              icon: Icon(
                _impCameraActive ? Icons.videocam : Icons.videocam_off,
                size: 16,
                color: _impCameraActive ? const Color(0xFF0F766E) : const Color(0xFF64748B),
              ),
              label: Text(
                _impCameraActive ? 'Tắt Cam' : 'Bật Cam',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                  color: _impCameraActive ? const Color(0xFF115E59) : const Color(0xFF475569),
                ),
              ),
            ),
          ],
        ),
        if (_impCameraActive) ...[
          const SizedBox(height: 6),
          InlineScannerBox(
            label: 'Quét nhập hàng liên tục',
            onCodeDetected: (code) {
              _impBarcodeCtrl.text = code;
              _lookupImportCode(code);
            },
            onClose: () => setState(() => _impCameraActive = false),
          ),
        ],
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _submitting ? null : _bulkImportFromFile,
          icon: const Icon(Icons.upload_file_rounded, color: Color(0xFF15803D)),
          label: const Text(
            'Nhập hàng loạt từ file Excel (.xlsx) / CSV (.csv)',
            style: TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF15803D)),
          ),
          style: OutlinedButton.styleFrom(
            backgroundColor: const Color(0xFFF0FDF4),
            side: const BorderSide(color: Color(0xFF15803D)),
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 10),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFE2E8F0)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Field 1: Barcode (also accepts typing Mã hàng to search!)
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _impBarcodeCtrl,
                        onSubmitted: _lookupImportCode,
                        decoration: InputDecoration(
                          labelText: 'Mã vạch (hoặc gõ Mã hàng để tìm)',
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filled(
                      style: IconButton.styleFrom(
                        backgroundColor: _impCameraActive
                            ? const Color(0xFF0F766E)
                            : const Color(0xFF475569),
                      ),
                      icon: Icon(
                        _impCameraActive ? Icons.videocam : Icons.qr_code_scanner,
                        color: Colors.white,
                      ),
                      tooltip: _impCameraActive ? 'Tắt camera quét' : 'Bật camera quét',
                      onPressed: () {
                        setState(() {
                          _impCameraActive = !_impCameraActive;
                          if (_impCameraActive) _expCameraActive = false;
                        });
                      },
                    ),
                    IconButton.outlined(
                      icon: const Icon(Icons.search),
                      onPressed: () => _lookupImportCode(_impBarcodeCtrl.text),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                // Field 2: Mã hàng — Default: Tự nhập (editable), or Random 6 số from Barcode (guaranteed unique!)
                if (!isLocked)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: const Center(
                              child: Text(
                                'Tự nhập Mã hàng',
                                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                            ),
                            selected: !_impAutoSkuMode,
                            onSelected: (_) {
                              setState(() => _impAutoSkuMode = false);
                            },
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: const Center(
                              child: Text(
                                'Random 6 số từ Barcode',
                                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                            ),
                            selected: _impAutoSkuMode,
                            onSelected: (_) async {
                              final sku = await DatabaseHelper.instance
                                  .generateUnique6DigitSku(_impBarcodeCtrl.text);
                              if (!mounted) return;
                              setState(() {
                                _impAutoSkuMode = true;
                                _impSkuLockedCtrl.text = sku;
                              });
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                TextField(
                  controller: _impSkuLockedCtrl,
                  readOnly: isLocked || _impAutoSkuMode,
                  decoration: InputDecoration(
                    labelText: isLocked
                        ? 'Mã hàng (tự điền - khóa)'
                        : (_impAutoSkuMode
                            ? 'Mã hàng 6 số duy nhất (Random từ Barcode)'
                            : 'Mã hàng * (Tự nhập - không trùng)'),
                    prefixIcon: Icon(
                      (isLocked || _impAutoSkuMode) ? Icons.lock : Icons.tag,
                      size: 16,
                    ),
                    suffixIcon: (!isLocked && _impAutoSkuMode)
                        ? IconButton(
                            tooltip: 'Tạo mã 6 số khác',
                            icon: const Icon(Icons.casino_outlined, size: 18, color: Color(0xFF0F766E)),
                            onPressed: () async {
                              final sku = await DatabaseHelper.instance.generateUnique6DigitSku(
                                '${_impBarcodeCtrl.text}_${DateTime.now().microsecondsSinceEpoch}',
                              );
                              if (mounted) {
                                setState(() => _impSkuLockedCtrl.text = sku);
                              }
                            },
                          )
                        : null,
                    filled: isLocked || _impAutoSkuMode,
                    fillColor: const Color(0xFFE2E8F0),
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _impNameCtrl,
                  readOnly: isLocked,
                  decoration: InputDecoration(
                    labelText: isLocked ? 'Tên sản phẩm (tự điền - khóa)' : 'Tên sản phẩm *',
                    filled: isLocked,
                    fillColor: const Color(0xFFE2E8F0),
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        readOnly: true,
                        controller: TextEditingController(text: formatQty(_impCurrentWarehouseStock)),
                        decoration: InputDecoration(
                          labelText: 'Tồn kho tại ${_selectedWarehouse?.code ?? "kho"} (Khóa)',
                          prefixIcon: const Icon(Icons.lock, size: 15),
                          filled: true,
                          fillColor: const Color(0xFFE2E8F0),
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _impQtyCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: 'SL nhập thực tế *',
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Tồn kho mới tại ${_selectedWarehouse?.name ?? "kho"}: ${formatQty(_impCurrentWarehouseStock)} + ${formatQty(impQty)} = ${formatQty(_impCurrentWarehouseStock + impQty)}',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF0F766E)),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _pickDate(_impDate, (v) => setState(() => _impDate = v)),
                        child: Text('Nhập\n${formatDateVn(_impDate)}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 11.5)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _pickDate(_impMfgDate, (v) => setState(() => _impMfgDate = v)),
                        child: Text('NSX\n${formatDateVn(_impMfgDate)}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 11.5)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _pickDate(_impExpDate, (v) => setState(() => _impExpDate = v)),
                        child: Text('HSD\n${formatDateVn(_impExpDate)}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 11.5)),
                      ),
                    ),
                  ],
                ),
                if (eval.isComplete) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: eval.valid ? const Color(0xFFDCFCE7) : const Color(0xFFFEE2E2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      eval.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: eval.valid ? const Color(0xFF15803D) : const Color(0xFFB91C1C),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                ElevatedButton.icon(
                  onPressed: _addToImportCart,
                  icon: const Icon(Icons.add_circle_outline),
                  label: const Text('Thêm vào phiếu nhập'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0F766E),
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_importCart.isNotEmpty) ...[
          const SizedBox(height: 8),
          ..._importCart.asMap().entries.map((e) {
            final item = e.value;
            return Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                dense: true,
                title: Text(item.productName, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text('Mã hàng: ${item.sku} • SL: +${formatQty(item.quantity)} • HSD: ${formatDateVn(item.expDate)}'),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  onPressed: () => setState(() => _importCart.removeAt(e.key)),
                ),
              ),
            );
          }),
        ],
        const SizedBox(height: 8),
        _buildFiveStaffFieldsCard(),
        const SizedBox(height: 12),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _submitting ? null : _cancelImport,
              icon: const Icon(Icons.cancel_outlined, color: Colors.red),
              label: const Text(
                'HỦY',
                style: TextStyle(fontWeight: FontWeight.w800, color: Colors.red),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.red),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _submitting ? null : _submitImport,
                icon: const Icon(Icons.check_circle),
                label: Text(
                  'XÁC NHẬN NHẬP (${formatQty(_importCart.fold<double>(0, (s, i) => s + i.quantity))} SP)',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF15803D),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _buildExportTab() {
    final totalQty = _exportCart.fold<double>(0, (s, i) => s + i.quantity);
    final totalAmt = _exportCart.fold<double>(0, (s, i) => s + (i.unitPrice * i.quantity));

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          elevation: 0,
          color: const Color(0xFFEFF6FF),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFF93C5FD)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Quét QR Hóa đơn → Mở Link → Đọc mục "Chi Tiết" (chọn đa kho & sửa SL tay)',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: Color(0xFF1E40AF)),
                ),
                const SizedBox(height: 8),
                ElevatedButton.icon(
                  onPressed: _toggleReceiptQrCamera,
                  icon: Icon(
                    _expQrCameraActive ? Icons.videocam_off : Icons.qr_code_scanner,
                    size: 18,
                  ),
                  label: Text(
                    _expQrCameraActive ? 'Tắt Camera Quét QR Hóa đơn' : 'Quét QR Hóa đơn',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _expQrCameraActive
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF2563EB),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
                if (_expQrCameraActive) ...[
                  const SizedBox(height: 8),
                  InlineScannerBox(
                    label: 'Quét QR trên Hóa đơn',
                    onCodeDetected: _handleScannedReceiptQr,
                    onClose: () => setState(() => _expQrCameraActive = false),
                  ),
                ],
                const SizedBox(height: 8),
                TextField(
                  controller: _expInvoiceNoCtrl,
                  maxLines: 1,
                  decoration: InputDecoration(
                    labelText: 'Số hóa đơn',
                    prefixIcon: const Icon(Icons.receipt_long_outlined, size: 18),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        onPressed: () => _pickDate(_expDate, (v) => setState(() => _expDate = v)),
                        icon: const Icon(Icons.calendar_today, size: 15, color: Color(0xFF0F766E)),
                        label: Text(
                          formatDateVn(_expDate),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF0F172A)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        onPressed: () async {
                          final parts = _expTime.split(':');
                          final initial = TimeOfDay(
                            hour: int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? TimeOfDay.now().hour,
                            minute: int.tryParse(parts.length > 1 ? parts[1] : '') ?? TimeOfDay.now().minute,
                          );
                          final picked = await showTimePicker(context: context, initialTime: initial);
                          if (picked != null) {
                            setState(() {
                              _expTime =
                                  '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
                            });
                          }
                        },
                        icon: const Icon(Icons.access_time, size: 15, color: Color(0xFF0F766E)),
                        label: Text(
                          'Giờ: $_expTime',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF0F172A)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _expSearchCtrl,
                onSubmitted: _addProductToExportByCode,
                decoration: InputDecoration(
                  hintText: 'Nhập Mã vạch / Mã hàng (SKU) để thêm vào phiếu xuất...',
                  isDense: true,
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton.filled(
              style: IconButton.styleFrom(
                backgroundColor: _expCameraActive
                    ? const Color(0xFFDC2626)
                    : const Color(0xFF0F766E),
              ),
              icon: Icon(
                _expCameraActive ? Icons.videocam_off : Icons.barcode_reader,
                color: Colors.white,
              ),
              tooltip: _expCameraActive ? 'Tắt camera quét' : 'Mở camera quét mã vạch',
              onPressed: () {
                setState(() {
                  _expCameraActive = !_expCameraActive;
                  if (_expCameraActive) {
                    _expQrCameraActive = false;
                    _impCameraActive = false;
                  }
                });
              },
            ),
          ],
        ),
        if (_expCameraActive) ...[
          const SizedBox(height: 8),
          InlineScannerBox(
            label: 'Quét xuất hàng liên tục',
            onCodeDetected: (code) {
              _addProductToExportByCode(code);
            },
            onClose: () => setState(() => _expCameraActive = false),
          ),
        ],
        const SizedBox(height: 8),
        if (_exportCart.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text(
              'Chưa có sản phẩm nào. Quét QR Hóa đơn hoặc mã vạch SP để xuất hàng.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
            ),
          )
        else
          ..._exportCart.asMap().entries.map((e) {
            final idx = e.key;
            final item = e.value;
            final selectedWhId = item.warehouseId ?? _selectedWarehouse?.id;

            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(item.productName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                              Text(
                                'Mã: ${item.sku} • Đơn giá: ${formatVnd(item.unitPrice)}',
                                style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                              ),
                            ],
                          ),
                        ),
                        // Manual quantity edit + steppers
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.remove_circle_outline, size: 20),
                              onPressed: () {
                                setState(() {
                                  if (item.quantity <= 1) {
                                    _exportCart.removeAt(idx);
                                  } else {
                                    _exportCart[idx] = item.copyWith(quantity: item.quantity - 1);
                                  }
                                });
                              },
                            ),
                            InkWell(
                              onTap: () => _editExportItemQtyDialog(idx),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFCCFBF1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: const Color(0xFF0F766E)),
                                ),
                                child: Text(
                                  formatQty(item.quantity),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 14,
                                    color: Color(0xFF115E59),
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.add_circle_outline, size: 20),
                              onPressed: () {
                                setState(() {
                                  _exportCart[idx] = item.copyWith(quantity: item.quantity + 1.0);
                                });
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    // Per-item Warehouse Picker + Live Stock Badge (Multi-Warehouse Export!)
                    Builder(
                      builder: (_) {
                        final liveStock = selectedWhId != null
                            ? (_exportStockCache[_exportStockKey(selectedWhId, item)] ?? 0.0)
                            : 0.0;
                        final isLow = liveStock <= 0;
                        return Row(
                          children: [
                            const Icon(Icons.warehouse_outlined, size: 15, color: Color(0xFF0F766E)),
                            const SizedBox(width: 4),
                            const Text(
                              'Kho:',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF475569)),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF8FAFC),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: const Color(0xFFCBD5E1)),
                                ),
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<int>(
                                    isDense: true,
                                    isExpanded: true,
                                    value: selectedWhId,
                                    items: _warehouses
                                        .map(
                                          (w) => DropdownMenuItem(
                                            value: w.id,
                                            child: Text(
                                              '${w.name} (${w.code})',
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                            ),
                                          ),
                                        )
                                        .toList(),
                                    onChanged: (val) async {
                                      if (val == null) return;
                                      final wh = _warehouses.firstWhere((w) => w.id == val);
                                      final updatedItem = item.copyWith(
                                        warehouseId: wh.id,
                                        warehouseName: wh.name,
                                      );
                                      setState(() {
                                        _exportCart[idx] = updatedItem;
                                      });
                                      final qty = await DatabaseHelper.instance.getStockQuantityByCode(
                                        wh.id,
                                        productId: updatedItem.productId,
                                        skuOrBarcode: updatedItem.sku,
                                      );
                                      if (mounted) {
                                        setState(() {
                                          _exportStockCache[_exportStockKey(wh.id, updatedItem)] = qty;
                                        });
                                      }
                                    },
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                              decoration: BoxDecoration(
                                color: isLow ? const Color(0xFFFEE2E2) : const Color(0xFFDCFCE7),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: isLow ? const Color(0xFFEF4444) : const Color(0xFF16A34A),
                                ),
                              ),
                              child: Text(
                                'Tồn: ${formatQty(liveStock)}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: isLow ? const Color(0xFFB91C1C) : const Color(0xFF15803D),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          }),
        const SizedBox(height: 8),
        _buildFiveStaffFieldsCard(),
        const SizedBox(height: 12),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _submitting ? null : _cancelExport,
              icon: const Icon(Icons.cancel_outlined, color: Colors.red),
              label: const Text(
                'HỦY',
                style: TextStyle(fontWeight: FontWeight.w800, color: Colors.red),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.red),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _submitting ? null : _submitExport,
                icon: const Icon(Icons.outbox_rounded),
                label: Text(
                  'XÁC NHẬN XUẤT (${formatQty(totalQty)} SP • ${formatVnd(totalAmt)})',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0F766E),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  // ==================== CHUYỂN KHO (WAREHOUSE TRANSFER) ====================

  Future<void> _refreshTransferStocks() async {
    final prod = _trMatchedProduct;
    if (prod == null) return;
    final fromWh = _trFromWarehouse;
    final toWh = _trToWarehouse;
    final fromQty = fromWh != null
        ? await DatabaseHelper.instance.getStockQuantityInWarehouse(fromWh.id, prod.id)
        : 0.0;
    final toQty = toWh != null
        ? await DatabaseHelper.instance.getStockQuantityInWarehouse(toWh.id, prod.id)
        : 0.0;
    if (!mounted) return;
    setState(() {
      _trFromStock = fromQty;
      _trToStock = toQty;
    });
  }

  Future<void> _lookupTransferProduct(String rawCode) async {
    final code = rawCode.trim();
    if (code.isEmpty) return;
    final prod = await DatabaseHelper.instance.findProductByCode(code);
    if (!mounted) return;
    if (prod == null) {
      setState(() {
        _trMatchedProduct = null;
        _trFromStock = 0;
        _trToStock = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không tìm thấy sản phẩm có mã "$code" trong hệ thống.')),
      );
      return;
    }
    setState(() {
      _trMatchedProduct = prod;
      _trSearchCtrl.text = prod.sku.isNotEmpty ? prod.sku : prod.barcode;
    });
    await _refreshTransferStocks();
  }

  void _addToTransferCart() {
    final prod = _trMatchedProduct;
    if (prod == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng quét hoặc tìm sản phẩm cần chuyển kho trước.')),
      );
      return;
    }
    final qty = parseQty(_trQtyCtrl.text.trim()) ?? 0.0;
    if (qty <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Số lượng chuyển phải lớn hơn 0.')),
      );
      return;
    }
    setState(() {
      final idx = _transferCart.indexWhere((e) => e.productId == prod.id);
      if (idx >= 0) {
        final cur = _transferCart[idx];
        _transferCart[idx] = (
          productId: cur.productId,
          sku: cur.sku,
          name: cur.name,
          quantity: cur.quantity + qty,
        );
      } else {
        _transferCart.add((
          productId: prod.id,
          sku: prod.sku,
          name: prod.name,
          quantity: qty,
        ));
      }
      _trSearchCtrl.clear();
      _trQtyCtrl.text = '1';
      _trMatchedProduct = null;
      _trFromStock = 0;
      _trToStock = 0;
    });
  }

  void _cancelTransfer() {
    setState(() {
      _trSearchCtrl.clear();
      _trQtyCtrl.text = '1';
      _trNoteCtrl.clear();
      _trMatchedProduct = null;
      _trFromStock = 0;
      _trToStock = 0;
      _transferCart.clear();
      _trCameraActive = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã hủy phiếu chuyển kho hiện tại.')),
    );
  }

  Future<void> _submitTransfer() async {
    if (_warehouses.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cần ít nhất 2 kho để thực hiện chuyển kho.')),
      );
      return;
    }
    final fromWh = _trFromWarehouse;
    final toWh = _trToWarehouse;
    if (fromWh == null || toWh == null || fromWh.id == toWh.id) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Kho nguồn và Kho đích phải khác nhau!')),
      );
      return;
    }
    if (_transferCart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa có sản phẩm nào trong danh sách chuyển kho.')),
      );
      return;
    }

    setState(() => _submitting = true);
    try {
      final items = List<({int productId, String sku, String name, double quantity})>.from(
        _transferCart,
      );
      await DatabaseHelper.instance.transferStockBetweenWarehouses(
        fromWarehouse: fromWh,
        toWarehouse: toWh,
        actor: widget.currentUser,
        items: items,
        note: _trNoteCtrl.text,
      );
      final totalQty = items.fold<double>(0, (s, e) => s + e.quantity);
      NotificationService.instance.sendExternalAndIslandAlert(
        title: 'Chuyển kho: ${fromWh.name} → ${toWh.name}',
        body: '${widget.currentUser.fullName} vừa chuyển ${formatQty(totalQty)} SP',
        type: 'info',
        targetTab: 'inventory',
      );
      if (!mounted) return;
      setState(() {
        _transferCart.clear();
        _trNoteCtrl.clear();
        _trMatchedProduct = null;
        _trFromStock = 0;
        _trToStock = 0;
      });
      widget.onTransactionCompleted();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF0F766E),
          content: Text(
            'Đã chuyển ${formatQty(totalQty)} SP từ "${fromWh.name}" sang "${toWh.name}" & đồng bộ Firebase!',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi chuyển kho: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildTransferTab() {
    final totalQty = _transferCart.fold<double>(0, (s, e) => s + e.quantity);

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (_trCameraActive) ...[
          InlineScannerBox(
            label: 'Quét mã vạch sản phẩm cần chuyển kho',
            height: 185,
            onCodeDetected: (code) => _lookupTransferProduct(code),
            onClose: () => setState(() => _trCameraActive = false),
          ),
          const SizedBox(height: 10),
        ],
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFE2E8F0)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Row(
                  children: [
                    Icon(Icons.compare_arrows_rounded, color: Color(0xFF0F766E), size: 20),
                    SizedBox(width: 6),
                    Text(
                      'Chuyển số lượng hàng hóa giữa các Kho',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_warehouses.length < 2)
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF3C7),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      'Hệ thống cần ít nhất 2 kho để chuyển hàng. Quản lý có thể tạo thêm kho ở mục "Kho hàng".',
                      style: TextStyle(fontSize: 12, color: Color(0xFF92400E), fontWeight: FontWeight.w600),
                    ),
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: _trFromWarehouse?.id,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Từ kho (Nguồn)',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          items: _warehouses
                              .map(
                                (w) => DropdownMenuItem(
                                  value: w.id,
                                  child: Text(w.name, overflow: TextOverflow.ellipsis),
                                ),
                              )
                              .toList(),
                          onChanged: (id) {
                            if (id == null) return;
                            setState(() {
                              _trFromWarehouse = _warehouses.firstWhere((w) => w.id == id);
                              if (_trToWarehouse?.id == id && _warehouses.length >= 2) {
                                _trToWarehouse = _warehouses.firstWhere((w) => w.id != id);
                              }
                            });
                            _refreshTransferStocks();
                          },
                        ),
                      ),
                      IconButton(
                        tooltip: 'Đảo chiều kho',
                        icon: const Icon(Icons.swap_horiz_rounded, color: Color(0xFF0F766E)),
                        onPressed: () {
                          setState(() {
                            final tmp = _trFromWarehouse;
                            _trFromWarehouse = _trToWarehouse;
                            _trToWarehouse = tmp;
                          });
                          _refreshTransferStocks();
                        },
                      ),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: _trToWarehouse?.id,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Đến kho (Đích)',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          items: _warehouses
                              .map(
                                (w) => DropdownMenuItem(
                                  value: w.id,
                                  child: Text(w.name, overflow: TextOverflow.ellipsis),
                                ),
                              )
                              .toList(),
                          onChanged: (id) {
                            if (id == null) return;
                            setState(() {
                              _trToWarehouse = _warehouses.firstWhere((w) => w.id == id);
                              if (_trFromWarehouse?.id == id && _warehouses.length >= 2) {
                                _trFromWarehouse = _warehouses.firstWhere((w) => w.id != id);
                              }
                            });
                            _refreshTransferStocks();
                          },
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _trSearchCtrl,
                        onSubmitted: _lookupTransferProduct,
                        decoration: InputDecoration(
                          labelText: 'Nhập hoặc quét Mã vạch / Mã hàng',
                          isDense: true,
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.search, color: Color(0xFF0F766E)),
                            onPressed: () => _lookupTransferProduct(_trSearchCtrl.text),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filled(
                      style: IconButton.styleFrom(
                        backgroundColor: _trCameraActive ? Colors.red : const Color(0xFF0F766E),
                      ),
                      tooltip: _trCameraActive ? 'Tắt camera' : 'Mở camera quét mã vạch',
                      icon: Icon(_trCameraActive ? Icons.videocam_off : Icons.qr_code_scanner),
                      onPressed: () => setState(() => _trCameraActive = !_trCameraActive),
                    ),
                  ],
                ),
                if (_trMatchedProduct != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0FDF4),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF86EFAC)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _trMatchedProduct!.name,
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Mã hàng: ${_trMatchedProduct!.sku} • Barcode: ${_trMatchedProduct!.barcode}',
                          style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Tồn ${_trFromWarehouse?.name ?? "Nguồn"}: ${formatQty(_trFromStock)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12.5,
                                  color: _trFromStock <= 0 ? Colors.red : const Color(0xFF0F766E),
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                'Tồn ${_trToWarehouse?.name ?? "Đích"}: ${formatQty(_trToStock)}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12.5,
                                  color: Color(0xFF2563EB),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _trQtyCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Số lượng chuyển (hỗ trợ số lẻ kg)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      onPressed: _addToTransferCart,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Thêm', style: TextStyle(fontWeight: FontWeight.w800)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0F766E),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        if (_transferCart.isNotEmpty) ...[
          Text(
            'Danh sách hàng chờ chuyển (${_transferCart.length} dòng • Tổng SL: ${formatQty(totalQty)})',
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
          ),
          const SizedBox(height: 6),
          ..._transferCart.asMap().entries.map((entry) {
            final idx = entry.key;
            final it = entry.value;
            return Card(
              margin: const EdgeInsets.only(bottom: 6),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              child: ListTile(
                dense: true,
                title: Text(it.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                subtitle: Text(
                  'Mã: ${it.sku} • ${_trFromWarehouse?.name ?? ""} → ${_trToWarehouse?.name ?? ""}',
                  style: const TextStyle(fontSize: 11.5),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0F2FE),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'SL: ${formatQty(it.quantity)}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF0369A1),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline, color: Colors.red, size: 19),
                      onPressed: () => setState(() => _transferCart.removeAt(idx)),
                    ),
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: 8),
        ],
        TextField(
          controller: _trNoteCtrl,
          decoration: InputDecoration(
            labelText: 'Ghi chú chuyển kho (tùy chọn)',
            filled: true,
            fillColor: Colors.white,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _submitting ? null : _cancelTransfer,
              icon: const Icon(Icons.cancel_outlined, color: Colors.red),
              label: const Text(
                'HỦY',
                style: TextStyle(fontWeight: FontWeight.w800, color: Colors.red),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.red),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _submitting ? null : _submitTransfer,
                icon: const Icon(Icons.compare_arrows_rounded),
                label: Text(
                  'XÁC NHẬN CHUYỂN KHO (${formatQty(totalQty)} SP)',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0F766E),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}
