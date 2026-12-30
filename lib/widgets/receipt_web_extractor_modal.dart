import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../models/models.dart';
import '../services/invoice_qr_parser.dart';

/// Opens a scanned e-invoice QR URL in a real WebView (Mobile) or direct text extractor (Web),
/// automatically clicks the "Chi Tiết" (Detail) tab/button if present, and scrapes every line item
/// (Mã hàng, Tên hàng, Số lượng, Đơn giá) + Ngày xuất, Giờ xuất, Số hóa đơn.
class ReceiptWebExtractorModal extends StatefulWidget {
  final String url;

  const ReceiptWebExtractorModal({super.key, required this.url});

  static Future<ParsedReceiptQr?> extractFromUrl(
    BuildContext context,
    String url,
  ) {
    return Navigator.of(context).push<ParsedReceiptQr>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ReceiptWebExtractorModal(url: url),
      ),
    );
  }

  @override
  State<ReceiptWebExtractorModal> createState() =>
      _ReceiptWebExtractorModalState();
}

class _ReceiptWebExtractorModalState extends State<ReceiptWebExtractorModal> {
  WebViewController? _controller;
  final _webPasteCtrl = TextEditingController();
  bool _loading = !kIsWeb;
  bool _autoClickedDetail = false;
  String _statusText = kIsWeb
      ? 'Bản Web: Dán nội dung mục "Chi Tiết" hóa đơn vào ô bên dưới để tự động tách sản phẩm.'
      : 'Đang mở đường link hóa đơn...';

