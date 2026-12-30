import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/models.dart';
import '../services/excel_report_service.dart';
import '../utils/business_logic.dart';

class ReportsScreen extends StatefulWidget {
  final int refreshTrigger;

  const ReportsScreen({super.key, required this.refreshTrigger});

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  String _period = 'day'; // 'day' | 'week' | 'month' | 'year'
  DateTime _baseDate = DateTime.now();
  int? _selectedWarehouseId;

  List<Warehouse> _warehouses = [];
  List<StockTransaction> _imports = [];
  List<StockTransaction> _exports = [];
  List<StockTransaction> _transfers = [];
  List<WarehouseStockEntry> _stocks = [];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _loadReport();
  }

  @override
  void didUpdateWidget(covariant ReportsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTrigger != widget.refreshTrigger) {
      _loadReport();
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  (String, String, String) _computeRange() {
    final d = DateTime(_baseDate.year, _baseDate.month, _baseDate.day);
    if (_period == 'day') {
      final iso = toIsoDate(d);
      return (iso, iso, 'Ngày ${formatDateVn(iso)}');
    }
    if (_period == 'week') {
      final diff = d.weekday - 1;
      final mon = d.subtract(Duration(days: diff));
      final sun = mon.add(const Duration(days: 6));
      return (toIsoDate(mon), toIsoDate(sun), 'Tuần ${formatDateVn(toIsoDate(mon))} - ${formatDateVn(toIsoDate(sun))}');
    }
    if (_period == 'month') {
      final first = DateTime(d.year, d.month, 1);
      final last = DateTime(d.year, d.month + 1, 0);
      return (toIsoDate(first), toIsoDate(last), 'Tháng ${d.month.toString().padLeft(2, '0')}/${d.year}');
    }
    return ('${d.year}-01-01', '${d.year}-12-31', 'Năm ${d.year}');
  }

  Future<void> _loadReport() async {
    final (start, end, _) = _computeRange();
    final wh = await DatabaseHelper.instance.getWarehouses();
    final imp = await DatabaseHelper.instance.getTransactions(
      type: 'import',
      warehouseId: _selectedWarehouseId,
      startDate: start,
      endDate: end,
    );
    final exp = await DatabaseHelper.instance.getTransactions(
      type: 'export',
      warehouseId: _selectedWarehouseId,
      startDate: start,
      endDate: end,
    );
    final tr = await DatabaseHelper.instance.getTransactions(
      type: 'transfer',
      warehouseId: _selectedWarehouseId,
      startDate: start,
      endDate: end,
    );
    final st = await DatabaseHelper.instance.getWarehouseStocks(
      warehouseId: _selectedWarehouseId,
    );
    if (!mounted) return;
    setState(() {
      _warehouses = wh;
      _imports = imp;
      _exports = exp;
      _transfers = tr;
      _stocks = st;
    });
  }

  void _shift(int dir) {
    setState(() {
      if (_period == 'day') {
        _baseDate = _baseDate.add(Duration(days: dir));
      } else if (_period == 'week') {
        _baseDate = _baseDate.add(Duration(days: dir * 7));
      } else if (_period == 'month') {
        _baseDate = DateTime(_baseDate.year, _baseDate.month + dir, 1);
      } else {
        _baseDate = DateTime(_baseDate.year + dir, 1, 1);
      }
    });
    _loadReport();
  }

  @override
  Widget build(BuildContext context) {
    final (_, _, label) = _computeRange();
    final totalImpQty = _imports.fold<double>(0, (s, t) => s + t.totalQty);
    final totalExpQty = _exports.fold<double>(0, (s, t) => s + t.totalQty);
    final totalTrQty = _transfers.fold<double>(0, (s, t) => s + t.totalQty);

    return Column(
      children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Báo cáo Nhập - Xuất - Chuyển kho',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                    ),
                  ),
                  ElevatedButton.icon(
                    onPressed: () async {
                      try {
                        await ExcelReportService.exportReportExcel(
                          periodLabel: label,
                          imports: _imports,
                          exports: _exports,
                          transfers: _transfers,
                          stocks: _stocks,
                        );
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Lỗi xuất Excel: $e')),
                          );
                        }
                      }
                    },
                    icon: const Icon(Icons.table_view, size: 16),
                    label: const Text('Xuất Excel', style: TextStyle(fontSize: 12)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF15803D),
                      foregroundColor: Colors.white,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  for (final p in [('day', 'Ngày'), ('week', 'Tuần'), ('month', 'Tháng'), ('year', 'Năm')])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: ChoiceChip(
                          label: Center(child: Text(p.$2, style: const TextStyle(fontSize: 12))),
                          selected: _period == p.$1,
                          onSelected: (_) {
                            setState(() => _period = p.$1);
                            _loadReport();
                          },
                        ),
                      ),
                    ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => _shift(-1)),
                  Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                  IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => _shift(1)),
                ],
              ),
              Row(
                children: [
                  _kpiBox('Nhập', '${_imports.length} (${formatQty(totalImpQty)})', const Color(0xFF15803D)),
                  const SizedBox(width: 6),
                  _kpiBox('Xuất', '${_exports.length} (${formatQty(totalExpQty)})', const Color(0xFF2563EB)),
                  const SizedBox(width: 6),
                  _kpiBox('Chuyển kho', '${_transfers.length} (${formatQty(totalTrQty)})', const Color(0xFFD97706)),
                ],
              ),
              if (_warehouses.isNotEmpty) ...[
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      FilterChip(
                        label: const Text('Tất cả kho', style: TextStyle(fontSize: 11.5)),
                        selected: _selectedWarehouseId == null,
                        onSelected: (_) {
                          setState(() => _selectedWarehouseId = null);
                          _loadReport();
                        },
                      ),
                      ..._warehouses.map(
                        (w) => Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: FilterChip(
                            label: Text(w.name, style: const TextStyle(fontSize: 11.5)),
                            selected: _selectedWarehouseId == w.id,
                            onSelected: (_) {
                              setState(() => _selectedWarehouseId = w.id);
                              _loadReport();
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        Container(
          color: Colors.white,
          child: TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelColor: const Color(0xFF0F766E),
            indicatorColor: const Color(0xFF0F766E),
            tabs: [
              Tab(text: 'Nhập (${_imports.length})'),
              Tab(text: 'Xuất (${_exports.length})'),
              Tab(text: 'Chuyển kho (${_transfers.length})'),
              Tab(text: 'Tồn kho (${_stocks.length})'),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              _buildTxList(_imports, 'import'),
              _buildTxList(_exports, 'export'),
              _buildTxList(_transfers, 'transfer'),
              _buildStockList(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kpiBox(String title, String val, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 11.5, color: color, fontWeight: FontWeight.w700)),
            Text(val, style: TextStyle(fontSize: 15, color: color, fontWeight: FontWeight.w900)),
          ],
        ),
      ),
    );
  }

  Widget _buildTxList(List<StockTransaction> list, String txType) {
    final isTransfer = txType == 'transfer';
    final isImport = txType == 'import';
    if (list.isEmpty) {
      return Center(
        child: Text(
          isTransfer
              ? 'Chưa có phiếu chuyển kho trong kỳ này.'
              : (isImport
                  ? 'Chưa có phiếu nhập trong kỳ này.'
                  : 'Chưa có phiếu xuất trong kỳ này.'),
          style: const TextStyle(color: Color(0xFF64748B)),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: list.length,
      itemBuilder: (_, idx) {
        final tx = list[idx];
        final fromWh = tx.categoryStaff.isNotEmpty ? tx.categoryStaff : tx.warehouseName;
        final toWh = tx.lpStaff.isNotEmpty ? tx.lpStaff : '';
        final titleText = isTransfer && toWh.isNotEmpty
            ? '${tx.invoiceNo} • $fromWh → $toWh'
            : '${tx.invoiceNo} • ${tx.warehouseName}';
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: isTransfer ? const Color(0xFFFDE68A) : const Color(0xFFE2E8F0),
            ),
          ),
          child: ExpansionTile(
            title: Text(
              titleText,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
            ),
            subtitle: Text(
              '${tx.txTime} ${formatDateVn(tx.txDate)} • Tổng SL: ${formatQty(tx.totalQty)} • NV lập: ${tx.createdByName}',
              style: const TextStyle(fontSize: 11.5),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (isTransfer) ...[
                      Text('• Từ kho: $fromWh', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      if (toWh.isNotEmpty)
                        Text('• Đến kho: $toWh', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      Text('• Người chuyển: ${tx.createdByName}', style: const TextStyle(fontSize: 12)),
                    ] else ...[
                      Text('• NV Bảo vệ: ${tx.securityStaff.isEmpty ? "--" : tx.securityStaff}', style: const TextStyle(fontSize: 12)),
                      Text('• NV Ngành hàng: ${tx.categoryStaff.isEmpty ? "--" : tx.categoryStaff}', style: const TextStyle(fontSize: 12)),
                      Text('• NV LP: ${tx.lpStaff.isEmpty ? "--" : tx.lpStaff}', style: const TextStyle(fontSize: 12)),
                      Text('• NV FM/Onduty: ${tx.fmOndutyStaff.isEmpty ? "--" : tx.fmOndutyStaff}', style: const TextStyle(fontSize: 12)),
                    ],
                    if (tx.note.isNotEmpty) Text('• Ghi chú: ${tx.note}', style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic)),
                    const Divider(),
                    ...tx.items.map(
                      (i) => Text(
                        '  - [${i.sku}] ${i.productName}: ${formatQty(i.quantity)}${(i.warehouseName != null && i.warehouseName!.isNotEmpty) ? " (${i.warehouseName})" : ""}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStockList() {
    if (_stocks.isEmpty) {
      return const Center(child: Text('Chưa có tồn kho.'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _stocks.length,
      itemBuilder: (_, idx) {
        final st = _stocks[idx];
        return Card(
          margin: const EdgeInsets.only(bottom: 6),
          child: ListTile(
            dense: true,
            title: Text(st.productName, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text('${st.warehouseName} • SKU: ${st.sku} • HSD: ${formatDateVn(st.expDate)}'),
            trailing: Text(
              formatQty(st.quantity),
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 16,
                color: st.quantity <= 0 ? Colors.red : const Color(0xFF0F172A),
              ),
            ),
          ),
        );
      },
    );
  }
}
