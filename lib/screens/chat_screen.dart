import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/models.dart';
import '../services/firebase_realtime_sync.dart';

/// Full-featured real-time Messaging Hub:
/// - Tab 1: "Trò chuyện chung" (Group chat + "Gửi yêu cầu cập nhật" button)
/// - Tab 2: "Nhắn tin riêng" (1-on-1 private chat with any user in the system)
/// Syncs in real-time across Android, iOS, and Web via Firebase!
class ChatScreen extends StatefulWidget {
  final AppUser currentUser;
  final ValueListenable<int> refreshListenable;
  final VoidCallback? onMessagesChanged;

  const ChatScreen({
    super.key,
    required this.currentUser,
    required this.refreshListenable,
    this.onMessagesChanged,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;

  // Group chat state
  List<ChatMessage> _groupMessages = [];
  final _groupInputCtrl = TextEditingController();
  final _groupScrollCtrl = ScrollController();
  bool _isUpdateRequestMode = false;
  bool _sendingGroup = false;
  int _groupUnread = 0;

  // Direct messages state
  List<AppUser> _otherUsers = [];
  Map<String, ChatMessage?> _dmLastMessage = {};
  Map<String, int> _dmUnread = {};
  int _totalDmUnread = 0;
  AppUser? _activeDmPartner;
  List<ChatMessage> _dmMessages = [];
  final _dmInputCtrl = TextEditingController();
  final _dmScrollCtrl = ScrollController();
  bool _sendingDm = false;

  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
    _tabCtrl.addListener(_onTabChanged);
    widget.refreshListenable.addListener(_onRemoteRefresh);
    _loadAll(markActiveRead: true, notifyParentBadge: true);
    FirebaseRealtimeSync.instance.pullIfRemoteChanged(force: true);
  }

  @override
  void dispose() {
    widget.refreshListenable.removeListener(_onRemoteRefresh);
    _tabCtrl.removeListener(_onTabChanged);
    _tabCtrl.dispose();
    _groupInputCtrl.dispose();
    _groupScrollCtrl.dispose();
    _dmInputCtrl.dispose();
    _dmScrollCtrl.dispose();
    super.dispose();
  }

  void _onRemoteRefresh() {
    if (mounted) {
      _loadAll(markActiveRead: true, notifyParentBadge: false);
    }
  }

  void _onTabChanged() {
    if (!_tabCtrl.indexIsChanging) {
      _loadAll(markActiveRead: true, notifyParentBadge: true);
    }
  }

  Future<void> _loadAll({
    bool markActiveRead = false,
    bool notifyParentBadge = false,
  }) async {
    if (_isLoading) return;
    _isLoading = true;
    try {
      final me = widget.currentUser.username;

      if (markActiveRead && _tabCtrl.index == 0) {
        await DatabaseHelper.instance.markChatRoomRead(ChatMessage.groupRoomId, me);
      }
      if (markActiveRead && _tabCtrl.index == 1 && _activeDmPartner != null) {
        final room = ChatMessage.dmRoomId(me, _activeDmPartner!.username);
        await DatabaseHelper.instance.markChatRoomRead(room, me);
      }

      final groupMsgs = await DatabaseHelper.instance.getChatMessages(ChatMessage.groupRoomId);
      final groupUnread = await DatabaseHelper.instance.getUnreadCountForRoom(ChatMessage.groupRoomId, me);

      final allUsers = await DatabaseHelper.instance.getUsers();
      final others = allUsers
          .where((u) => u.username.toLowerCase() != me.toLowerCase())
          .toList();

      final lastMap = <String, ChatMessage?>{};
      final unreadMap = <String, int>{};
      int dmUnreadTotal = 0;

      // Batch-fetch latest DM messages in 1 query instead of N+1 queries (smooth on Web WASM!)
      final allDmMsgs = await DatabaseHelper.instance.getAllDmMessagesForUser(me);
      final byRoom = <String, List<ChatMessage>>{};
      for (final m in allDmMsgs) {
        byRoom.putIfAbsent(m.roomId, () => []).add(m);
      }
      final seenMap = await DatabaseHelper.instance.getChatLastSeenMap(me);

      for (final u in others) {
        final room = ChatMessage.dmRoomId(me, u.username);
        final list = byRoom[room] ?? const <ChatMessage>[];
        final last = list.isNotEmpty ? list.last : null;
        final seenId = seenMap[room] ?? 0;
        final unread = list
            .where((m) =>
                m.id > seenId &&
                m.senderUsername.toLowerCase() != me.toLowerCase())
            .length;
        lastMap[u.username] = last;
        unreadMap[u.username] = unread;
        dmUnreadTotal += unread;
      }

      // Sort DM list so people with most recent messages appear first
      others.sort((a, b) {
        final la = lastMap[a.username]?.createdAt ?? '';
        final lb = lastMap[b.username]?.createdAt ?? '';
        if (la != lb) return lb.compareTo(la);
        return a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase());
      });

      List<ChatMessage> dmMsgs = [];
      if (_activeDmPartner != null) {
        final room = ChatMessage.dmRoomId(me, _activeDmPartner!.username);
        dmMsgs = byRoom[room] ?? const <ChatMessage>[];
      }

      if (!mounted) return;
      setState(() {
        _groupMessages = groupMsgs;
        _groupUnread = groupUnread;
        _otherUsers = others;
        _dmLastMessage = lastMap;
        _dmUnread = unreadMap;
        _totalDmUnread = dmUnreadTotal;
        _dmMessages = dmMsgs;
      });
      if (notifyParentBadge) {
        widget.onMessagesChanged?.call();
      }
      _scrollToBottom(_tabCtrl.index == 0 ? _groupScrollCtrl : _dmScrollCtrl);
    } finally {
      _isLoading = false;
    }
  }

