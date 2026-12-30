import 'package:flutter/services.dart';

class BeepService {
  static const MethodChannel _channel =
      MethodChannel('com.posandroid.pos_flutter/beep');

  /// Plays a crisp native Android scanner "Tít!" beep + haptic vibration
  static Future<void> playScanBeep() async {
    HapticFeedback.mediumImpact();
    try {
      await _channel.invokeMethod('beep');
    } catch (_) {
      SystemSound.play(SystemSoundType.click);
    }
  }
}
