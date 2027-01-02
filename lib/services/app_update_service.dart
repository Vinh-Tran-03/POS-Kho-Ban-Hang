// =============================================================================
// DỊCH VỤ THÔNG BÁO & CÀI ĐẶT BẢN CẬP NHẬT TRỰC TIẾP TRONG APP (v5.9.0)
// - Tự động kiểm tra bản mới từ Firebase (/pos_app_update.json) & GitHub Releases
// - Android: Tải file .APK kèm thanh tiến trình (%) & mở trình cài đặt trực tiếp trong app
// - Web: Xóa cache Service Worker cũ & nạp ngay bản mới chỉ với 1 chạm
// - iOS: Mở trực tiếp trang cài đặt / GitHub Release mới nhất
// =============================================================================
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../db/database_helper.dart';
import '../utils/business_logic.dart';
import 'web_platform_bridge_stub.dart'
    if (dart.library.js_interop) 'web_platform_bridge_web.dart' as web_bridge;

class AppUpdateInfo {
  final String version;
  final String notes;
  final String androidApkUrl;
  final String iosUrl;
  final String webUrl;
  final String publishedAt;
  final String publishedBy;

  const AppUpdateInfo({
    required this.version,
    required this.notes,
    this.androidApkUrl = '',
    this.iosUrl = '',
    this.webUrl = 'https://vinh-tran-03.github.io/POS-Kho-Ban-Hang/',
    this.publishedAt = '',
    this.publishedBy = '',
  });
}

class AppUpdateService {
  AppUpdateService._();
  static final AppUpdateService instance = AppUpdateService._();

  static const String currentVersion = '5.9.0';
  static const int currentBuildNumber = 37;
  static const String _githubLatestReleaseApi =
      'https://api.github.com/repos/Vinh-Tran-03/POS-Kho-Ban-Hang/releases/latest';
  static const String _globalRegistryUpdateUrl =
      'https://manage-database-stores-default-rtdb.asia-southeast1.firebasedatabase.app/pos_app_update.json';
  static const MethodChannel _updaterChannel =
      MethodChannel('com.posandroid.pos_flutter/updater');

  /// Semantic version comparator: returns > 0 if [remote] is newer than [local].
  static int compareVersions(String remote, String local) {
    List<int> parse(String v) {
      final clean = v.trim().toLowerCase().replaceFirst(RegExp(r'^v'), '').split('+').first;
      return clean
          .split('.')
          .map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
          .toList();
    }

    final a = parse(remote);
    final b = parse(local);
    final len = a.length > b.length ? a.length : b.length;
    for (int i = 0; i < len; i++) {
      final va = i < a.length ? a[i] : 0;
      final vb = i < b.length ? b[i] : 0;
      if (va != vb) return va - vb;
    }
    return 0;
  }

  /// Checks Firebase (/pos_app_update.json) + GitHub Releases for a newer version.
  Future<AppUpdateInfo?> checkForUpdate({bool includeCurrentIfPublished = false}) async {
    AppUpdateInfo? best;

    void consider(AppUpdateInfo? candidate) {
      if (candidate == null || candidate.version.trim().isEmpty) return;
      final cmpLocal = compareVersions(candidate.version, currentVersion);
      if (cmpLocal > 0 || (includeCurrentIfPublished && cmpLocal == 0)) {
        if (best == null || compareVersions(candidate.version, best!.version) > 0) {
          best = candidate;
        }
      }
    }

    // 1. Check active Firebase RTDB `/pos_app_update.json` (Admin-published instant update!)
    try {
      final cfg = await DatabaseHelper.instance.getFirebaseConfig();
      final dbUrl = cfg.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
      if (dbUrl.isNotEmpty) {
        final uri = Uri.parse('$dbUrl/pos_app_update.json');
        final resp = await http.get(uri).timeout(const Duration(seconds: 6));
        if (resp.statusCode == 200 && resp.body.trim() != 'null') {
          final map = jsonDecode(resp.body);
          if (map is Map<String, dynamic>) {
            consider(_fromFirebaseMap(map));
          }
        }
      }
    } catch (_) {}

    // 2. Check Global Cloud Registry `/pos_app_update.json`
    try {
      final resp = await http
          .get(Uri.parse(_globalRegistryUpdateUrl))
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200 && resp.body.trim() != 'null') {
        final map = jsonDecode(resp.body);
        if (map is Map<String, dynamic>) {
          consider(_fromFirebaseMap(map));
        }
      }
    } catch (_) {}

