import 'dart:async';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../services/beep_service.dart';
import '../services/image_barcode_scanner_service.dart';

/// Global sequential camera coordinator so switching tabs/pages or switching between
/// Barcode & QR cameras NEVER causes Android CameraX "camera busy / error" crashes.
class CameraHandover {
  static Future<void> _queue = Future.value();
  static MobileScannerController? _active;

  static Future<void> acquire(MobileScannerController next) {
    _queue = _queue.then((_) async {
      final prev = _active;
      if (prev != null && prev != next) {
        _active = null;
        try {
          await prev.stop();
        } catch (_) {}
        try {
          await prev.dispose();
        } catch (_) {}
        // Give Android CameraX hardware pipeline a brief window to release surface
        await Future.delayed(const Duration(milliseconds: 220));
      }
      _active = next;
      try {
        await next.start();
      } catch (_) {}
    });
    return _queue;
  }

  static Future<void> release(MobileScannerController ctrl) {
    _queue = _queue.then((_) async {
      if (_active == ctrl) {
        _active = null;
      }
      try {
        await ctrl.stop();
      } catch (_) {}
      try {
        await ctrl.dispose();
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 120));
    });
    return _queue;
  }
}

/// Reusable continuous inline camera scanner matching LookupScreen's design:
/// "Quét liên tục" pill, Gallery Image QR/Barcode picker, Flash toggle, Close button,
/// teal reticle + red laser line, and beep sound.
class InlineScannerBox extends StatefulWidget {
  final String label;
  final ValueChanged<String> onCodeDetected;
  final VoidCallback? onClose;
  final double height;

  const InlineScannerBox({
    super.key,
    this.label = 'Quét liên tục',
    required this.onCodeDetected,
    this.onClose,
    this.height = 185,
  });

  @override
  State<InlineScannerBox> createState() => _InlineScannerBoxState();
}

class _InlineScannerBoxState extends State<InlineScannerBox> {
  late final MobileScannerController _ctrl;
  bool _torchOn = false;
  bool _ready = false;
  bool _scanningImage = false;
  String _lastCode = '';
  DateTime _lastTime = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _ctrl = MobileScannerController(
      autoStart: false,
      detectionSpeed: DetectionSpeed.normal,
      facing: CameraFacing.back,
    );
    CameraHandover.acquire(_ctrl).then((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    CameraHandover.release(_ctrl);
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    for (final b in capture.barcodes) {
      final raw = b.rawValue?.trim();
      if (raw == null || raw.isEmpty) continue;
      final now = DateTime.now();
      if (raw == _lastCode && now.difference(_lastTime).inMilliseconds < 1800) {
        return;
      }
      _lastCode = raw;
      _lastTime = now;
      BeepService.playScanBeep();
      widget.onCodeDetected(raw);
      return;
    }
  }

  Future<void> _pickAndScanImage() async {
    if (_scanningImage) return;
    setState(() => _scanningImage = true);
    try {
      final res = await ImageBarcodeScannerService.pickAndScanImage(controller: _ctrl);
      if (!mounted) return;
      if (res.cancelled) return;
      if (res.code != null && res.code!.isNotEmpty) {
        _lastCode = res.code!;
        _lastTime = DateTime.now();
        BeepService.playScanBeep();
        widget.onCodeDetected(res.code!);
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
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Container(
        height: widget.height,
        width: double.infinity,
        color: const Color(0xFF0F172A),
        child: Stack(
          fit: StackFit.expand,
          children: [
            MobileScanner(
              controller: _ctrl,
              onDetect: _onDetect,
              errorBuilder: (context, error) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.videocam_off, color: Colors.white70, size: 28),
                    const SizedBox(height: 6),
                    const Text(
                      'Không mở được camera — có thể dùng nút "Chọn ảnh" góc dưới',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70, fontSize: 11.5),
                    ),
                    const SizedBox(height: 4),
                    TextButton(
                      onPressed: () => CameraHandover.acquire(_ctrl),
                      child: const Text(
                        'Thử lại camera',
                        style: TextStyle(color: Color(0xFF2DD4BF), fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!_ready)
              const Center(
                child: CircularProgressIndicator(color: Color(0xFF2DD4BF), strokeWidth: 2.5),
              ),
            // Top-left "Quét liên tục" pill
            Positioned(
              top: 10,
              left: 10,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A).withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircleAvatar(radius: 4, backgroundColor: Color(0xFF22C55E)),
                    const SizedBox(width: 6),
                    Text(
                      widget.label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // Top-right Flash & optional Close buttons
            Positioned(
              top: 8,
              right: 10,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    onTap: () {
                      _ctrl.toggleTorch();
                      setState(() => _torchOn = !_torchOn);
                    },
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A).withValues(alpha: 0.78),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _torchOn ? Icons.flash_on : Icons.flash_off,
                        color: _torchOn ? Colors.amber : Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                  if (widget.onClose != null) ...[
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: widget.onClose,
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A).withValues(alpha: 0.78),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.close, color: Colors.white, size: 18),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // Bottom-right "Chọn ảnh QR/Barcode" pill button (works on Android, iOS & Web!)
            Positioned(
              bottom: 8,
              right: 10,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: _scanningImage ? null : _pickAndScanImage,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F766E).withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.45)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_scanningImage)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        else
                          const Icon(Icons.photo_library_rounded, color: Colors.white, size: 15),
                        const SizedBox(width: 5),
                        Text(
                          _scanningImage ? 'Đang quét ảnh...' : 'Chọn ảnh',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Center teal reticle + red laser line
            Center(
              child: SizedBox(
                width: 220,
                height: 88,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: const Color(0xFF2DD4BF), width: 2.5),
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    Container(
                      height: 2,
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                      color: const Color(0xFFEF4444),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
