import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class IslandEvent {
  final int id;
  final String title;
  final String body;
  final String type; // 'import' | 'export' | 'expiry' | 'info' | 'error'
  final String? actionLabel;
  final String? targetTab; // 'reports' | 'inventory' | 'lookup' | 'ops'
  final bool isExternal;

  const IslandEvent({
    required this.id,
    required this.title,
    required this.body,
    required this.type,
    this.actionLabel,
    this.targetTab,
    this.isExternal = false,
  });
}

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final StreamController<IslandEvent> _islandController =
      StreamController<IslandEvent>.broadcast();

  Stream<IslandEvent> get islandStream => _islandController.stream;

  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;
    if (kIsWeb) {
      _initialized = true;
      return;
    }

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: androidInit);

    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        final payload = response.payload ?? '';
        final parts = payload.split('|');
        final type = parts.isNotEmpty && parts[0].isNotEmpty ? parts[0] : 'info';
        final title = parts.length > 1 ? parts[1] : 'Thông báo hệ thống POS';
        final body = parts.length > 2 ? parts[2] : 'Chạm để xem chi tiết';
        final tab = parts.length > 3 ? parts[3] : 'reports';

        _islandController.add(
          IslandEvent(
            id: DateTime.now().millisecondsSinceEpoch,
            title: title,
            body: body,
            type: type,
            actionLabel: 'Xem ngay',
            targetTab: tab,
            isExternal: true,
          ),
        );
      },
    );

    final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.requestNotificationsPermission();

    _initialized = true;
  }

  /// Emit an interactive event straight to Dynamic Island
  void pushToIsland(IslandEvent event) {
    _islandController.add(event);
  }

  /// Send BOTH an external Android notification AND push to the interactive Dynamic Island
  Future<void> sendExternalAndIslandAlert({
    required String title,
    required String body,
    required String type,
    String actionLabel = 'Xem chi tiết',
    String targetTab = 'reports',
  }) async {
    final id = DateTime.now().millisecondsSinceEpoch % 100000;

    pushToIsland(
      IslandEvent(
        id: id,
        title: title,
        body: body,
        type: type,
        actionLabel: actionLabel,
        targetTab: targetTab,
        isExternal: true,
      ),
    );

    if (kIsWeb) return;

    try {
      await init();
      const androidDetails = AndroidNotificationDetails(
        'pos_realtime_alerts',
        'Thông báo Nhập/Xuất & HSD POS',
        channelDescription:
            'Cảnh báo thời gian thực cho Quản lý khi nhân viên Nhập/Xuất hàng hoặc sản phẩm sắp hết hạn',
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
      );
      const details = NotificationDetails(android: androidDetails);
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: details,
        payload: '$type|$title|$body|$targetTab',
      );
    } catch (_) {
      // Ignore on environments where notification channels aren't available
    }
  }
}