  @override
  void initState() {
    super.initState();
    if (kIsWeb) return;
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) {
              setState(() {
                _loading = true;
                _statusText = 'Đang tải trang hóa đơn...';
              });
            }
          },
          onPageFinished: (_) async {
            if (!mounted) return;
            setState(() {
              _loading = false;
              _statusText = 'Đang tìm mục "Chi Tiết" để đọc từng dòng sản phẩm...';
            });
            if (!_autoClickedDetail) {
              _autoClickedDetail = true;
              await _clickChiTietTab();
            }
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.url));
  }

  @override
  void dispose() {
    _webPasteCtrl.dispose();
    super.dispose();
  }

  Future<void> _clickChiTietTab() async {
    const jsClickDetail = r'''
      (function() {
        const candidates = Array.from(document.querySelectorAll('a, button, div, span, li, td'));
        for (const el of candidates) {
          const txt = (el.innerText || el.textContent || '').trim().toLowerCase();
          if (txt === 'chi tiết' || txt === 'chi tiet' || txt.includes('chi tiết hóa đơn') || txt.includes('chi tiet hoa don') || txt === 'detail' || txt === 'details') {
            el.click();
            return 'CLICKED:' + txt;
          }
        }
        return 'NOT_FOUND';
      })();
    ''';

    final ctrl = _controller;
    if (ctrl == null) return;
    try {
      final res = await ctrl.runJavaScriptReturningResult(jsClickDetail);
      if (mounted) {
        setState(() {
          _statusText = res.toString().contains('CLICKED')
              ? 'Đã mở mục "Chi Tiết" — Bấm nút "Lấy dữ liệu" để đưa về Xuất hàng!'
              : 'Trang đã tải xong. Nếu cần hãy chạm "Chi Tiết" rồi bấm "Lấy dữ liệu".';
        });
      }
    } catch (_) {}
  }

  Future<void> _extractNow() async {
    const jsScrape = r'''
      (function() {
        const visibleText = document.body ? document.body.innerText : '';
        let cleanAllText = '';
        if (document.body) {
          const clone = document.body.cloneNode(true);
          clone.querySelectorAll('script, style, noscript, svg, template').forEach(el => el.remove());
          cleanAllText = clone.textContent || '';
        }
        // Extract structured metadata from MM Mega Market e-bill (if present)
        let metaInvoice = '';
        let metaDate = '';
        let metaTime = '';
        try {
          if (typeof data_global === 'object' && data_global !== null) {
            const invKeys = [
              'inv_no', 'invoice_no', 'invoiceNo', 'so_hd_gtgt', 'so_hd_tt',
              'so_hd', 'sohd', 'bill_no', 'billNo', 'receipt_no', 'receiptNo',
              'trans_no', 'transNo', 'order_no', 'doc_no', 'einv_no', 'inv_number'
            ];
            for (const k of invKeys) {
              if (data_global[k] != null && String(data_global[k]).trim() !== '') {
                metaInvoice = String(data_global[k]).trim();
                break;
              }
            }
            // Also scan any key containing 'hd' / 'inv' / 'bill' / 'receipt' (excluding secret/serec/url)
            if (!metaInvoice) {
              for (const k of Object.keys(data_global)) {
                const lk = k.toLowerCase();
                if ((lk.includes('inv') || lk.includes('so_hd') || lk.includes('bill') || lk.includes('receipt') || lk.includes('trans_no')) &&
                    !lk.includes('serec') && !lk.includes('secret') && !lk.includes('url') && !lk.includes('date') && !lk.includes('time') && !lk.includes('type')) {
                  const v = data_global[k];
                  if (typeof v === 'string' || typeof v === 'number') {
                    const sv = String(v).trim();
                    if (sv.length >= 4 && sv.length <= 32) {
                      metaInvoice = sv;
                      break;
                    }
                  }
                }
              }
            }
            metaDate = String(
              data_global.inv_date ||
              data_global.trans_date ||
              data_global.ngay_hd ||
              data_global.bill_date ||
              data_global.date ||
              ''
            ).trim();
            metaTime = String(
              data_global.inv_time ||
              data_global.trans_time ||
              data_global.gio_hd ||
              data_global.bill_time ||
              data_global.time ||
              ''
            ).trim();
          }
          // Check DOM #lb_* elements if still missing
          if (!metaInvoice) {
            const lbIds = ['lb_inv_no', 'lb_so_hd', 'lb_so_hd_gtgt', 'lb_so_hd_tt', 'lb_bill_no', 'lb_trans_no', 'lb_receipt_no'];
            for (const id of lbIds) {
              const el = document.getElementById(id);
              if (el && (el.textContent || '').trim().length >= 4) {
                metaInvoice = el.textContent.trim();
                break;
              }
            }
          }
        } catch (_) {}

        const rows = [];
        document.querySelectorAll('table tr').forEach(tr => {
          const cells = Array.from(tr.querySelectorAll('td, th')).map(c => (c.innerText || '').trim());
          if (cells.length >= 2) rows.push(cells);
        });
        return JSON.stringify({
          text: visibleText,
          cleanAllText: cleanAllText,
          metaInvoice: metaInvoice,
          metaDate: metaDate,
          metaTime: metaTime,
          tableRows: rows
        });
      })();
    ''';

    final ctrl = _controller;
    if (ctrl == null) {
      final rawText = _webPasteCtrl.text.trim();
      if (rawText.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Vui lòng dán nội dung mục "Chi Tiết" hóa đơn trước khi lấy dữ liệu.')),
          );
        }
        return;
      }
      final parsed = InvoiceQrParser.parseWebText(rawText);
      if (mounted) Navigator.pop(context, parsed);
      return;
    }

    try {
      final rawResult = await ctrl.runJavaScriptReturningResult(jsScrape);
      String jsonStr = rawResult.toString();
      if (jsonStr.startsWith('"') && jsonStr.endsWith('"')) {
        jsonStr = jsonDecode(jsonStr) as String;
      }
      final data = jsonDecode(jsonStr) as Map<String, dynamic>;
      final fullText = (data['text'] ?? '').toString();
      final cleanAllText = (data['cleanAllText'] ?? '').toString();
      final metaInvoice = InvoiceQrParser.sanitizeInvoiceNo(
        (data['metaInvoice'] ?? '').toString(),
      );
      final metaDateRaw = (data['metaDate'] ?? '').toString();
      final metaTimeRaw = (data['metaTime'] ?? '').toString();
      final tableRows = (data['tableRows'] as List?) ?? [];

      // Parse items from visible 'Chi Tiết' text, and metadata from clean DOM text (no <script>/<style>!)
      final baseParsed = InvoiceQrParser.parseWebText(
        fullText,
        fallbackInvoice: metaInvoice,
      );
      final metaParsed = InvoiceQrParser.parseWebText(
        '$metaDateRaw $metaTimeRaw\n$cleanAllText',
        fallbackInvoice: metaInvoice,
      );
      final extractedItems = <ParsedReceiptItem>[
        if (baseParsed.items.isNotEmpty)
          ...baseParsed.items
        else
          ...metaParsed.items,
      ];

      // Fallback HTML table parser for non-card e-invoice portals
      if (extractedItems.isEmpty && tableRows.isNotEmpty) {
        for (final row in tableRows) {
          if (row is! List || row.length < 3) continue;
          final cells = row.map((e) => e.toString().trim()).toList();
          final joined = cells.join(' ').toLowerCase();
          if (joined.contains('tên hàng') ||
              joined.contains('mã hàng') ||
              joined.contains('số lượng') ||
              joined.contains('stt')) {
            continue;
          }
          String sku = '';
          String name = '';
          double qty = 0;
          double price = 0;
          for (final c in cells) {
            if (sku.isEmpty &&
                RegExp(r'^[A-Za-z0-9\-]{4,14}$').hasMatch(c) &&
                !RegExp(r'^\d{1,3}$').hasMatch(c)) {
              sku = c;
            } else if (name.isEmpty &&
                c.length >= 4 &&
                RegExp(r'[A-Za-zÀ-ỹ]').hasMatch(c)) {
              name = c;
            } else if (RegExp(r'^[\d,\.]+$').hasMatch(c)) {
              final n = double.tryParse(c.replaceAll(',', '.')) ?? 0;
              final intLike = double.tryParse(c.replaceAll('.', '').replaceAll(',', '')) ?? 0;
              if (n > 0 && n <= 100000 && qty == 0) {
                qty = n;
              } else if (intLike >= 1000 && price == 0) {
                price = intLike;
              }
            }
          }
          if (name.isNotEmpty && qty > 0) {
            extractedItems.add(
              ParsedReceiptItem(
                sku: sku.isEmpty ? 'SP-${extractedItems.length + 1}' : sku,
                name: name,
                quantity: qty,
                unitPrice: price,
              ),
            );
          }
        }
      }

      // Extract fallback invoice code from URL query/path if still empty
      String urlInvoice = '';
      final uri = Uri.tryParse(widget.url);
      if (uri != null) {
        final qp = uri.queryParameters;
        urlInvoice = InvoiceQrParser.sanitizeInvoiceNo(
          qp['sohd'] ??
              qp['invoiceNo'] ??
              qp['inv'] ??
              qp['bill'] ??
              qp['code'] ??
              '',
        );
      }

      final candidateInv = InvoiceQrParser.sanitizeInvoiceNo(
        metaInvoice.isNotEmpty
            ? metaInvoice
            : (baseParsed.invoiceNo.isNotEmpty
                ? baseParsed.invoiceNo
                : (metaParsed.invoiceNo.isNotEmpty
                    ? metaParsed.invoiceNo
                    : urlInvoice)),
      );
      final finalInvoiceNo = candidateInv.isNotEmpty
          ? candidateInv
          : 'HD-QR-${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}';

      final finalTime = InvoiceQrParser.sanitizeTime(
        metaTimeRaw.isNotEmpty
            ? metaTimeRaw
            : (metaParsed.exportTime.isNotEmpty
                ? metaParsed.exportTime
                : baseParsed.exportTime),
        baseParsed.exportTime,
      );

      final finalParsed = ParsedReceiptQr(
        invoiceNo: finalInvoiceNo,
        exportDate: metaParsed.exportDate.isNotEmpty
            ? metaParsed.exportDate
            : baseParsed.exportDate,
        exportTime: finalTime,
        rawContent: widget.url,
        items: extractedItems,
      );

      if (mounted) {
        Navigator.of(context).pop(finalParsed);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không đọc được nội dung trang: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F766E),
        foregroundColor: Colors.white,
        title: const Text('Đọc Chi Tiết Hóa Đơn QR', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
        actions: [
          TextButton.icon(
            onPressed: _extractNow,
            icon: const Icon(Icons.download_done, color: Colors.white),
            label: const Text(
              'Lấy dữ liệu',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: const Color(0xFFEFF6FF),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                if (_loading)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  const Icon(Icons.info_outline, size: 17, color: Color(0xFF1D4ED8)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _statusText,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF1E3A8A)),
                  ),
                ),
                TextButton(
                  onPressed: _clickChiTietTab,
                  child: const Text('Mở Chi Tiết', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                ),
              ],
            ),
          ),
          Expanded(
            child: _controller != null
                ? WebViewWidget(controller: _controller!)
                : Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SelectableText(
                          'Link hóa đơn: ${widget.url}',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0F766E),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Expanded(
                          child: TextField(
                            controller: _webPasteCtrl,
                            maxLines: null,
                            expands: true,
                            textAlignVertical: TextAlignVertical.top,
                            decoration: InputDecoration(
                              hintText: 'Mở link hóa đơn ở tab mới, copy phần "Chi Tiết" và dán vào đây rồi bấm "Lấy dữ liệu"...',
                              filled: true,
                              fillColor: const Color(0xFFF8FAFC),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
