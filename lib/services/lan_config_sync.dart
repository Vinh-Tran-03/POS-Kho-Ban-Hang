import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'firebase_realtime_sync.dart';

/// Lightweight UDP LAN Config Auto-Discovery (port 45888):
/// - Allows child devices on the SAME WiFi (even brand-new unconfigured installs!)
///   to automatically discover & adopt the Admin's active Firebase `.json` config in < 1s.
/// - Zero polling overhead: purely event-driven UDP packets, safely no-ops on restricted networks & Web.
class LanConfigSync {
  LanConfigSync._();
  static final LanConfigSync instance = LanConfigSync._();

  static const int _port = 45888;
  static const String _magicCfg = 'POS_FB_CFG_V5';
  static const String _magicDiscover = 'POS_FB_DISCOVER_V5';

  RawDatagramSocket? _socket;
  FirebaseSyncConfig? _activeHostConfig;
  String _lastAppliedFingerprint = '';

  Future<void> startListening({
    required Future<void> Function(FirebaseSyncConfig incoming) onConfigDiscovered,
    required Future<FirebaseSyncConfig?> Function() getCurrentConfig,
  }) async {
    if (kIsWeb) return;
    stop();
    try {
      final sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        _port,
        reuseAddress: true,
        reusePort: false,
      );
      sock.broadcastEnabled = true;
      _socket = sock;

      sock.listen((event) async {
        if (event != RawSocketEvent.read) return;
        final dg = sock.receive();
        if (dg == null || dg.data.isEmpty) return;
        try {
          final text = utf8.decode(dg.data, allowMalformed: true);
          final map = jsonDecode(text);
          if (map is! Map<String, dynamic>) return;
          final magic = map['magic']?.toString() ?? '';

          if (magic == _magicDiscover) {
            // Another device on WiFi is asking for the active Firebase config -> reply if we have one!
            final cur = _activeHostConfig ?? await getCurrentConfig();
            if (cur != null && cur.isConfigured && cur.enabled) {
              _sendPayload(sock, _buildBeaconPayload(cur), dg.address);
            }
          } else if (magic == _magicCfg) {
            final dbUrl = (map['databaseUrl'] ?? '').toString().trim();
            final projId = (map['projectId'] ?? '').toString().trim();
            final apiKey = (map['apiKey'] ?? '').toString().trim();
            final storeId = (map['storeId'] ?? 'STORES_001').toString().trim();
            final preferFs = map['preferFirestore'] == true;
            final senderDev = (map['senderDeviceId'] ?? '').toString().trim();
            if (dbUrl.isEmpty && projId.isEmpty) return;

            final cur = await getCurrentConfig();
            if (cur != null && senderDev.isNotEmpty && senderDev == cur.deviceId) {
              return; // Ignore our own broadcast
            }

            final fp = '$dbUrl|$projId|$apiKey|$storeId|$preferFs';
            if (fp == _lastAppliedFingerprint) return;

            final curFp = cur == null
                ? ''
                : '${cur.databaseUrl.trim()}|${cur.projectId.trim()}|${cur.apiKey.trim()}|${cur.storeId.trim()}|${cur.preferFirestore}';
            if (fp == curFp && (cur?.enabled ?? false)) {
              _lastAppliedFingerprint = fp;
              return;
            }

            _lastAppliedFingerprint = fp;
            final incoming = FirebaseSyncConfig(
              enabled: true,
              databaseUrl: dbUrl,
              projectId: projId,
              apiKey: apiKey,
              storeId: storeId.isEmpty ? 'STORES_001' : storeId,
              deviceId: cur?.deviceId ??
                  'DEV-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}',
              lastSyncedAt: '',
              preferFirestore: preferFs,
            );
            await onConfigDiscovered(incoming);
          }
        } catch (_) {}
      });

      // If this device has no config yet, send a single discovery ping on WiFi!
      final cur = await getCurrentConfig();
      if (cur == null || !cur.isConfigured) {
        sendDiscoveryPing();
      } else {
        _activeHostConfig = cur;
      }
    } catch (_) {
      // Safe no-op if OS/WiFi restricts UDP bind
    }
  }

  void sendDiscoveryPing() {
    final sock = _socket;
    if (sock == null) return;
    try {
      final bytes = utf8.encode(jsonEncode({'magic': _magicDiscover}));
      sock.send(bytes, InternetAddress('255.255.255.255'), _port);
    } catch (_) {}
  }

  /// Broadcast Admin's newly saved `.json` Firebase config over WiFi (3 short bursts)
  /// so all other devices on the same WiFi auto-connect immediately!
  Future<void> broadcastConfig(FirebaseSyncConfig cfg) async {
    if (!cfg.isConfigured) return;
    _activeHostConfig = cfg;
    _lastAppliedFingerprint =
        '${cfg.databaseUrl.trim()}|${cfg.projectId.trim()}|${cfg.apiKey.trim()}|${cfg.storeId.trim()}|${cfg.preferFirestore}';

    final sock = _socket;
    if (sock == null) return;
    final payload = _buildBeaconPayload(cfg);
    for (int i = 0; i < 3; i++) {
      _sendPayload(sock, payload, InternetAddress('255.255.255.255'));
      if (i < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
  }

  List<int> _buildBeaconPayload(FirebaseSyncConfig cfg) => utf8.encode(
        jsonEncode({
          'magic': _magicCfg,
          'databaseUrl': cfg.databaseUrl.trim(),
          'projectId': cfg.projectId.trim(),
          'apiKey': cfg.apiKey.trim(),
          'storeId': cfg.storeId.trim().isEmpty ? 'STORES_001' : cfg.storeId.trim(),
          'preferFirestore': cfg.preferFirestore,
          'senderDeviceId': cfg.deviceId,
        }),
      );

  void _sendPayload(RawDatagramSocket sock, List<int> bytes, InternetAddress addr) {
    try {
      sock.send(bytes, addr, _port);
    } catch (_) {}
  }

  void stop() {
    try {
      _socket?.close();
    } catch (_) {}
    _socket = null;
  }
}
