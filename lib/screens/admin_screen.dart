import 'dart:async';
import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/models.dart';
import '../services/app_update_service.dart';
import '../services/bulk_import_service.dart';
import '../services/firebase_config_parser.dart';
import '../services/firebase_realtime_sync.dart';
import '../services/lan_config_sync.dart';
import '../services/master_catalog_service.dart';
import '../services/notification_service.dart';
import '../utils/business_logic.dart';
import '../widgets/user_qr_card_dialog.dart';
import 'liquor_vault_screen.dart';

class AdminScreen extends StatefulWidget {
  final AppUser currentUser;
  final int refreshTrigger;
  final VoidCallback onLogout;
  final VoidCallback onNotificationsRead;
  final void Function(AppUser updatedUser) onUserUpdated;

  const AdminScreen({
    super.key,
    required this.currentUser,
    required this.refreshTrigger,
    required this.onLogout,
    required this.onNotificationsRead,
    required this.onUserUpdated,
  });

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  List<AppUser> _users = [];
  List<ActivityNotificationItem> _notifications = [];
  FirebaseSyncConfig? _fbConfig;
  bool _syncingNow = false;
  bool _fbPreferFirestore = false;

  // Master Barcode Catalog (DS_Barcode) lightweight .tsv.gz file stats
  int _customCatalogCount = 0;
  int _customCatalogSizeBytes = 0;

  String _notifDate = toIsoDate();
  bool _filterNotifByDay = true;

