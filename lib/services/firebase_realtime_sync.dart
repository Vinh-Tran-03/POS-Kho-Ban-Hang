// =============================================================================
// ĐỒNG BỘ FIREBASE THỜI GIAN THỰC (lib/services/firebase_realtime_sync.dart)
// - Hỗ trợ cả Firebase Realtime Database (RTDB) và Cloud Firestore.
// - Đồng bộ 3 lớp chuỗi kết nối: Cloud Config Registry SSE (~200ms) + Redirect DB cũ + WiFi LAN.
// - Đồng bộ riêng file danh mục siêu nhẹ `.tsv.gz` (/pos_catalog_files/<storeId>) không làm nặng DB chính.
// =============================================================================
import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show ValueNotifier, compute, kIsWeb;
import 'package:flutter/services.dart' show EventChannel;
import 'package:http/http.dart' as http;
import '../db/database_helper.dart';
import '../utils/business_logic.dart';
import 'lan_config_sync.dart';
import 'master_catalog_service.dart';
import 'notification_service.dart';

String _encodeJsonInIsolate(Map<String, dynamic> data) => jsonEncode(data);

dynamic _decodeJsonInIsolate(String body) => jsonDecode(body);

/// Clean default config (v5.2.0): ZERO hardcoded operational DB credentials.
/// Admin connects via `.json` file; the lightweight Cloud Config Registry pointer
/// broadcasts the active DB connection to ALL devices on ANY WiFi/4G in < 1s!
class DefaultFirebaseConfig {
  static const String apiKey = '';
  static const String authDomain = '';
  static const String databaseUrl = '';
  static const String projectId = '';
  static const String storageBucket = '';
  static const String messagingSenderId = '';
  static const String appId = '';
  static const String storeId = 'STORES_001';

  /// Global Cloud Config Registry node (~200 bytes) used ONLY to broadcast Admin's
  /// active Firebase `.json` connection to all child devices across any WiFi/4G network.
  static const String configRegistryUrl =
      'https://manage-database-stores-default-rtdb.asia-southeast1.firebasedatabase.app/pos_config_registry';
}

class FirebaseSyncConfig {
  final bool enabled;
  final String databaseUrl;
  final String projectId;
  final String apiKey;
  final String storeId;
  final String deviceId;
  final String lastSyncedAt;
  final bool preferFirestore;

  const FirebaseSyncConfig({
    required this.enabled,
    this.databaseUrl = '',
    required this.projectId,
    required this.apiKey,
    required this.storeId,
    required this.deviceId,
    required this.lastSyncedAt,
    this.preferFirestore = false,
  });

  bool get isConfigured =>
      (databaseUrl.trim().isNotEmpty || projectId.trim().isNotEmpty) &&
      storeId.trim().isNotEmpty;

  bool get useFirestorePrimary =>
      (preferFirestore || databaseUrl.trim().isEmpty) &&
      projectId.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'databaseUrl': databaseUrl,
        'projectId': projectId,
        'apiKey': apiKey,
        'storeId': storeId,
        'deviceId': deviceId,
        'lastSyncedAt': lastSyncedAt,
        'preferFirestore': preferFirestore,
      };

  factory FirebaseSyncConfig.fromJson(Map<String, dynamic> map) =>
      FirebaseSyncConfig(
        enabled: map['enabled'] == true,
        databaseUrl: (map['databaseUrl'] ?? '').toString(),
        projectId: (map['projectId'] ?? '').toString(),
        apiKey: (map['apiKey'] ?? '').toString(),
        storeId: (map['storeId'] ?? DefaultFirebaseConfig.storeId).toString(),
        deviceId: (map['deviceId'] ?? '').toString(),
        lastSyncedAt: (map['lastSyncedAt'] ?? '').toString(),
        preferFirestore: map['preferFirestore'] == true,
      );
}

/// Rock-solid, universal-WiFi Firebase RTDB + Firestore sync engine (v5.2.0):
/// - Layer 1: Global Cloud Config Registry SSE (~200ms) -> auto-updates ALL devices on ANY WiFi/4G (even fresh installs!)
/// - Layer 2: Cloud `_redirectConfig` on old RTDB & Firestore
/// - Layer 3: Hardened WiFi LAN Auto-Discovery (`LanConfigSync` + Android MulticastLock)
class FirebaseRealtimeSync {
  FirebaseRealtimeSync._();
  static final FirebaseRealtimeSync instance = FirebaseRealtimeSync._();

  static const EventChannel _networkChannel =
      EventChannel('com.posandroid.pos_flutter/network');

  http.Client _pushClient = http.Client();
  http.Client _pullClient = http.Client();
  final ValueNotifier<String> statusText =
      ValueNotifier<String>('Đang tìm cấu hình đồng bộ...');
  final ValueNotifier<bool> remoteSyncPaused = ValueNotifier<bool>(false);

  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  Timer? _registryReconnectTimer;
  Timer? _networkDebounceTimer;
  io.HttpClient? _sseHttpClient;
  StreamSubscription<String>? _sseSub;
  io.HttpClient? _registrySseClient;
  StreamSubscription<String>? _registrySseSub;
  StreamSubscription<dynamic>? _networkSub;
  String _lastRegistryUpdatedAt = '';
  String _lastMasterCatalogStamp = '';
  bool _pullingMasterCatalog = false;

  bool _running = false;
  bool _pushing = false;
  bool _pulling = false;
  bool _sseConnected = false;
  bool _initialPullDone = false;
  int _localWriteDepth = 0;
  int _heartbeatTicks = 0;
  int _reconnectDelayMs = 2000;
  int _pushFailCount = 0;
  DateTime _nextPushRetryAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _pendingPush = false;
  bool _hasUnsyncedLocalChanges = false;
  String _lastRemoteStamp = '';
  DateTime _lastSseActivity = DateTime.now();
  FirebaseSyncConfig? _cachedConfig;
  VoidCallback? _onRemoteChange;

  void _recyclePushClient() {
    try {
      _pushClient.close();
    } catch (_) {}
    _pushClient = http.Client();
  }

  void _recyclePullClient() {
    try {
      _pullClient.close();
    } catch (_) {}
    _pullClient = http.Client();
  }

  void _recycleAllHttpClients() {
    _recyclePushClient();
    _recyclePullClient();
  }

  void beginLocalWrite() {
    _localWriteDepth++;
  }

  void endLocalWrite() {
    if (_localWriteDepth > 0) _localWriteDepth--;
  }

  void invalidateConfigCache() {
    _cachedConfig = null;
    _lastRemoteStamp = '';
    _pushFailCount = 0;
    _nextPushRetryAt = DateTime.fromMillisecondsSinceEpoch(0);
  }

  Future<FirebaseSyncConfig> _getConfig() async {
    _cachedConfig ??= await DatabaseHelper.instance.getFirebaseConfig();
    return _cachedConfig!;
  }

  Uri _registryUri(String storeId) {
    final s = Uri.encodeComponent(
      storeId.trim().isEmpty ? DefaultFirebaseConfig.storeId : storeId.trim(),
    );
    return Uri.parse('${DefaultFirebaseConfig.configRegistryUrl}/$s.json');
  }

