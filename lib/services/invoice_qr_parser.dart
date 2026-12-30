import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/models.dart';
import '../utils/business_logic.dart';

class InvoiceQrParser {
  /// Exact demo receipt matching the user's attached MM Mega Market invoice photo
  static ParsedReceiptQr buildMmMegaMarketDemoReceipt() {
    return const ParsedReceiptQr(
      invoiceNo: '00547063 (ISR07000089048)',
      exportDate: '2026-12-13',
      exportTime: '12:32',
      rawContent:
          'Ngay: 13/12/2026 12:32 | So HD GTGT: 00547063 | So HD TT: ISR07000089048',
      items: [
        ParsedReceiptItem(
          sku: '386205',
          name: 'NTL STING DAU SLEEK320ML*24L',
          quantity: 100,
          unitPrice: 173000,
        ),
        ParsedReceiptItem(
          sku: '409403',
          name: 'TRA OLONG TEA+ 320ML*24CH',
          quantity: 100,
          unitPrice: 112000,
        ),
      ],
    );
  }

  /// Universal parser for Invoice QR Codes (URL, JSON, Pipe-delimited, or Receipt text)
  static Future<ParsedReceiptQr> parse(String rawQr) async {
    final trimmed = rawQr.trim();
    final now = DateTime.now();
    String invoiceNo = '';
    String exportDate = toIsoDate(now);
    String exportTime = toTimeHm(now);
    final items = <ParsedReceiptItem>[];

    // 1. JSON format
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final map = jsonDecode(trimmed) as Map<String, dynamic>;
        invoiceNo = (map['invoice_no'] ??
                map['so_hd'] ??
                map['bill_code'] ??
                map['invoiceNo'] ??
                '')
            .toString();
        final rawDate = (map['date'] ?? map['export_date'] ?? map['ngay'] ?? '').toString();
        if (rawDate.isNotEmpty) exportDate = _normalizeDate(rawDate, exportDate);
        final rawTime = (map['time'] ?? map['export_time'] ?? map['gio'] ?? '').toString();
        if (rawTime.isNotEmpty) exportTime = rawTime;

        final rawItems = map['items'];
        if (rawItems is List) {
          for (final entry in rawItems) {
            if (entry is Map) {
              items.add(
                ParsedReceiptItem(
                  sku: (entry['sku'] ?? entry['code'] ?? entry['ma_hang'] ?? '').toString(),
                  name: (entry['name'] ?? entry['ten_hang'] ?? 'Hàng hóa').toString(),
                  quantity: parseQty((entry['qty'] ?? entry['quantity'] ?? entry['so_luong'] ?? '1').toString()) ?? 1.0,
                  unitPrice: double.tryParse((entry['price'] ?? entry['unit_price'] ?? '0').toString()) ?? 0,
                ),
              );
            }
          }
        }
        return ParsedReceiptQr(
          invoiceNo: invoiceNo.isEmpty ? 'QR-${now.millisecondsSinceEpoch.toString().substring(7)}' : invoiceNo,
          exportDate: exportDate,
          exportTime: exportTime,
          rawContent: trimmed,
          items: items,
        );
      } catch (_) {}
    }

    // 2. HTTP(S) E-Invoice Lookup URL (e.g., MM Mega Market receipt QR)
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        final qp = uri.queryParameters;
        invoiceNo = qp['sohd'] ??
            qp['invoiceNo'] ??
            qp['inv'] ??
            qp['code'] ??
            qp['bill'] ??
            qp['fkey'] ??
            (uri.pathSegments.isNotEmpty ? uri.pathSegments.last : '');
        final dParam = qp['date'] ?? qp['ngay'] ?? '';
        if (dParam.isNotEmpty) exportDate = _normalizeDate(dParam, exportDate);
        final tParam = qp['time'] ?? qp['gio'] ?? '';
        if (tParam.isNotEmpty) exportTime = tParam;

        // Try fetching the e-invoice lookup page/JSON when online
        try {
          final resp = await http.get(uri).timeout(const Duration(seconds: 5));
          if (resp.statusCode == 200 && resp.body.isNotEmpty) {
            final extracted = _parseTextReceipt(resp.body, exportDate, exportTime, invoiceNo);
            if (extracted.items.isNotEmpty || extracted.invoiceNo.isNotEmpty) {
              return ParsedReceiptQr(
                invoiceNo: extracted.invoiceNo.isNotEmpty ? extracted.invoiceNo : invoiceNo,
                exportDate: extracted.exportDate,
                exportTime: extracted.exportTime,
                rawContent: trimmed,
                items: extracted.items,
              );
            }
          }
        } catch (_) {
          // Offline or portal requires auth -> return parsed URL metadata gracefully
        }
      }

      return ParsedReceiptQr(
        invoiceNo: invoiceNo.isEmpty ? 'HD-QR-${now.millisecondsSinceEpoch.toString().substring(8)}' : invoiceNo,
        exportDate: exportDate,
        exportTime: exportTime,
        rawContent: trimmed,
        items: items,
      );
    }

    // 3. Pipe-delimited format (single-line QR payload only):
    //    INVOICE|DD/MM/YYYY|HH:mm|SKU:NAME:QTY;SKU2:NAME2:QTY2
    if (trimmed.contains('|') && !trimmed.contains('\n') && trimmed.length < 600) {
      final parts = trimmed.split('|').map((e) => e.trim()).toList();
      if (parts.isNotEmpty) invoiceNo = sanitizeInvoiceNo(parts[0]);
      if (parts.length > 1) exportDate = _normalizeDate(parts[1], exportDate);
      if (parts.length > 2) exportTime = sanitizeTime(parts[2], exportTime);
      if (parts.length > 3) {
        for (final seg in parts[3].split(';')) {
          final cols = seg.split(':');
          if (cols.length >= 3) {
            items.add(
              ParsedReceiptItem(
                sku: cols[0].trim(),
                name: cols[1].trim(),
                quantity: parseQty(cols[2].trim()) ?? 1.0,
                unitPrice: cols.length > 3 ? (double.tryParse(cols[3].trim()) ?? 0) : 0,
              ),
            );
          }
        }
      }
      return ParsedReceiptQr(
        invoiceNo: invoiceNo,
        exportDate: exportDate,
        exportTime: exportTime,
        rawContent: trimmed,
        items: items,
      );
    }

    // 4. Plain receipt text (MM Mega Market / Vietnamese e-invoice text)
    return _parseTextReceipt(trimmed, exportDate, exportTime, invoiceNo);
  }

  /// Dedicated parser for scraped WebView text (never triggers pipe-delimited QR branch)
  static ParsedReceiptQr parseWebText(
    String cleanText, {
    String fallbackInvoice = '',
    String? fallbackDate,
    String? fallbackTime,
  }) {
    final now = DateTime.now();
    return _parseTextReceipt(
      cleanText,
      fallbackDate ?? toIsoDate(now),
      fallbackTime ?? toTimeHm(now),
      sanitizeInvoiceNo(fallbackInvoice),
    );
  }

  /// Ensures invoice numbers are short, clean, single-line strings (never CSS/JS/HTML)
  static String sanitizeInvoiceNo(String raw) {
    final firstLine = raw
        .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (firstLine.isEmpty) return '';
    // Reject obvious CSS / JS / HTML snippets
    if (firstLine.contains('{') ||
        firstLine.contains('}') ||
        firstLine.contains(';') ||
        firstLine.contains('function(') ||
        firstLine.contains('startsWith(') ||
        firstLine.contains('!important') ||
        firstLine.contains('var ') ||
        firstLine.contains('const ')) {
      return '';
    }
    return firstLine.length > 40 ? firstLine.substring(0, 40).trim() : firstLine;
  }

  /// Ensures export time is strictly HH:mm (or HH:mm:ss)
  static String sanitizeTime(String raw, String fallback) {
    final m = RegExp(r'\b([01]?\d|2[0-3]):([0-5]\d)(?::[0-5]\d)?\b').firstMatch(raw.trim());
    if (m != null) {
      final hh = m.group(1)!.padLeft(2, '0');
      final mm = m.group(2)!;
      return '$hh:$mm';
    }
    return fallback;
  }

  static ParsedReceiptQr _parseTextReceipt(
    String text,
    String fallbackDate,
    String fallbackTime,
    String fallbackInvoice,
  ) {
    String invoiceNo = sanitizeInvoiceNo(fallbackInvoice);
    String exportDate = fallbackDate;
    String exportTime = sanitizeTime(fallbackTime, toTimeHm());
    final items = <ParsedReceiptItem>[];

    // Match Ngay: 13/12/2026 12:32 (prefer explicitly labeled date/time first)
    final labeledDtMatch = RegExp(
      r'(?:Ngày\s*(?:lập|xuất|HĐ|hóa\s*đơn|mua)?|Ngay\s*(?:lap|xuat|HD)?|Date|Thời\s*gian)\s*[:：]?\s*(\d{2}[/\-]\d{2}[/\-]\d{4})(?:\s+(?:lúc\s+)?(\d{1,2}:\d{2})(?::\d{2})?)?',
      caseSensitive: false,
    ).firstMatch(text);
    if (labeledDtMatch != null) {
      exportDate = _normalizeDate(labeledDtMatch.group(1)!, exportDate);
      if (labeledDtMatch.group(2) != null) {
        exportTime = sanitizeTime(labeledDtMatch.group(2)!, exportTime);
      }
    } else {
      final dtMatch = RegExp(
        r'(\d{2}[/\-]\d{2}[/\-]\d{4})\s+(?:lúc\s+)?(\d{1,2}:\d{2})(?::\d{2})?',
        caseSensitive: false,
      ).firstMatch(text);
      if (dtMatch != null) {
        exportDate = _normalizeDate(dtMatch.group(1)!, exportDate);
        exportTime = sanitizeTime(dtMatch.group(2)!, exportTime);
      }
    }
    final tOnly = RegExp(
      r'(?:Giờ|Gio|Time|Lúc)\s*[:：]?\s*([01]?\d|2[0-3]):([0-5]\d)',
      caseSensitive: false,
    ).firstMatch(text);
    if (tOnly != null) {
      exportTime = sanitizeTime('${tOnly.group(1)}:${tOnly.group(2)}', exportTime);
    }

    // Match Số hóa đơn / Số HĐ GTGT / Số HĐ TT / Số biên lai / Số phiếu / Invoice No
    final invPatterns = [
      RegExp(
        r'(?:Số\s*HĐ\s*GTGT|So\s*HD\s*GTGT|Số\s*hóa\s*đơn|So\s*hoa\s*don|Invoice\s*No\.?)\s*[:：#]?\s*([A-Za-z0-9\-/]{4,32})',
        caseSensitive: false,
      ),
      RegExp(
        r'(?:Số\s*HĐ\s*TT|So\s*HD\s*TT|Số\s*HĐ|So\s*HD|Số\s*biên\s*lai|So\s*bien\s*lai|Số\s*phiếu|So\s*phieu|Bill\s*No\.?|Receipt\s*No\.?|Mã\s*HĐ|Ma\s*HD|Số\s*CT)\s*[:：#]?\s*([A-Za-z0-9\-/]{4,32})',
        caseSensitive: false,
      ),
      // MM Mega Market receipt code pattern e.g. ISR07000089048
      RegExp(r'\b(ISR\d{6,16})\b', caseSensitive: false),
    ];
    for (final rx in invPatterns) {
      final m = rx.firstMatch(text);
      if (m != null) {
        final candidate = sanitizeInvoiceNo(m.group(1)!);
        if (candidate.isNotEmpty) {
          invoiceNo = candidate;
          break;
        }
      }
    }

    final lines = text
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    // Pattern A: MM Mega Market Web 'Chi Tiết' cards:
    //   "1/2. 386205-NTL STING DAU SLEEK320ML*24L"
    //   "Đơn giá:173,000 đ    Số lượng:100    T.tiền:17,300,030 đ"
    //   Or kg items: "Đơn giá:45,000 đ    Số lượng:1.5    T.tiền:67,500 đ"
    final mmHeaderRegex = RegExp(
      r'^(?:\d+\s*/\s*\d+\.?\s*)?(\d{4,14})\s*[-–]\s*(.+)$',
    );
    final qtyRegex = RegExp(
      r'(?:Số\s*lượng|So\s*luong|SL|Qty)\s*[:：]\s*([\d,\.]+)',
      caseSensitive: false,
    );
    final priceRegex = RegExp(
      r'(?:Đơn\s*giá|Don\s*gia|Price)\s*[:：]\s*([\d,\.]+)',
      caseSensitive: false,
    );

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      final mmMatch = mmHeaderRegex.firstMatch(line);
      if (mmMatch != null) {
        final sku = mmMatch.group(1)!.trim();
        final name = mmMatch.group(2)!.trim();
        double qty = 1.0;
        double price = 0;

        // Look ahead up to 4 lines for Đơn giá & Số lượng
        for (int j = i + 1; j < lines.length && j <= i + 4; j++) {
          if (mmHeaderRegex.hasMatch(lines[j])) break;
          final qm = qtyRegex.firstMatch(lines[j]);
          if (qm != null) {
            qty = parseQty(qm.group(1)!) ?? qty;
          }
          final pm = priceRegex.firstMatch(lines[j]);
          if (pm != null) {
            final cleanP = pm.group(1)!.replaceAll(',', '').replaceAll('.', '');
            price = double.tryParse(cleanP) ?? price;
          }
        }

        items.add(
          ParsedReceiptItem(
            sku: sku,
            name: name,
            quantity: qty,
            unitPrice: price,
          ),
        );
        continue;
      }

      // Pattern B: Printed receipt lines like "386205 NTL STING DAU SLEEK320ML*24L"
      final prodMatch =
          RegExp(r'^(\d{5,13})\s+([A-Za-z0-9\+\*\-\s/\.]+)$').firstMatch(line);
      if (prodMatch != null) {
        final sku = prodMatch.group(1)!;
        final name = prodMatch.group(2)!.trim();
        double qty = 1.0;
        double price = 0;
        if (i + 1 < lines.length) {
          final nextLine = lines[i + 1];
          final qm = qtyRegex.firstMatch(nextLine);
          final pm = priceRegex.firstMatch(nextLine);
          if (qm != null || pm != null) {
            if (qm != null) {
              qty = parseQty(qm.group(1)!) ?? 1.0;
            }
            if (pm != null) {
              price = double.tryParse(pm.group(1)!.replaceAll(',', '').replaceAll('.', '')) ?? 0;
            }
          } else {
            final nums = RegExp(r'[\d,\.]+')
                .allMatches(nextLine)
                .map((m) => m.group(0)!)
                .toList();
            if (nums.length >= 2) {
              price = double.tryParse(nums[0].replaceAll('.', '').replaceAll(',', '')) ?? 0;
              qty = parseQty(nums[1]) ?? 1.0;
            }
          }
        }
        items.add(
          ParsedReceiptItem(
            sku: sku,
            name: name,
            quantity: qty,
            unitPrice: price,
          ),
        );
      }
    }

    return ParsedReceiptQr(
      invoiceNo: invoiceNo,
      exportDate: exportDate,
      exportTime: exportTime,
      rawContent: text,
      items: items,
    );
  }

  static String _normalizeDate(String raw, String fallback) {
    final s = raw.trim();
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) return s;
    final dm = RegExp(r'^(\d{2})[/\-](\d{2})[/\-](\d{4})$').firstMatch(s);
    if (dm != null) {
      return '${dm.group(3)}-${dm.group(2)}-${dm.group(1)}';
    }
    return fallback;
  }
}