    // 3. Check GitHub Releases latest
    try {
      final resp = await http.get(
        Uri.parse(_githubLatestReleaseApi),
        headers: {'Accept': 'application/vnd.github+json'},
      ).timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final map = jsonDecode(resp.body) as Map<String, dynamic>;
        final tag = (map['tag_name'] ?? '').toString().trim();
        final body = (map['body'] ?? '').toString().trim();
        String apkUrl = '';
        String ipaUrl = '';
        final assets = map['assets'];
        if (assets is List) {
          for (final a in assets) {
            if (a is! Map) continue;
            final name = (a['name'] ?? '').toString().toLowerCase();
            final dl = (a['browser_download_url'] ?? '').toString();
            if (name.endsWith('.apk') && apkUrl.isEmpty) apkUrl = dl;
            if (name.endsWith('.ipa') && ipaUrl.isEmpty) ipaUrl = dl;
          }
        }
        consider(
          AppUpdateInfo(
            version: tag.replaceFirst(RegExp(r'^[vV]'), ''),
            notes: body.isEmpty ? 'Phiên bản mới nhất từ GitHub Releases.' : body,
            androidApkUrl: apkUrl,
            iosUrl: ipaUrl.isNotEmpty
                ? ipaUrl
                : 'https://vinh-tran-03.github.io/POS-Kho-Ban-Hang/install_ios.html',
            webUrl: 'https://vinh-tran-03.github.io/POS-Kho-Ban-Hang/',
            publishedAt: (map['published_at'] ?? '').toString(),
            publishedBy: 'GitHub Releases',
          ),
        );
      }
    } catch (_) {}

    return best;
  }

  AppUpdateInfo _fromFirebaseMap(Map<String, dynamic> m) => AppUpdateInfo(
        version: (m['version'] ?? '').toString().trim(),
        notes: (m['notes'] ?? '').toString().trim(),
        androidApkUrl: (m['androidApkUrl'] ?? '').toString().trim(),
        iosUrl: (m['iosUrl'] ?? '').toString().trim(),
        webUrl: (m['webUrl'] ?? 'https://vinh-tran-03.github.io/POS-Kho-Ban-Hang/').toString().trim(),
        publishedAt: (m['publishedAt'] ?? '').toString().trim(),
        publishedBy: (m['publishedBy'] ?? '').toString().trim(),
      );

  /// Admin publishes a new version announcement to Firebase so ALL devices receive
  /// an in-app update notification & 1-tap direct install button!
  Future<bool> publishUpdateAnnouncement({
    required String version,
    required String notes,
    required String androidApkUrl,
    String iosUrl = 'https://vinh-tran-03.github.io/POS-Kho-Ban-Hang/install_ios.html',
    String webUrl = 'https://vinh-tran-03.github.io/POS-Kho-Ban-Hang/',
    required String publishedBy,
  }) async {
    final payload = jsonEncode({
      'version': version.trim().replaceFirst(RegExp(r'^[vV]'), ''),
      'notes': notes.trim(),
      'androidApkUrl': androidApkUrl.trim(),
      'iosUrl': iosUrl.trim(),
      'webUrl': webUrl.trim(),
      'publishedAt': toIsoDateTime(),
      'publishedBy': publishedBy,
    });

    bool ok = false;
    try {
      final cfg = await DatabaseHelper.instance.getFirebaseConfig();
      final dbUrl = cfg.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
      if (dbUrl.isNotEmpty) {
        final r = await http
            .put(
              Uri.parse('$dbUrl/pos_app_update.json'),
              headers: {'Content-Type': 'application/json'},
              body: payload,
            )
            .timeout(const Duration(seconds: 10));
        if (r.statusCode >= 200 && r.statusCode < 300) ok = true;
      }
    } catch (_) {}

    try {
      final r = await http
          .put(
            Uri.parse(_globalRegistryUpdateUrl),
            headers: {'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 10));
      if (r.statusCode >= 200 && r.statusCode < 300) ok = true;
    } catch (_) {}

    return ok;
  }

  /// Downloads APK directly inside the app with progress callback and launches Android native installer.
  Future<({bool ok, String message})> downloadAndInstallAndroidApk(
    String rawUrl, {
    required void Function(double progress, String statusText) onProgress,
  }) async {
    if (kIsWeb) {
      await web_bridge.webForceUpdate();
      return (ok: true, message: 'Đang tải lại bản Web mới nhất...');
    }
    final url = _normalizeDirectDownloadUrl(rawUrl);
    if (url.isEmpty) {
      return (ok: false, message: 'Chưa có đường link tải file .APK hợp lệ.');
    }

    final client = http.Client();
    try {
      onProgress(0.02, 'Đang kết nối máy chủ tải bản cập nhật...');
      final req = http.Request('GET', Uri.parse(url));
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return (ok: false, message: 'Không tải được file APK (HTTP ${resp.statusCode}).');
      }

      final contentType = (resp.headers['content-type'] ?? '').toLowerCase();
      if (contentType.contains('text/html')) {
        // E.g. Google Drive large-file confirmation page -> open in system browser seamlessly
        await _updaterChannel.invokeMethod('openUrl', {'url': rawUrl});
        return (
          ok: true,
          message: 'Đã mở trình duyệt tải file APK — sau khi tải xong bấm vào file để cài đặt!',
        );
      }

      final totalBytes = resp.contentLength ?? 0;
      final dir = await getTemporaryDirectory();
      final apkFile = File('${dir.path}/pos_update_latest.apk');
      if (await apkFile.exists()) await apkFile.delete();
      final sink = apkFile.openWrite();

      int received = 0;
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (totalBytes > 0) {
          final pct = (received / totalBytes).clamp(0.0, 1.0);
          final mb = (received / (1024 * 1024)).toStringAsFixed(1);
          final totMb = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
          onProgress(pct, 'Đang tải bản mới: $mb / $totMb MB (${(pct * 100).round()}%)');
        } else {
          final mb = (received / (1024 * 1024)).toStringAsFixed(1);
          onProgress(0.5, 'Đang tải bản mới: $mb MB...');
        }
      }
      await sink.flush();
      await sink.close();

      onProgress(1.0, 'Đang mở trình cài đặt Android...');
      await _updaterChannel.invokeMethod('installApk', {'path': apkFile.path});
      return (ok: true, message: 'Đã mở trình cài đặt bản mới trực tiếp!');
    } catch (e) {
      return (ok: false, message: 'Lỗi tải/cài bản cập nhật: $e');
    } finally {
      client.close();
    }
  }

  /// Converts standard Google Drive share link to direct download URL if possible.
  static String _normalizeDirectDownloadUrl(String raw) {
    final trimmed = raw.trim();
    final driveMatch = RegExp(r'drive\.google\.com/file/d/([a-zA-Z0-9_-]+)').firstMatch(trimmed);
    if (driveMatch != null) {
      final id = driveMatch.group(1)!;
      return 'https://drive.usercontent.google.com/download?id=$id&export=download&confirm=t';
    }
    return trimmed;
  }

  /// Shows a sleek in-app Update Dialog with live progress bar and 1-tap direct install!
  static Future<void> showUpdateDialog(
    BuildContext context,
    AppUpdateInfo info,
  ) async {
    bool installing = false;
    double progress = 0;
    String status = '';

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              const CircleAvatar(
                backgroundColor: Color(0xFF0F766E),
                child: Icon(Icons.system_update_rounded, color: Colors.white, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Có bản cập nhật mới v${info.version}',
                      style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w900),
                    ),
                    Text(
                      'Bản hiện tại: v$currentVersion',
                      style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (info.notes.isNotEmpty) ...[
                  const Text(
                    'Nội dung cập nhật:',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: Text(
                      info.notes,
                      style: const TextStyle(fontSize: 12.5, height: 1.4),
                    ),
                  ),
                ],
                if (installing) ...[
                  const SizedBox(height: 14),
                  LinearProgressIndicator(
                    value: progress > 0 ? progress : null,
                    color: const Color(0xFF0F766E),
                    backgroundColor: const Color(0xFFCCFBF1),
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    status,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0F766E),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (!installing)
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Để sau'),
              ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0F766E),
                foregroundColor: Colors.white,
              ),
              onPressed: installing
                  ? null
                  : () async {
                      if (kIsWeb) {
                        setLocal(() {
                          installing = true;
                          status = 'Đang cập nhật & tải lại phiên bản mới nhất...';
                        });
                        await web_bridge.webForceUpdate();
                        return;
                      }
                      if (Platform.isIOS) {
                        final target = info.iosUrl.isNotEmpty ? info.iosUrl : info.webUrl;
                        await _updaterChannel.invokeMethod('openUrl', {'url': target});
                        if (ctx.mounted) Navigator.pop(ctx);
                        return;
                      }
                      setLocal(() {
                        installing = true;
                        progress = 0.05;
                        status = 'Đang chuẩn bị tải bản cập nhật APK...';
                      });
                      final res = await AppUpdateService.instance.downloadAndInstallAndroidApk(
                        info.androidApkUrl,
                        onProgress: (p, txt) {
                          if (ctx.mounted) {
                            setLocal(() {
                              progress = p;
                              status = txt;
                            });
                          }
                        },
                      );
                      if (ctx.mounted) {
                        setLocal(() {
                          installing = false;
                          status = res.message;
                        });
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(
                            backgroundColor:
                                res.ok ? const Color(0xFF0F766E) : Colors.orange.shade800,
                            content: Text(res.message),
                          ),
                        );
                        if (res.ok) Navigator.pop(ctx);
                      }
                    },
              icon: const Icon(Icons.download_for_offline_rounded, size: 18),
              label: Text(
                kIsWeb ? 'Cập nhật Web ngay' : 'Cài đặt bản mới ngay',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