  /// Admin publishes the active `.json` Firebase connection to the Global Cloud Config Registry
  /// so EVERY child device (on ANY WiFi/4G, even freshly installed or previously offline!)
  /// automatically receives and switches to the exact new DB in < 1 second!
  Future<bool> publishToCloudConfigRegistry(
    FirebaseSyncConfig cfg, {
    required String updatedBy,
  }) async {
    if (!cfg.isConfigured) return false;
    final nowStr =
        '${toIsoDateTime()}.${DateTime.now().millisecond.toString().padLeft(3, '0')}';
    _lastRegistryUpdatedAt = nowStr;
    final payload = jsonEncode({
      'databaseUrl': cfg.databaseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
      'projectId': cfg.projectId.trim(),
      'apiKey': cfg.apiKey.trim(),
      'storeId': cfg.storeId.trim().isEmpty
          ? DefaultFirebaseConfig.storeId
          : cfg.storeId.trim(),
      'preferFirestore': cfg.preferFirestore,
      'updatedAt': nowStr,
      'updatedBy': updatedBy,
      'senderDeviceId': cfg.deviceId,
    });
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _pushClient
            .put(
              _registryUri(cfg.storeId),
              headers: {'Content-Type': 'application/json'},
              body: payload,
            )
            .timeout(const Duration(seconds: 12));
        if (resp.statusCode >= 200 && resp.statusCode < 300) return true;
        return false;
      } catch (_) {
        _recyclePushClient();
      }
    }
    return false;
  }

  /// Checks the Global Cloud Config Registry (~200 bytes) and auto-switches this device
  /// if Admin saved a new `.json` Firebase connection!
  Future<bool> checkCloudConfigRegistry() async {
    if (_localWriteDepth > 0) return false;
    final cur = await _getConfig();
    try {
      final resp = await _pullClient
          .get(_registryUri(cur.storeId))
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode == 200 && resp.body.isNotEmpty && resp.body != 'null') {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          return await _applyRegistryConfig(decoded);
        }
      }
    } catch (_) {}
    return false;
  }

  Future<bool> _applyRegistryConfig(Map<String, dynamic> rMap) async {
    if (_localWriteDepth > 0) return false;
    final newUrl =
        (rMap['databaseUrl'] ?? '').toString().trim().replaceAll(RegExp(r'/+$'), '');
    final newProj = (rMap['projectId'] ?? '').toString().trim();
    final newKey = (rMap['apiKey'] ?? '').toString().trim();
    final newStore = (rMap['storeId'] ?? DefaultFirebaseConfig.storeId).toString().trim();
    final newPreferFs = rMap['preferFirestore'] == true;
    final regUpdatedAt = (rMap['updatedAt'] ?? '').toString().trim();
    final senderDev = (rMap['senderDeviceId'] ?? '').toString().trim();

    if (newUrl.isEmpty && newProj.isEmpty) return false;

    final cur = await _getConfig();
    if (senderDev.isNotEmpty && senderDev == cur.deviceId) {
      if (regUpdatedAt.isNotEmpty) _lastRegistryUpdatedAt = regUpdatedAt;
      return false;
    }

    final curUrl = cur.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final changed = !cur.isConfigured ||
        !cur.enabled ||
        newUrl != curUrl ||
        newProj != cur.projectId.trim() ||
        newKey != cur.apiKey.trim() ||
        newStore != cur.storeId.trim() ||
        newPreferFs != cur.preferFirestore;

    if (!changed) {
      if (regUpdatedAt.isNotEmpty) _lastRegistryUpdatedAt = regUpdatedAt;
      return false;
    }

    final adopted = FirebaseSyncConfig(
      enabled: true,
      databaseUrl: newUrl,
      projectId: newProj,
      apiKey: newKey,
      storeId: newStore.isEmpty ? DefaultFirebaseConfig.storeId : newStore,
      deviceId: cur.deviceId,
      lastSyncedAt: toIsoDateTime(),
      preferFirestore: newPreferFs,
    );
    await DatabaseHelper.instance.saveFirebaseConfig(adopted);
    _cachedConfig = adopted;
    _lastRemoteStamp = '';
    _pushFailCount = 0;
    if (regUpdatedAt.isNotEmpty) _lastRegistryUpdatedAt = regUpdatedAt;
    remoteSyncPaused.value = false;
    statusText.value = 'Đã tự cập nhật DB mới (${adopted.storeId})';
    _recycleAllHttpClients();
    if (_running) {
      unawaited(_startSseStream());
    }
    await pullIfRemoteChanged(force: true);
    unawaited(pullMasterCatalogCustom());
    _onRemoteChange?.call();
    return true;
  }

  /// Zero-buffer SSE stream on the Global Cloud Config Registry so ANY device on ANY WiFi/4G
  /// auto-switches in ~200ms the instant Admin saves a new `.json` Firebase config!
  Future<void> _startRegistrySseStream() async {
    if (kIsWeb || !_running) return;
    await _registrySseSub?.cancel();
    _registrySseSub = null;
    _registrySseClient?.close(force: true);
    _registrySseClient = null;

    final cur = await _getConfig();
    try {
      final client = io.HttpClient()
        ..autoUncompress = false
        ..connectionTimeout = const Duration(seconds: 10)
        ..idleTimeout = const Duration(seconds: 120);
      _registrySseClient = client;

      final req = await client.getUrl(_registryUri(cur.storeId));
      req.followRedirects = true;
      req.maxRedirects = 5;
      req.headers.set('Accept', 'text/event-stream');
      req.headers.set('Cache-Control', 'no-cache');

      final resp = await req.close().timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        client.close(force: true);
        _scheduleRegistryReconnect();
        return;
      }

      String currentEvent = '';
      _registrySseSub = resp
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (line.startsWith('event:')) {
            currentEvent = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            final payload = line.substring(5).trim();
            if ((currentEvent == 'put' || currentEvent == 'patch') &&
                payload.isNotEmpty &&
                payload != 'null') {
              try {
                final env = jsonDecode(payload);
                if (env is Map<String, dynamic> && env['data'] is Map) {
                  final map = Map<String, dynamic>.from(env['data'] as Map);
                  final stamp = (map['updatedAt'] ?? '').toString();
                  if (stamp.isEmpty || stamp != _lastRegistryUpdatedAt) {
                    unawaited(_applyRegistryConfig(map));
                  }
                }
              } catch (_) {}
            }
          }
        },
        onError: (_) => _scheduleRegistryReconnect(),
        onDone: () => _scheduleRegistryReconnect(),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleRegistryReconnect();
    }
  }

  void _scheduleRegistryReconnect() {
    if (!_running) return;
    _registryReconnectTimer?.cancel();
    _registryReconnectTimer = Timer(const Duration(seconds: 8), () {
      if (_running) unawaited(_startRegistrySseStream());
    });
  }

  /// Called automatically by Android NetworkCallback whenever WiFi / 4G switches or reconnects!
  void onNetworkChanged() {
    if (!_running) return;
    _networkDebounceTimer?.cancel();
    _networkDebounceTimer = Timer(const Duration(milliseconds: 700), () async {
      if (!_running) return;
      _recycleAllHttpClients();
      _reconnectDelayMs = 2000;
      _pushFailCount = 0;
      _nextPushRetryAt = DateTime.fromMillisecondsSinceEpoch(0);

      // ALWAYS check Global Cloud Config Registry FIRST before pushing so child devices NEVER write to an old DB!
      await checkCloudConfigRegistry();
      unawaited(_startRegistrySseStream());

      final cfg = await _getConfig();
      if (!cfg.isConfigured) {
        LanConfigSync.instance.sendDiscoveryPing();
        return;
      }
      unawaited(_startSseStream());
      unawaited(pullMasterCatalogCustom());
      if (_hasUnsyncedLocalChanges && !_pushing && _localWriteDepth == 0) {
        final pushed = await pushNow();
        if (pushed) _hasUnsyncedLocalChanges = false;
      }
      await pullIfRemoteChanged(force: true);
    });
  }

  void startContinuousSync(VoidCallback onRemoteChange) {
    _onRemoteChange = onRemoteChange;
    _running = true;
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    _registryReconnectTimer?.cancel();
    _networkSub?.cancel();
    _heartbeatTicks = 0;
    _reconnectDelayMs = 2000;
    _pushFailCount = 0;
    _nextPushRetryAt = DateTime.fromMillisecondsSinceEpoch(0);

    // 1. Listen for ANY WiFi / 4G switch on Android so sockets recycle cleanly & never stall
    try {
      _networkSub = _networkChannel.receiveBroadcastStream().listen(
        (_) => onNetworkChanged(),
        onError: (_) {},
      );
    } catch (_) {}

    // 2. Listen on Global Cloud Config Registry (works across ANY WiFi / 4G, even brand-new installs!)
    unawaited(checkCloudConfigRegistry());
    unawaited(_startRegistrySseStream());

    // 3. Listen for Admin's `.json` Firebase config over LAN WiFi (redundant local layer!)
    unawaited(
      LanConfigSync.instance.startListening(
        getCurrentConfig: () async => await _getConfig(),
        onConfigDiscovered: (incoming) async {
          await DatabaseHelper.instance.saveFirebaseConfig(incoming);
          _cachedConfig = incoming;
          _lastRemoteStamp = '';
          _lastMasterCatalogStamp = '';
          _pushFailCount = 0;
          remoteSyncPaused.value = false;
          statusText.value = 'Đã tự nhận cấu hình Firebase (${incoming.storeId})';
          _recycleAllHttpClients();
          unawaited(_startSseStream());
          await pullIfRemoteChanged(force: true);
          unawaited(pullMasterCatalogCustom(force: true));
          _onRemoteChange?.call();
        },
      ),
    );

    // 4. Immediate pull to catch up on launch (both operational DB and Admin Master Barcode CSV updates!)
    unawaited(pullIfRemoteChanged(force: true));
    unawaited(pullMasterCatalogCustom());
    // 5. Open zero-buffer raw dart:io SSE stream on /updatedAt.json (real-time push ~150-300ms)
    unawaited(_startSseStream());
    // 6. Calm 3-second heartbeat with exponential push-retry backoff (ZERO CPU/JSON storm!)
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      _heartbeatTicks++;
      if (_hasUnsyncedLocalChanges &&
          !_pushing &&
          _localWriteDepth == 0 &&
          DateTime.now().isAfter(_nextPushRetryAt)) {
        final pushed = await pushNow();
        if (pushed) _hasUnsyncedLocalChanges = false;
      }

      // Recycle SSE silently ONLY if mobile network froze the socket for > 90s
      if (_sseConnected && DateTime.now().difference(_lastSseActivity).inSeconds > 90) {
        _sseConnected = false;
        _lastSseActivity = DateTime.now();
        unawaited(_startSseStream());
      }

      // Every 15s: verify Global Cloud Config Registry + Master Catalog stamp so NO device ever drifts!
      if (_heartbeatTicks % 5 == 0) {
        await checkCloudConfigRegistry();
        unawaited(pullMasterCatalogCustom());
      }

      // When SSE is healthy: check 21-byte stamp every 15s; when down: every 9s (never spam!)
      final shouldCheckStamp = _sseConnected
          ? (_heartbeatTicks % 5 == 0)
          : (_heartbeatTicks % 3 == 0);
      if (shouldCheckStamp) {
        await _checkStamp21Bytes();
      }
    });
  }

  /// Factory-reset ALL operational + imported file data on BOTH local SQLite AND Firebase
  /// while KEEPING ALL CREATED USER ACCOUNTS intact, broadcasting to all child devices immediately!
  Future<({bool localCleared, bool cloudCleared, String message})>
      resetCloudAndLocalDatabase() async {
    beginLocalWrite();
    try {
      await DatabaseHelper.instance.resetDatabaseToCleanState(keepUsers: true);
      await MasterCatalogService.instance.clearCustomCatalogFile();
      _pushFailCount = 0;
      _nextPushRetryAt = DateTime.fromMillisecondsSinceEpoch(0);
      _lastRemoteStamp = '';
      final ok = await pushNow(force: true);
      final mcOk = await clearCatalogFileOnCloud(updatedBy: 'Admin');
      _onRemoteChange?.call();
      if (ok || mcOk) {
        return (
          localCleared: true,
          cloudCleared: true,
          message: 'Đã xóa sạch toàn bộ dữ liệu (bao gồm file DS Barcode đã nạp) và GIỮ LẠI toàn bộ tài khoản User! Các máy con sẽ tự đồng bộ theo ngay.',
        );
      }
      return (
        localCleared: true,
        cloudCleared: false,
        message: 'Đã xóa sạch dữ liệu trên máy này (giữ lại User). Firebase báo lỗi (${statusText.value}) — kiểm tra file .JSON / mạng.',
      );
    } finally {
      endLocalWrite();
    }
  }

  /// Delete ONLY Admin-selected database sections locally AND sync immediately to Firebase + all child devices!
  Future<({bool localCleared, bool cloudCleared, String message})>
      deleteSelectedSectionsAndSync(Set<String> sections) async {
    if (sections.isEmpty) {
      return (localCleared: false, cloudCleared: false, message: 'Chưa chọn mục nào để xóa.');
    }
    beginLocalWrite();
    try {
      await DatabaseHelper.instance.deleteDatabaseSections(sections);
      if (sections.contains('master_catalog_custom')) {
        await MasterCatalogService.instance.clearCustomCatalogFile();
      }
      _pushFailCount = 0;
      _nextPushRetryAt = DateTime.fromMillisecondsSinceEpoch(0);
      final bool onlyMaster =
          sections.length == 1 && sections.contains('master_catalog_custom');
      final opOk = onlyMaster ? true : await pushNow(force: true);
      final mcOk = sections.contains('master_catalog_custom')
          ? await clearCatalogFileOnCloud(updatedBy: 'Admin')
          : true;
      _onRemoteChange?.call();
      final ok = opOk && mcOk;
      if (ok) {
        return (
          localCleared: true,
          cloudCleared: true,
          message: 'Đã xóa ${sections.length} mục đã chọn trên máy & đồng bộ lên toàn bộ các máy khác!',
        );
      }
      return (
        localCleared: true,
        cloudCleared: false,
        message: 'Đã xóa ${sections.length} mục trên máy này. Chưa đồng bộ được lên Firebase (${statusText.value}).',
      );
    } finally {
      endLocalWrite();
    }
  }

  /// Re-establish SSE stream and sync immediately (call on app resume or storeId change)
  Future<void> ensureConnectedAndSync({bool forcePull = true}) async {
    invalidateConfigCache();
    _recycleAllHttpClients();
    _reconnectDelayMs = 2000;
    await checkCloudConfigRegistry();
    if (_running) {
      unawaited(_startRegistrySseStream());
    }
    final cfg = await _getConfig();
    if (!cfg.isConfigured) {
      LanConfigSync.instance.sendDiscoveryPing();
      return;
    }
    if (_running) {
      unawaited(_startSseStream());
    }
    if (_hasUnsyncedLocalChanges && !_pushing && _localWriteDepth == 0) {
      final pushed = await pushNow();
      if (pushed) _hasUnsyncedLocalChanges = false;
    }
    await pullIfRemoteChanged(force: forcePull);
  }

  void stop() {
    _running = false;
    _sseConnected = false;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _registryReconnectTimer?.cancel();
    _registryReconnectTimer = null;
    _networkDebounceTimer?.cancel();
    _networkDebounceTimer = null;
    _networkSub?.cancel();
    _networkSub = null;
    _sseSub?.cancel();
    _sseSub = null;
    _sseHttpClient?.close(force: true);
    _sseHttpClient = null;
    _registrySseSub?.cancel();
    _registrySseSub = null;
    _registrySseClient?.close(force: true);
    _registrySseClient = null;
    LanConfigSync.instance.stop();
  }

  String _rtdbBase(FirebaseSyncConfig cfg) {
    final baseUrl = cfg.databaseUrl.trim().isNotEmpty
        ? cfg.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '')
        : 'https://${cfg.projectId.trim()}-default-rtdb.firebaseio.com';
    final store = Uri.encodeComponent(cfg.storeId.trim());
    return '$baseUrl/pos_stores/$store';
  }

  Uri _rtdbUri(FirebaseSyncConfig cfg) => Uri.parse('${_rtdbBase(cfg)}.json');

  Uri _rtdbStampUri(FirebaseSyncConfig cfg) =>
      Uri.parse('${_rtdbBase(cfg)}/updatedAt.json');

  Uri _firestoreUri(FirebaseSyncConfig cfg) {
    final base =
        'https://firestore.googleapis.com/v1/projects/${cfg.projectId.trim()}/databases/(default)/documents/pos_stores/${cfg.storeId.trim()}';
    if (cfg.apiKey.trim().isNotEmpty) {
      return Uri.parse('$base?key=${Uri.encodeComponent(cfg.apiKey.trim())}');
    }
    return Uri.parse(base);
  }

  /// Zero-buffer raw dart:io HttpClient SSE listener on /updatedAt.json for instant sub-second push
  Future<void> _startSseStream() async {
    if (kIsWeb || !_running) return;
    _sseConnected = false;
    await _sseSub?.cancel();
    _sseSub = null;
    _sseHttpClient?.close(force: true);
    _sseHttpClient = null;

    final cfg = await _getConfig();
    if (!cfg.isConfigured) {
      statusText.value = 'Chưa cấu hình Database';
      return;
    }

    // Firestore-primary mode uses calm 3s REST polling (Firestore REST has no RTDB SSE endpoint)
    if (cfg.useFirestorePrimary) {
      statusText.value = cfg.enabled
          ? (remoteSyncPaused.value ? 'Quản lý tạm khóa đồng bộ' : 'Đã kết nối Firestore')
          : 'Đang theo dõi trạng thái đồng bộ (Firestore)';
      return;
    }

    try {
      final client = io.HttpClient()
        ..autoUncompress = false
        ..connectionTimeout = const Duration(seconds: 10)
        ..idleTimeout = const Duration(seconds: 120);
      _sseHttpClient = client;

      final req = await client.getUrl(_rtdbStampUri(cfg));
      req.followRedirects = true;
      req.maxRedirects = 5;
      req.headers.set('Accept', 'text/event-stream');
      req.headers.set('Cache-Control', 'no-cache');

      final resp = await req.close().timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        final code = resp.statusCode;
        client.close(force: true);
        if (code == 404) {
          statusText.value = 'Lỗi Firebase 404 (DB không tồn tại/đã bị khóa)';
          _reconnectDelayMs = 30000;
        } else if (code == 401 || code == 403) {
          statusText.value = 'Lỗi Firebase $code (Chưa mở quyền Rules)';
          _reconnectDelayMs = 30000;
        }
        _scheduleReconnect(keepStatus: code == 404 || code == 401 || code == 403);
        return;
      }

      String currentEvent = '';
      _sseConnected = true;
      _reconnectDelayMs = 2000;
      _lastSseActivity = DateTime.now();
      statusText.value = !cfg.enabled
          ? 'Đồng bộ đang tắt (Đang theo dõi Admin)'
          : (remoteSyncPaused.value
              ? 'Quản lý tạm khóa đồng bộ'
              : 'Đã kết nối Realtime (SSE)');

      _sseSub = resp
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          _lastSseActivity = DateTime.now();
          if (line.startsWith('event:')) {
            currentEvent = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            final payload = line.substring(5).trim();
            if (currentEvent == 'put' || currentEvent == 'patch') {
              unawaited(_handleSseStampPayload(payload));
            }
          }
        },
        onError: (_) {
          _sseConnected = false;
          _scheduleReconnect();
        },
        onDone: () {
          _sseConnected = false;
          _scheduleReconnect();
        },
        cancelOnError: true,
      );
    } catch (_) {
      _sseConnected = false;
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect({bool keepStatus = false}) {
    if (!_running) return;
    if (!keepStatus) {
      statusText.value = 'Đang kết nối lại...';
    }
    _reconnectTimer?.cancel();
    final delay = _reconnectDelayMs;
    _reconnectDelayMs = (_reconnectDelayMs * 2).clamp(2000, 30000);
    _reconnectTimer = Timer(Duration(milliseconds: delay), () {
      if (_running) unawaited(_startSseStream());
    });
  }

  Future<void> _handleSseStampPayload(String rawJson) async {
    if (rawJson.isEmpty || rawJson == 'null') return;
    try {
      final envelope = jsonDecode(rawJson);
      if (envelope is! Map<String, dynamic>) return;
      final rawData = envelope['data'];
      if (rawData == null) {
        _initialPullDone = true;
        return;
      }
      final stamp = rawData.toString();
      if (stamp.isNotEmpty && stamp != _lastRemoteStamp) {
        await pullIfRemoteChanged(force: false);
      }
    } catch (_) {}
  }

  Future<dynamic> _fastDecode(String body) async {
    if (body.length > 150000) {
      return compute(_decodeJsonInIsolate, body);
    }
    return jsonDecode(body);
  }

  Future<String> _fastEncode(Map<String, dynamic> map) async {
    final prodCount = ((map['snapshotJson'] as Map?)?['products'] as List?)?.length ?? 0;
    if (prodCount > 400) {
      return compute(_encodeJsonInIsolate, map);
    }
    return jsonEncode(map);
  }

  /// Ultra-lightweight 21-byte check on /updatedAt.json (or Firestore check);
  /// Always active even if sync switch is OFF so child devices detect Admin re-enabling sync or DB switches!
  Future<void> _checkStamp21Bytes() async {
    if (_pulling || _pushing || _localWriteDepth > 0) return;
    final cfg = await _getConfig();
    if (!cfg.isConfigured) return;

    if (cfg.useFirestorePrimary) {
      await pullIfRemoteChanged(force: false);
      return;
    }

    try {
      final resp = await _pullClient
          .get(_rtdbStampUri(cfg))
          .timeout(const Duration(seconds: 6));
      if (_localWriteDepth > 0 || _pushing) return;
      if (resp.statusCode == 200) {
        _initialPullDone = true;
        if (resp.body.isNotEmpty && resp.body != 'null') {
          final remoteStamp = jsonDecode(resp.body).toString();
          if (remoteStamp.isNotEmpty && remoteStamp != _lastRemoteStamp) {
            await pullIfRemoteChanged(force: false);
          }
        }
      }
    } catch (_) {}
  }

  Future<bool> _applyRemotePayload(
    Map<String, dynamic> data,
    FirebaseSyncConfig cfg, {
    required bool force,
    bool skipPullGuard = false,
  }) async {
    if (!skipPullGuard && _pulling && !force) return false;
    if (!force && (_localWriteDepth > 0 || _pushing)) return false;

    // 1. Check Admin broadcast sync control (_syncControl)
    final rawControl = data['_syncControl'];
    if (rawControl is Map) {
      final ctrl = Map<String, dynamic>.from(rawControl);
      final remoteEnabled = ctrl['syncEnabled'] != false;
      final prevPaused = remoteSyncPaused.value;
      remoteSyncPaused.value = !remoteEnabled;
      if (!remoteEnabled) {
        statusText.value = 'Quản lý tạm khóa đồng bộ';
      } else if (prevPaused) {
        statusText.value = cfg.useFirestorePrimary
            ? 'Đã kết nối Firestore'
            : (_sseConnected ? 'Đã kết nối Realtime (SSE)' : 'Đã đồng bộ');
      }
    }

    // 2. Auto-redirect check: if Admin migrated to a NEW Firebase database, automatically switch this child device!
    final rawRedirect = data['_redirectConfig'];
    if (rawRedirect is Map) {
      final rMap = Map<String, dynamic>.from(rawRedirect);
      final newUrl = (rMap['databaseUrl'] ?? '').toString().trim().replaceAll(RegExp(r'/+$'), '');
      final newProject = (rMap['projectId'] ?? cfg.projectId).toString().trim();
      final newStore = (rMap['storeId'] ?? '').toString().trim();
      final newPreferFs = rMap['preferFirestore'] == true;
      final curUrl = cfg.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
      final curStore = cfg.storeId.trim();
      final changed = newStore.isNotEmpty &&
          (newUrl != curUrl ||
              newStore != curStore ||
              newProject != cfg.projectId.trim() ||
              newPreferFs != cfg.preferFirestore);
      if (changed && (newUrl.isNotEmpty || newProject.isNotEmpty)) {
        final redirectedCfg = FirebaseSyncConfig(
          enabled: true,
          databaseUrl: newUrl,
          projectId: newProject,
          apiKey: (rMap['apiKey'] ?? cfg.apiKey).toString().trim(),
          storeId: newStore,
          deviceId: cfg.deviceId,
          lastSyncedAt: toIsoDateTime(),
          preferFirestore: newPreferFs,
        );
        await DatabaseHelper.instance.saveFirebaseConfig(redirectedCfg);
        _cachedConfig = redirectedCfg;
        _lastRemoteStamp = '';
        remoteSyncPaused.value = false;
        statusText.value = 'Đã tự chuyển sang DB mới ($newStore)';
        if (_running) {
          unawaited(_startSseStream());
        }
        _pulling = false;
        await pullIfRemoteChanged(force: true);
        _onRemoteChange?.call();
        return true;
      }
    }

    // 2b. Check Admin Master Barcode Catalog update stamp (masterCatalogUpdatedAt)
    final remoteMcStamp = (data['masterCatalogUpdatedAt'] ?? '').toString().trim();
    if (remoteMcStamp.isNotEmpty && remoteMcStamp != _lastMasterCatalogStamp) {
      unawaited(pullMasterCatalogCustom(expectedStamp: remoteMcStamp));
    }

    final updatedAt = (data['updatedAt'] ?? '').toString();
    final updatedBy = (data['updatedBy'] ?? '').toString();
    final rawSnapshot = data['snapshotJson'];
    if (rawSnapshot == null) {
      if (updatedAt.isNotEmpty) _lastRemoteStamp = updatedAt;
      return false;
    }
    if (!force && updatedAt.isNotEmpty && updatedAt == _lastRemoteStamp) return false;
    if (!force && updatedBy.isNotEmpty && updatedBy == cfg.deviceId) {
      _lastRemoteStamp = updatedAt;
      return false;
    }

    final Map<String, dynamic> snapshotMap = rawSnapshot is String
        ? ((await _fastDecode(rawSnapshot)) as Map<String, dynamic>)
        : Map<String, dynamic>.from(rawSnapshot as Map);

    await DatabaseHelper.instance.mergeRemoteSnapshot(snapshotMap);
    _lastRemoteStamp = updatedAt;
    _initialPullDone = true;

    // Notify UI IMMEDIATELY (0ms delay!) before writing lastSyncedAt metadata
    _onRemoteChange?.call();

    final updatedCfg = FirebaseSyncConfig(
      enabled: cfg.enabled,
      databaseUrl: cfg.databaseUrl,
      projectId: cfg.projectId,
      apiKey: cfg.apiKey,
      storeId: cfg.storeId,
      deviceId: cfg.deviceId,
      lastSyncedAt: toIsoDateTime(),
      preferFirestore: cfg.preferFirestore,
    );
    _cachedConfig = updatedCfg;
    unawaited(DatabaseHelper.instance.saveFirebaseConfig(updatedCfg));
    return true;
  }

  /// Admin broadcasts sync ON/OFF state so every child device (installed or newly installed)
  /// immediately knows whether live sync is open or paused and stays in lockstep.
  Future<bool> broadcastSyncControl({
    required bool syncEnabled,
    required String updatedBy,
  }) async {
    final cfg = await _getConfig();
    if (!cfg.isConfigured) return false;
    remoteSyncPaused.value = !syncEnabled;

    final nowStr =
        '${toIsoDateTime()}.${DateTime.now().millisecond.toString().padLeft(3, '0')}';
    final ctrlObj = {
      'syncEnabled': syncEnabled,
      'updatedBy': updatedBy,
      'updatedAt': nowStr,
    };

    bool ok = false;
    if (!cfg.useFirestorePrimary) {
      try {
        final resp = await _pushClient
            .patch(
              _rtdbUri(cfg),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'updatedAt': nowStr,
                'updatedBy': cfg.deviceId,
                '_syncControl': ctrlObj,
              }),
            )
            .timeout(const Duration(seconds: 10));
        ok = resp.statusCode >= 200 && resp.statusCode < 300;
      } catch (_) {}
    }

    if ((!ok || cfg.useFirestorePrimary) && cfg.projectId.trim().isNotEmpty) {
      // Push full snapshot with syncControlJson embedded for Firestore
      ok = await pushNow(force: true);
    }

    if (syncEnabled) {
      statusText.value = cfg.useFirestorePrimary
          ? 'Đã kết nối Firestore'
          : (_sseConnected ? 'Đã kết nối Realtime (SSE)' : 'Đã bật đồng bộ');
      // Immediately push latest local changes so all child devices catch up in < 1s
      unawaited(pushNow(force: true));
    } else {
      statusText.value = 'Quản lý tạm khóa đồng bộ';
    }
    return ok;
  }

  /// Admin one-tap database upgrade/migration (v5.0.0 — Stock-Only Migration!):
  /// 1) Exports ONLY `users` + `products` with `quantity > 0` (+ warehouses & master_catalog_custom).
  /// 2) Pushes that clean stock-only snapshot to the NEW Firebase Database (RTDB or Firestore).
  /// 3) Updates Admin's local DB to match the migrated stock-only state.
  /// 4) Writes a `_redirectConfig` pointer + bumps `updatedAt` on the OLD Firebase node
  ///    so all connected child devices automatically switch to the new DB in < 1s!
  Future<({bool pushedNewDb, bool notifiedOldDevices, int migratedProducts, int migratedUsers})>
      migrateToNewDatabase({
    required FirebaseSyncConfig? oldConfig,
    required FirebaseSyncConfig newConfig,
    required String switchedBy,
  }) async {
    beginLocalWrite();
    bool pushedNew = false;
    bool notifiedOld = false;
    int migratedProducts = 0;
    int migratedUsers = 0;
    try {
      final stockOnlySnapshot = await DatabaseHelper.instance.exportMigrationSnapshot();
      migratedProducts = (stockOnlySnapshot['products'] as List?)?.length ?? 0;
      migratedUsers = (stockOnlySnapshot['users'] as List?)?.length ?? 0;

      await DatabaseHelper.instance.saveFirebaseConfig(newConfig);
      _cachedConfig = newConfig;
      _lastRemoteStamp = '';
      remoteSyncPaused.value = false;
      _recycleAllHttpClients();

      // 1. Push stock-only snapshot (users + products with stock > 0) to the NEW database
      pushedNew = await pushNow(force: true, customSnapshot: stockOnlySnapshot);

      if (pushedNew) {
        // Sync Admin's own local DB to the migrated snapshot (notifications cleared, all data preserved)
        await DatabaseHelper.instance.mergeRemoteSnapshot(stockOnlySnapshot);
        // Also carry over Admin's lightweight `.tsv.gz` Master Barcode catalog file if present
        final gzBytes = await MasterCatalogService.instance.readCustomCatalogFileBytes();
        if (gzBytes != null && gzBytes.isNotEmpty) {
          final stats = await MasterCatalogService.instance.getCustomCatalogStats();
          await pushCatalogFileToCloud(
            gzBytes: gzBytes,
            skuCount: stats.skuCount,
            fileName: 'custom_master_catalog.tsv.gz',
            updatedBy: switchedBy,
          );
        }
        // Layer 1: Publish to Global Cloud Config Registry (reaches ALL devices on ANY WiFi/4G in ~200ms!)
        final regOk = await publishToCloudConfigRegistry(newConfig, updatedBy: switchedBy);
        if (regOk) notifiedOld = true;
        // Layer 3: Broadcast over WiFi LAN (same-WiFi instant discovery)
        unawaited(LanConfigSync.instance.broadcastConfig(newConfig));
        _onRemoteChange?.call();
      }

      // 2. If DB target changed, notify child devices listening on the OLD database (BOTH RTDB & Firestore!)
      if (pushedNew && oldConfig != null && oldConfig.isConfigured) {
        final oldUrl = oldConfig.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
        final newUrl = newConfig.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
        final oldStore = oldConfig.storeId.trim();
        final newStore = newConfig.storeId.trim();
        final oldProj = oldConfig.projectId.trim();
        final newProj = newConfig.projectId.trim();
        if (oldUrl != newUrl ||
            oldStore != newStore ||
            oldProj != newProj ||
            oldConfig.preferFirestore != newConfig.preferFirestore) {
          final nowStr =
              '${toIsoDateTime()}.${DateTime.now().millisecond.toString().padLeft(3, '0')}';
          final redirectObj = {
            'databaseUrl': newUrl,
            'projectId': newProj,
            'apiKey': newConfig.apiKey.trim(),
            'storeId': newStore,
            'preferFirestore': newConfig.preferFirestore,
            'switchedAt': nowStr,
            'switchedBy': switchedBy,
          };
          // Notify OLD RTDB
          if (oldUrl.isNotEmpty) {
            try {
              final resp = await _pushClient
                  .patch(
                    _rtdbUri(oldConfig),
                    headers: {'Content-Type': 'application/json'},
                    body: jsonEncode({
                      'updatedAt': nowStr,
                      'updatedBy': newConfig.deviceId,
                      '_redirectConfig': redirectObj,
                    }),
                  )
                  .timeout(const Duration(seconds: 10));
              if (resp.statusCode >= 200 && resp.statusCode < 300) {
                notifiedOld = true;
              }
            } catch (_) {}
          }
          // Notify OLD Firestore as well (covers Firestore -> RTDB or Firestore -> Firestore switches!)
          if (oldProj.isNotEmpty) {
            try {
              final resp = await _pushClient
                  .patch(
                    _firestoreUri(oldConfig),
                    headers: {'Content-Type': 'application/json'},
                    body: jsonEncode({
                      'fields': {
                        'updatedAt': {'stringValue': nowStr},
                        'updatedBy': {'stringValue': newConfig.deviceId},
                        'redirectConfigJson': {'stringValue': jsonEncode(redirectObj)},
                      },
                    }),
                  )
                  .timeout(const Duration(seconds: 10));
              if (resp.statusCode >= 200 && resp.statusCode < 300) {
                notifiedOld = true;
              }
            } catch (_) {}
          }
        }
      }

      if (_running) {
        unawaited(_startSseStream());
      }
      return (
        pushedNewDb: pushedNew,
        notifiedOldDevices: notifiedOld,
        migratedProducts: migratedProducts,
        migratedUsers: migratedUsers,
      );
    } finally {
      endLocalWrite();
    }
  }

  Future<bool> _pushToRtdb(
    FirebaseSyncConfig cfg,
    String nowStr,
    Map<String, dynamic> snapshot,
  ) async {
    if (cfg.databaseUrl.trim().isEmpty && cfg.projectId.trim().isEmpty) {
      return false;
    }
    final rtdbBody = await _fastEncode({
      'updatedAt': nowStr,
      'updatedBy': cfg.deviceId,
      'storeId': cfg.storeId.trim(),
      if (_lastMasterCatalogStamp.isNotEmpty)
        'masterCatalogUpdatedAt': _lastMasterCatalogStamp,
      '_syncControl': {
        'syncEnabled': !remoteSyncPaused.value,
        'updatedAt': nowStr,
      },
      'snapshotJson': snapshot,
    });
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _pushClient
            .put(
              _rtdbUri(cfg),
              headers: {'Content-Type': 'application/json'},
              body: rtdbBody,
            )
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode >= 200 && resp.statusCode < 300) return true;
        if (resp.statusCode == 404) {
          statusText.value = 'Lỗi Firebase 404 (DB không tồn tại/đã bị khóa)';
        } else if (resp.statusCode == 401 || resp.statusCode == 403) {
          statusText.value = 'Lỗi Firebase ${resp.statusCode} (Chưa mở quyền Rules)';
        }
        return false;
      } catch (_) {
        // Stale WiFi socket -> recycle client and retry once on a fresh TCP connection!
        _recyclePushClient();
      }
    }
    return false;
  }

  Future<bool> _pushToFirestore(
    FirebaseSyncConfig cfg,
    String nowStr,
    Map<String, dynamic> snapshot,
  ) async {
    if (cfg.projectId.trim().isEmpty) return false;
    final snapStr = await _fastEncode(snapshot);
    final ctrlStr = jsonEncode({
      'syncEnabled': !remoteSyncPaused.value,
      'updatedAt': nowStr,
    });
    final fsBody = jsonEncode({
      'fields': {
        'updatedAt': {'stringValue': nowStr},
        'updatedBy': {'stringValue': cfg.deviceId},
        'storeId': {'stringValue': cfg.storeId.trim()},
        'syncControlJson': {'stringValue': ctrlStr},
        'snapshotJson': {'stringValue': snapStr},
      },
    });
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _pushClient
            .patch(
              _firestoreUri(cfg),
              headers: {'Content-Type': 'application/json'},
              body: fsBody,
            )
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode >= 200 && resp.statusCode < 300) return true;
        if (resp.statusCode == 401 || resp.statusCode == 403) {
          statusText.value = 'Lỗi Firestore ${resp.statusCode} (Chưa mở quyền Rules)';
        }
        return false;
      } catch (_) {
        _recyclePushClient();
      }
    }
    return false;
  }

  /// Immediately push local database snapshot to Firebase RTDB or Firestore over dedicated Keep-Alive socket
  Future<bool> pushNow({
    bool force = false,
    Map<String, dynamic>? customSnapshot,
  }) async {
    if (_pushing) {
      _pendingPush = true;
      return false;
    }
    final cfg = await _getConfig();
    if ((!cfg.enabled && !force) || !cfg.isConfigured) return false;
    if (!force && remoteSyncPaused.value) return false;

    _pushing = true;
    try {
      final snapshot = customSnapshot ?? await DatabaseHelper.instance.exportFullSnapshot();

      // Anti-wipe guard: never let an un-synced fresh/empty install overwrite live Firebase data!
      if (!_initialPullDone && !force) {
        final prodCount = (snapshot['products'] as List?)?.length ?? 0;
        final whCount = (snapshot['warehouses'] as List?)?.length ?? 0;
        if (prodCount == 0 && whCount == 0) {
          return false;
        }
      }

      final nowStr =
          '${toIsoDateTime()}.${DateTime.now().millisecond.toString().padLeft(3, '0')}';

      bool ok = false;
      if (cfg.useFirestorePrimary) {
        ok = await _pushToFirestore(cfg, nowStr, snapshot);
        if (!ok && cfg.databaseUrl.trim().isNotEmpty) {
          ok = await _pushToRtdb(cfg, nowStr, snapshot);
        }
      } else {
        ok = await _pushToRtdb(cfg, nowStr, snapshot);
        if (!ok && cfg.projectId.trim().isNotEmpty) {
          ok = await _pushToFirestore(cfg, nowStr, snapshot);
        }
      }

      if (ok) {
        _hasUnsyncedLocalChanges = false;
        _pushFailCount = 0;
        _nextPushRetryAt = DateTime.fromMillisecondsSinceEpoch(0);
        _lastRemoteStamp = nowStr;
        _initialPullDone = true;
        statusText.value = cfg.useFirestorePrimary
            ? 'Đã đồng bộ Firestore'
            : (_sseConnected ? 'Đã kết nối Realtime (SSE)' : 'Đã đồng bộ');
        final updatedCfg = FirebaseSyncConfig(
          enabled: cfg.enabled,
          databaseUrl: cfg.databaseUrl,
          projectId: cfg.projectId,
          apiKey: cfg.apiKey,
          storeId: cfg.storeId,
          deviceId: cfg.deviceId,
          lastSyncedAt: toIsoDateTime(),
          preferFirestore: cfg.preferFirestore,
        );
        _cachedConfig = updatedCfg;
        unawaited(DatabaseHelper.instance.saveFirebaseConfig(updatedCfg));
      } else {
        _hasUnsyncedLocalChanges = true;
        _pushFailCount++;
        final delaySec = _pushFailCount <= 1 ? 5 : (_pushFailCount == 2 ? 15 : 30);
        _nextPushRetryAt = DateTime.now().add(Duration(seconds: delaySec));
        if (!statusText.value.startsWith('Lỗi Firebase') &&
            !statusText.value.startsWith('Lỗi Firestore')) {
          statusText.value = 'Không kết nối được Firebase (thử lại sau ${delaySec}s)';
        }
      }
      return ok;
    } catch (_) {
      _hasUnsyncedLocalChanges = true;
      _pushFailCount++;
      final delaySec = _pushFailCount <= 1 ? 5 : (_pushFailCount == 2 ? 15 : 30);
      _nextPushRetryAt = DateTime.now().add(Duration(seconds: delaySec));
      return false;
    } finally {
      _pushing = false;
      if (_pendingPush && _pushFailCount == 0) {
        _pendingPush = false;
        unawaited(pushNow());
      } else {
        _pendingPush = false;
      }
    }
  }

  Future<bool> _pullFromRtdb(FirebaseSyncConfig cfg, {required bool force}) async {
    if (cfg.databaseUrl.trim().isEmpty && cfg.projectId.trim().isEmpty) return false;
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _pullClient
            .get(
              _rtdbUri(cfg),
              headers: {'Accept-Encoding': 'gzip'},
            )
            .timeout(const Duration(seconds: 15));
        if (resp.statusCode == 200) {
          _initialPullDone = true;
          if (resp.body.isNotEmpty && resp.body != 'null') {
            final decoded = await _fastDecode(resp.body);
            if (decoded is Map<String, dynamic>) {
              return await _applyRemotePayload(decoded, cfg, force: force, skipPullGuard: true);
            }
          }
        }
        return false;
      } catch (_) {
        _recyclePullClient();
      }
    }
    return false;
  }

  Future<bool> _pullFromFirestore(FirebaseSyncConfig cfg, {required bool force}) async {
    if (cfg.projectId.trim().isEmpty) return false;
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _pullClient
            .get(_firestoreUri(cfg))
            .timeout(const Duration(seconds: 15));
        if (resp.statusCode == 200) {
          _initialPullDone = true;
          final decoded = (await _fastDecode(resp.body)) as Map<String, dynamic>;
          final fields = decoded['fields'] as Map<String, dynamic>?;
          if (fields != null) {
            Map<String, dynamic>? syncCtrl;
            final ctrlRaw = (fields['syncControlJson']?['stringValue'] ?? '').toString();
            if (ctrlRaw.isNotEmpty) {
              try {
                syncCtrl = jsonDecode(ctrlRaw) as Map<String, dynamic>;
              } catch (_) {}
            }
            Map<String, dynamic>? redirectCfg;
            final redRaw = (fields['redirectConfigJson']?['stringValue'] ?? '').toString();
            if (redRaw.isNotEmpty) {
              try {
                redirectCfg = jsonDecode(redRaw) as Map<String, dynamic>;
              } catch (_) {}
            }
            return await _applyRemotePayload(
              {
                'updatedAt': (fields['updatedAt']?['stringValue'] ?? '').toString(),
                'updatedBy': (fields['updatedBy']?['stringValue'] ?? '').toString(),
                'snapshotJson': (fields['snapshotJson']?['stringValue'] ?? '').toString(),
                'masterCatalogUpdatedAt':
                    (fields['masterCatalogUpdatedAt']?['stringValue'] ?? '').toString(),
                if (syncCtrl != null) '_syncControl': syncCtrl,
                if (redirectCfg != null) '_redirectConfig': redirectCfg,
              },
              cfg,
              force: force,
              skipPullGuard: true,
            );
          }
        }
        return false;
      } catch (_) {
        _recyclePullClient();
      }
    }
    return false;
  }

  /// Pull remote Firebase snapshot and merge into local SQLite if another device updated it
  Future<bool> pullIfRemoteChanged({bool force = false}) async {
    if (_pulling || (!force && (_localWriteDepth > 0 || _pushing))) return false;
    final cfg = await _getConfig();
    if (!cfg.isConfigured) return false;

    _pulling = true;
    try {
      if (cfg.useFirestorePrimary) {
        final fsOk = await _pullFromFirestore(cfg, force: force);
        if (fsOk) return true;
        if (cfg.databaseUrl.trim().isNotEmpty) {
          return await _pullFromRtdb(cfg, force: force);
        }
        return false;
      } else {
        final rtdbOk = await _pullFromRtdb(cfg, force: force);
        if (rtdbOk) return true;
        if (cfg.projectId.trim().isNotEmpty) {
          return await _pullFromFirestore(cfg, force: force);
        }
        return false;
      }
    } catch (_) {
      return false;
    } finally {
      _pulling = false;
    }
  }

  Uri _rtdbCatalogFileUri(FirebaseSyncConfig cfg) {
    final baseUrl = cfg.databaseUrl.trim().isNotEmpty
        ? cfg.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '')
        : 'https://${cfg.projectId.trim()}-default-rtdb.firebaseio.com';
    final store = Uri.encodeComponent(cfg.storeId.trim());
    return Uri.parse('$baseUrl/pos_catalog_files/$store.json');
  }

  Uri _rtdbCatalogFileStampUri(FirebaseSyncConfig cfg) {
    final baseUrl = cfg.databaseUrl.trim().isNotEmpty
        ? cfg.databaseUrl.trim().replaceAll(RegExp(r'/+$'), '')
        : 'https://${cfg.projectId.trim()}-default-rtdb.firebaseio.com';
    final store = Uri.encodeComponent(cfg.storeId.trim());
    return Uri.parse('$baseUrl/pos_catalog_files/$store/updatedAt.json');
  }

  Uri _firestoreCatalogFileUri(FirebaseSyncConfig cfg) {
    final base =
        'https://firestore.googleapis.com/v1/projects/${cfg.projectId.trim()}/databases/(default)/documents/pos_catalog_files/${cfg.storeId.trim()}';
    if (cfg.apiKey.trim().isNotEmpty) {
      return Uri.parse('$base?key=${Uri.encodeComponent(cfg.apiKey.trim())}');
    }
    return Uri.parse(base);
  }

  /// Broadcasts the ultra-lightweight compressed `.tsv.gz` catalog file (NEVER pushed into operational DB!)
  /// and wakes up ALL other installed devices via SSE (~200ms) with a sync notification.
  Future<bool> pushCatalogFileToCloud({
    required Uint8List gzBytes,
    required int skuCount,
    required String fileName,
    required String updatedBy,
  }) async {
    final cfg = await _getConfig();
    if (!cfg.enabled || !cfg.isConfigured) return false;
    try {
      final nowStr =
          '${toIsoDateTime()}.${DateTime.now().millisecond.toString().padLeft(3, '0')}';
      final b64 = base64Encode(gzBytes);

      bool ok = false;
      if (!cfg.useFirestorePrimary) {
        final body = jsonEncode({
          'format': 'tsv.gz',
          'cleared': false,
          'fileName': fileName,
          'skuCount': skuCount,
          'sizeBytes': gzBytes.length,
          'updatedAt': nowStr,
          'updatedBy': updatedBy,
          'senderDeviceId': cfg.deviceId,
          'gzipBase64': b64,
        });
        for (int attempt = 0; attempt < 2; attempt++) {
          try {
            final resp = await _pushClient
                .put(
                  _rtdbCatalogFileUri(cfg),
                  headers: {'Content-Type': 'application/json'},
                  body: body,
                )
                .timeout(const Duration(seconds: 60));
            if (resp.statusCode >= 200 && resp.statusCode < 300) {
              ok = true;
              break;
            }
            break;
          } catch (_) {
            _recyclePushClient();
          }
        }
        // Broadcast tiny SSE wake-up stamp on main store node so EVERY child device auto-updates in ~200ms!
        if (ok) {
          _lastMasterCatalogStamp = nowStr;
          try {
            await _pushClient
                .patch(
                  _rtdbUri(cfg),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'masterCatalogUpdatedAt': nowStr,
                    'updatedAt': nowStr,
                    'updatedBy': cfg.deviceId,
                  }),
                )
                .timeout(const Duration(seconds: 10));
          } catch (_) {}
        }
      } else if (cfg.projectId.trim().isNotEmpty) {
        final fsBody = jsonEncode({
          'fields': {
            'format': {'stringValue': 'tsv.gz'},
            'cleared': {'booleanValue': false},
            'fileName': {'stringValue': fileName},
            'skuCount': {'integerValue': skuCount.toString()},
            'sizeBytes': {'integerValue': gzBytes.length.toString()},
            'updatedAt': {'stringValue': nowStr},
            'updatedBy': {'stringValue': updatedBy},
            'senderDeviceId': {'stringValue': cfg.deviceId},
            'gzipBase64': {'stringValue': b64},
          },
        });
        for (int attempt = 0; attempt < 2; attempt++) {
          try {
            final resp = await _pushClient
                .patch(
                  _firestoreCatalogFileUri(cfg),
                  headers: {'Content-Type': 'application/json'},
                  body: fsBody,
                )
                .timeout(const Duration(seconds: 60));
            if (resp.statusCode >= 200 && resp.statusCode < 300) {
              ok = true;
              break;
            }
            break;
          } catch (_) {
            _recyclePushClient();
          }
        }
        if (ok) {
          _lastMasterCatalogStamp = nowStr;
          try {
            await _pushClient
                .patch(
                  _firestoreUri(cfg),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'fields': {
                      'masterCatalogUpdatedAt': {'stringValue': nowStr},
                      'updatedAt': {'stringValue': nowStr},
                      'updatedBy': {'stringValue': cfg.deviceId},
                    },
                  }),
                )
                .timeout(const Duration(seconds: 10));
          } catch (_) {}
        }
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  /// Clears the synced `.tsv.gz` catalog file on Firebase and notifies all child devices to clear theirs.
  Future<bool> clearCatalogFileOnCloud({required String updatedBy}) async {
    final cfg = await _getConfig();
    if (!cfg.isConfigured) return false;
    try {
      final nowStr =
          '${toIsoDateTime()}.${DateTime.now().millisecond.toString().padLeft(3, '0')}';
      bool ok = false;
      if (!cfg.useFirestorePrimary) {
        final resp = await _pushClient
            .put(
              _rtdbCatalogFileUri(cfg),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'format': 'tsv.gz',
                'cleared': true,
                'skuCount': 0,
                'sizeBytes': 0,
                'updatedAt': nowStr,
                'updatedBy': updatedBy,
                'senderDeviceId': cfg.deviceId,
                'gzipBase64': '',
              }),
            )
            .timeout(const Duration(seconds: 15));
        ok = resp.statusCode >= 200 && resp.statusCode < 300;
        if (ok) {
          _lastMasterCatalogStamp = nowStr;
          try {
            await _pushClient
                .patch(
                  _rtdbUri(cfg),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'masterCatalogUpdatedAt': nowStr,
                    'updatedAt': nowStr,
                    'updatedBy': cfg.deviceId,
                  }),
                )
                .timeout(const Duration(seconds: 10));
          } catch (_) {}
        }
      } else if (cfg.projectId.trim().isNotEmpty) {
        final resp = await _pushClient
            .patch(
              _firestoreCatalogFileUri(cfg),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'fields': {
                  'format': {'stringValue': 'tsv.gz'},
                  'cleared': {'booleanValue': true},
                  'skuCount': {'integerValue': '0'},
                  'sizeBytes': {'integerValue': '0'},
                  'updatedAt': {'stringValue': nowStr},
                  'updatedBy': {'stringValue': updatedBy},
                  'senderDeviceId': {'stringValue': cfg.deviceId},
                  'gzipBase64': {'stringValue': ''},
                },
              }),
            )
            .timeout(const Duration(seconds: 15));
        ok = resp.statusCode >= 200 && resp.statusCode < 300;
        if (ok) _lastMasterCatalogStamp = nowStr;
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  /// Backward-compatible alias used by legacy callers
  Future<bool> pushMasterCatalogCustom() async {
    final bytes = await MasterCatalogService.instance.readCustomCatalogFileBytes();
    if (bytes == null || bytes.isEmpty) {
      return clearCatalogFileOnCloud(updatedBy: 'Admin');
    }
    final stats = await MasterCatalogService.instance.getCustomCatalogStats();
    return pushCatalogFileToCloud(
      gzBytes: bytes,
      skuCount: stats.skuCount,
      fileName: 'custom_master_catalog.tsv.gz',
      updatedBy: 'Admin',
    );
  }

  /// Checks if Admin published a new ultra-light `.tsv.gz` catalog file, downloads it into local
  /// file storage (NEVER touches operational DB!), rebuilds the <1ms index, and notifies the user!
  Future<bool> pullMasterCatalogCustom({
    String? expectedStamp,
    bool force = false,
  }) async {
    if (_pullingMasterCatalog) return false;
    final cfg = await _getConfig();
    if (!cfg.isConfigured) return false;

    _pullingMasterCatalog = true;
    try {
      String stamp = '';
      String updatedBy = 'Quản lý';
      String senderDeviceId = '';
      bool cleared = false;
      String gzipBase64 = '';

      if (!cfg.useFirestorePrimary) {
        // 1. Lightweight 25-byte stamp check first
        if (!force && expectedStamp == null) {
          try {
            final stResp = await _pullClient
                .get(_rtdbCatalogFileStampUri(cfg))
                .timeout(const Duration(seconds: 6));
            if (stResp.statusCode != 200 ||
                stResp.body.isEmpty ||
                stResp.body == 'null') {
              return false;
            }
            final remoteStamp = jsonDecode(stResp.body).toString().trim();
            if (remoteStamp.isEmpty || remoteStamp == _lastMasterCatalogStamp) {
              return false;
            }
          } catch (_) {
            return false;
          }
        }

        // 2. Download compressed `.tsv.gz` file payload
        final resp = await _pullClient
            .get(
              _rtdbCatalogFileUri(cfg),
              headers: {'Accept-Encoding': 'gzip'},
            )
            .timeout(const Duration(seconds: 45));
        if (resp.statusCode != 200 || resp.body.isEmpty || resp.body == 'null') {
          return false;
        }
        final decoded = await _fastDecode(resp.body);
        if (decoded is! Map) return false;
        stamp = (decoded['updatedAt'] ?? expectedStamp ?? '').toString().trim();
        updatedBy = (decoded['updatedBy'] ?? 'Quản lý').toString().trim();
        senderDeviceId = (decoded['senderDeviceId'] ?? '').toString().trim();
        cleared = decoded['cleared'] == true;
        gzipBase64 = (decoded['gzipBase64'] ?? '').toString().trim();
      } else if (cfg.projectId.trim().isNotEmpty) {
        final resp = await _pullClient
            .get(_firestoreCatalogFileUri(cfg))
            .timeout(const Duration(seconds: 45));
        if (resp.statusCode != 200 || resp.body.isEmpty) return false;
        final decoded = await _fastDecode(resp.body);
        final fields = (decoded as Map?)?['fields'] as Map?;
        if (fields == null) return false;
        stamp = (fields['updatedAt']?['stringValue'] ?? '').toString().trim();
        if (!force && stamp.isNotEmpty && stamp == _lastMasterCatalogStamp) {
          return false;
        }
        updatedBy = (fields['updatedBy']?['stringValue'] ?? 'Quản lý').toString().trim();
        senderDeviceId = (fields['senderDeviceId']?['stringValue'] ?? '').toString().trim();
        cleared = fields['cleared']?['booleanValue'] == true;
        gzipBase64 = (fields['gzipBase64']?['stringValue'] ?? '').toString().trim();
      } else {
        return false;
      }

      if (!force && stamp.isNotEmpty && stamp == _lastMasterCatalogStamp) {
        return false;
      }

      if (cleared || gzipBase64.isEmpty) {
        await MasterCatalogService.instance.clearCustomCatalogFile();
        if (stamp.isNotEmpty) _lastMasterCatalogStamp = stamp;
        _onRemoteChange?.call();
        return true;
      }

      final gzBytes = base64Decode(gzipBase64);
      final applied = await MasterCatalogService.instance.applyDownloadedTsvGzFile(
        Uint8List.fromList(gzBytes),
      );
      if (stamp.isNotEmpty) _lastMasterCatalogStamp = stamp;
      _onRemoteChange?.call();

      // Send clear real-time sync notification on child devices (never losing operational data!)
      if (senderDeviceId != cfg.deviceId) {
        final sizeKb = (applied.fileSizeBytes / 1024).toStringAsFixed(1);
        NotificationService.instance.sendExternalAndIslandAlert(
          title: '📄 Đã đồng bộ file DS Barcode mới',
          body:
              'Nhận ${applied.skuCount} mã hàng ($sizeKb KB) từ $updatedBy • Dữ liệu kho vẫn giữ nguyên!',
          type: 'info',
          targetTab: 'ops',
        );
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      _pullingMasterCatalog = false;
    }
  }
}

typedef VoidCallback = void Function();
