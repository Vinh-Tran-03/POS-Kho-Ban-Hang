import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/models.dart';
import '../services/bulk_import_service.dart';
import '../services/firebase_realtime_sync.dart';
import '../utils/business_logic.dart';
import '../widgets/barcode_scanner_modal.dart';

class InventoryScreen extends StatefulWidget {
  final AppUser currentUser;
  final int refreshTrigger;
  final VoidCallback onDataChanged;

  const InventoryScreen({
    super.key,
    required this.currentUser,
    required this.refreshTrigger,
    required this.onDataChanged,
  });

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen> {
  List<Warehouse> _warehouses = [];
  List<WarehouseStockEntry> _stocks = [];
  int? _selectedWarehouseId;
  bool _showOutOfStockOnly = false;
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant InventoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTrigger != widget.refreshTrigger) {
      _loadData();
    }
  }

  Future<void> _loadData() async {
    final wh = await DatabaseHelper.instance.getWarehouses();
    final st = await DatabaseHelper.instance.getWarehouseStocks(
      warehouseId: _selectedWarehouseId,
    );
    if (!mounted) return;
    setState(() {
      _warehouses = wh;
      _stocks = st;
    });
  }

  Future<void> _confirmAndExecuteBulkDelete(List<String> skus, {String? sourceLabel}) async {
    if (!widget.currentUser.isAdmin || skus.isEmpty) return;
    final preview = skus.take(8).join(', ') + (skus.length > 8 ? ' ... (+${skus.length - 8} mã nữa)' : '');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xác nhận Xóa hàng loạt'),
        content: Text(
          '${sourceLabel != null ? "Nguồn: $sourceLabel\n" : ""}'
          'Tìm thấy ${skus.length} Mã hàng:\n$preview\n\n'
          'Bạn chắc chắn muốn xóa vĩnh viễn tất cả sản phẩm trùng các Mã hàng này khỏi toàn bộ kho và đồng bộ Firebase?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Xóa ${skus.length} mã'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final result = await DatabaseHelper.instance.deleteProductsBySkus(skus);
    await _loadData();
    widget.onDataChanged();
    if (!mounted) return;

    final notFoundMsg = result.notFoundSkus.isEmpty
        ? ''
        : ' • Không tìm thấy ${result.notFoundSkus.length} mã (${result.notFoundSkus.take(5).join(", ")}${result.notFoundSkus.length > 5 ? "..." : ""})';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã xóa vĩnh viễn ${result.deletedCount} sản phẩm theo Mã hàng$notFoundMsg'),
        backgroundColor: result.deletedCount > 0 ? const Color(0xFF0F766E) : Colors.orange.shade800,
      ),
    );
  }

  void _openBulkDeleteBySkuDialog() {
    if (!widget.currentUser.isAdmin) return;
    final manualCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.delete_sweep, color: Colors.red),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Xóa hàng loạt theo Mã hàng',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Cách 1: Chọn file .CSV hoặc .XLSX có cột "Mã hàng" (hoặc SKU)',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () async {
                  try {
                    final picked = await BulkImportService.pickAndParseDeleteSkusFile();
                    if (picked == null) return;
                    if (ctx.mounted) Navigator.pop(ctx);
                    if (picked.skus.isEmpty) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('File không có Mã hàng nào hợp lệ.')),
                        );
                      }
                      return;
                    }
                    await _confirmAndExecuteBulkDelete(
                      picked.skus,
                      sourceLabel: picked.fileName,
                    );
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Lỗi đọc file xóa hàng loạt: $e')),
                      );
                    }
                  }
                },
                icon: const Icon(Icons.upload_file, size: 18),
                label: const Text('Chọn file .CSV / .XLSX', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
              const Divider(height: 24),
              const Text(
                'Cách 2: Nhập hoặc dán nhanh danh sách Mã hàng (mỗi dòng hoặc cách dấu phẩy)',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: manualCtrl,
                maxLines: 4,
                decoration: InputDecoration(
                  hintText: 'VD:\n386205\n409403\n551020',
                  filled: true,
                  fillColor: const Color(0xFFF8FAFC),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Đóng')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () async {
              final skus = BulkImportService.parseDeleteSkusFromText(manualCtrl.text);
              if (skus.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Vui lòng nhập ít nhất 1 Mã hàng.')),
                );
                return;
              }
              Navigator.pop(ctx);
              await _confirmAndExecuteBulkDelete(skus, sourceLabel: 'Nhập danh sách thủ công');
            },
            child: const Text('Xóa theo danh sách'),
          ),
        ],
      ),
    );
  }

  void _openWarehouseFormDialog({Warehouse? existing}) {
    if (!widget.currentUser.isAdmin) return;
    final codeCtrl = TextEditingController(text: existing?.code ?? '');
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Thêm Kho mới' : 'Sửa thông tin Kho'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: codeCtrl,
              decoration: const InputDecoration(labelText: 'Mã kho (VD: KHO-04) *'),
            ),
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Tên kho *'),
            ),
            TextField(
              controller: descCtrl,
              decoration: const InputDecoration(labelText: 'Mô tả'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          ElevatedButton(
            onPressed: () async {
              if (codeCtrl.text.trim().isEmpty || nameCtrl.text.trim().isEmpty) return;
              try {
                if (existing == null) {
                  await DatabaseHelper.instance.createWarehouse(
                    code: codeCtrl.text,
                    name: nameCtrl.text,
                    description: descCtrl.text,
                  );
                } else {
                  await DatabaseHelper.instance.updateWarehouse(
                    existing.id,
                    code: codeCtrl.text,
                    name: nameCtrl.text,
                    description: descCtrl.text,
                  );
                }
                FirebaseRealtimeSync.instance.pushNow();
                if (ctx.mounted) Navigator.pop(ctx);
                await _loadData();
                widget.onDataChanged();
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Lỗi lưu kho: $e')),
                  );
                }
              }
            },
            child: Text(existing == null ? 'Thêm kho' : 'Cập nhật'),
          ),
        ],
      ),
    );
  }

  void _openManageWarehousesSheet() {
    if (!widget.currentUser.isAdmin) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Quản lý Kho (Thêm / Sửa / Xóa)',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                  ),
                  ElevatedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _openWarehouseFormDialog();
                    },
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Thêm kho', style: TextStyle(fontSize: 12)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0F766E),
                      foregroundColor: Colors.white,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ..._warehouses.map(
                (w) => Card(
                  margin: const EdgeInsets.only(bottom: 6),
                  child: ListTile(
                    dense: true,
                    leading: const Icon(Icons.warehouse, color: Color(0xFF0F766E)),
                    title: Text('${w.name} (${w.code})', style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(w.description.isEmpty ? 'Không có mô tả' : w.description),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, color: Color(0xFF2563EB)),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openWarehouseFormDialog(existing: w);
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.red),
                          onPressed: () {
                            showDialog(
                              context: context,
                              builder: (dCtx) => AlertDialog(
                                title: const Text('Xóa Kho'),
                                content: Text('Xóa kho "${w.name}" và toàn bộ tồn kho thuộc kho này?'),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Hủy')),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
                                    onPressed: () async {
                                      await DatabaseHelper.instance.deleteWarehouse(w.id);
                                      FirebaseRealtimeSync.instance.pushNow();
                                      if (_selectedWarehouseId == w.id) {
                                        _selectedWarehouseId = null;
                                      }
                                      if (dCtx.mounted) Navigator.pop(dCtx);
                                      if (ctx.mounted) Navigator.pop(ctx);
                                      await _loadData();
                                      widget.onDataChanged();
                                    },
                                    child: const Text('Xóa kho'),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openEditProductDialog(WarehouseStockEntry entry) {
    if (!widget.currentUser.isAdmin) return;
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
        title: const Text('Sửa sản phẩm & Tồn kho (Quản lý)'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Tên sản phẩm')),
              TextField(
                controller: skuCtrl,
                decoration: const InputDecoration(
                  labelText: 'Mã hàng (Quản lý có thể sửa)',
                  filled: true,
                  fillColor: Color(0xFFEFF6FF),
                ),
              ),
              TextField(
                controller: bcCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: 'Mã vạch (hỗ trợ nhiều Barcode, ngăn cách dấu phẩy)',
                  helperText: 'Bấm biểu tượng quét để THÊM barcode mới vào Mã hàng này',
                  suffixIcon: IconButton(
                    tooltip: 'Quét thêm mã vạch mới',
                    icon: const Icon(Icons.qr_code_scanner, color: Color(0xFF0F766E)),
                    onPressed: () async {
                      final scanned = await BarcodeScannerModal.scan(
                        ctx,
                        title: 'Quét thêm mã vạch cho Mã hàng',
                        hint: 'Đưa camera vào mã vạch mới để gắn thêm vào Mã hàng này',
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
                  labelText: 'Số lượng tồn tại ${entry.warehouseName} (sửa khi nhập/xuất sai)',
                  helperText: 'Hỗ trợ số lẻ (kg), số 0 hoặc số âm',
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
                  category: entry.category,
                  unit: unitCtrl.text,
                  costPrice: double.tryParse(costCtrl.text) ?? entry.costPrice,
                  sellPrice: double.tryParse(sellCtrl.text) ?? entry.sellPrice,
                  discountPercent: entry.discountPercent,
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
                    SnackBar(content: Text('Không thể lưu (có thể trùng Mã hàng/Mã vạch): $e')),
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

  void _confirmDeleteProduct(WarehouseStockEntry entry) {
    if (!widget.currentUser.isAdmin) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xóa sản phẩm khỏi Database'),
        content: Text('Xóa hẳn "${entry.productName}" khỏi toàn bộ cơ sở dữ liệu?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () async {
              await DatabaseHelper.instance.deleteProductPermanently(entry.productId);
              FirebaseRealtimeSync.instance.pushNow();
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

  List<WarehouseStockEntry> _filteredBySearch() {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return _stocks;
    return _stocks.where((s) {
      return s.productName.toLowerCase().contains(q) ||
          s.sku.toLowerCase().contains(q) ||
          s.barcode.toLowerCase().contains(q) ||
          s.warehouseName.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = widget.currentUser.isAdmin;
    final searchedStocks = _filteredBySearch();
    final inStockCount = searchedStocks.where((s) => s.quantity != 0).length;
    final zeroStockCount = searchedStocks.where((s) => s.quantity == 0).length;

    return Column(
      children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Phân loại Kho & Tồn kho',
                          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                        ),
                        Text(
                          isAdmin
                              ? 'Quản lý: Tìm kiếm, Sửa, Xóa đơn & Xóa hàng loạt'
                              : 'Nhân viên: Chỉ xem (không được sửa/xóa)',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: isAdmin ? const Color(0xFF0F766E) : const Color(0xFFB45309),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isAdmin) ...[
                    OutlinedButton.icon(
                      onPressed: _openBulkDeleteBySkuDialog,
                      icon: const Icon(Icons.delete_sweep, size: 16),
                      label: const Text('Xóa loạt', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        side: const BorderSide(color: Color(0xFFFCA5A5)),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    const SizedBox(width: 6),
                    ElevatedButton.icon(
                      onPressed: _openManageWarehousesSheet,
                      icon: const Icon(Icons.settings_outlined, size: 15),
                      label: const Text('QL Kho', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0F766E),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              // Search bar to quickly find any product by Name / SKU / Barcode to Edit or Delete
              TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _searchQuery = v),
                decoration: InputDecoration(
                  hintText: 'Tìm theo Tên hàng, Mã hàng hoặc Mã vạch để sửa/xóa...',
                  hintStyle: const TextStyle(fontSize: 12.5),
                  prefixIcon: const Icon(Icons.search, size: 20, color: Color(0xFF0F766E)),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_searchQuery.isNotEmpty)
                        IconButton(
                          tooltip: 'Xóa tìm kiếm',
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _searchQuery = '');
                          },
                        ),
                      IconButton(
                        tooltip: 'Quét mã vạch tìm sản phẩm',
                        icon: const Icon(Icons.qr_code_scanner, size: 19, color: Color(0xFF0F766E)),
                        onPressed: () async {
                          final scanned = await BarcodeScannerModal.scan(
                            context,
                            title: 'Quét mã tìm sản phẩm',
                            hint: 'Đưa camera vào mã vạch để tìm nhanh trong kho',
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
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  filled: true,
                  fillColor: const Color(0xFFF8FAFC),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                  ),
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
                          label: Text('${w.name} (${w.code})'),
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
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: zeroStockCount > 0 ? const Color(0xFFB91C1C) : null,
                          ),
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
          child: Builder(
            builder: (_) {
              final visibleStocks = searchedStocks
                  .where((s) => _showOutOfStockOnly ? s.quantity == 0 : s.quantity != 0)
                  .toList()
                ..sort(
                  (a, b) => a.productName
                      .toLowerCase()
                      .compareTo(b.productName.toLowerCase()),
                );
              if (visibleStocks.isEmpty) {
                final otherCount = _showOutOfStockOnly ? inStockCount : zeroStockCount;
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _searchQuery.trim().isNotEmpty
                            ? 'Không tìm thấy "${_searchQuery.trim()}" trong mục ${_showOutOfStockOnly ? "Hết stock" : "Còn hàng"}.'
                            : (_showOutOfStockOnly
                                ? 'Không có sản phẩm nào hết stock (SL = 0).'
                                : 'Kho này chưa có sản phẩm còn tồn nào.'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Color(0xFF64748B)),
                      ),
                      if (_searchQuery.trim().isNotEmpty && otherCount > 0) ...[
                        const SizedBox(height: 8),
                        OutlinedButton(
                          onPressed: () => setState(() => _showOutOfStockOnly = !_showOutOfStockOnly),
                          child: Text(
                            'Xem $otherCount kết quả ở mục ${_showOutOfStockOnly ? "Còn hàng" : "Hết stock"}',
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              }
              return ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: visibleStocks.length,
                itemBuilder: (_, idx) {
                  final st = visibleStocks[idx];
                  final exp = evaluateCurrentExpiry(st.mfgDate, st.expDate);
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: _showOutOfStockOnly
                            ? const Color(0xFFFCA5A5)
                            : const Color(0xFFE2E8F0),
                      ),
                    ),
                    child: ListTile(
                      title: Text(st.productName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${st.warehouseName} • Mã: ${st.sku} • Giá: ${formatVnd(st.finalPrice)}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          Text(
                            'HSD: ${formatDateVn(st.expDate)} (${exp.label})',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: exp.level == ExpiryLevel.red
                                  ? Colors.red
                                  : exp.level == ExpiryLevel.yellow
                                      ? Colors.orange.shade800
                                      : Colors.green.shade700,
                            ),
                          ),
                        ],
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
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                  color: st.quantity <= 0 ? Colors.red : const Color(0xFF0F172A),
                                ),
                              ),
                            ],
                          ),
                          if (isAdmin) ...[
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 19, color: Color(0xFF2563EB)),
                              onPressed: () => _openEditProductDialog(st),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 19, color: Colors.red),
                              onPressed: () => _confirmDeleteProduct(st),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
