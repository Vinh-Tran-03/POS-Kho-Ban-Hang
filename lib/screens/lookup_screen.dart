import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/models.dart';
import '../utils/business_logic.dart';
import '../widgets/inline_scanner_box.dart';

class LookupScreen extends StatefulWidget {
  final int refreshTrigger;

  const LookupScreen({super.key, required this.refreshTrigger});

  @override
  State<LookupScreen> createState() => _LookupScreenState();
}

class _LookupScreenState extends State<LookupScreen> {
  final _searchCtrl = TextEditingController();

  bool _cameraActive = true;
  String _lastScannedCode = '';
  List<WarehouseStockEntry> _results = [];
  bool _searched = false;

  @override
  void initState() {
    super.initState();
    // Leave blank by default; only show results when scanned or searched!
  }

  @override
  void didUpdateWidget(covariant LookupScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTrigger != widget.refreshTrigger &&
        _searchCtrl.text.trim().isNotEmpty) {
      _runLookup(_searchCtrl.text);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _clearResults() {
    setState(() {
      _searchCtrl.clear();
      _lastScannedCode = '';
      _results = [];
      _searched = false;
    });
  }

  Future<void> _runLookup(String query) async {
    final q = query.trim();
    if (q.isEmpty) {
      setState(() {
        _results = [];
        _searched = false;
      });
      return;
    }
    // Searches the ENTIRE system across all warehouses (including 0-stock items)
    final list = await DatabaseHelper.instance.lookupProductAcrossWarehouses(q);
    if (!mounted) return;
    setState(() {
      _results = list;
      _searched = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    // Separate per warehouse (NEVER merge quantities across warehouses!)
    final Map<String, List<WarehouseStockEntry>> groupedByWarehouse = {};
    for (final entry in _results) {
      final key = '${entry.warehouseName} (${entry.warehouseCode})';
      groupedByWarehouse.putIfAbsent(key, () => []).add(entry);
    }

    return Column(
      children: [
        // Header matching attached reference screenshot
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Tra cứu nhanh',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 19,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    Text(
                      'Kiểm tra Giá bán & Hạn sử dụng (toàn bộ hệ thống, tách từng kho)',
                      style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: _cameraActive ? const Color(0xFFCCFBF1) : const Color(0xFFF1F5F9),
                  side: BorderSide(
                    color: _cameraActive ? const Color(0xFF0F766E) : const Color(0xFFCBD5E1),
                  ),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
                onPressed: () {
                  setState(() => _cameraActive = !_cameraActive);
                },
                icon: Icon(
                  _cameraActive ? Icons.videocam : Icons.videocam_off,
                  size: 16,
                  color: _cameraActive ? const Color(0xFF0F766E) : const Color(0xFF64748B),
                ),
                label: Text(
                  _cameraActive ? 'Tắt Cam' : 'Bật Cam',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                    color: _cameraActive ? const Color(0xFF115E59) : const Color(0xFF475569),
                  ),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              // Globally-coordinated Continuous Inline Camera Box (zero CameraX conflict!)
              if (_cameraActive)
                InlineScannerBox(
                  label: _lastScannedCode.isNotEmpty
                      ? 'Vừa quét: $_lastScannedCode'
                      : 'Quét liên tục',
                  height: 195,
                  onCodeDetected: (code) {
                    setState(() {
                      _lastScannedCode = code;
                      _searchCtrl.text = code;
                    });
                    _runLookup(code);
                  },
                )
              else
                Container(
                  height: 62,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.videocam_off_outlined, color: Color(0xFF94A3B8)),
                      SizedBox(width: 8),
                      Text(
                        'Camera đang tắt để tiết kiệm pin',
                        style: TextStyle(color: Color(0xFF64748B), fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 10),

              // Search bar + Teal "Tra cứu" button
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: _runLookup,
                      decoration: InputDecoration(
                        hintText: 'Nhập Mã vạch, Mã hàng (SKU) hoặc Tên...',
                        filled: true,
                        fillColor: Colors.white,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: _clearResults,
                              )
                            : null,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: () => _runLookup(_searchCtrl.text),
                    icon: const Icon(Icons.search, size: 18),
                    label: const Text('Tra cứu', style: TextStyle(fontWeight: FontWeight.w800)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0F766E),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Per-Warehouse Results (NEVER merged!) — Blank until scanned or searched!
              if (!_searched)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 36, horizontal: 16),
                  child: Column(
                    children: [
                      Icon(Icons.qr_code_scanner_rounded, size: 42, color: Color(0xFF94A3B8)),
                      SizedBox(height: 10),
                      Text(
                        'Đưa camera vào mã vạch hoặc nhập Mã vạch / Mã hàng / Tên sản phẩm rồi bấm "Tra cứu".',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
                      ),
                    ],
                  ),
                )
              else if (_results.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Text(
                    'Không tìm thấy sản phẩm khớp "${_searchCtrl.text}".',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFF64748B)),
                  ),
                )
              else
                ...groupedByWarehouse.entries.map((group) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        margin: const EdgeInsets.only(top: 4, bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F766E),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.warehouse, color: Colors.white, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                group.key,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                            Text(
                              '${group.value.length} mã hàng',
                              style: const TextStyle(
                                color: Color(0xFFCCFBF1),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      ...group.value.map((st) {
                        final exp = evaluateCurrentExpiry(st.mfgDate, st.expDate);
                        final badgeColor = exp.level == ExpiryLevel.red
                            ? const Color(0xFFB91C1C)
                            : exp.level == ExpiryLevel.yellow
                                ? const Color(0xFFB45309)
                                : const Color(0xFF15803D);
                        final badgeBg = exp.level == ExpiryLevel.red
                            ? const Color(0xFFFEE2E2)
                            : exp.level == ExpiryLevel.yellow
                                ? const Color(0xFFFEF3C7)
                                : const Color(0xFFDCFCE7);

                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: const BorderSide(color: Color(0xFFE2E8F0)),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            st.productName,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              fontSize: 15,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Mã hàng: ${st.sku.isEmpty ? "--" : st.sku} • BC: ${st.barcode.isEmpty ? "--" : st.barcode}',
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              color: Color(0xFF64748B),
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            'Giá bán: ${formatVnd(st.finalPrice)}',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              fontSize: 15.5,
                                              color: Color(0xFF0F766E),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                      decoration: BoxDecoration(
                                        color: st.quantity <= 0
                                            ? const Color(0xFFFEE2E2)
                                            : const Color(0xFFF1F5F9),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Column(
                                        children: [
                                          const Text(
                                            'Tồn kho này',
                                            style: TextStyle(fontSize: 10.5, color: Color(0xFF64748B)),
                                          ),
                                          Text(
                                            formatQty(st.quantity),
                                            style: TextStyle(
                                              fontSize: 20,
                                              fontWeight: FontWeight.w900,
                                              color: st.quantity <= 0
                                                  ? const Color(0xFFB91C1C)
                                                  : const Color(0xFF0F172A),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: badgeBg,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        exp.label,
                                        style: TextStyle(
                                          color: badgeColor,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      'HSD: ${formatDateVn(st.expDate)}',
                                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                    ],
                  );
                }),
            ],
          ),
        ),
      ],
    );
  }
}
