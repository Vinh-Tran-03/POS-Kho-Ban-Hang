import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/models.dart';
import '../services/biometric_auth_service.dart';
import '../services/firebase_realtime_sync.dart';
import '../widgets/inline_scanner_box.dart';
import '../widgets/user_qr_card_dialog.dart';

class LoginScreen extends StatefulWidget {
  final void Function(AppUser user) onLoggedIn;

  const LoginScreen({super.key, required this.onLoggedIn});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool _obscure = true;
  bool _loading = false;
  bool _qrCameraActive = false;
  bool _biometricSupported = false;
  bool _rememberBiometric = false;
  SavedBiometricAccount? _savedBiometric;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Pre-sync accounts from Firebase as soon as the Login screen opens
    FirebaseRealtimeSync.instance.pullIfRemoteChanged(force: true);
    _loadBiometricState();
  }

  Future<void> _loadBiometricState() async {
    final supported = await BiometricAuthService.instance.isBiometricSupported();
    final saved = await BiometricAuthService.instance.getSavedAccount();
    if (!mounted) return;
    setState(() {
      _biometricSupported = supported;
      _savedBiometric = saved;
      if (saved != null && _userCtrl.text.isEmpty) {
        _userCtrl.text = saved.username;
      }
    });
  }

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit({bool skipBiometricEnroll = false}) async {
    if (_userCtrl.text.trim().isEmpty || _passCtrl.text.isEmpty) {
      setState(() => _error = 'Vui lòng nhập đầy đủ tài khoản và mật khẩu.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // Always pull latest accounts/passwords/locks from Firebase first (max 6s timeout)
      await FirebaseRealtimeSync.instance.pullIfRemoteChanged(force: true);
      final user = await DatabaseHelper.instance.login(
        _userCtrl.text,
        _passCtrl.text,
      );
      if (user == null) {
        setState(() => _error = 'Sai tên đăng nhập hoặc mật khẩu.');
        return;
      }
      if (user.isLocked) {
        setState(
          () => _error = 'Tài khoản này đã bị Quản trị viên khóa. Không thể đăng nhập!',
        );
        return;
      }
      if (!skipBiometricEnroll && _rememberBiometric && _biometricSupported) {
        final enrollRes = await BiometricAuthService.instance.enrollForAccount(
          username: user.username,
          password: _passCtrl.text,
          fullName: user.fullName,
        );
        if (mounted && !enrollRes.ok) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(enrollRes.message)),
          );
        }
      }
      widget.onLoggedIn(user);
    } catch (e) {
      setState(() => _error = 'Lỗi đăng nhập: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loginWithBiometrics() async {
    if (_loading) return;
    setState(() => _error = null);

    // If user hasn't linked fingerprint yet, but typed credentials, enroll & login directly!
    if (_savedBiometric == null) {
      if (_userCtrl.text.trim().isNotEmpty && _passCtrl.text.isNotEmpty) {
        setState(() => _rememberBiometric = true);
        await _submit();
        return;
      }
      setState(() {
        _error = kIsWeb
            ? 'Chưa liên kết vân tay trên trình duyệt này. Hãy nhập Tài khoản + Mật khẩu, tick "Lưu vân tay cho lần sau" rồi nhấn Đăng nhập.'
            : 'Chưa liên kết vân tay trên máy này. Hãy nhập Tài khoản + Mật khẩu, tick "Lưu vân tay cho lần sau" rồi nhấn Đăng nhập.';
      });
      return;
    }

    setState(() => _loading = true);
    try {
      final res = await BiometricAuthService.instance.authenticateAndLoadAccount();
      if (!res.ok || res.account == null) {
        if (mounted) setState(() => _error = res.message);
        return;
      }
      _userCtrl.text = res.account!.username;
      _passCtrl.text = res.account!.password;
      if (mounted) setState(() => _loading = false);
      await _submit(skipBiometricEnroll: true);
    } catch (e) {
      if (mounted) setState(() => _error = 'Lỗi xác thực vân tay: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toggleQrCamera() {
    final next = !_qrCameraActive;
    setState(() {
      _qrCameraActive = next;
      _error = null;
    });
    if (next && _scrollCtrl.hasClients) {
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> _onQrScanned(String raw) async {
    if (!mounted || _loading) return;
    setState(() => _qrCameraActive = false);
    final creds = UserQrCodec.decode(raw);
    if (creds == null) {
      setState(() => _error = 'Mã QR không hợp lệ hoặc không phải thẻ đăng nhập của hệ thống.');
      return;
    }
    _userCtrl.text = creds.username;
    _passCtrl.text = creds.password;
    await _submit();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFF0B132B),
              Color(0xFF0F4C5C),
              Color(0xFF0F766E),
              Color(0xFF14B8A6),
            ],
          ),
        ),
        child: Stack(
          children: [
            // Decorative vibrant orbs
            Positioned(
              top: -70,
              right: -50,
              child: Container(
                width: 220,
                height: 220,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.08),
                ),
              ),
            ),
            Positioned(
              bottom: -90,
              left: -60,
              child: Container(
                width: 260,
                height: 260,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF5EEAD4).withValues(alpha: 0.12),
                ),
              ),
            ),
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 520),
                    curve: Curves.easeOutCubic,
                    builder: (context, value, child) => Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(0, (1 - value) * 24),
                        child: child,
                      ),
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 400),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Always keep Logo & Brand Title cleanly visible at the top!
                          if (_qrCameraActive) ...[
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    gradient: const LinearGradient(
                                      colors: [Color(0xFF2DD4BF), Color(0xFF0F766E)],
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                    ),
                                    border: Border.all(
                                      color: Colors.white.withValues(alpha: 0.55),
                                      width: 2,
                                    ),
                                  ),
                                  child: const Icon(
                                    Icons.inventory_2_rounded,
                                    size: 22,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                const Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'POS KHO & BÁN HÀNG',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w900,
                                        color: Colors.white,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                    Text(
                                      'Quét thẻ QR nhân viên để đăng nhập nhanh',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: Color(0xFFCCFBF1),
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            // Compact inline camera box (same sleek style as Lookup screen)
                            ClipRRect(
                              borderRadius: BorderRadius.circular(18),
                              child: InlineScannerBox(
                                label: 'Quét mã QR Đăng nhập',
                                height: 175,
                                onCodeDetected: _onQrScanned,
                                onClose: () => setState(() => _qrCameraActive = false),
                              ),
                            ),
                            const SizedBox(height: 14),
                          ] else ...[
                            // Floating Brand Badge
                            Container(
                              width: 82,
                              height: 82,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: const LinearGradient(
                                  colors: [Color(0xFF2DD4BF), Color(0xFF0F766E)],
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.28),
                                    blurRadius: 20,
                                    offset: const Offset(0, 8),
                                  ),
                                ],
                                border: Border.all(color: Colors.white.withValues(alpha: 0.5), width: 2.5),
                              ),
                              child: const Icon(
                                Icons.inventory_2_rounded,
                                size: 40,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 16),
                            const Text(
                              'POS KHO & BÁN HÀNG',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                letterSpacing: 0.8,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Quản lý đa kho thông minh • Đồng bộ thời gian thực',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.white.withValues(alpha: 0.86),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 26),
                          ],

                          // Login Card
                          Container(
                            padding: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.96),
                              borderRadius: BorderRadius.circular(26),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.22),
                                  blurRadius: 28,
                                  offset: const Offset(0, 14),
                                ),
                              ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const Text(
                                  'Chào mừng trở lại',
                                  style: TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFF0F172A),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Nhập tài khoản để bắt đầu ca làm việc',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Color(0xFF64748B),
                                  ),
                                ),
                                const SizedBox(height: 20),
                                TextField(
                                  controller: _userCtrl,
                                  textInputAction: TextInputAction.next,
                                  decoration: InputDecoration(
                                    labelText: 'Tên đăng nhập',
                                    prefixIcon: const Icon(Icons.person_rounded, color: Color(0xFF0F766E)),
                                    filled: true,
                                    fillColor: const Color(0xFFF8FAFC),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 14),
                                TextField(
                                  controller: _passCtrl,
                                  obscureText: _obscure,
                                  onSubmitted: (_) => _submit(),
                                  decoration: InputDecoration(
                                    labelText: 'Mật khẩu',
                                    prefixIcon: const Icon(Icons.lock_rounded, color: Color(0xFF0F766E)),
                                    suffixIcon: IconButton(
                                      icon: Icon(
                                        _obscure
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined,
                                        color: const Color(0xFF64748B),
                                      ),
                                      onPressed: () =>
                                          setState(() => _obscure = !_obscure),
                                    ),
                                    filled: true,
                                    fillColor: const Color(0xFFF8FAFC),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    SizedBox(
                                      height: 28,
                                      width: 28,
                                      child: Checkbox(
                                        value: _rememberBiometric,
                                        activeColor: const Color(0xFF0F766E),
                                        onChanged: _loading
                                            ? null
                                            : (v) => setState(() => _rememberBiometric = v ?? false),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: _loading
                                            ? null
                                            : () => setState(() => _rememberBiometric = !_rememberBiometric),
                                        child: Text(
                                          kIsWeb
                                              ? 'Lưu vân tay / Face ID trên trình duyệt (WebAuthn)'
                                              : 'Lưu vân tay / Face ID cho lần đăng nhập sau',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: Color(0xFF334155),
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (_savedBiometric != null)
                                      TextButton(
                                        style: TextButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(horizontal: 6),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        onPressed: () async {
                                          await BiometricAuthService.instance.clearSavedAccount();
                                          await _loadBiometricState();
                                        },
                                        child: const Text(
                                          'Hủy vân tay',
                                          style: TextStyle(fontSize: 11.5, color: Color(0xFFDC2626)),
                                        ),
                                      ),
                                  ],
                                ),
                                if (_error != null) ...[
                                  const SizedBox(height: 12),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFEE2E2),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: const Color(0xFFFCA5A5)),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(Icons.error_outline, color: Color(0xFFB91C1C), size: 18),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _error!,
                                            style: const TextStyle(
                                              color: Color(0xFFB91C1C),
                                              fontWeight: FontWeight.w700,
                                              fontSize: 12.5,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 18),
                                Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(14),
                                    gradient: const LinearGradient(
                                      colors: [Color(0xFF0F766E), Color(0xFF0D9488)],
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: const Color(0xFF0F766E).withValues(alpha: 0.35),
                                        blurRadius: 12,
                                        offset: const Offset(0, 6),
                                      ),
                                    ],
                                  ),
                                  child: ElevatedButton(
                                    onPressed: _loading ? null : _submit,
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.transparent,
                                      shadowColor: Colors.transparent,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(vertical: 15),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                    ),
                                    child: _loading
                                        ? const SizedBox(
                                            height: 20,
                                            width: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2.5,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Row(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Text(
                                                'ĐĂNG NHẬP HỆ THỐNG',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: 15,
                                                  letterSpacing: 0.4,
                                                ),
                                              ),
                                              SizedBox(width: 8),
                                              Icon(Icons.arrow_forward_rounded, size: 19),
                                            ],
                                          ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton.icon(
                                  onPressed: _loading ? null : _loginWithBiometrics,
                                  icon: const Icon(Icons.fingerprint_rounded, size: 22),
                                  label: Text(
                                    _savedBiometric != null
                                        ? 'ĐĂNG NHẬP VÂN TAY (${_savedBiometric!.username})'
                                        : (kIsWeb
                                            ? 'ĐĂNG NHẬP BẰNG VÂN TAY (WEB)'
                                            : 'ĐĂNG NHẬP BẰNG VÂN TAY / FACE ID'),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13,
                                    ),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xFF1D4ED8),
                                    backgroundColor: const Color(0xFFEFF6FF),
                                    side: const BorderSide(
                                      color: Color(0xFF2563EB),
                                      width: 1.5,
                                    ),
                                    padding: const EdgeInsets.symmetric(vertical: 13),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton.icon(
                                  onPressed: _loading ? null : _toggleQrCamera,
                                  icon: Icon(
                                    _qrCameraActive ? Icons.videocam_off : Icons.qr_code_scanner,
                                    size: 20,
                                  ),
                                  label: Text(
                                    _qrCameraActive
                                        ? 'TẮT CAMERA QUÉT QR'
                                        : 'ĐĂNG NHẬP BẰNG MÃ QR',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: _qrCameraActive
                                        ? const Color(0xFFDC2626)
                                        : const Color(0xFF0F766E),
                                    side: BorderSide(
                                      color: _qrCameraActive
                                          ? const Color(0xFFDC2626)
                                          : const Color(0xFF0F766E),
                                      width: 1.5,
                                    ),
                                    padding: const EdgeInsets.symmetric(vertical: 13),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
