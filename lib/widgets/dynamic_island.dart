import 'dart:async';
import 'package:flutter/material.dart';
import '../services/firebase_realtime_sync.dart';
import '../services/notification_service.dart';

/// In-app Interactive Dynamic Island for POS notifications & quick navigation.
class InteractiveDynamicIsland extends StatefulWidget {
  final int unreadCount;
  final String activeUserLabel;
  final VoidCallback? onTapIdle;
  final void Function(String targetTab)? onNavigateTab;

  const InteractiveDynamicIsland({
    super.key,
    required this.unreadCount,
    required this.activeUserLabel,
    this.onTapIdle,
    this.onNavigateTab,
  });

  @override
  State<InteractiveDynamicIsland> createState() =>
      _InteractiveDynamicIslandState();
}

class _InteractiveDynamicIslandState extends State<InteractiveDynamicIsland> {
  StreamSubscription<IslandEvent>? _sub;
  IslandEvent? _currentEvent;
  bool _isExpanded = false;
  bool _controlHubOpen = false;
  bool _syncingPulse = false;
  Timer? _autoHideTimer;

  @override
  void initState() {
    super.initState();
    _sub = NotificationService.instance.islandStream.listen((event) {
      if (!mounted) return;
      _autoHideTimer?.cancel();
      setState(() {
        _controlHubOpen = false;
        _currentEvent = event;
        _isExpanded = event.isExternal;
      });
      _scheduleAutoCollapse(event.isExternal ? 6 : 4);
    });
  }

  void _scheduleAutoCollapse(int seconds) {
    _autoHideTimer?.cancel();
    _autoHideTimer = Timer(Duration(seconds: seconds), () {
      if (!mounted) return;
      setState(() {
        _isExpanded = false;
        _currentEvent = null;
      });
    });
  }

