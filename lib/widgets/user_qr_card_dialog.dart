import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../models/models.dart';

/// Encodes & decodes staff/admin login QR payloads.
/// Because the payload encodes live (username, password), changing password
/// automatically generates a fresh QR code and invalidates the old QR code!
class UserQrCodec {
  static const String _prefix = 'POSQR1:';

  static String encode(AppUser user) {
    final jsonStr = jsonEncode({'u': user.username, 'p': user.password});
    return '$_prefix${base64UrlEncode(utf8.encode(jsonStr))}';
  }

  static ({String username, String password})? decode(String raw) {
    final s = raw.trim();
    if (!s.startsWith(_prefix)) return null;
    try {
      final b64 = s.substring(_prefix.length);
      final decoded = utf8.decode(base64Url.decode(base64Url.normalize(b64)));
      final map = jsonDecode(decoded);
      if (map is! Map) return null;
      final u = (map['u'] ?? '').toString().trim();
      final p = (map['p'] ?? '').toString();
      if (u.isEmpty || p.isEmpty) return null;
      return (username: u, password: p);
    } catch (_) {
      return null;
    }
  }
}

class UserQrCardDialog {
  static Future<void> show(
    BuildContext context,
    AppUser user, {
    String? headerNote,
  }) {
    final qrData = UserQrCodec.encode(user);
    return showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            const Icon(Icons.qr_code_2, color: Color(0xFF0F766E)),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Mã QR Đăng Nhập',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (headerNote != null && headerNote.isNotEmpty) ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDCFCE7),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    headerNote,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF15803D),
                    ),
                  ),
                ),
              ],
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFCBD5E1), width: 1.5),
                ),
                child: QrImageView(
                  data: qrData,
                  version: QrVersions.auto,
                  size: 210,
                  backgroundColor: Colors.white,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                user.fullName,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                textAlign: TextAlign.center,
              ),
              Text(
                'TK: ${user.username} • ${user.isAdmin ? "Quản lý" : "Nhân viên"}',
                style: const TextStyle(fontSize: 12.5, color: Color(0xFF475569)),
              ),
              const SizedBox(height: 8),
              const Text(
                'Quét mã QR này tại màn hình Đăng nhập để vào hệ thống nhanh. Khi đổi mật khẩu, mã QR sẽ tự động cập nhật lại.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Đóng'),
          ),
          ElevatedButton.icon(
            onPressed: () => _printQrCard(user, qrData),
            icon: const Icon(Icons.print, size: 17),
            label: const Text('In mã QR'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0F766E),
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  static Future<void> _printQrCard(AppUser user, String qrData) async {
    final doc = pw.Document();
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a6,
        margin: const pw.EdgeInsets.all(20),
        build: (pw.Context context) {
          return pw.Center(
            child: pw.Container(
              padding: const pw.EdgeInsets.all(16),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(width: 1.5, color: PdfColors.teal700),
                borderRadius: pw.BorderRadius.circular(12),
              ),
              child: pw.Column(
                mainAxisSize: pw.MainAxisSize.min,
                children: [
                  pw.Text(
                    'THE DANG NHAP POS KHO',
                    style: pw.TextStyle(
                      fontSize: 13,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColors.teal800,
                    ),
                  ),
                  pw.SizedBox(height: 12),
                  pw.BarcodeWidget(
                    barcode: pw.Barcode.qrCode(),
                    data: qrData,
                    width: 160,
                    height: 160,
                  ),
                  pw.SizedBox(height: 12),
                  pw.Text(
                    'TK: ${user.username}',
                    style: pw.TextStyle(
                      fontSize: 14,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    'Quyen: ${user.isAdmin ? "Quan ly" : "Nhan vien"}',
                    style: const pw.TextStyle(fontSize: 11),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    await Printing.layoutPdf(
      name: 'QR_Dang_Nhap_${user.username}.pdf',
      onLayout: (PdfPageFormat format) async => doc.save(),
    );
  }
}
