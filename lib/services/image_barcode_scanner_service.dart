import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';
import 'web_platform_bridge_stub.dart'
    if (dart.library.js_interop) 'web_platform_bridge_web.dart' as web_bridge;

/// Picks a QR or Barcode image from the device gallery/files and decodes it
/// on Android, iOS, AND Web!
class ImageBarcodeScannerService {
  static Future<({String? code, String? error, bool cancelled})> pickAndScanImage({
    MobileScannerController? controller,
  }) async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.image);
      if (files.isEmpty) {
        return (code: null, error: null, cancelled: true);
      }
      final picked = files.first;

      if (kIsWeb) {
        final bytes = await picked.readAsBytes();
        if (bytes.isEmpty) {
          return (code: null, error: 'Không đọc được dữ liệu ảnh đã chọn.', cancelled: false);
        }
        final ext = (picked.extension ?? 'png').toLowerCase();
        final mime = ext == 'jpg' || ext == 'jpeg'
            ? 'image/jpeg'
            : ext == 'webp'
                ? 'image/webp'
                : 'image/png';
        final decoded = await web_bridge.webScanImageBytes(bytes, mime);
        if (decoded == null || decoded.trim().isEmpty) {
          return (
            code: null,
            error: 'Không tìm thấy mã QR hoặc Mã vạch rõ nét trong ảnh này.',
            cancelled: false,
          );
        }
        return (code: decoded.trim(), error: null, cancelled: false);
      }

      // Android & iOS: resolve file path (or write picked bytes to temporary file)
      String? filePath = picked.path;
      File? tempFile;
      if (filePath == null || filePath.isEmpty || !await File(filePath).exists()) {
        final bytes = await picked.readAsBytes();
        if (bytes.isEmpty) {
          return (code: null, error: 'Không đọc được ảnh từ bộ nhớ máy.', cancelled: false);
        }
        final dir = await getTemporaryDirectory();
        final ext = (picked.extension ?? 'jpg').toLowerCase();
        tempFile = File('${dir.path}/pos_scan_${DateTime.now().millisecondsSinceEpoch}.$ext');
        await tempFile.writeAsBytes(bytes, flush: true);
        filePath = tempFile.path;
      }

      MobileScannerController? ownedCtrl;
      final activeCtrl = controller ?? (ownedCtrl = MobileScannerController(autoStart: false));
      try {
        final capture = await activeCtrl.analyzeImage(filePath);
        if (capture != null) {
          for (final b in capture.barcodes) {
            final raw = b.rawValue?.trim();
            if (raw != null && raw.isNotEmpty) {
              return (code: raw, error: null, cancelled: false);
            }
          }
        }
        return (
          code: null,
          error: 'Không nhận diện được mã QR hoặc Mã vạch trong ảnh. Hãy chọn ảnh rõ nét hơn.',
          cancelled: false,
        );
      } finally {
        if (ownedCtrl != null) {
          try {
            await ownedCtrl.dispose();
          } catch (_) {}
        }
        if (tempFile != null) {
          try {
            if (await tempFile.exists()) await tempFile.delete();
          } catch (_) {}
        }
      }
    } catch (e) {
      return (code: null, error: 'Lỗi quét mã từ ảnh: $e', cancelled: false);
    }
  }
}
