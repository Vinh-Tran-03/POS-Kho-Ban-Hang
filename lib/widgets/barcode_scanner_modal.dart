import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../services/beep_service.dart';
import '../services/image_barcode_scanner_service.dart';

class BarcodeScannerModal extends StatefulWidget {
  final String title;
  final String hint;

  const BarcodeScannerModal({
    super.key,
    this.title = 'Quét mã vạch / QR Code',
    this.hint = 'Đưa mã vào khung hình hoặc chọn ảnh QR/Barcode từ máy',
  });

  static Future<String?> scan(
    BuildContext context, {
    String title = 'Quét mã vạch / QR Code',
    String hint = 'Đưa mã vào khung hình hoặc chọn ảnh QR/Barcode từ máy',
  }) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => BarcodeScannerModal(title: title, hint: hint),
      ),
    );
  }

  @override
  State<BarcodeScannerModal> createState() => _BarcodeScannerModalState();
}

class _BarcodeScannerModalState extends State<BarcodeScannerModal> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
  );
  bool _handled = false;
  bool _torchOn = false;
  bool _scanningImage = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pickAndScanImage() async {
    if (_scanningImage || _handled) return;
    setState(() => _scanningImage = true);
    try {
      final res = await ImageBarcodeScannerService.pickAndScanImage(controller: _controller);
      if (!mounted) return;
      if (res.cancelled) return;
      if (res.code != null && res.code!.isNotEmpty) {
        _handled = true;
        BeepService.playScanBeep();
        Navigator.of(context).pop(res.code!);
      } else if (res.error != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(res.error!)),
        );
      }
    } finally {
      if (mounted) setState(() => _scanningImage = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        actions: [
          TextButton.icon(
            onPressed: _scanningImage ? null : _pickAndScanImage,
            icon: _scanningImage
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                  )
                : const Icon(Icons.photo_library_rounded, color: Color(0xFF2DD4BF), size: 20),
            label: const Text(
              'Chọn ảnh',
              style: TextStyle(color: Color(0xFF2DD4BF), fontWeight: FontWeight.w800),
            ),
          ),
          IconButton(
            icon: Icon(_torchOn ? Icons.flash_on : Icons.flash_off, color: _torchOn ? Colors.amber : Colors.white),
            onPressed: () {
              _controller.toggleTorch();
              setState(() => _torchOn = !_torchOn);
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: (capture) {
              if (_handled) return;
              for (final barcode in capture.barcodes) {
                final val = barcode.rawValue?.trim();
                if (val != null && val.isNotEmpty) {
                  _handled = true;
                  BeepService.playScanBeep();
                  Navigator.of(context).pop(val);
                  return;
                }
              }
            },
          ),
          Center(
            child: Container(
              width: 260,
              height: 220,
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFF2DD4BF), width: 3),
                borderRadius: BorderRadius.circular(18),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 30,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ElevatedButton.icon(
                  onPressed: _scanningImage ? null : _pickAndScanImage,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0F766E),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                  ),
                  icon: const Icon(Icons.photo_library_rounded, size: 20),
                  label: Text(
                    _scanningImage ? 'Đang quét ảnh...' : 'Chọn ảnh QR / Barcode từ máy',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    widget.hint,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
