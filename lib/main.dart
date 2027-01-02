// =============================================================================
// TỆP KHỞI CHẠY CHÍNH (lib/main.dart) — POS KHO & BÁN HÀNG v5.8.0
// - Khởi tạo SQLite (Android/iOS dùng sqflite gốc; Web dùng sqlite3.wasm không SharedWorker)
// - Cấu hình giao diện, màu sắc chủ đạo (0xFF0F766E) & tự co giãn theo màn hình
// - Quản lý thanh Dynamic Island, nút Chat thời gian thực & 5 tab điều hướng chính
// =============================================================================
import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';
import 'db/database_helper.dart';
import 'models/models.dart';
import 'screens/admin_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/inventory_screen.dart';
import 'screens/login_screen.dart';
import 'screens/lookup_screen.dart';
import 'screens/operations_screen.dart';
import 'screens/reports_screen.dart';
import 'services/app_update_service.dart';
import 'services/firebase_realtime_sync.dart';
import 'services/notification_service.dart';
import 'widgets/dynamic_island.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Trên bản Web: dùng NoWebWorker để chạy ổn định trên cả Chrome Android & Safari iOS
  if (kIsWeb) {
    databaseFactory = databaseFactoryFfiWebNoWebWorker;
  }
  try {
    await DatabaseHelper.instance.database;
  } catch (_) {}
  try {
    await NotificationService.instance.init();
  } catch (_) {}
  runApp(const PosFlutterApp());
}

class PosFlutterApp extends StatelessWidget {
  const PosFlutterApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'POS Kho & Bán Hàng',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F766E),
          surface: Colors.white,
        ),
        scaffoldBackgroundColor: const Color(0xFFF1F5F9),
      ),
      // Responsive scaling for every Android/iOS device (small phones -> 6.67" -> tablets)
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        final w = mq.size.width;
        final baseScale = w < 350
            ? 0.86
            : w < 390
                ? 0.93
                : w > 600
                    ? 1.06
                    : 1.0;
        final clamped = mq.textScaler.clamp(
          minScaleFactor: baseScale * 0.9,
          maxScaleFactor: baseScale * 1.08,
        );
        final density = w < 370 ? VisualDensity.compact : VisualDensity.standard;
        return MediaQuery(
          data: mq.copyWith(textScaler: clamped),
          child: Theme(
            data: Theme.of(context).copyWith(visualDensity: density),
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: const PosRootShell(),
    );
  }
}

class PosRootShell extends StatefulWidget {
  const PosRootShell({super.key});

  @override
  State<PosRootShell> createState() => _PosRootShellState();
}