  void _scrollToBottom(ScrollController ctrl) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (ctrl.hasClients) {
        ctrl.animateTo(
          ctrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendGroupMessage() async {
    final text = _groupInputCtrl.text.trim();
    if (text.isEmpty || _sendingGroup) return;
    setState(() => _sendingGroup = true);
    try {
      await DatabaseHelper.instance.sendChatMessage(
        roomId: ChatMessage.groupRoomId,
        sender: widget.currentUser,
        recipientUsername: '',
        messageType: _isUpdateRequestMode ? 'update_request' : 'text',
        content: text,
      );
      _groupInputCtrl.clear();
      if (_isUpdateRequestMode && mounted) {
        setState(() => _isUpdateRequestMode = false);
      }
      await _loadAll(markActiveRead: true);
    } finally {
      if (mounted) setState(() => _sendingGroup = false);
    }
  }

  Future<void> _sendDmMessage() async {
    final partner = _activeDmPartner;
    final text = _dmInputCtrl.text.trim();
    if (partner == null || text.isEmpty || _sendingDm) return;
    setState(() => _sendingDm = true);
    try {
      final room = ChatMessage.dmRoomId(widget.currentUser.username, partner.username);
      await DatabaseHelper.instance.sendChatMessage(
        roomId: room,
        sender: widget.currentUser,
        recipientUsername: partner.username,
        messageType: 'text',
        content: text,
      );
      _dmInputCtrl.clear();
      await _loadAll(markActiveRead: true);
    } finally {
      if (mounted) setState(() => _sendingDm = false);
    }
  }

  String _formatTime(String iso) {
    if (iso.length >= 16) {
      return '${iso.substring(11, 16)} • ${iso.substring(8, 10)}/${iso.substring(5, 7)}';
    }
    return iso;
  }

  Widget _buildBubble(ChatMessage m) {
    final isMe = m.senderUsername.toLowerCase() == widget.currentUser.username.toLowerCase();
    final isReq = m.isUpdateRequest;

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        decoration: BoxDecoration(
          color: isReq
              ? const Color(0xFFFFF7ED)
              : (isMe ? const Color(0xFF0F766E) : Colors.white),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isMe ? 16 : 4),
            bottomRight: Radius.circular(isMe ? 4 : 16),
          ),
          border: isReq
              ? Border.all(color: const Color(0xFFEA580C), width: 1.5)
              : (isMe ? null : Border.all(color: const Color(0xFFE2E8F0))),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isReq)
              Container(
                margin: const EdgeInsets.only(bottom: 5),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFEA580C),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.campaign_rounded, size: 13, color: Colors.white),
                    SizedBox(width: 4),
                    Text(
                      'YÊU CẦU CẬP NHẬT',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
            if (!isMe || isReq)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '${m.senderName} (${m.senderRole == "admin" ? "Quản lý" : "NV"})',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: isReq
                        ? const Color(0xFF9A3412)
                        : (m.senderRole == 'admin'
                            ? const Color(0xFF0F766E)
                            : const Color(0xFF475569)),
                  ),
                ),
              ),
            Text(
              m.content,
              style: TextStyle(
                fontSize: 14,
                height: 1.35,
                color: isReq
                    ? const Color(0xFF431407)
                    : (isMe ? Colors.white : const Color(0xFF0F172A)),
              ),
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.bottomRight,
              child: Text(
                _formatTime(m.createdAt),
                style: TextStyle(
                  fontSize: 10,
                  color: isReq
                      ? const Color(0xFF9A3412).withValues(alpha: 0.75)
                      : (isMe ? Colors.white70 : const Color(0xFF94A3B8)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupTab() {
    return Column(
      children: [
        Expanded(
          child: _groupMessages.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Chưa có tin nhắn nhóm nào.\nBạn có thể trò chuyện chung với toàn bộ nhân sự hoặc gửi "Yêu cầu cập nhật" cho Quản lý tại đây!',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _groupScrollCtrl,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  itemCount: _groupMessages.length,
                  itemBuilder: (_, i) => _buildBubble(_groupMessages[i]),
                ),
        ),
        Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
          ),
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  FilterChip(
                    selected: _isUpdateRequestMode,
                    selectedColor: const Color(0xFFFFEDD5),
                    checkmarkColor: const Color(0xFFEA580C),
                    avatar: Icon(
                      Icons.campaign_rounded,
                      size: 16,
                      color: _isUpdateRequestMode
                          ? const Color(0xFFEA580C)
                          : const Color(0xFF64748B),
                    ),
                    label: Text(
                      'Gửi yêu cầu cập nhật',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: _isUpdateRequestMode
                            ? const Color(0xFF9A3412)
                            : const Color(0xFF475569),
                      ),
                    ),
                    onSelected: (v) => setState(() => _isUpdateRequestMode = v),
                  ),
                  if (_isUpdateRequestMode)
                    const Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(left: 8),
                        child: Text(
                          'Sẽ nổi bật & báo cho Quản lý',
                          style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFFEA580C),
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _groupInputCtrl,
                      minLines: 1,
                      maxLines: 3,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _sendGroupMessage(),
                      decoration: InputDecoration(
                        hintText: _isUpdateRequestMode
                            ? 'Nhập nội dung yêu cầu cập nhật hàng/giá/tồn kho...'
                            : 'Nhắn tin vào nhóm chung...',
                        isDense: true,
                        filled: true,
                        fillColor: _isUpdateRequestMode
                            ? const Color(0xFFFFF7ED)
                            : const Color(0xFFF1F5F9),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  CircleAvatar(
                    backgroundColor: _isUpdateRequestMode
                        ? const Color(0xFFEA580C)
                        : const Color(0xFF0F766E),
                    child: IconButton(
                      onPressed: _sendingGroup ? null : _sendGroupMessage,
                      icon: _sendingGroup
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded, color: Colors.white, size: 19),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDirectMessagesTab() {
    final partner = _activeDmPartner;
    if (partner != null) {
      return Column(
        children: [
          Container(
            color: const Color(0xFFF8FAFC),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              children: [
                IconButton(
                  onPressed: () {
                    setState(() => _activeDmPartner = null);
                    _loadAll();
                  },
                  icon: const Icon(Icons.arrow_back_rounded, color: Color(0xFF0F172A)),
                ),
                CircleAvatar(
                  radius: 18,
                  backgroundColor: partner.isAdmin
                      ? const Color(0xFF0F766E)
                      : const Color(0xFF2563EB),
                  child: Text(
                    partner.fullName.isNotEmpty ? partner.fullName[0].toUpperCase() : '?',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        partner.fullName,
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                      ),
                      Text(
                        '@${partner.username} • ${partner.isAdmin ? "Quản lý" : "Nhân viên"} • Nhắn tin riêng',
                        style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _dmMessages.isEmpty
                ? Center(
                    child: Text(
                      'Bắt đầu cuộc trò chuyện riêng với ${partner.fullName}.\nChỉ bạn và ${partner.fullName} thấy tin nhắn này.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Color(0xFF64748B), fontSize: 13),
                    ),
                  )
                : ListView.builder(
                    controller: _dmScrollCtrl,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    itemCount: _dmMessages.length,
                    itemBuilder: (_, i) => _buildBubble(_dmMessages[i]),
                  ),
          ),
          Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
            ),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _dmInputCtrl,
                    minLines: 1,
                    maxLines: 3,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _sendDmMessage(),
                    decoration: InputDecoration(
                      hintText: 'Nhắn tin riêng cho ${partner.fullName}...',
                      isDense: true,
                      filled: true,
                      fillColor: const Color(0xFFF1F5F9),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                CircleAvatar(
                  backgroundColor: const Color(0xFF2563EB),
                  child: IconButton(
                    onPressed: _sendingDm ? null : _sendDmMessage,
                    icon: _sendingDm
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        : const Icon(Icons.send_rounded, color: Colors.white, size: 19),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (_otherUsers.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Chưa có tài khoản nhân sự nào khác trong hệ thống để nhắn tin riêng.\nQuản lý có thể tạo thêm tài khoản ở tab Quản trị.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(10),
      itemCount: _otherUsers.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (_, i) {
        final u = _otherUsers[i];
        final last = _dmLastMessage[u.username];
        final unread = _dmUnread[u.username] ?? 0;

        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: unread > 0 ? const Color(0xFF2563EB) : const Color(0xFFE2E8F0),
              width: unread > 0 ? 1.4 : 1,
            ),
          ),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: u.isAdmin ? const Color(0xFF0F766E) : const Color(0xFF2563EB),
              child: Text(
                u.fullName.isNotEmpty ? u.fullName[0].toUpperCase() : '?',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
              ),
            ),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    u.fullName,
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: u.isAdmin ? const Color(0xFFCCFBF1) : const Color(0xFFDBEAFE),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    u.isAdmin ? 'Quản lý' : 'Nhân viên',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: u.isAdmin ? const Color(0xFF0F766E) : const Color(0xFF1D4ED8),
                    ),
                  ),
                ),
              ],
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                last != null
                    ? '${last.senderUsername.toLowerCase() == widget.currentUser.username.toLowerCase() ? "Bạn: " : ""}${last.content}'
                    : '@${u.username} • Nhấn để nhắn tin riêng',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: unread > 0 ? FontWeight.w700 : FontWeight.w400,
                  color: unread > 0 ? const Color(0xFF0F172A) : const Color(0xFF64748B),
                ),
              ),
            ),
            trailing: unread > 0
                ? CircleAvatar(
                    radius: 11,
                    backgroundColor: const Color(0xFFEF4444),
                    child: Text(
                      '$unread',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  )
                : const Icon(Icons.chevron_right_rounded, color: Color(0xFF94A3B8)),
            onTap: () {
              setState(() => _activeDmPartner = u);
              _loadAll(markActiveRead: true);
            },
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F766E),
        foregroundColor: Colors.white,
        title: const Text(
          'Trò chuyện & Nhắn tin',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            tooltip: 'Đồng bộ tin nhắn ngay',
            onPressed: () async {
              await FirebaseRealtimeSync.instance.pullIfRemoteChanged(force: true);
              await _loadAll(markActiveRead: true);
            },
            icon: const Icon(Icons.sync_rounded),
          ),
        ],
        bottom: TabBar(
          controller: _tabCtrl,
          indicatorColor: Colors.white,
          indicatorWeight: 3,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
          tabs: [
            Tab(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.groups_rounded, size: 18),
                  const SizedBox(width: 6),
                  const Text('Trò chuyện chung'),
                  if (_groupUnread > 0) ...[
                    const SizedBox(width: 5),
                    CircleAvatar(
                      radius: 9,
                      backgroundColor: const Color(0xFFEF4444),
                      child: Text(
                        '$_groupUnread',
                        style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Tab(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.person_rounded, size: 18),
                  const SizedBox(width: 6),
                  const Text('Nhắn tin riêng'),
                  if (_totalDmUnread > 0) ...[
                    const SizedBox(width: 5),
                    CircleAvatar(
                      radius: 9,
                      backgroundColor: const Color(0xFFEF4444),
                      child: Text(
                        '$_totalDmUnread',
                        style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _buildGroupTab(),
          _buildDirectMessagesTab(),
        ],
      ),
    );
  }
}
