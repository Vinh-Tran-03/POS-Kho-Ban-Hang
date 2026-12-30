import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:local_auth/local_auth.dart';
import '../db/database_helper.dart';
import 'web_platform_bridge_stub.dart'
    if (dart.library.js_interop) 'web_platform_bridge_web.dart' as web_bridge;

class SavedBiometricAccount {
  final String username;
  final String password;
  final String fullName;
  final String webAuthnCredentialId;

  const SavedBiometricAccount({
    required this.username,
    required this.password,
    required this.fullName,
    this.webAuthnCredentialId = '',
  });
}

/// Cross-platform Biometric Authentication Service:
/// - Android: BiometricPrompt (Fingerprint / Face) via `local_auth`
/// - iOS 15+: Touch ID / Face ID via `local_auth`
/// - Web (Chrome/Edge/Safari): WebAuthn Platform Authenticator (Touch ID / Face ID /
///   Android Fingerprint / Windows Hello) via `navigator.credentials`
class BiometricAuthService {
  BiometricAuthService._();
  static final BiometricAuthService instance = BiometricAuthService._();

  static const _kSettingKey = 'pos_biometric_account_v1';
  final LocalAuthentication _localAuth = LocalAuthentication();

  Future<bool> isBiometricSupported() async {
    if (kIsWeb) {
      return await web_bridge.webAuthnIsAvailable();
    }
    try {
      final canCheck = await _localAuth.canCheckBiometrics;
      final supported = await _localAuth.isDeviceSupported();
      return canCheck || supported;
    } catch (_) {
      return false;
    }
  }

  Future<SavedBiometricAccount?> getSavedAccount() async {
    String? raw;
    if (kIsWeb) {
      raw = web_bridge.webStorageGet(_kSettingKey);
    }
    if (raw == null || raw.isEmpty) {
      try {
        final db = await DatabaseHelper.instance.database;
        final rows = await db.query(
          'app_settings',
          where: 'key = ?',
          whereArgs: [_kSettingKey],
          limit: 1,
        );
        if (rows.isNotEmpty) {
          raw = (rows.first['value'] as String?) ?? '';
        }
      } catch (_) {}
    }
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(utf8.decode(base64Decode(raw))) as Map<String, dynamic>;
      final u = (map['u'] ?? '').toString().trim();
      final p = (map['p'] ?? '').toString();
      final f = (map['f'] ?? u).toString();
      final c = (map['c'] ?? '').toString();
      if (u.isEmpty || p.isEmpty) return null;
      return SavedBiometricAccount(
        username: u,
        password: p,
        fullName: f,
        webAuthnCredentialId: c,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _persistAccount(SavedBiometricAccount acct) async {
    final encoded = base64Encode(
      utf8.encode(
        jsonEncode({
          'u': acct.username,
          'p': acct.password,
          'f': acct.fullName,
          'c': acct.webAuthnCredentialId,
        }),
      ),
    );
    if (kIsWeb) {
      web_bridge.webStorageSet(_kSettingKey, encoded);
    }
    try {
      final db = await DatabaseHelper.instance.database;
      await db.rawInsert(
        'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)',
        [_kSettingKey, encoded],
      );
    } catch (_) {}
  }

  Future<void> clearSavedAccount() async {
    if (kIsWeb) {
      web_bridge.webStorageRemove(_kSettingKey);
    }
    try {
      final db = await DatabaseHelper.instance.database;
      await db.delete('app_settings', where: 'key = ?', whereArgs: [_kSettingKey]);
    } catch (_) {}
  }

  /// Enrolls fingerprint / Face ID / WebAuthn for the given verified account.
  /// Returns `(ok, message)`.
  Future<({bool ok, String message})> enrollForAccount({
    required String username,
    required String password,
    required String fullName,
  }) async {
    final supported = await isBiometricSupported();
    if (!supported) {
      return (
        ok: false,
        message: kIsWeb
            ? 'Trình duyệt hiện tại chưa hỗ trợ vân tay/WebAuthn (cần mở qua HTTPS hoặc localhost trên thiết bị có vân tay/Face ID/Windows Hello).'
            : 'Thiết bị chưa bật hoặc chưa hỗ trợ đăng nhập bằng vân tay / Face ID.',
      );
    }

    if (kIsWeb) {
      final credId = await web_bridge.webAuthnRegister(username);
      if (credId == null || credId.isEmpty) {
        return (
          ok: false,
          message: 'Đã hủy hoặc không xác thực được vân tay trên trình duyệt.',
        );
      }
      await _persistAccount(
        SavedBiometricAccount(
          username: username,
          password: password,
          fullName: fullName,
          webAuthnCredentialId: credId,
        ),
      );
      return (
        ok: true,
        message: 'Đã kích hoạt đăng nhập bằng vân tay (WebAuthn) cho $fullName!',
      );
    }

    try {
      final verified = await _localAuth.authenticate(
        localizedReason: 'Quét vân tay / Face ID để kích hoạt đăng nhập nhanh cho $fullName',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
      if (!verified) {
        return (ok: false, message: 'Xác thực vân tay bị hủy.');
      }
      await _persistAccount(
        SavedBiometricAccount(
          username: username,
          password: password,
          fullName: fullName,
        ),
      );
      return (
        ok: true,
        message: 'Đã kích hoạt đăng nhập bằng vân tay / Face ID cho $fullName!',
      );
    } catch (e) {
      return (ok: false, message: 'Lỗi kích hoạt vân tay: $e');
    }
  }

  /// Authenticates via Fingerprint / Face ID / WebAuthn and returns the saved credentials if verified.
  Future<({bool ok, SavedBiometricAccount? account, String message})> authenticateAndLoadAccount() async {
    final saved = await getSavedAccount();
    if (saved == null) {
      return (
        ok: false,
        account: null,
        message: 'Chưa liên kết tài khoản vân tay. Hãy đăng nhập 1 lần và bật "Lưu đăng nhập bằng vân tay".',
      );
    }

    final supported = await isBiometricSupported();
    if (!supported) {
      return (
        ok: false,
        account: null,
        message: kIsWeb
            ? 'Trình duyệt không hỗ trợ WebAuthn vân tay trên kết nối này (cần HTTPS hoặc localhost).'
            : 'Thiết bị không hỗ trợ cảm biến vân tay / Face ID.',
      );
    }

    if (kIsWeb) {
      final ok = await web_bridge.webAuthnVerify(saved.webAuthnCredentialId);
      if (!ok) {
        return (
          ok: false,
          account: null,
          message: 'Xác thực vân tay trên trình duyệt không thành công hoặc đã hủy.',
        );
      }
      return (ok: true, account: saved, message: 'Xác thực vân tay thành công!');
    }

    try {
      final ok = await _localAuth.authenticate(
        localizedReason: 'Xác thực vân tay / Face ID để đăng nhập (${saved.fullName})',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
      if (!ok) {
        return (ok: false, account: null, message: 'Đã hủy xác thực vân tay.');
      }
      return (ok: true, account: saved, message: 'Xác thực vân tay thành công!');
    } catch (e) {
      return (ok: false, account: null, message: 'Lỗi xác thực vân tay: $e');
    }
  }
}