class _PosRootShellState extends State<PosRootShell> with WidgetsBindingObserver {
  AppUser? _currentUser;
  int _tabIndex = 0;
  int _refreshTrigger = 0;
  int _unreadCount = 0;
  int _unreadChatCount = 0;
  AppUpdateInfo? _availableUpdate;
  final ValueNotifier<int> _refreshNotifier = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Continuously sync products, warehouse stocks, users, chat & transactions in real-time via SSE + 3s heartbeat
    FirebaseRealtimeSync.instance.startContinuousSync(() {
      _refreshAll();
      NotificationService.instance.pushToIsland(
        IslandEvent(
          id: DateTime.now().millisecondsSinceEpoch,
          title: 'Đã đồng bộ dữ liệu từ Firebase',
          body: 'Kho hàng, tồn kho & tin nhắn vừa được cập nhật theo thời gian thực',
          type: 'info',
        ),
      );
    });
    unawaited(_checkAppUpdate());
  }

  Future<void> _checkAppUpdate() async {
    try {
      final info = await AppUpdateService.instance.checkForUpdate();
      if (!mounted || info == null) return;
      setState(() => _availableUpdate = info);
      NotificationService.instance.pushToIsland(
        IslandEvent(
          id: DateTime.now().millisecondsSinceEpoch,
          title: 'Có bản cập nhật mới v${info.version}!',
          body: info.notes.isNotEmpty ? info.notes : 'Chạm để cài đặt bản mới trực tiếp trong ứng dụng.',
          type: 'info',
          actionLabel: 'Cập nhật ngay',
          targetTab: 'update',
          isExternal: true,
        ),
      );
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      FirebaseRealtimeSync.instance.ensureConnectedAndSync(forcePull: true);
      unawaited(_checkAppUpdate());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FirebaseRealtimeSync.instance.stop();
    _refreshNotifier.dispose();
    super.dispose();
  }

  /// Lightweight unread badge refresh for ChatScreen (NEVER increments _refreshNotifier -> zero loop!)
  Future<void> _refreshChatUnreadOnly() async {
    final active = _currentUser;
    if (active == null) return;
    final chatUnread = await DatabaseHelper.instance.getUnreadChatCount(active.username);
    if (!mounted) return;
    if (chatUnread != _unreadChatCount) {
      setState(() => _unreadChatCount = chatUnread);
    }
  }

  Future<void> _refreshAll() async {
    // Repaint active screen & open Chat screen IMMEDIATELY (0ms) so remote Firebase changes appear instantaneously
    if (mounted) {
      setState(() => _refreshTrigger++);
      _refreshNotifier.value = _refreshTrigger;
    }
    final notifs = await DatabaseHelper.instance.getNotifications();
    final unread = notifs.where((n) => !n.isRead).length;
    AppUser? active = _currentUser;
    bool forceLogout = false;
    if (active != null && active.username.toLowerCase() != 'admin') {
      final latest = await DatabaseHelper.instance.getUserById(active.id);
      if (latest == null || latest.isLocked) {
        forceLogout = true;
      } else {
        active = latest;
      }
    }
    final chatUnread = active != null
        ? await DatabaseHelper.instance.getUnreadChatCount(active.username)
        : 0;
    if (!mounted) return;
    setState(() {
      if (forceLogout) {
        _currentUser = null;
      } else if (active != null) {
        _currentUser = active;
      }
      _unreadCount = unread;
      _unreadChatCount = chatUnread;
    });
  }

  void _openChatScreen() {
    final user = _currentUser;
    if (user == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          currentUser: user,
          refreshListenable: _refreshNotifier,
          onMessagesChanged: _refreshChatUnreadOnly,
        ),
      ),
    );
  }

  void _handleLoggedIn(AppUser user) async {
    setState(() {
      _currentUser = user;
      _tabIndex = 0;
    });
    await _refreshAll();
    FirebaseRealtimeSync.instance.pullIfRemoteChanged();
    unawaited(_checkAppUpdate());

    if (user.isAdmin && _unreadCount > 0) {
      NotificationService.instance.pushToIsland(
        IslandEvent(
          id: DateTime.now().millisecondsSinceEpoch,
          title: 'Xin chào Quản lý (${user.fullName})',
          body: 'Có $_unreadCount thông báo nhập/xuất mới từ nhân viên.',
          type: 'info',
          actionLabel: 'Xem ngay',
          targetTab: 'admin',
          isExternal: true,
        ),
      );
    } else {
      NotificationService.instance.pushToIsland(
        IslandEvent(
          id: DateTime.now().millisecondsSinceEpoch,
          title: 'Đăng nhập thành công',
          body: '${user.fullName} (${user.isAdmin ? "Quản lý" : "Nhân viên"})',
          type: 'import',
        ),
      );
    }
  }

  void _navigateByKey(String key) {
    if (key == 'chat') {
      _openChatScreen();
      return;
    }
    if (key == 'update' && _availableUpdate != null) {
      AppUpdateService.showUpdateDialog(context, _availableUpdate!);
      return;
    }
    setState(() {
      switch (key) {
        case 'ops':
          _tabIndex = 0;
          break;
        case 'lookup':
          _tabIndex = 1;
          break;
        case 'inventory':
          _tabIndex = 2;
          break;
        case 'reports':
          _tabIndex = 3;
          break;
        case 'admin':
          _tabIndex = 4;
          break;
      }
      _refreshTrigger++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final user = _currentUser;
    if (user == null) {
      return LoginScreen(onLoggedIn: _handleLoggedIn);
    }

    final screens = [
      OperationsScreen(
        currentUser: user,
        refreshTrigger: _refreshTrigger,
        onTransactionCompleted: _refreshAll,
      ),
      LookupScreen(refreshTrigger: _refreshTrigger),
      InventoryScreen(
        currentUser: user,
        refreshTrigger: _refreshTrigger,
        onDataChanged: _refreshAll,
      ),
      ReportsScreen(refreshTrigger: _refreshTrigger),
      AdminScreen(
        currentUser: user,
        refreshTrigger: _refreshTrigger,
        onLogout: () => setState(() => _currentUser = null),
        onNotificationsRead: _refreshAll,
        onUserUpdated: (updated) => setState(() => _currentUser = updated),
      ),
    ];

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Container(
              color: Colors.white,
              width: double.infinity,
              padding: const EdgeInsets.only(right: 8),
              child: Row(
                children: [
                  Expanded(
                    child: InteractiveDynamicIsland(
                      unreadCount: user.isAdmin ? _unreadCount : 0,
                      activeUserLabel: '${user.isAdmin ? "Quản lý" : "NV"}: ${user.fullName}',
                      onTapIdle: () => _navigateByKey('admin'),
                      onNavigateTab: _navigateByKey,
                    ),
                  ),
                  Tooltip(
                    message: 'Trò chuyện chung & Nhắn tin riêng',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: _openChatScreen,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: _unreadChatCount > 0
                              ? const Color(0xFFFEF2F2)
                              : const Color(0xFFF0FDFA),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: _unreadChatCount > 0
                                ? const Color(0xFFEF4444)
                                : const Color(0xFF0F766E),
                            width: 1.2,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Badge(
                              isLabelVisible: _unreadChatCount > 0,
                              label: Text('$_unreadChatCount'),
                              child: Icon(
                                Icons.chat_bubble_rounded,
                                size: 17,
                                color: _unreadChatCount > 0
                                    ? const Color(0xFFDC2626)
                                    : const Color(0xFF0F766E),
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'Chat',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: _unreadChatCount > 0
                                    ? const Color(0xFFDC2626)
                                    : const Color(0xFF0F766E),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_availableUpdate != null)
              Material(
                color: const Color(0xFF0F766E),
                child: InkWell(
                  onTap: () => AppUpdateService.showUpdateDialog(context, _availableUpdate!),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    child: Row(
                      children: [
                        const Icon(Icons.system_update_rounded, color: Colors.white, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Có phiên bản mới v${_availableUpdate!.version} — Bấm để cài đặt trực tiếp trong app!',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Text(
                            'Cài ngay',
                            style: TextStyle(
                              color: Color(0xFF0F766E),
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Expanded(child: screens[_tabIndex]),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (idx) {
          setState(() {
            _tabIndex = idx;
            _refreshTrigger++;
          });
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.swap_vert_circle_outlined),
            selectedIcon: Icon(Icons.swap_vert_circle),
            label: 'Nhập/Xuất',
          ),
          const NavigationDestination(
            icon: Icon(Icons.qr_code_scanner_outlined),
            selectedIcon: Icon(Icons.qr_code_scanner),
            label: 'Tra cứu',
          ),
          const NavigationDestination(
            icon: Icon(Icons.warehouse_outlined),
            selectedIcon: Icon(Icons.warehouse),
            label: 'Kho hàng',
          ),
          const NavigationDestination(
            icon: Icon(Icons.bar_chart_outlined),
            selectedIcon: Icon(Icons.bar_chart),
            label: 'Báo cáo',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: user.isAdmin && _unreadCount > 0,
              label: Text('$_unreadCount'),
              child: const Icon(Icons.notifications_outlined),
            ),
            selectedIcon: const Icon(Icons.notifications),
            label: user.isAdmin ? 'Quản trị' : 'Tài khoản',
          ),
        ],
      ),
    );
  }
}
