import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/models.dart';
import '../services/bulk_import_service.dart';
import '../services/firebase_realtime_sync.dart';
import '../services/invoice_qr_parser.dart';
import '../services/master_catalog_service.dart';
import '../services/notification_service.dart';
import '../utils/business_logic.dart';
import '../widgets/barcode_scanner_modal.dart';
import '../widgets/inline_scanner_box.dart';
import '../widgets/receipt_web_extractor_modal.dart';

/// Hidden Admin-Only Screen:
/// Tab 1: Kho Rượu Mạnh (Danh sách, Tìm kiếm, Thêm/Sửa/Xóa & Xóa loạt rượu mạnh theo kho)
/// Tab 2: Xuất Rượu (QR Hóa đơn — chỉ Quản lý sử dụng)
class LiquorVaultScreen extends StatefulWidget {
  final AppUser currentUser;
  final VoidCallback onDataChanged;

  const LiquorVaultScreen({
    super.key,
    required this.currentUser,
    required this.onDataChanged,
  });

  @override
  State<LiquorVaultScreen> createState() => _LiquorVaultScreenState();
}

class _LiquorVaultScreenState extends State<LiquorVaultScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  // Inventory (Kho Rượu Mạnh) state
  List<Warehouse> _warehouses = [];
  List<WarehouseStockEntry> _liquorStocks = [];
  int? _selectedWarehouseId;
  bool _showOutOfStockOnly = false;
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';

  // Export Liquor via QR Invoice state
  bool _qrCameraActive = false;
  bool _onlyLiquorLinesFromInvoice = false;
  final _invoiceNoCtrl = TextEditingController();
  String _expDate = toIsoDate();
  String _expTime = toTimeHm();
  final _noteCtrl = TextEditingController();
  late final TextEditingController _securityStaffCtrl;
  final _categoryStaffCtrl = TextEditingController();
  final _lpStaffCtrl = TextEditingController();
  final _fmOndutyCtrl = TextEditingController();
  final List<StockTransactionItem> _exportCart = [];
  final Map<String, double> _stockCache = {};
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(() {
      if (!mounted) return;
      if (_tabController.index != 1 && _qrCameraActive) {
        setState(() => _qrCameraActive = false);
      }
    });
    _securityStaffCtrl = TextEditingController(text: widget.currentUser.fullName);
    _loadData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchCtrl.dispose();
    _invoiceNoCtrl.dispose();
    _noteCtrl.dispose();
    _securityStaffCtrl.dispose();
    _categoryStaffCtrl.dispose();
    _lpStaffCtrl.dispose();
    _fmOndutyCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final wh = await DatabaseHelper.instance.getWarehouses();
    final st = await DatabaseHelper.instance.getWarehouseStocks(
      warehouseId: _selectedWarehouseId,
      liquorOnly: true,
    );
    if (!mounted) return;
    setState(() {
      _warehouses = wh;
      _liquorStocks = st;
    });
    await _refreshExportStockCache();
  }

  String _stockKey(int whId, StockTransactionItem item) =>
      '${whId}_${item.productId ?? item.sku.trim().toLowerCase()}';

  Future<void> _refreshExportStockCache() async {
    if (_exportCart.isEmpty) return;
    final updated = <String, double>{};
    for (final item in _exportCart) {
      final whId = item.warehouseId ?? (_warehouses.isNotEmpty ? _warehouses.first.id : null);
      if (whId == null) continue;
      final qty = await DatabaseHelper.instance.getStockQuantityByCode(
        whId,
        productId: item.productId,
        skuOrBarcode: item.sku,
      );
      updated[_stockKey(whId, item)] = qty;
    }
    if (!mounted) return;
    setState(() => _stockCache.addAll(updated));
  }

  // ==================== TAB 1: KHO RƯỢU MẠNH ====================

  void _openAddLiquorDialog() {
    if (!widget.currentUser.isAdmin) return;
    if (_warehouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa có kho nào. Vui lòng tạo kho trước.')),
      );
      return;
    }
    Warehouse selectedWh = _warehouses.firstWhere(
      (w) => w.id == _selectedWarehouseId,
      orElse: () => _warehouses.first,
    );
    final bcCtrl = TextEditingController();
    final skuCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: 'Chai');
    final qtyCtrl = TextEditingController(text: '1');
    final costCtrl = TextEditingController(text: '0');
    final sellCtrl = TextEditingController(text: '0');

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.wine_bar_rounded, color: Color(0xFF7F1D1D)),
              SizedBox(width: 8),
              Text('Thêm Rượu Mạnh vào Kho', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  initialValue: selectedWh.id,
                  decoration: const InputDecoration(labelText: 'Kho lưu trữ *'),
                  items: _warehouses
                      .map((w) => DropdownMenuItem(value: w.id, child: Text('${w.name} (${w.code})')))
                      .toList(),
                  onChanged: (id) {
                    if (id != null) {
                      setLocal(() => selectedWh = _warehouses.firstWhere((w) => w.id == id));
                    }
                  },
                ),
                TextField(
                  controller: bcCtrl,
                  decoration: InputDecoration(
                    labelText: 'Mã vạch (bấm biểu tượng để quét)',
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.qr_code_scanner, color: Color(0xFF7F1D1D)),
                      onPressed: () async {
                        final scanned = await BarcodeScannerModal.scan(
                          ctx,
                          title: 'Quét mã vạch rượu mạnh',
                          hint: 'Đưa camera vào mã vạch trên chai rượu',
                        );
                        if (scanned != null && scanned.trim().isNotEmpty) {
                          bcCtrl.text = scanned.trim();
                          final existing = await DatabaseHelper.instance.findProductByCode(scanned.trim());
                          if (existing != null) {
                            bcCtrl.text = existing.barcode.isNotEmpty ? existing.barcode : scanned.trim();
                            skuCtrl.text = existing.sku;
                            nameCtrl.text = existing.name;
                            unitCtrl.text = existing.unit.isEmpty ? 'Chai' : existing.unit;
                            costCtrl.text = existing.costPrice.round().toString();
                            sellCtrl.text = existing.sellPrice.round().toString();
                          } else {
                            final master = await MasterCatalogService.instance.lookupByCode(scanned.trim());
                            if (master != null) {
                              bcCtrl.text = master.joinedBarcodes.isNotEmpty
                                  ? master.joinedBarcodes
                                  : scanned.trim();
                              skuCtrl.text = master.sku;
                              nameCtrl.text = master.name;
                              if (master.unit.isNotEmpty) unitCtrl.text = master.unit;
                            }
                          }
                        }
                      },
                    ),
                  ),
                ),
                TextField(
                  controller: skuCtrl,
                  decoration: InputDecoration(
                    labelText: 'Mã hàng * (tự nhập hoặc bấm random)',
                    suffixIcon: IconButton(
                      tooltip: 'Random 6 số không trùng',
                      icon: const Icon(Icons.casino_outlined, color: Color(0xFF7F1D1D)),
                      onPressed: () async {
                        final gen = await DatabaseHelper.instance.generateUnique6DigitSku(bcCtrl.text);
                        skuCtrl.text = gen;
                      },
                    ),
                  ),
                ),
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Tên rượu mạnh *')),
                TextField(controller: unitCtrl, decoration: const InputDecoration(labelText: 'Quy cách (VD: Chai 700ml)')),
                TextField(
                  controller: qtyCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Số lượng nhập (cho phép >= 0)'),
                ),
                TextField(controller: costCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Giá gốc')),
                TextField(controller: sellCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Giá bán')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF7F1D1D),
                foregroundColor: Colors.white,
              ),
              onPressed: () async {
                final sku = skuCtrl.text.trim();
                final name = nameCtrl.text.trim();
                final qty = parseQty(qtyCtrl.text.trim());
                if (sku.isEmpty || name.isEmpty || qty == null || qty < 0) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Vui lòng nhập Mã hàng, Tên rượu và Số lượng >= 0.')),
                  );
                  return;
                }
                try {
                  await DatabaseHelper.instance.addOrUpdateLiquorStock(
                    warehouseId: selectedWh.id,
                    barcode: bcCtrl.text,
                    sku: sku,
                    name: name,
                    unit: unitCtrl.text,
                    quantity: qty,
                    costPrice: double.tryParse(costCtrl.text) ?? 0,
                    sellPrice: double.tryParse(sellCtrl.text) ?? 0,
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadData();
                  widget.onDataChanged();
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Lỗi lưu rượu mạnh: $e')),
                    );
                  }
                }
              },
              child: const Text('Lưu Rượu Mạnh'),
            ),
          ],
        ),
      ),
    );
  }

  void _openEditLiquorDialog(WarehouseStockEntry entry) {
    final nameCtrl = TextEditingController(text: entry.productName);
    final skuCtrl = TextEditingController(text: entry.sku);
    final bcCtrl = TextEditingController(text: entry.barcode);
    final unitCtrl = TextEditingController(text: entry.unit);
    final qtyCtrl = TextEditingController(text: formatQty(entry.quantity));
    final costCtrl = TextEditingController(text: entry.costPrice.round().toString());
    final sellCtrl = TextEditingController(text: entry.sellPrice.round().toString());

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sửa Rượu Mạnh & Tồn kho'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Tên rượu')),
              TextField(controller: skuCtrl, decoration: const InputDecoration(labelText: 'Mã hàng')),
              TextField(
                controller: bcCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: 'Mã vạch (nhiều Barcode cách nhau dấu phẩy)',
                  suffixIcon: IconButton(
                    tooltip: 'Quét thêm mã vạch mới',
                    icon: const Icon(Icons.qr_code_scanner, color: Color(0xFF7F1D1D)),
                    onPressed: () async {
                      final scanned = await BarcodeScannerModal.scan(
                        ctx,
                        title: 'Quét thêm mã vạch rượu',
                        hint: 'Đưa camera vào mã vạch mới để gắn thêm',
                      );
                      if (scanned != null && scanned.trim().isNotEmpty) {
                        bcCtrl.text = mergeBarcodes(bcCtrl.text, scanned.trim());
                      }
                    },
                  ),
                ),
              ),
              TextField(controller: unitCtrl, decoration: const InputDecoration(labelText: 'Quy cách')),
              TextField(
                controller: qtyCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                decoration: InputDecoration(
                  labelText: 'Số lượng tồn tại ${entry.warehouseName}',
                  filled: true,
                  fillColor: const Color(0xFFF0FDF4),
                ),
              ),
              TextField(controller: costCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Giá gốc')),
              TextField(controller: sellCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Giá bán')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          ElevatedButton(
            onPressed: () async {
              try {
                await DatabaseHelper.instance.updateProduct(
                  entry.productId,
                  barcode: bcCtrl.text,
                  sku: skuCtrl.text,
                  name: nameCtrl.text,
                  category: entry.category.isEmpty ? 'Rượu mạnh' : entry.category,
                  unit: unitCtrl.text,
                  costPrice: double.tryParse(costCtrl.text) ?? entry.costPrice,
                  sellPrice: double.tryParse(sellCtrl.text) ?? entry.sellPrice,
                  discountPercent: entry.discountPercent,
                  isLiquor: true,
                );
                final parsedQty = parseQty(qtyCtrl.text);
                if (parsedQty != null && parsedQty != entry.quantity) {
                  await DatabaseHelper.instance.updateWarehouseStockQuantity(
                    stockId: entry.stockId,
                    newQuantity: parsedQty,
                  );
                }
                FirebaseRealtimeSync.instance.pushNow();
                if (ctx.mounted) Navigator.pop(ctx);
                await _loadData();
                widget.onDataChanged();
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Lỗi cập nhật: $e')),
                  );
                }
              }
            },
            child: const Text('Cập nhật'),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteLiquor(WarehouseStockEntry entry) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xóa sản phẩm Rượu Mạnh'),
        content: Text('Xóa vĩnh viễn "${entry.productName}" khỏi hệ thống?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () async {
              await DatabaseHelper.instance.deleteProductPermanently(entry.productId);
              if (ctx.mounted) Navigator.pop(ctx);
              await _loadData();
              widget.onDataChanged();
            },
            child: const Text('Xóa hẳn'),
          ),
        ],
      ),
    );
  }

  Future<void> _bulkImportLiquorFromFile() async {
    try {
      final selectedFiles = await BulkImportService.pickMultipleFilesRaw();
      if (selectedFiles == null || selectedFiles.isEmpty || !mounted) return;

      final preview = selectedFiles.map((f) => '• ${f.fileName}').take(6).join('\n') +
          (selectedFiles.length > 6 ? '\n... (+${selectedFiles.length - 6} file nữa)' : '');
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            selectedFiles.length > 1
                ? 'Nhập lần lượt ${selectedFiles.length} file Rượu Mạnh'
                : 'Xác nhận Nhập hàng loạt Rượu Mạnh',
          ),
          content: Text(
            'Đã chọn ${selectedFiles.length} file:\n$preview\n\n'
            'Hệ thống sẽ tự nhập từng file (xong file này tự qua file kế tiếp), gắn cờ Rượu Mạnh và đồng bộ Firebase.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF7F1D1D),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Nhập hàng loạt ngay'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      final fallbackWh = _warehouses.isNotEmpty
          ? _warehouses.firstWhere(
              (w) => w.id == _selectedWarehouseId,
              orElse: () => _warehouses.first,
            )
          : null;

      final progressNotifier = ValueNotifier<
          ({int fileIdx, int totalFiles, String fileName, int done, int total, int batch, int batches})>((
        fileIdx: 1,
        totalFiles: selectedFiles.length,
        fileName: selectedFiles.first.fileName,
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
                      child: CircularProgressIndicator(strokeWidth: 2.8, color: Color(0xFF7F1D1D)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Nhập Rượu File ${p.fileIdx}/${p.totalFiles}...',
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
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF7F1D1D)),
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: pct,
                        minHeight: 10,
                        backgroundColor: const Color(0xFFE2E8F0),
                        valueColor: const AlwaysStoppedAnimation(Color(0xFF7F1D1D)),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      p.total > 0
                          ? 'Đợt ${p.batch}/${p.batches} • ${p.done} / ${p.total} dòng (${((pct ?? 0) * 100).round()}%)'
                          : 'Đang đọc dữ liệu file...',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ).then((_) => dialogOpen = false);

      int grandRows = 0;
      double grandQty = 0;
      int filesImported = 0;
      try {
        for (int i = 0; i < selectedFiles.length; i++) {
          final f = selectedFiles[i];
          progressNotifier.value = (
            fileIdx: i + 1,
            totalFiles: selectedFiles.length,
            fileName: f.fileName,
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
            fallbackWarehouse: fallbackWh,
            actor: widget.currentUser,
            securityStaff: widget.currentUser.fullName,
            categoryStaff: '',
            lpStaff: '',
            fmOndutyStaff: '',
            note: '[RƯỢU MẠNH] Nhập hàng loạt từ ${f.fileName}',
            forceLiquor: true,
            onProgress: (done, total, batch, batches) {
              progressNotifier.value = (
                fileIdx: i + 1,
                totalFiles: selectedFiles.length,
                fileName: f.fileName,
                done: done,
                total: total,
                batch: batch,
                batches: batches,
              );
            },
          );
          grandRows += res.importedRows;
          grandQty += res.totalQty;
          filesImported++;
        }
      } finally {
        if (dialogOpen && mounted) {
          Navigator.of(context, rootNavigator: true).pop();
        }
        progressNotifier.dispose();
      }

      await _loadData();
      widget.onDataChanged();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFF0F766E),
            duration: const Duration(seconds: 5),
            content: Text(
              'Hoàn tất nhập $filesImported/${selectedFiles.length} file rượu: $grandRows dòng (Tổng SL: ${formatQty(grandQty)})!',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi nhập hàng loạt rượu: $e')),
        );
      }
    }
  }

  void _openBulkDeleteDialog() {
    final manualCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xóa hàng loạt Rượu theo Mã hàng'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
              onPressed: () async {
                final picked = await BulkImportService.pickAndParseDeleteSkusFile();
                if (picked == null || picked.skus.isEmpty) return;
                if (ctx.mounted) Navigator.pop(ctx);
                final res = await DatabaseHelper.instance.deleteProductsBySkus(picked.skus);
                await _loadData();
                widget.onDataChanged();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Đã xóa ${res.deletedCount} sản phẩm từ ${picked.fileName}')),
                  );
                }
              },
              icon: const Icon(Icons.upload_file),
              label: const Text('Chọn file .CSV / .XLSX'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: manualCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Hoặc nhập danh sách Mã hàng',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Đóng')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () async {
              final skus = BulkImportService.parseDeleteSkusFromText(manualCtrl.text);
              if (skus.isEmpty) return;
              Navigator.pop(ctx);
              final res = await DatabaseHelper.instance.deleteProductsBySkus(skus);
              await _loadData();
              widget.onDataChanged();
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Đã xóa ${res.deletedCount} sản phẩm theo Mã hàng.')),
                );
              }
            },
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
  }

  // ==================== TAB 2: XUẤT RƯỢU (QR HÓA ĐƠN) ====================

  Future<void> _handleInvoiceQrScanned(String raw) async {
    if (!mounted) return;
    setState(() => _qrCameraActive = false);

    ParsedReceiptQr parsed;
    final clean = raw.trim();
    if (clean.startsWith('http://') || clean.startsWith('https://')) {
      final extracted = await ReceiptWebExtractorModal.extractFromUrl(
        context,
        clean,
      );
      if (extracted == null) return;
      parsed = extracted;
    } else {
      parsed = await InvoiceQrParser.parse(clean);
    }

    if (!mounted) return;
    if (parsed.invoiceNo.isNotEmpty) _invoiceNoCtrl.text = parsed.invoiceNo;
    if (parsed.exportDate.isNotEmpty) _expDate = parsed.exportDate;
    if (parsed.exportTime.isNotEmpty) _expTime = parsed.exportTime;

    final defaultWh = _warehouses.isNotEmpty ? _warehouses.first : null;
    final added = <StockTransactionItem>[];
    int skippedNonLiquor = 0;

    for (final it in parsed.items) {
      final matched = await DatabaseHelper.instance.findProductByCode(it.sku);
      final isLiquor = matched != null
          ? isLikelyLiquorProduct(
              name: matched.name,
              category: matched.category,
              isLiquorFlag: matched.isLiquor,
            )
          : isLikelyLiquorProduct(name: it.name);

      if (_onlyLiquorLinesFromInvoice && !isLiquor) {
        skippedNonLiquor++;
        continue;
      }

      added.add(
        StockTransactionItem(
          productId: matched?.id,
          warehouseId: defaultWh?.id,
          warehouseName: defaultWh?.name,
          sku: matched?.sku.isNotEmpty == true ? matched!.sku : it.sku,
          productName: matched?.name.isNotEmpty == true ? matched!.name : it.name,
          quantity: it.quantity,
          unitPrice: it.unitPrice > 0 ? it.unitPrice : (matched?.finalPrice ?? 0),
        ),
      );
    }

    setState(() {
      _exportCart
        ..clear()
        ..addAll(added);
    });
    await _refreshExportStockCache();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF7F1D1D),
          content: Text(
            'Đã lấy ${added.length} dòng từ hóa đơn ${parsed.invoiceNo}'
            '${skippedNonLiquor > 0 ? " (đã bỏ qua $skippedNonLiquor dòng không phải rượu)" : ""}',
          ),
        ),
      );
    }
  }

  void _cancelLiquorExport() {
    setState(() {
      _exportCart.clear();
      _invoiceNoCtrl.clear();
      _noteCtrl.clear();
      _qrCameraActive = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Đã hủy phiếu xuất rượu hiện tại.')),
    );
  }

  Future<void> _submitLiquorExport() async {
    if (_exportCart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa có chai rượu nào trong danh sách xuất.')),
      );
      return;
    }
    if (_warehouses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chưa có kho nào để trừ tồn.')),
      );
      return;
    }
    setState(() => _submitting = true);
    try {
      final defaultWh = _warehouses.first;
      final prepared = _exportCart.map((it) {
        final wh = _warehouses.firstWhere(
          (w) => w.id == it.warehouseId,
          orElse: () => defaultWh,
        );
        return it.copyWith(warehouseId: wh.id, warehouseName: wh.name);
      }).toList();

      final notePrefix = '[XUẤT RƯỢU MẠNH]';
      final fullNote = _noteCtrl.text.trim().isEmpty
          ? notePrefix
          : '$notePrefix ${_noteCtrl.text.trim()}';

      final tx = await DatabaseHelper.instance.recordExportTransaction(
        warehouse: defaultWh,
        actor: widget.currentUser,
        items: prepared,
        customInvoiceNo: _invoiceNoCtrl.text.trim(),
        txDate: _expDate,
        txTime: _expTime,
        note: fullNote,
        securityStaff: _securityStaffCtrl.text,
        categoryStaff: _categoryStaffCtrl.text,
        lpStaff: _lpStaffCtrl.text,
        fmOndutyStaff: _fmOndutyCtrl.text,
      );
      final invNo = tx.invoiceNo;

      final totalQty = prepared.fold<double>(0, (s, i) => s + i.quantity);
      NotificationService.instance.sendExternalAndIslandAlert(
        title: 'Xuất Rượu Mạnh ($invNo)',
        body: 'Quản lý ${widget.currentUser.fullName} vừa xuất ${formatQty(totalQty)} SP rượu mạnh',
        type: 'export',
        targetTab: 'reports',
      );

      if (!mounted) return;
      setState(() {
        _exportCart.clear();
        _invoiceNoCtrl.clear();
        _noteCtrl.clear();
      });
      await _loadData();
      widget.onDataChanged();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF0F766E),
          content: Text('Đã xuất rượu mạnh thành công ($invNo) & đồng bộ Firebase!'),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi xuất rượu: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.currentUser.isAdmin) {
      return Scaffold(
        appBar: AppBar(title: const Text('Truy cập bị từ chối')),
        body: const Center(
          child: Text('Khu vực này chỉ dành riêng cho Quản lý (Admin).'),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        backgroundColor: const Color(0xFF4C0519),
        foregroundColor: Colors.white,
        title: const Row(
          children: [
            Icon(Icons.wine_bar_rounded, color: Color(0xFFFDE68A), size: 22),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Kho Rượu Mạnh (Quản lý)',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
              ),
            ),
          ],
        ),
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: const Color(0xFFFDE68A),
          indicatorWeight: 3,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
          tabs: const [
            Tab(icon: Icon(Icons.liquor_rounded, size: 19), text: 'KHO RƯỢU MẠNH'),
            Tab(icon: Icon(Icons.qr_code_scanner, size: 19), text: 'XUẤT RƯỢU (QR HĐ)'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildLiquorInventoryTab(),
          _buildLiquorQrExportTab(),
        ],
      ),
    );
  }

  Widget _buildLiquorInventoryTab() {
    final q = _searchQuery.trim().toLowerCase();
    final searched = q.isEmpty
        ? _liquorStocks
        : _liquorStocks
            .where((s) =>
                s.productName.toLowerCase().contains(q) ||
                s.sku.toLowerCase().contains(q) ||
                s.barcode.toLowerCase().contains(q) ||
                s.warehouseName.toLowerCase().contains(q))
            .toList();

    final inStockCount = searched.where((s) => s.quantity != 0).length;
    final zeroStockCount = searched.where((s) => s.quantity == 0).length;
    final visible = searched
        .where((s) => _showOutOfStockOnly ? s.quantity == 0 : s.quantity != 0)
        .toList()
      ..sort((a, b) => a.productName.toLowerCase().compareTo(b.productName.toLowerCase()));

    return Column(
      children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Danh sách Rượu Mạnh',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _bulkImportLiquorFromFile,
                    icon: const Icon(Icons.upload_file, size: 15),
                    label: const Text('Nhập loạt', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF0F766E),
                      side: const BorderSide(color: Color(0xFF0F766E)),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  const SizedBox(width: 4),
                  OutlinedButton.icon(
                    onPressed: _openBulkDeleteDialog,
                    icon: const Icon(Icons.delete_sweep, size: 15),
                    label: const Text('Xóa loạt', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red,
                      side: const BorderSide(color: Color(0xFFFCA5A5)),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  const SizedBox(width: 4),
                  ElevatedButton.icon(
                    onPressed: _openAddLiquorDialog,
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('Thêm', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF7F1D1D),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _searchQuery = v),
                decoration: InputDecoration(
                  hintText: 'Tìm tên rượu, Mã hàng hoặc Mã vạch...',
                  hintStyle: const TextStyle(fontSize: 12.5),
                  prefixIcon: const Icon(Icons.search, size: 20, color: Color(0xFF7F1D1D)),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_searchQuery.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _searchQuery = '');
                          },
                        ),
                      IconButton(
                        icon: const Icon(Icons.qr_code_scanner, size: 19, color: Color(0xFF7F1D1D)),
                        onPressed: () async {
                          final scanned = await BarcodeScannerModal.scan(
                            context,
                            title: 'Quét mã tìm rượu mạnh',
                            hint: 'Đưa camera vào mã vạch trên chai rượu',
                          );
                          if (scanned != null && scanned.trim().isNotEmpty && mounted) {
                            _searchCtrl.text = scanned.trim();
                            setState(() => _searchQuery = scanned.trim());
                          }
                        },
                      ),
                    ],
                  ),
                  isDense: true,
                  filled: true,
                  fillColor: const Color(0xFFF8FAFC),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: const Text('Tất cả kho'),
                        selected: _selectedWarehouseId == null,
                        onSelected: (_) {
                          setState(() => _selectedWarehouseId = null);
                          _loadData();
                        },
                      ),
                    ),
                    ..._warehouses.map(
                      (w) => Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(w.name),
                          selected: _selectedWarehouseId == w.id,
                          onSelected: (_) {
                            setState(() => _selectedWarehouseId = w.id);
                            _loadData();
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: ChoiceChip(
                      label: Center(
                        child: Text(
                          'Còn hàng A→Z ($inStockCount)',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                      selected: !_showOutOfStockOnly,
                      onSelected: (_) => setState(() => _showOutOfStockOnly = false),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceChip(
                      selectedColor: const Color(0xFFFEE2E2),
                      label: Center(
                        child: Text(
                          'Hết stock ($zeroStockCount)',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                      selected: _showOutOfStockOnly,
                      onSelected: (_) => setState(() => _showOutOfStockOnly = true),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Text(
                    _showOutOfStockOnly
                        ? 'Không có chai rượu nào hết stock.'
                        : 'Chưa có danh sách rượu mạnh nào. Bấm "+ Thêm rượu" để thêm mới.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFF64748B)),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: visible.length,
                  itemBuilder: (_, idx) {
                    final st = visible[idx];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: const BorderSide(color: Color(0xFFFECDD3)),
                      ),
                      child: ListTile(
                        leading: const CircleAvatar(
                          backgroundColor: Color(0xFFFFF1F2),
                          child: Icon(Icons.wine_bar_rounded, color: Color(0xFF9F1239)),
                        ),
                        title: Text(st.productName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                        subtitle: Text(
                          '${st.warehouseName} • Mã: ${st.sku} • Giá: ${formatVnd(st.finalPrice)}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                const Text('Tồn', style: TextStyle(fontSize: 10, color: Color(0xFF64748B))),
                                Text(
                                  formatQty(st.quantity),
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w900,
                                    color: st.quantity <= 0 ? Colors.red : const Color(0xFF4C0519),
                                  ),
                                ),
                              ],
                            ),
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 19, color: Color(0xFF2563EB)),
                              onPressed: () => _openEditLiquorDialog(st),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 19, color: Colors.red),
                              onPressed: () => _confirmDeleteLiquor(st),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildLiquorQrExportTab() {
    final totalQty = _exportCart.fold<double>(0, (s, i) => s + i.quantity);
    final totalAmt = _exportCart.fold<double>(0, (s, i) => s + (i.quantity * i.unitPrice));

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (_qrCameraActive) ...[
          InlineScannerBox(
            label: 'Quét QR Hóa đơn xuất Rượu Mạnh',
            height: 190,
            onCodeDetected: _handleInvoiceQrScanned,
            onClose: () => setState(() => _qrCameraActive = false),
          ),
          const SizedBox(height: 10),
        ],
        Card(
          elevation: 0,
          color: const Color(0xFFFFF1F2),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFFDA4AF)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Row(
                  children: [
                    Icon(Icons.qr_code_2_rounded, color: Color(0xFF881337)),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Xuất Rượu Mạnh qua QR Hóa đơn (Chỉ Quản lý)',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                          color: Color(0xFF881337),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _qrCameraActive ? Colors.red : const Color(0xFF881337),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () => setState(() => _qrCameraActive = !_qrCameraActive),
                  icon: Icon(_qrCameraActive ? Icons.videocam_off : Icons.qr_code_scanner),
                  label: Text(
                    _qrCameraActive ? 'TẮT CAMERA QUÉT QR HÓA ĐƠN' : 'MỞ CAMERA QUÉT QR HÓA ĐƠN RƯỢU',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: FilterChip(
                        label: const Text(
                          'Chỉ lọc các dòng Rượu mạnh trên hóa đơn',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                        selected: _onlyLiquorLinesFromInvoice,
                        onSelected: (v) => setState(() => _onlyLiquorLinesFromInvoice = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _invoiceNoCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Số hóa đơn xuất rượu',
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        if (_exportCart.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(18),
              child: Text(
                'Bấm "MỞ CAMERA QUÉT QR HÓA ĐƠN RƯỢU" để đọc tự động danh sách rượu từ hóa đơn.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF64748B)),
              ),
            ),
          )
        else
          ..._exportCart.asMap().entries.map((entry) {
            final idx = entry.key;
            final it = entry.value;
            final whId = it.warehouseId ?? (_warehouses.isNotEmpty ? _warehouses.first.id : 0);
            final liveStock = _stockCache[_stockKey(whId, it)];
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
                          child: Text(
                            it.productName,
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.red, size: 19),
                          onPressed: () => setState(() => _exportCart.removeAt(idx)),
                        ),
                      ],
                    ),
                    Text(
                      'Mã: ${it.sku} • Đơn giá: ${formatVnd(it.unitPrice)}',
                      style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        if (_warehouses.isNotEmpty)
                          Expanded(
                            child: DropdownButtonFormField<int>(
                              initialValue: whId,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Kho xuất',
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
                              onChanged: (nextId) {
                                if (nextId == null) return;
                                final wh = _warehouses.firstWhere((w) => w.id == nextId);
                                setState(() {
                                  _exportCart[idx] = it.copyWith(
                                    warehouseId: wh.id,
                                    warehouseName: wh.name,
                                  );
                                });
                                _refreshExportStockCache();
                              },
                            ),
                          ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          decoration: BoxDecoration(
                            color: (liveStock ?? 0) < it.quantity
                                ? const Color(0xFFFEE2E2)
                                : const Color(0xFFDCFCE7),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'Tồn: ${liveStock == null ? "..." : formatQty(liveStock)}',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                              color: (liveStock ?? 0) < it.quantity
                                  ? const Color(0xFFB91C1C)
                                  : const Color(0xFF15803D),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 68,
                          child: TextFormField(
                            key: ValueKey('lq_${idx}_${it.sku}_${it.quantity}'),
                            initialValue: formatQty(it.quantity),
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: const InputDecoration(
                              labelText: 'SL',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                            onChanged: (v) {
                              final q = parseQty(v);
                              if (q != null && q > 0) {
                                _exportCart[idx] = it.copyWith(quantity: q);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
        const SizedBox(height: 8),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFE2E8F0)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                TextField(
                  controller: _noteCtrl,
                  decoration: const InputDecoration(labelText: 'Ghi chú xuất rượu', isDense: true),
                ),
                TextField(
                  controller: _securityStaffCtrl,
                  decoration: const InputDecoration(labelText: 'Tên NV Bảo vệ', isDense: true),
                ),
                TextField(
                  controller: _categoryStaffCtrl,
                  decoration: const InputDecoration(labelText: 'Tên NV Ngành hàng', isDense: true),
                ),
                TextField(
                  controller: _lpStaffCtrl,
                  decoration: const InputDecoration(labelText: 'Tên NV LP', isDense: true),
                ),
                TextField(
                  controller: _fmOndutyCtrl,
                  decoration: const InputDecoration(labelText: 'Tên NV FM/Onduty', isDense: true),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _submitting ? null : _cancelLiquorExport,
              icon: const Icon(Icons.cancel_outlined, color: Colors.red),
              label: const Text('HỦY', style: TextStyle(fontWeight: FontWeight.w800, color: Colors.red)),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.red),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _submitting ? null : _submitLiquorExport,
                icon: const Icon(Icons.wine_bar_rounded),
                label: Text(
                  'XÁC NHẬN XUẤT RƯỢU (${formatQty(totalQty)} • ${formatVnd(totalAmt)})',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF7F1D1D),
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