  final _fbUrlCtrl = TextEditingController();
  final _fbProjectCtrl = TextEditingController();
  final _fbApiKeyCtrl = TextEditingController();
  final _fbStoreCtrl = TextEditingController();
  final _notifScrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void didUpdateWidget(covariant AdminScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTrigger != widget.refreshTrigger) {
      _loadData();
    }
  }

  @override
  void dispose() {
    _fbUrlCtrl.dispose();
    _fbProjectCtrl.dispose();
    _fbApiKeyCtrl.dispose();
    _fbStoreCtrl.dispose();
    _notifScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final notifs = await DatabaseHelper.instance.getNotifications(
      dateIso: _filterNotifByDay ? _notifDate : null,
    );
    final fb = await DatabaseHelper.instance.getFirebaseConfig();
    final users = widget.currentUser.isAdmin
        ? await DatabaseHelper.instance.getUsers()
        : <AppUser>[];
    final mcStats = await MasterCatalogService.instance.getCustomCatalogStats();
    if (!mounted) return;
    setState(() {
      _notifications = notifs;
      _users = users;
      _fbConfig = fb;
      _fbPreferFirestore = fb.preferFirestore;
      _customCatalogCount = mcStats.skuCount;
      _customCatalogSizeBytes = mcStats.fileSizeBytes;
      _fbUrlCtrl.text = fb.databaseUrl;
      _fbProjectCtrl.text = fb.projectId;
      _fbApiKeyCtrl.text = fb.apiKey;
      _fbStoreCtrl.text = fb.storeId;
    });
  }

  void _shiftNotifDate(int deltaDays) {
    final base = parseIsoDate(_notifDate) ?? DateTime.now();
    setState(() {
      _filterNotifByDay = true;
      _notifDate = toIsoDate(base.add(Duration(days: deltaDays)));
    });
    _loadData();
  }

  /// BOTH Admin and Staff can edit THEIR OWN profile name & password
  void _openEditOwnProfileDialog() {
    final nameCtrl = TextEditingController(text: widget.currentUser.fullName);
    final passCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sửa thông tin & mật khẩu của tôi'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              readOnly: true,
              controller: TextEditingController(text: widget.currentUser.username),
              decoration: const InputDecoration(labelText: 'Tên đăng nhập (không đổi)'),
            ),
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Họ tên hiển thị *'),
            ),
            TextField(
              controller: passCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Mật khẩu mới (để trống nếu giữ nguyên)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          ElevatedButton(
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty) return;
              final changedPass = passCtrl.text.trim().isNotEmpty;
              final updated = await DatabaseHelper.instance.updateOwnProfile(
                userId: widget.currentUser.id,
                fullName: nameCtrl.text,
                newPassword: passCtrl.text,
              );
              if (updated != null) {
                widget.onUserUpdated(updated);
              }
              if (ctx.mounted) Navigator.pop(ctx);
              await _loadData();
              if (mounted) {
                if (updated != null && changedPass) {
                  await UserQrCardDialog.show(
                    context,
                    updated,
                    headerNote: 'Đã đổi mật khẩu! Mã QR đăng nhập của bạn đã tự động cập nhật.',
                  );
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Đã cập nhật thông tin tài khoản của bạn!')),
                  );
                }
              }
            },
            child: const Text('Lưu thay đổi'),
          ),
        ],
      ),
    );
  }

  void _openAddUserDialog() {
    if (!widget.currentUser.isAdmin) return;
    final userCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    String role = 'staff';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Tạo tài khoản mới'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: userCtrl, decoration: const InputDecoration(labelText: 'Tên đăng nhập *')),
                TextField(controller: passCtrl, decoration: const InputDecoration(labelText: 'Mật khẩu *')),
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Họ tên (dùng cho NV Bảo vệ) *')),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: const InputDecoration(labelText: 'Phân quyền'),
                  items: const [
                    DropdownMenuItem(value: 'staff', child: Text('Nhân viên (Chỉ Nhập/Xuất & Tra cứu)')),
                    DropdownMenuItem(value: 'admin', child: Text('Quản lý (Toàn quyền)')),
                  ],
                  onChanged: (v) {
                    if (v != null) setLocal(() => role = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
            ElevatedButton(
              onPressed: () async {
                if (userCtrl.text.trim().isEmpty ||
                    passCtrl.text.isEmpty ||
                    nameCtrl.text.trim().isEmpty) {
                  return;
                }
                try {
                  final uname = userCtrl.text.trim();
                  final pwd = passCtrl.text;
                  await DatabaseHelper.instance.createUser(
                    username: uname,
                    password: pwd,
                    fullName: nameCtrl.text,
                    role: role,
                  );
                  FirebaseRealtimeSync.instance.pushNow();
                  final created = await DatabaseHelper.instance.login(uname, pwd);
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadData();
                  if (mounted && created != null) {
                    await UserQrCardDialog.show(
                      context,
                      created,
                      headerNote: 'Đã tạo tài khoản & tự sinh mã QR đăng nhập! Bạn có thể in ngay.',
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Lỗi tạo tài khoản: $e')),
                    );
                  }
                }
              },
              child: const Text('Tạo tài khoản & Tạo QR'),
            ),
          ],
        ),
      ),
    );
  }

  void _applyParsedFirebaseConfig(ParsedFirebaseConnection parsed) {
    if (!parsed.isValid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Không nhận dạng được Project ID hoặc Database URL từ nội dung vừa dán/chọn.'),
        ),
      );
      return;
    }
    setState(() {
      if (parsed.databaseUrl.isNotEmpty) {
        _fbUrlCtrl.text = parsed.databaseUrl;
      } else if (parsed.projectId.isNotEmpty && !parsed.preferFirestore) {
        _fbUrlCtrl.text = 'https://${parsed.projectId}-default-rtdb.firebaseio.com';
      } else if (parsed.preferFirestore) {
        _fbUrlCtrl.text = '';
      }
      if (parsed.projectId.isNotEmpty) _fbProjectCtrl.text = parsed.projectId;
      if (parsed.apiKey.isNotEmpty) _fbApiKeyCtrl.text = parsed.apiKey;
      if (parsed.storeId.isNotEmpty) _fbStoreCtrl.text = parsed.storeId;
      _fbPreferFirestore = parsed.preferFirestore;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFF0F766E),
        content: Text(
          'Đã nhận dạng định dạng ${parsed.detectedFormat} (${parsed.preferFirestore ? "Firestore" : "RTDB"})! '
          'Bấm "Lưu & Chuyển DB" để đồng bộ toàn bộ máy.',
        ),
      ),
    );
  }

  Future<void> _pickFirebaseJsonFile() async {
    try {
      final picked = await FirebaseConfigParser.pickAndParseJsonFile();
      if (!mounted || picked == null) return;
      _applyParsedFirebaseConfig(picked.parsed);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.red.shade700,
          content: Text('Lỗi đọc file .JSON: $e'),
        ),
      );
    }
  }

  void _openPasteFirebaseConfigDialog() {
    final pasteCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Dán cấu hình Firebase / Firestore'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Hỗ trợ tự nhận dạng: Node.js, Java, Python, Go, google-services.json, serviceAccountKey.json hoặc RTDB URL:',
              style: TextStyle(fontSize: 12, color: Color(0xFF475569)),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: pasteCtrl,
              maxLines: 7,
              decoration: InputDecoration(
                hintText:
                    'Dán đoạn code Node.js / Java / Python / Go hoặc nội dung file .json vào đây...',
                filled: true,
                fillColor: const Color(0xFFF8FAFC),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          ElevatedButton(
            onPressed: () {
              final raw = pasteCtrl.text.trim();
              if (raw.isEmpty) return;
              final parsed = FirebaseConfigParser.parse(raw);
              Navigator.pop(ctx);
              _applyParsedFirebaseConfig(parsed);
            },
            child: const Text('Tự động nhận dạng'),
          ),
        ],
      ),
    );
  }

  Future<void> _saveFirebaseSettings({
    required bool enabled,
    bool isToggleOnly = false,
    String mode = 'save', // 'save' | 'sync' | 'migrate'
  }) async {
    final oldCfg = _fbConfig;
    final rawUrl = _fbUrlCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    final projId = _fbProjectCtrl.text.trim();
    final apiKey = _fbApiKeyCtrl.text.trim();
    final storeId = _fbStoreCtrl.text.trim().isEmpty
        ? DefaultFirebaseConfig.storeId
        : _fbStoreCtrl.text.trim();

    if (enabled && rawUrl.isEmpty && projId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: Colors.orange,
          content: Text('Chưa có cấu hình Firebase! Vui lòng bấm "Chọn file .JSON" để nạp kết nối mới.'),
        ),
      );
      return;
    }

    final resolvedUrl = _fbPreferFirestore && rawUrl.isEmpty
        ? ''
        : (rawUrl.isNotEmpty
            ? rawUrl
            : (projId.isNotEmpty ? 'https://$projId-default-rtdb.firebaseio.com' : ''));

    final next = FirebaseSyncConfig(
      enabled: enabled,
      databaseUrl: resolvedUrl,
      projectId: projId,
      apiKey: apiKey,
      storeId: storeId,
      deviceId: oldCfg?.deviceId ?? 'DEV-001',
      lastSyncedAt: oldCfg?.lastSyncedAt ?? '',
      preferFirestore: _fbPreferFirestore,
    );

    if (isToggleOnly) {
      await DatabaseHelper.instance.saveFirebaseConfig(next);
      setState(() => _fbConfig = next);
      FirebaseRealtimeSync.instance.invalidateConfigCache();
      await FirebaseRealtimeSync.instance.broadcastSyncControl(
        syncEnabled: enabled,
        updatedBy: widget.currentUser.fullName,
      );
      if (enabled) {
        await LanConfigSync.instance.broadcastConfig(next);
        await FirebaseRealtimeSync.instance.ensureConnectedAndSync(forcePull: true);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: enabled ? const Color(0xFF0F766E) : Colors.orange.shade800,
            content: Text(
              enabled
                  ? 'Đã BẬT đồng bộ & phát tín hiệu tới toàn bộ máy con cập nhật liên tục!'
                  : 'Đã TẠM KHÓA đồng bộ & thông báo tới các máy con.',
            ),
          ),
        );
      }
      return;
    }

    if (!enabled || !next.isConfigured) {
      await DatabaseHelper.instance.saveFirebaseConfig(next);
      setState(() => _fbConfig = next);
      await FirebaseRealtimeSync.instance.broadcastSyncControl(
        syncEnabled: false,
        updatedBy: widget.currentUser.fullName,
      );
      return;
    }

    // MODE 3: CHUYỂN DB (chuyển toàn bộ tài khoản, kho, hàng hóa, tồn kho, phiếu & DS Barcode sang DB mới; chỉ xóa thông báo)
    if (mode == 'migrate') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          title: const Text('Chuyển sang Database mới?'),
          content: Text(
            'Hệ thống sẽ chuyển TOÀN BỘ dữ liệu hiện tại sang Database mới (${next.storeId} • ${next.useFirestorePrimary ? "Firestore" : "RTDB"}):\n\n'
            '✅ Giữ toàn bộ tài khoản User đã tạo\n'
            '✅ Giữ toàn bộ Kho hàng, Hàng hóa, Tồn kho, Phiếu nhập/xuất/chuyển kho & File DS Barcode\n'
            '🗑️ Chỉ xóa toàn bộ lịch sử Thông báo cũ\n'
            '📡 Tự động gửi tín hiệu chuyển đổi sang DB mới cho toàn bộ các máy khác.\n\n'
            'Bạn có chắc chắn muốn thực hiện không?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dCtx, false),
              child: const Text('Hủy'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD97706),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dCtx, true),
              child: const Text('Xác nhận Chuyển DB'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;

      setState(() => _syncingNow = true);
      final res = await FirebaseRealtimeSync.instance.migrateToNewDatabase(
        oldConfig: oldCfg,
        newConfig: next,
        switchedBy: widget.currentUser.fullName,
      );
      if (mounted) {
        setState(() {
          _fbConfig = next;
          _syncingNow = false;
        });
        await _loadData();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: res.pushedNewDb ? const Color(0xFF0F766E) : Colors.orange.shade800,
            duration: const Duration(seconds: 6),
            content: Text(
              res.pushedNewDb
                  ? 'Đã chuyển sang DB mới (${next.storeId})! Mang theo ${res.migratedUsers} tài khoản, ${res.migratedProducts} sản phẩm & toàn bộ dữ liệu (chỉ xóa thông báo) và phát đồng bộ tới mọi máy khác!'
                  : 'Không kết nối được Database mới (${FirebaseRealtimeSync.instance.statusText.value}). Kiểm tra lại file .JSON & Rules Firebase.',
            ),
          ),
        );
      }
      return;
    }

    // MODE 2: ĐỒNG BỘ (kéo & đồng bộ toàn bộ dữ liệu có sẵn trong Database về hệ thống)
    if (mode == 'sync') {
      setState(() => _syncingNow = true);
      await DatabaseHelper.instance.saveFirebaseConfig(next);
      setState(() => _fbConfig = next);
      FirebaseRealtimeSync.instance.invalidateConfigCache();
      final pulled = await FirebaseRealtimeSync.instance.pullIfRemoteChanged(force: true);
      await FirebaseRealtimeSync.instance.pullMasterCatalogCustom(force: true);
      unawaited(FirebaseRealtimeSync.instance.ensureConnectedAndSync(forcePull: false));
      if (mounted) {
        setState(() => _syncingNow = false);
        await _loadData();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: pulled ? const Color(0xFF0F766E) : Colors.blueGrey.shade700,
            duration: const Duration(seconds: 5),
            content: Text(
              pulled
                  ? 'Đã đồng bộ toàn bộ dữ liệu (tài khoản, kho, hàng hóa, phiếu & DS Barcode) từ Database (${next.storeId}) về hệ thống!'
                  : 'Đã kết nối Database (${next.storeId}) — dữ liệu trên máy hiện đã khớp mới nhất hoặc Database đang trống.',
            ),
          ),
        );
      }
      return;
    }

    // MODE 1: LƯU (lưu cấu hình kết nối & phát chuỗi kết nối tới mọi máy khác mà không ghi đè dữ liệu)
    setState(() => _syncingNow = true);
    await DatabaseHelper.instance.saveFirebaseConfig(next);
    setState(() => _fbConfig = next);
    FirebaseRealtimeSync.instance.invalidateConfigCache();
    final regOk = await FirebaseRealtimeSync.instance.publishToCloudConfigRegistry(
      next,
      updatedBy: widget.currentUser.fullName,
    );
    await LanConfigSync.instance.broadcastConfig(next);
    unawaited(FirebaseRealtimeSync.instance.ensureConnectedAndSync(forcePull: true));
    if (mounted) {
      setState(() => _syncingNow = false);
      await _loadData();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF2563EB),
          duration: const Duration(seconds: 5),
          content: Text(
            'Đã lưu cấu hình ${next.useFirestorePrimary ? "Firestore" : "Firebase RTDB"} (${next.storeId})! '
            '${regOk ? "Đã phát chuỗi kết nối tới toàn bộ máy khác." : "Đã lưu cục bộ & phát WiFi nội bộ."}',
          ),
        ),
      );
    }
  }

  /// Admin Master Barcode Catalog (DS_Barcode 207,861 rows + custom edits synced across all devices)
  Future<void> _openMasterCatalogManager() async {
    final searchCtrl = TextEditingController();
    List<MasterCatalogEntry> results = await MasterCatalogService.instance.searchCatalog('', limit: 35);

    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Future<void> runSearch(String q) async {
            final found = await MasterCatalogService.instance.searchCatalog(q, limit: 40);
            setLocal(() => results = found);
          }

          Future<void> openEditEntry({MasterCatalogEntry? entry}) async {
            final skuC = TextEditingController(text: entry?.sku ?? '');
            final bcC = TextEditingController(text: entry?.joinedBarcodes ?? '');
            final nameC = TextEditingController(text: entry?.name ?? '');
            final unitC = TextEditingController(text: entry?.unit ?? '');
            final saved = await showDialog<bool>(
              context: ctx,
              builder: (eCtx) => AlertDialog(
                title: Text(entry == null ? 'Thêm mã vào Danh mục Master' : 'Sửa Danh mục Master'),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: skuC,
                        readOnly: entry != null,
                        decoration: const InputDecoration(labelText: 'Mã hàng (SKU) *'),
                      ),
                      TextField(
                        controller: bcC,
                        decoration: const InputDecoration(
                          labelText: 'Mã vạch (nhiều barcode cách nhau dấu phẩy)',
                        ),
                      ),
                      TextField(
                        controller: nameC,
                        decoration: const InputDecoration(labelText: 'Tên hàng *'),
                      ),
                      TextField(
                        controller: unitC,
                        decoration: const InputDecoration(labelText: 'Quy cách'),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(eCtx, false), child: const Text('Hủy')),
                  ElevatedButton(
                    onPressed: () async {
                      if (skuC.text.trim().isEmpty || nameC.text.trim().isEmpty) return;
                      final res = await MasterCatalogService.instance.upsertSingleCustomEntry(
                        sku: skuC.text.trim(),
                        barcodes: bcC.text.trim(),
                        name: nameC.text.trim(),
                        unit: unitC.text.trim(),
                      );
                      await FirebaseRealtimeSync.instance.pushCatalogFileToCloud(
                        gzBytes: res.gzBytes,
                        skuCount: res.skuCount,
                        fileName: 'custom_master_catalog.tsv.gz',
                        updatedBy: widget.currentUser.fullName,
                      );
                      if (eCtx.mounted) Navigator.pop(eCtx, true);
                    },
                    child: const Text('Lưu & Đồng bộ'),
                  ),
                ],
              ),
            );
            if (saved == true) {
              await runSearch(searchCtrl.text);
              await _loadData();
            }
          }

          Future<void> importCatalogFile() async {
            try {
              final files = await BulkImportService.pickMultipleFilesRaw();
              if (files == null || files.isEmpty || !ctx.mounted) return;

              showDialog(
                context: ctx,
                barrierDismissible: false,
                builder: (_) => const AlertDialog(
                  content: Row(
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          'Đang xuất sang file dữ liệu siêu nhẹ (.tsv.gz) & gửi thông báo đồng bộ tới toàn bộ các máy khác...',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              );

              int totalSkuCount = 0;
              int fileSizeBytes = 0;
              bool syncedCloud = false;
              try {
                final allMapped = <Map<String, String>>[];
                for (final f in files) {
                  final parsed = await BulkImportService.parseFileBytes(
                    ext: f.ext,
                    bytes: f.bytes,
                  );
                  for (final r in parsed) {
                    allMapped.add({
                      'sku': r.sku,
                      'barcodes': r.barcode,
                      'name': r.name,
                      'unit': r.unit,
                    });
                  }
                }
                final exported = await MasterCatalogService.instance
                    .mergeAndExportCustomCatalogFile(allMapped);
                totalSkuCount = exported.skuCount;
                fileSizeBytes = exported.fileSizeBytes;
                final displayFileName = files.length == 1
                    ? files.first.fileName
                    : '${files.length} file DS Barcode';
                syncedCloud = await FirebaseRealtimeSync.instance.pushCatalogFileToCloud(
                  gzBytes: exported.gzBytes,
                  skuCount: exported.skuCount,
                  fileName: displayFileName,
                  updatedBy: widget.currentUser.fullName,
                );
              } finally {
                if (ctx.mounted) Navigator.of(ctx, rootNavigator: false).pop();
              }

              await runSearch(searchCtrl.text);
              await _loadData();
              if (mounted) {
                final kbStr = (fileSizeBytes / 1024).toStringAsFixed(1);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    backgroundColor: syncedCloud ? const Color(0xFF0F766E) : Colors.orange.shade800,
                    duration: const Duration(seconds: 6),
                    content: Text(
                      syncedCloud
                          ? 'Đã xuất $totalSkuCount mã ra file siêu nhẹ ($kbStr KB .tsv.gz — không đẩy vào DB chính) & gửi thông báo đồng bộ tức thì tới TOÀN BỘ các máy khác!'
                          : 'Đã xuất $totalSkuCount mã ra file cục bộ ($kbStr KB .tsv.gz) nhưng chưa đẩy được lên Firebase (kiểm tra mạng/file .JSON).',
                    ),
                  ),
                );
              }
            } catch (e) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Lỗi nhập file danh mục: $e')),
                );
              }
            }
          }

          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.menu_book_rounded, color: Color(0xFF0F766E)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Danh mục Master Barcode',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              height: 430,
              child: Column(
                children: [
                  Text(
                    'Tích hợp sẵn ${MasterCatalogService.instance.bundledRowCount} dòng DS_Barcode '
                    '(${MasterCatalogService.instance.uniqueSkuCount} mã hàng) + '
                    '$_customCatalogCount mã trong file siêu nhẹ '
                    '(${(_customCatalogSizeBytes / 1024).toStringAsFixed(1)} KB .tsv.gz, tách rời DB chính).',
                    style: const TextStyle(fontSize: 11.5, color: Color(0xFF475569)),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: searchCtrl,
                          decoration: InputDecoration(
                            hintText: 'Tìm mã vạch, mã hàng, tên...',
                            isDense: true,
                            prefixIcon: const Icon(Icons.search, size: 18),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onChanged: runSearch,
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        tooltip: 'Thêm mã mới',
                        onPressed: () => openEditEntry(),
                        icon: const Icon(Icons.add_circle, color: Color(0xFF0F766E)),
                      ),
                      IconButton(
                        tooltip: 'Cập nhật từ file Excel/CSV',
                        onPressed: importCatalogFile,
                        icon: const Icon(Icons.upload_file_rounded, color: Color(0xFF2563EB)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: results.isEmpty
                        ? const Center(
                            child: Text(
                              'Nhập Mã vạch, Mã hàng hoặc Tên hàng để tra cứu trong 207.861 dòng DS_Barcode.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                            ),
                          )
                        : ListView.separated(
                            itemCount: results.length,
                            separatorBuilder: (_, __) => const Divider(height: 8),
                            itemBuilder: (_, idx) {
                              final item = results[idx];
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  '${item.sku} • ${item.name}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                                ),
                                subtitle: Text(
                                  'BC: ${item.joinedBarcodes}${item.unit.isNotEmpty ? " • QC: ${item.unit}" : ""}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                trailing: IconButton(
                                  icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF2563EB)),
                                  onPressed: () => openEditEntry(entry: item),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Đóng'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = widget.currentUser.isAdmin;

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // Active Account Card (Self-edit allowed for BOTH Admin & Staff!)
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFE2E8F0)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: isAdmin ? const Color(0xFF0F766E) : const Color(0xFF2563EB),
                      child: Icon(
                        isAdmin ? Icons.admin_panel_settings : Icons.badge,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.currentUser.fullName,
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                          ),
                          Text(
                            'TK: ${widget.currentUser.username} • ${isAdmin ? "Quản lý (Toàn quyền)" : "Nhân viên"}',
                            style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _openEditOwnProfileDialog,
                        icon: const Icon(Icons.edit_outlined, size: 16),
                        label: const Text('Sửa / Đổi MK', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF0F766E),
                        side: const BorderSide(color: Color(0xFF0F766E)),
                      ),
                      onPressed: () => UserQrCardDialog.show(context, widget.currentUser),
                      icon: const Icon(Icons.qr_code_2, size: 16),
                      label: const Text('Mã QR', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        side: const BorderSide(color: Color(0xFFFCA5A5)),
                      ),
                      onPressed: widget.onLogout,
                      icon: const Icon(Icons.logout, size: 16),
                      label: const Text('Thoát', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // Continuous Firebase RTDB / Firestore Sync Card (Connect via .JSON file + Auto-Discovery across devices)
        if (isAdmin) ...[
          const SizedBox(height: 12),
          Card(
            elevation: 0,
            color: const Color(0xFFEFF6FF),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: const BorderSide(color: Color(0xFF93C5FD)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Row(
                          children: [
                            Icon(Icons.cloud_sync, color: Color(0xFF1D4ED8), size: 20),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Kết nối Firebase bằng file .JSON',
                                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Color(0xFF1E3A8A)),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: _fbConfig?.enabled ?? false,
                        onChanged: (v) => _saveFirebaseSettings(enabled: v, isToggleOnly: true),
                      ),
                    ],
                  ),
                  ValueListenableBuilder<String>(
                    valueListenable: FirebaseRealtimeSync.instance.statusText,
                    builder: (_, st, __) => Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFBFDBFE)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            st.contains('Đã kết nối') || st.contains('Đã đồng bộ') || st.contains('DB mới') || st.contains('tự nhận')
                                ? Icons.check_circle
                                : Icons.sync,
                            size: 15,
                            color: st.contains('Đã kết nối') || st.contains('Đã đồng bộ') || st.contains('tự nhận')
                                ? const Color(0xFF16A34A)
                                : const Color(0xFF2563EB),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Trạng thái: $st',
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF1E3A8A)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0F766E),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                      ),
                      onPressed: _pickFirebaseJsonFile,
                      icon: const Icon(Icons.file_open_rounded, size: 18),
                      label: const Text(
                        'Chọn file .JSON kết nối Firebase',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          backgroundColor: Colors.white,
                        ),
                        onPressed: _openPasteFirebaseConfigDialog,
                        icon: const Icon(Icons.code_rounded, size: 15),
                        label: const Text('Dán Node/Java/Python/Go', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
                      ),
                      ChoiceChip(
                        label: Text(
                          _fbPreferFirestore ? 'Chế độ: Firestore' : 'Chế độ: RTDB',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
                        ),
                        selected: _fbPreferFirestore,
                        onSelected: (v) => setState(() => _fbPreferFirestore = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '• Lưu: lưu cấu hình kết nối & gửi chuỗi kết nối tới máy khác.\n'
                    '• Đồng bộ: kéo & đồng bộ toàn bộ dữ liệu đang có trong Database về máy.\n'
                    '• Chuyển DB: chuyển toàn bộ tài khoản, hàng hóa & dữ liệu sang DB mới (chỉ xóa thông báo).',
                    style: TextStyle(fontSize: 11, color: Color(0xFF334155), height: 1.35),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _fbUrlCtrl,
                    decoration: InputDecoration(
                      labelText: _fbPreferFirestore
                          ? 'RTDB URL (để trống nếu dùng thuần Firestore)'
                          : 'Firebase Realtime Database URL *',
                      hintText: 'https://your-project-default-rtdb.firebaseio.com',
                      isDense: true,
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _fbProjectCtrl,
                          decoration: InputDecoration(
                            labelText: 'Firebase Project ID *',
                            isDense: true,
                            filled: true,
                            fillColor: Colors.white,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _fbStoreCtrl,
                          decoration: InputDecoration(
                            labelText: 'Mã cửa hàng (Store ID)',
                            isDense: true,
                            filled: true,
                            fillColor: Colors.white,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _fbApiKeyCtrl,
                    decoration: InputDecoration(
                      labelText: 'Web API Key (tùy chọn)',
                      isDense: true,
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Đồng bộ gần nhất: ${(_fbConfig?.lastSyncedAt.isNotEmpty == true) ? _fbConfig!.lastSyncedAt : "Chưa đồng bộ"}',
                    style: const TextStyle(fontSize: 11, color: Color(0xFF475569)),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _syncingNow
                              ? null
                              : () => _saveFirebaseSettings(enabled: true, mode: 'save'),
                          icon: _syncingNow
                              ? const SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                )
                              : const Icon(Icons.save_rounded, size: 15),
                          label: const Text('Lưu', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF2563EB),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _syncingNow
                              ? null
                              : () => _saveFirebaseSettings(enabled: true, mode: 'sync'),
                          icon: const Icon(Icons.sync_rounded, size: 15),
                          label: const Text('Đồng bộ', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF0F766E),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _syncingNow
                              ? null
                              : () => _saveFirebaseSettings(enabled: true, mode: 'migrate'),
                          icon: const Icon(Icons.swap_horiz_rounded, size: 15),
                          label: const Text('Chuyển DB', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFD97706),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.red.shade700,
                            side: BorderSide(color: Colors.red.shade300),
                            backgroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                          ),
                          onPressed: _syncingNow
                              ? null
                              : () async {
                                  final confirm = await showDialog<bool>(
                                    context: context,
                                    builder: (dCtx) => AlertDialog(
                                      title: const Text('Xóa hết Database?'),
                                      content: const Text(
                                        'Thao tác này sẽ XÓA TOÀN BỘ sản phẩm, tồn kho, kho hàng, phiếu nhập/xuất/chuyển kho, thông báo và toàn bộ dữ liệu file DS Barcode đã nạp (trên máy này + Firebase + mọi máy con).\n\n'
                                        '✅ Toàn bộ tài khoản User đã tạo sẽ được GIỮ LẠI!\n\n'
                                        'Bạn có chắc chắn muốn xóa hết không?',
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(dCtx, false),
                                          child: const Text('Hủy'),
                                        ),
                                        ElevatedButton(
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: Colors.red,
                                            foregroundColor: Colors.white,
                                          ),
                                          onPressed: () => Navigator.pop(dCtx, true),
                                          child: const Text('Xóa hết (Giữ User)'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirm != true || !mounted) return;
                                  setState(() => _syncingNow = true);
                                  final res = await FirebaseRealtimeSync.instance.resetCloudAndLocalDatabase();
                                  if (!mounted) return;
                                  setState(() => _syncingNow = false);
                                  await _loadData();
                                  widget.onNotificationsRead();
                                  if (!mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      backgroundColor: res.cloudCleared ? const Color(0xFF0F766E) : Colors.orange.shade800,
                                      duration: const Duration(seconds: 6),
                                      content: Text(res.message),
                                    ),
                                  );
                                },
                          icon: const Icon(Icons.delete_forever_rounded, size: 16),
                          label: const Text(
                            'Xóa hết DB',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.orange.shade900,
                            side: BorderSide(color: Colors.orange.shade400),
                            backgroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                          ),
                          onPressed: _syncingNow
                              ? null
                              : () async {
                                  final counts = await DatabaseHelper.instance.getDatabaseSectionCounts();
                                  if (!mounted) return;
                                  final selected = <String>{};
                                  final items = <(String, String, String)>[
                                    ('products', 'Sản phẩm & Tồn kho', '${counts['products'] ?? 0} mã hàng'),
                                    ('warehouses', 'Danh sách Kho hàng', '${counts['warehouses'] ?? 0} kho'),
                                    ('imports', 'Phiếu & Lịch sử Nhập hàng', '${counts['imports'] ?? 0} phiếu'),
                                    ('exports', 'Phiếu & Lịch sử Xuất hàng', '${counts['exports'] ?? 0} phiếu'),
                                    ('transfers', 'Phiếu & Lịch sử Chuyển kho', '${counts['transfers'] ?? 0} phiếu'),
                                    ('notifications', 'Thông báo hoạt động', '${counts['notifications'] ?? 0} thông báo'),
                                    ('master_catalog_custom', 'Dữ liệu file DS Barcode đã nạp', '${counts['master_catalog_custom'] ?? 0} mã'),
                                    ('staff_users', 'Tài khoản Nhân viên (giữ Admin gốc)', '${counts['staff_users'] ?? 0} tài khoản'),
                                  ];

                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (dCtx) => StatefulBuilder(
                                      builder: (dCtx, setLocal) => AlertDialog(
                                        title: const Text(
                                          'Chọn phần Database cần xóa',
                                          style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
                                        ),
                                        content: SizedBox(
                                          width: double.maxFinite,
                                          child: SingleChildScrollView(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                const Text(
                                                  'Tích chọn các mục bạn muốn xóa (dữ liệu đã chọn sẽ xóa trên máy này, trên Firebase và đồng bộ xóa tới mọi máy con):',
                                                  style: TextStyle(fontSize: 11.5, color: Color(0xFF475569)),
                                                ),
                                                const SizedBox(height: 6),
                                                ...items.map((it) {
                                                  final key = it.$1;
                                                  return CheckboxListTile(
                                                    dense: true,
                                                    contentPadding: EdgeInsets.zero,
                                                    value: selected.contains(key),
                                                    title: Text(
                                                      it.$2,
                                                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                                                    ),
                                                    subtitle: Text(
                                                      it.$3,
                                                      style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                                                    ),
                                                    onChanged: (v) {
                                                      setLocal(() {
                                                        if (v == true) {
                                                          selected.add(key);
                                                        } else {
                                                          selected.remove(key);
                                                        }
                                                      });
                                                    },
                                                  );
                                                }),
                                              ],
                                            ),
                                          ),
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () => Navigator.pop(dCtx, false),
                                            child: const Text('Hủy'),
                                          ),
                                          ElevatedButton(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: Colors.orange.shade800,
                                              foregroundColor: Colors.white,
                                            ),
                                            onPressed: selected.isEmpty
                                                ? null
                                                : () => Navigator.pop(dCtx, true),
                                            child: Text('Xóa (${selected.length} mục)'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                  if (confirmed != true || selected.isEmpty || !mounted) return;
                                  setState(() => _syncingNow = true);
                                  final res = await FirebaseRealtimeSync.instance
                                      .deleteSelectedSectionsAndSync(selected);
                                  if (!mounted) return;
                                  setState(() => _syncingNow = false);
                                  await _loadData();
                                  widget.onNotificationsRead();
                                  if (!mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      backgroundColor: res.cloudCleared ? const Color(0xFF0F766E) : Colors.orange.shade800,
                                      duration: const Duration(seconds: 6),
                                      content: Text(res.message),
                                    ),
                                  );
                                },
                          icon: const Icon(Icons.checklist_rtl_rounded, size: 16),
                          label: const Text(
                            'Xóa một phần',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // Master Barcode Dictionary Card (DS_Barcode 207,861 rows + Admin edits synced to all devices)
          const SizedBox(height: 10),
          Card(
            elevation: 0,
            color: const Color(0xFFF0FDF4),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: const BorderSide(color: Color(0xFF86EFAC)),
            ),
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFF0F766E),
                child: Icon(Icons.menu_book_rounded, color: Colors.white, size: 20),
              ),
              title: const Text(
                'Danh mục Master Barcode (DS_Barcode)',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Color(0xFF14532D)),
              ),
              subtitle: Text(
                _customCatalogSizeBytes > 0
                    ? 'Sẵn 207.861 dòng + $_customCatalogCount mã (${(_customCatalogSizeBytes / 1024).toStringAsFixed(1)} KB file .tsv.gz) • Tự điền khi quét & đồng bộ mọi máy'
                    : 'Sẵn 207.861 dòng (63.843 mã hàng) + $_customCatalogCount mã • File siêu nhẹ .tsv.gz tách rời DB chính',
                style: const TextStyle(fontSize: 11.5, color: Color(0xFF166534)),
              ),
              trailing: const Icon(Icons.chevron_right_rounded, color: Color(0xFF0F766E)),
              onTap: _openMasterCatalogManager,
            ),
          ),
        ],

        const SizedBox(height: 10),
        Card(
          elevation: 0,
          color: const Color(0xFFEFF6FF),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFF93C5FD)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const CircleAvatar(
                      radius: 18,
                      backgroundColor: Color(0xFF1D4ED8),
                      child: Icon(Icons.system_update_rounded, color: Colors.white, size: 19),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Cập nhật phần mềm trong ứng dụng',
                            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: Color(0xFF1E3A8A)),
                          ),
                          Text(
                            'Phiên bản hiện tại: v${AppUpdateService.currentVersion} • Tự động báo & cài đặt trực tiếp',
                            style: const TextStyle(fontSize: 11.5, color: Color(0xFF1D4ED8)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1D4ED8),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                        ),
                        onPressed: () async {
                          final info = await AppUpdateService.instance.checkForUpdate();
                          if (!mounted) return;
                          if (info != null) {
                            await AppUpdateService.showUpdateDialog(context, info);
                          } else {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                backgroundColor: Color(0xFF0F766E),
                                content: Text('Bạn đang dùng phiên bản mới nhất (v${AppUpdateService.currentVersion})!'),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('Kiểm tra & Cài bản mới', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                      ),
                    ),
                    if (widget.currentUser.isAdmin) ...[
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF1D4ED8),
                          side: const BorderSide(color: Color(0xFF2563EB)),
                          backgroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                        ),
                        onPressed: () async {
                          final verCtrl = TextEditingController(text: AppUpdateService.currentVersion);
                          final urlCtrl = TextEditingController();
                          final noteCtrl = TextEditingController(text: 'Cập nhật tính năng mới & sửa lỗi ổn định hơn.');
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (dCtx) => AlertDialog(
                              title: const Text('Phát thông báo bản cập nhật mới'),
                              content: SingleChildScrollView(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextField(
                                      controller: verCtrl,
                                      decoration: const InputDecoration(
                                        labelText: 'Số phiên bản mới (vd: 6.0.0) *',
                                        isDense: true,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    TextField(
                                      controller: urlCtrl,
                                      decoration: const InputDecoration(
                                        labelText: 'Link tải file .APK trực tiếp (Google Drive / GitHub)',
                                        isDense: true,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    TextField(
                                      controller: noteCtrl,
                                      maxLines: 3,
                                      decoration: const InputDecoration(
                                        labelText: 'Nội dung thay đổi (Changelog)',
                                        isDense: true,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dCtx, false),
                                  child: const Text('Hủy'),
                                ),
                                ElevatedButton(
                                  onPressed: () => Navigator.pop(dCtx, true),
                                  child: const Text('Phát thông báo tới mọi máy'),
                                ),
                              ],
                            ),
                          );
                          if (ok == true && verCtrl.text.trim().isNotEmpty) {
                            final sent = await AppUpdateService.instance.publishUpdateAnnouncement(
                              version: verCtrl.text.trim(),
                              notes: noteCtrl.text.trim(),
                              androidApkUrl: urlCtrl.text.trim(),
                              publishedBy: widget.currentUser.fullName,
                            );
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  backgroundColor: sent ? const Color(0xFF0F766E) : Colors.orange.shade800,
                                  content: Text(
                                    sent
                                        ? 'Đã phát thông báo cập nhật v${verCtrl.text.trim()} tới TOÀN BỘ thiết bị!'
                                        : 'Không phát được thông báo (kiểm tra mạng/Firebase).',
                                  ),
                                ),
                              );
                            }
                          }
                        },
                        icon: const Icon(Icons.campaign_rounded, size: 16),
                        label: const Text('Phát bản mới', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 12),

        // Manager Activity Notification Center (managed by Day, framed with Scrollbar)
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Thông báo theo ngày (${_notifications.length})',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
            TextButton(
              onPressed: () async {
                await DatabaseHelper.instance.markAllNotificationsRead();
                await _loadData();
                widget.onNotificationsRead();
              },
              child: const Text('Đánh dấu đã đọc', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left, size: 20),
                onPressed: () => _shiftNotifDate(-1),
              ),
              Expanded(
                child: InkWell(
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: parseIsoDate(_notifDate) ?? DateTime.now(),
                      firstDate: DateTime(2023),
                      lastDate: DateTime(2035),
                    );
                    if (picked != null) {
                      setState(() {
                        _filterNotifByDay = true;
                        _notifDate = toIsoDate(picked);
                      });
                      _loadData();
                    }
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.calendar_today, size: 15, color: Color(0xFF0F766E)),
                      const SizedBox(width: 6),
                      Text(
                        _filterNotifByDay ? 'Ngày ${formatDateVn(_notifDate)}' : 'Tất cả các ngày',
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right, size: 20),
                onPressed: () => _shiftNotifDate(1),
              ),
              TextButton(
                onPressed: () {
                  setState(() => _filterNotifByDay = !_filterNotifByDay);
                  _loadData();
                },
                child: Text(
                  _filterNotifByDay ? 'Tất cả' : 'Theo ngày',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
        Container(
          height: _notifications.isEmpty ? null : 310,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: _notifications.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    _filterNotifByDay
                        ? 'Không có thông báo nào trong ngày ${formatDateVn(_notifDate)}.'
                        : 'Chưa có thông báo hoạt động nào.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFF64748B)),
                  ),
                )
              : Scrollbar(
                  controller: _notifScrollCtrl,
                  thumbVisibility: true,
                  radius: const Radius.circular(8),
                  child: ListView.builder(
                    controller: _notifScrollCtrl,
                    padding: const EdgeInsets.all(8),
                    itemCount: _notifications.length,
                    itemBuilder: (_, idx) {
                      final n = _notifications[idx];
                      return Card(
                        margin: const EdgeInsets.only(bottom: 6),
                        color: n.isRead ? const Color(0xFFF8FAFC) : const Color(0xFFF0FDF4),
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                          side: BorderSide(
                            color: n.isRead ? const Color(0xFFE2E8F0) : const Color(0xFF86EFAC),
                          ),
                        ),
                        child: ListTile(
                          dense: true,
                          title: Text(
                            n.title.replaceAll(RegExp(r'\s+'), ' ').trim(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                          ),
                          subtitle: Text(
                            '${n.body}\n${n.createdAt}',
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          trailing: IconButton(
                            tooltip: 'Phát lên Dynamic Island',
                            icon: const Icon(Icons.notifications_active_outlined, size: 19, color: Color(0xFF0F766E)),
                            onPressed: () {
                              NotificationService.instance.sendExternalAndIslandAlert(
                                title: n.title,
                                body: n.body,
                                type: n.type,
                                targetTab: 'reports',
                              );
                            },
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),

        // Account Management (Admin can ONLY change role of OTHER created accounts!)
        if (isAdmin) ...[
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Quản lý Tài khoản đã tạo',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                    ),
                    Text(
                      'Tài khoản đã tạo có thể đổi Quyền, Khóa (chặn đăng nhập) hoặc Xóa',
                      style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
              ElevatedButton.icon(
                onPressed: _openAddUserDialog,
                icon: const Icon(Icons.person_add, size: 16),
                label: const Text('Thêm TK', style: TextStyle(fontSize: 12)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0F766E),
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ..._users.map(
            (u) {
              final isSelf = u.id == widget.currentUser.id;
              final isRootAdmin = u.username.toLowerCase() == 'admin';
              return Card(
                margin: const EdgeInsets.only(bottom: 6),
                color: u.isLocked ? const Color(0xFFFEF2F2) : Colors.white,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            u.isLocked
                                ? Icons.lock
                                : (u.isAdmin ? Icons.admin_panel_settings : Icons.person_outline),
                            color: u.isLocked
                                ? Colors.red
                                : (u.isAdmin ? const Color(0xFF0F766E) : const Color(0xFF2563EB)),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${u.fullName} (${u.username})${isSelf ? " • Bạn" : ""}',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    decoration: u.isLocked ? TextDecoration.lineThrough : null,
                                  ),
                                ),
                                Text(
                                  '${u.isAdmin ? "Quyền: Quản lý" : "Quyền: Nhân viên"}${u.isLocked ? " • ĐÃ KHÓA" : ""}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: u.isLocked ? Colors.red : const Color(0xFF64748B),
                                    fontWeight: u.isLocked ? FontWeight.w700 : FontWeight.normal,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Xem & In mã QR đăng nhập',
                            icon: const Icon(Icons.qr_code_2, color: Color(0xFF0F766E)),
                            onPressed: () => UserQrCardDialog.show(context, u),
                          ),
                          if (isRootAdmin || isSelf)
                            const Chip(label: Text('Của bạn', style: TextStyle(fontSize: 10))),
                        ],
                      ),
                      if (!isRootAdmin && !isSelf) ...[
                        const Divider(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            DropdownButton<String>(
                              value: u.role,
                              isDense: true,
                              underline: const SizedBox.shrink(),
                              items: const [
                                DropdownMenuItem(
                                  value: 'staff',
                                  child: Text('Nhân viên', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                                ),
                                DropdownMenuItem(
                                  value: 'admin',
                                  child: Text('Quản lý', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                                ),
                              ],
                              onChanged: (nextRole) async {
                                if (nextRole == null || nextRole == u.role) return;
                                await DatabaseHelper.instance.updateUserRole(u.id, nextRole);
                                await _loadData();
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Đã đổi quyền tài khoản ${u.username} sang ${nextRole == "admin" ? "Quản lý" : "Nhân viên"}',
                                      ),
                                    ),
                                  );
                                }
                              },
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: () async {
                                final nextLocked = !u.isLocked;
                                await DatabaseHelper.instance.setUserLocked(u.id, nextLocked);
                                await _loadData();
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        nextLocked
                                            ? 'Đã khóa tài khoản ${u.username} (không thể đăng nhập).'
                                            : 'Đã mở khóa tài khoản ${u.username}.',
                                      ),
                                    ),
                                  );
                                }
                              },
                              icon: Icon(
                                u.isLocked ? Icons.lock_open : Icons.lock_outline,
                                size: 15,
                                color: u.isLocked ? const Color(0xFF15803D) : Colors.orange.shade800,
                              ),
                              label: Text(
                                u.isLocked ? 'Mở khóa' : 'Khóa',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: u.isLocked ? const Color(0xFF15803D) : Colors.orange.shade800,
                                ),
                              ),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                side: BorderSide(
                                  color: u.isLocked ? const Color(0xFF15803D) : Colors.orange.shade800,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            OutlinedButton.icon(
                              onPressed: () {
                                showDialog(
                                  context: context,
                                  builder: (dCtx) => AlertDialog(
                                    title: const Text('Xóa tài khoản'),
                                    content: Text(
                                      'Bạn chắc chắn muốn xóa vĩnh viễn tài khoản "${u.fullName} (${u.username})"?',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(dCtx),
                                        child: const Text('Hủy'),
                                      ),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: Colors.red,
                                          foregroundColor: Colors.white,
                                        ),
                                        onPressed: () async {
                                          await DatabaseHelper.instance.deleteUser(u.id);
                                          if (dCtx.mounted) Navigator.pop(dCtx);
                                          await _loadData();
                                          if (mounted) {
                                            ScaffoldMessenger.of(context).showSnackBar(
                                              SnackBar(content: Text('Đã xóa tài khoản ${u.username}.')),
                                            );
                                          }
                                        },
                                        child: const Text('Xóa tài khoản'),
                                      ),
                                    ],
                                  ),
                                );
                              },
                              icon: const Icon(Icons.delete_outline, size: 15, color: Colors.red),
                              label: const Text(
                                'Xóa',
                                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.red),
                              ),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                side: const BorderSide(color: Colors.red),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 18),
          // Hidden Admin-Only Strong Liquor Vault & QR Export Entry
          Card(
            elevation: 0,
            color: const Color(0xFF4C0519),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFF881337),
                child: Icon(Icons.wine_bar_rounded, color: Color(0xFFFDE68A)),
              ),
              title: const Text(
                'Trang ẩn: Kho Rượu Mạnh & Xuất QR Rượu',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 13.5,
                ),
              ),
              subtitle: const Text(
                'Chỉ hiển thị với Quản lý • Quản lý danh sách rượu mạnh & xuất rượu bằng QR hóa đơn',
                style: TextStyle(color: Color(0xFFFECDD3), fontSize: 11.5),
              ),
              trailing: const Icon(Icons.lock_open_rounded, color: Color(0xFFFDE68A)),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => LiquorVaultScreen(
                      currentUser: widget.currentUser,
                      onDataChanged: widget.onNotificationsRead,
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 20),
        ],
      ],
    );
  }
}