  void _dismissAll() {
    _autoHideTimer?.cancel();
    setState(() {
      _isExpanded = false;
      _controlHubOpen = false;
      _currentEvent = null;
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _autoHideTimer?.cancel();
    super.dispose();
  }

  Color _accentFor(String type) {
    switch (type) {
      case 'import':
        return const Color(0xFF34D399);
      case 'export':
        return const Color(0xFF38BDF8);
      case 'expiry':
      case 'error':
        return const Color(0xFFF87171);
      default:
        return const Color(0xFFFBBF24);
    }
  }

  IconData _iconFor(String type) {
    switch (type) {
      case 'import':
        return Icons.move_to_inbox_rounded;
      case 'export':
        return Icons.outbox_rounded;
      case 'expiry':
      case 'error':
        return Icons.warning_amber_rounded;
      default:
        return Icons.notifications_active_rounded;
    }
  }

  Future<void> _triggerQuickSync() async {
    if (_syncingPulse) return;
    setState(() => _syncingPulse = true);
    await FirebaseRealtimeSync.instance.ensureConnectedAndSync(forcePull: true);
    if (mounted) {
      setState(() => _syncingPulse = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.of(context).size.width;
    final hasEvent = _currentEvent != null;
    final isWide = _controlHubOpen || (hasEvent && _isExpanded);

    final double targetWidth = isWide
        ? (screenW - 20).clamp(305, 430)
        : (hasEvent ? (screenW - 44).clamp(275, 365) : (widget.unreadCount > 0 ? 205 : 178));

    final double targetRadius = isWide ? 30 : 24;

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 5),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onVerticalDragEnd: (details) {
                final v = details.primaryVelocity ?? 0;
                if (v < -130) {
                  _dismissAll();
                } else if (v > 130) {
                  _autoHideTimer?.cancel();
                  setState(() {
                    if (hasEvent) {
                      _isExpanded = true;
                    } else {
                      _controlHubOpen = true;
                    }
                  });
                }
              },
              onHorizontalDragEnd: (details) {
                if ((details.primaryVelocity ?? 0).abs() > 180) {
                  _dismissAll();
                }
              },
              onLongPress: () {
                _autoHideTimer?.cancel();
                setState(() {
                  _currentEvent = null;
                  _isExpanded = false;
                  _controlHubOpen = !_controlHubOpen;
                });
              },
              onTap: () {
                if (hasEvent) {
                  _autoHideTimer?.cancel();
                  setState(() => _isExpanded = !_isExpanded);
                  if (!_isExpanded) _scheduleAutoCollapse(3);
                } else {
                  setState(() => _controlHubOpen = !_controlHubOpen);
                }
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 360),
                curve: Curves.easeOutBack,
                width: targetWidth,
                padding: EdgeInsets.symmetric(
                  horizontal: isWide ? 16 : 13,
                  vertical: isWide ? 14 : 8,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF000000),
                  borderRadius: BorderRadius.circular(targetRadius),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: isWide ? 0.16 : 0.11),
                    width: 1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isWide ? 0.42 : 0.28),
                      blurRadius: isWide ? 24 : 12,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  child: _controlHubOpen
                      ? _buildControlHub()
                      : (!hasEvent
                          ? _buildIdleContent()
                          : (_isExpanded
                              ? _buildExpandedContent(_currentEvent!)
                              : _buildCompactContent(_currentEvent!))),
                ),
              ),
            ),
            // iPhone 17 Pro Max Detached Split Activity Bubble when idle
            if (!isWide && !hasEvent) ...[
              const SizedBox(width: 6),
              GestureDetector(
                onTap: () {
                  if (widget.unreadCount > 0) {
                    widget.onTapIdle?.call();
                  } else {
                    _triggerQuickSync();
                  }
                },
                child: ValueListenableBuilder<String>(
                  valueListenable: FirebaseRealtimeSync.instance.statusText,
                  builder: (_, status, __) {
                    final online = status.contains('Đã kết nối') ||
                        status.contains('Đã đồng bộ') ||
                        status.contains('DB mới');
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 280),
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: const Color(0xFF000000),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                          width: 1,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.28),
                            blurRadius: 10,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: Center(
                        child: _syncingPulse
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFF38BDF8),
                                ),
                              )
                            : widget.unreadCount > 0
                                ? Text(
                                    widget.unreadCount > 99 ? '99+' : '${widget.unreadCount}',
                                    style: const TextStyle(
                                      color: Color(0xFFF87171),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  )
                                : Icon(
                                    online ? Icons.cloud_done_rounded : Icons.cloud_sync_rounded,
                                    size: 16,
                                    color: online ? const Color(0xFF34D399) : const Color(0xFFFBBF24),
                                  ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildIdleContent() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.unreadCount > 0
                ? const Color(0xFFEF4444)
                : const Color(0xFF34D399),
            boxShadow: [
              BoxShadow(
                color: (widget.unreadCount > 0
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF34D399))
                    .withValues(alpha: 0.65),
                blurRadius: 6,
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            widget.unreadCount > 0
                ? '${widget.unreadCount} thông báo mới'
                : widget.activeUserLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
        ),
        const SizedBox(width: 4),
        const Icon(Icons.keyboard_arrow_down_rounded, color: Color(0xFF64748B), size: 15),
      ],
    );
  }

  /// In-app Quick Control Hub (expanded on Tap/Long-Press)
  Widget _buildControlHub() {
    Widget navChip(String key, IconData icon, String label, Color color) {
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            setState(() => _controlHubOpen = false);
            widget.onNavigateTab?.call(key);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: color, size: 18),
                const SizedBox(height: 3),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [Color(0xFF14B8A6), Color(0xFF0F766E)],
                ),
              ),
              child: const Icon(Icons.bolt_rounded, color: Colors.white, size: 19),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: FirebaseRealtimeSync.instance.statusText,
                builder: (_, st, __) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.activeUserLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      'Firebase: $st',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF34D399),
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: 'Đồng bộ ngay',
              onPressed: _triggerQuickSync,
              icon: _syncingPulse
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF38BDF8)),
                    )
                  : const Icon(Icons.sync_rounded, color: Color(0xFF38BDF8), size: 20),
            ),
            IconButton(
              tooltip: 'Thu gọn',
              onPressed: () => setState(() => _controlHubOpen = false),
              icon: const Icon(Icons.close_rounded, color: Color(0xFF94A3B8), size: 19),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            navChip('ops', Icons.swap_vert_circle_rounded, 'Nhập/Xuất', const Color(0xFF34D399)),
            const SizedBox(width: 6),
            navChip('lookup', Icons.qr_code_scanner_rounded, 'Tra cứu', const Color(0xFF38BDF8)),
            const SizedBox(width: 6),
            navChip('inventory', Icons.warehouse_rounded, 'Kho hàng', const Color(0xFFFBBF24)),
            const SizedBox(width: 6),
            navChip('reports', Icons.bar_chart_rounded, 'Báo cáo', const Color(0xFFA78BFA)),
            const SizedBox(width: 6),
            navChip('admin', Icons.notifications_rounded, 'Quản lý', const Color(0xFFF87171)),
          ],
        ),
      ],
    );
  }

  Widget _buildCompactContent(IslandEvent ev) {
    final accent = _accentFor(ev.type);
    return Row(
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.22),
            shape: BoxShape.circle,
          ),
          child: Icon(_iconFor(ev.type), color: accent, size: 17),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                ev.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                ev.body,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
        const Icon(Icons.expand_more, color: Color(0xFF94A3B8), size: 18),
      ],
    );
  }

  Widget _buildExpandedContent(IslandEvent ev) {
    final accent = _accentFor(ev.type);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.22),
                shape: BoxShape.circle,
              ),
              child: Icon(_iconFor(ev.type), color: accent, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ev.isExternal ? 'LIVE ACTIVITY • NGOÀI HỆ THỐNG' : 'DYNAMIC ISLAND • POS REALTIME',
                    style: TextStyle(
                      color: accent,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    ev.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          ev.body,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Color(0xFFE2E8F0),
            fontSize: 12,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            if (ev.targetTab != null)
              Expanded(
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  onPressed: () {
                    final tab = ev.targetTab!;
                    _dismissAll();
                    widget.onNavigateTab?.call(tab);
                  },
                  child: Text(
                    ev.actionLabel ?? 'Xem ngay',
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                  ),
                ),
              ),
            if (ev.targetTab != null) const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0xFF334155)),
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                onPressed: _dismissAll,
                child: const Text(
                  'Đóng',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
