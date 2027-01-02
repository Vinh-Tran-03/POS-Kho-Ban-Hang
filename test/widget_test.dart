import 'dart:convert';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_flutter/models/models.dart';
import 'package:pos_flutter/services/app_update_service.dart';
import 'package:pos_flutter/services/bulk_import_service.dart';
import 'package:pos_flutter/services/firebase_config_parser.dart';
import 'package:pos_flutter/services/invoice_qr_parser.dart';
import 'package:pos_flutter/services/master_catalog_service.dart';
import 'package:pos_flutter/utils/business_logic.dart';
import 'package:pos_flutter/widgets/user_qr_card_dialog.dart';

void main() {
  test('60% HSD rule matches spec example', () {
    final violated = evaluateImportShelfLife('2026-01-01', '2026-11-01', '2026-07-15');
    expect(violated.valid, false);
    expect(violated.totalDays, 304);
    expect(violated.elapsedDays, 195);
    expect(violated.lostPercent, 64.1);

    final ok = evaluateImportShelfLife('2026-01-01', '2026-11-01', '2026-07-02');
    expect(ok.valid, true);
  });

  test('Unique deterministic SKU generated from barcode', () {
    final sku1 = generateUniqueSkuFromBarcode('8934588062018');
    final sku2 = generateUniqueSkuFromBarcode('8934588062018');
    final sku3 = generateUniqueSkuFromBarcode('8934588023057');
    expect(sku1, equals(sku2));
    expect(sku1, isNot(equals(sku3)));
    expect(sku1.startsWith('MH'), true);
  });

  test('6-digit numeric SKU from barcode is strictly 6 digits and salt-unique', () {
    final s0 = generate6DigitSkuFromBarcode('8934588062018');
    final s0Again = generate6DigitSkuFromBarcode('8934588062018');
    final s1 = generate6DigitSkuFromBarcode('8934588062018', salt: 1);
    final sOther = generate6DigitSkuFromBarcode('8934588023057');
    expect(RegExp(r'^\d{6}$').hasMatch(s0), true);
    expect(RegExp(r'^\d{6}$').hasMatch(s1), true);
    expect(RegExp(r'^\d{6}$').hasMatch(sOther), true);
    expect(s0, equals(s0Again));
    expect(s0, isNot(equals(s1)));
    expect(s0, isNot(equals(sOther)));
  });

  test('InvoiceQrParser extracts exact MM Mega Market Chi Tiet web cards', () async {
    const webChiTietText = '''
CHI NHANH CONG TY TNHH MM MEGA MARKET (VIET NAM) TAI TINH AN GIANG
Chi Tiết
1/2. 386205-NTL STING DAU SLEEK320ML*24L
Đơn giá:173,000 đ    Số lượng:100    T.tiền:17,300,030 đ
Giảm giá:0 đ
2/2. 409403-TRA OLONG TEA+ 320ML*24CH
Đơn giá:112,000 đ    Số lượng:100    T.tiền:11,200,032 đ
Giảm giá:0 đ
''';
    final parsed = await InvoiceQrParser.parse(webChiTietText);
    expect(parsed.items.length, 2);
    expect(parsed.items[0].sku, '386205');
    expect(parsed.items[0].name, 'NTL STING DAU SLEEK320ML*24L');
    expect(parsed.items[0].quantity, 100);
    expect(parsed.items[0].unitPrice, 173000);
    expect(parsed.items[1].sku, '409403');
    expect(parsed.items[1].name, 'TRA OLONG TEA+ 320ML*24CH');
    expect(parsed.items[1].quantity, 100);
    expect(parsed.items[1].unitPrice, 112000);
  });

  test('InvoiceQrParser never leaks CSS/JS or || into invoiceNo/exportTime', () async {
    const dirtyWebDump = '''
MM EBILL 1.0.7
label:not(.form-check-label) { font-weight: normal !important; }
if (data.sale_channel.startsWith("3-") || data.sale_channel.startsWith("200-")) {}
Ngày: 15/12/2026 14:25
Số HĐ: 00547063
1/1. 386205-NTL STING DAU SLEEK320ML*24L
Đơn giá:173,000 đ    Số lượng:100
''';
    final parsed = InvoiceQrParser.parseWebText(dirtyWebDump);
    expect(parsed.invoiceNo, '00547063');
    expect(parsed.exportDate, '2026-12-15');
    expect(parsed.exportTime, '14:25');
    expect(parsed.items.length, 1);

    // Even direct parse() must reject CSS/JS snippets
    final parsed2 = await InvoiceQrParser.parse(dirtyWebDump);
    expect(parsed2.invoiceNo, '00547063');
    expect(parsed2.exportTime, '14:25');
    expect(InvoiceQrParser.sanitizeInvoiceNo('label:not(.a) { font-weight: normal; }'), '');
    expect(InvoiceQrParser.sanitizeTime('data.sale_channel.startsWith("200-")', '10:00'), '10:00');
  });

  test('Decimal kg quantities parse and format accurately', () {
    const kgReceipt = '''
Số HĐ GTGT: 00547063
Ngày lập: 15/12/2026 09:45
1/2. 551020-THIT HEO BA ROI (KG)
Đơn giá:145,000 đ    Số lượng:1.5    T.tiền:217,500 đ
2/2. 551021-CA HOI PHI LE (KG)
Đơn giá:320,000 đ    Số lượng:0,45    T.tiền:144,000 đ
''';
    final parsed = InvoiceQrParser.parseWebText(kgReceipt);
    expect(parsed.invoiceNo, '00547063');
    expect(parsed.items.length, 2);
    expect(parsed.items[0].quantity, 1.5);
    expect(parsed.items[1].quantity, 0.45);
    expect(formatQty(100.0), '100');
    expect(formatQty(1.5), '1.5');
    expect(formatQty(0.45), '0.45');
  });

  test('BulkImportService parses CSV and Excel (.xlsx) with decimal kg & auto SKU', () {
    const csv = 'Mã vạch,Tên hàng,Tên kho,Số lượng,Giá gốc,NSX,HSD\n'
        '8934588062018,Nước Sting Dâu,Kho Chính,24,155000,01/11/2026,01/11/2027\n'
        '8930001112223,Thịt Heo Ba Rọi (kg),Kho Mát,2.5,145000,14/12/2026,20/12/2026\n';
    final csvRows = BulkImportService.parseCsvBytes(Uint8List.fromList(utf8.encode(csv)));
    expect(csvRows.length, 2);
    expect(csvRows[0].barcode, '8934588062018');
    expect(csvRows[0].sku, generateUniqueSkuFromBarcode('8934588062018'));
    expect(csvRows[0].warehouseName, 'Kho Chính');
    expect(csvRows[0].quantity, 24.0);
    expect(csvRows[1].quantity, 2.5);
    expect(csvRows[1].expDate, '2026-12-20');

    final excel = Excel.createExcel();
    final sheet = excel[excel.getDefaultSheet()!];
    sheet.appendRow([
      TextCellValue('Mã vạch'),
      TextCellValue('Mã hàng'),
      TextCellValue('Tên hàng'),
      TextCellValue('Số lượng'),
    ]);
    sheet.appendRow([
      TextCellValue('8934588023057'),
      TextCellValue('409403'),
      TextCellValue('Trà Olong Tea+'),
      DoubleCellValue(12.5),
    ]);
    final xlsxBytes = Uint8List.fromList(excel.encode()!);
    final xlsxRows = BulkImportService.parseExcelBytes(xlsxBytes);
    expect(xlsxRows.length, 1);
    expect(xlsxRows[0].sku, '409403');
    expect(xlsxRows[0].quantity, 12.5);
  });

  test('UserQrCodec encodes, decodes, and updates QR payload on password change', () {
    const u1 = AppUser(
      id: 2,
      username: 'nv01',
      password: 'oldPassword',
      fullName: 'Nhân Viên A',
      role: 'staff',
      createdAt: '2026-12-15',
    );
    const u2 = AppUser(
      id: 2,
      username: 'nv01',
      password: 'newPassword123',
      fullName: 'Nhân Viên A',
      role: 'staff',
      createdAt: '2026-12-15',
    );
    final qr1 = UserQrCodec.encode(u1);
    final qr2 = UserQrCodec.encode(u2);
    expect(qr1, isNot(equals(qr2)));
    final d1 = UserQrCodec.decode(qr1);
    final d2 = UserQrCodec.decode(qr2);
    expect(d1?.username, 'nv01');
    expect(d1?.password, 'oldPassword');
    expect(d2?.password, 'newPassword123');
    expect(UserQrCodec.decode('INVALID_QR'), isNull);
  });

  test('BulkImportService parses bulk delete SKUs from CSV, Excel, and text', () {
    const csv = '\uFEFFMã hàng,Ghi chú\n386205,Ngừng bán\n409403,Nhập sai\n386205,Trùng lặp\n';
    final csvSkus = BulkImportService.parseDeleteSkusCsvBytes(Uint8List.fromList(utf8.encode(csv)));
    expect(csvSkus, ['386205', '409403']);

    final excel = Excel.createExcel();
    final sheet = excel[excel.getDefaultSheet()!];
    sheet.appendRow([TextCellValue('Mã hàng'), TextCellValue('Ghi chú')]);
    sheet.appendRow([TextCellValue('551020'), TextCellValue('Xóa')]);
    sheet.appendRow([IntCellValue(409403), TextCellValue('Xóa')]);
    final xlsxSkus = BulkImportService.parseDeleteSkusExcelBytes(Uint8List.fromList(excel.encode()!));
    expect(xlsxSkus, ['551020', '409403']);

    final textSkus = BulkImportService.parseDeleteSkusFromText('386205, 409403\n551020; 386205');
    expect(textSkus, ['386205', '409403', '551020']);
  });

  test('isLikelyLiquorProduct detects strong spirits and explicit flag', () {
    expect(isLikelyLiquorProduct(name: 'Chivas Regal 18 700ml'), true);
    expect(isLikelyLiquorProduct(name: 'Rượu Hennessy VSOP'), true);
    expect(isLikelyLiquorProduct(name: 'Nước suối Lavie', isLiquorFlag: true), true);
    expect(isLikelyLiquorProduct(name: 'Nước Sting Dâu'), false);
  });

  test('BulkImportService accepts quantity = 0 rows', () {
    const csv = 'Mã vạch,Mã hàng,Tên hàng,Số lượng\n8934588062018,386205,SP Tồn Bằng 0,0\n';
    final rows = BulkImportService.parseCsvBytes(Uint8List.fromList(utf8.encode(csv)));
    expect(rows.length, 1);
    expect(rows.first.quantity, 0.0);
  });

  test('Multi-barcode merge and split per SKU deduplicates cleanly', () {
    final m1 = mergeBarcodes('8930001', '8930002');
    expect(m1, '8930001,8930002');
    final m2 = mergeBarcodes(m1, '8930002, 8930003; 8930004');
    expect(splitBarcodes(m2), ['8930001', '8930002', '8930003', '8930004']);
  });

  test('BulkImportService reads ALL Excel sheets and skips title banner rows', () {
    final excel = Excel.createExcel();
    final s1 = excel['BIA SG'];
    s1.appendRow([TextCellValue('DANH SÁCH BIA SAIGON')]);
    s1.appendRow([TextCellValue('Mã vạch'), TextCellValue('Mã hàng'), TextCellValue('Tên hàng'), TextCellValue('Số lượng')]);
    s1.appendRow([TextCellValue('893001'), TextCellValue('404673'), TextCellValue('BIA SG 12CA'), IntCellValue(0)]);
    s1.appendRow([TextCellValue('893002'), TextCellValue('404673'), TextCellValue('BIA SG 12CA'), IntCellValue(0)]);

    final s2 = excel['HEINEKEN'];
    s2.appendRow([TextCellValue('Mã vạch'), TextCellValue('Mã hàng'), TextCellValue('Tên hàng'), TextCellValue('Số lượng')]);
    s2.appendRow([TextCellValue('893003'), TextCellValue('501001'), TextCellValue('HEINEKEN 24L'), IntCellValue(10)]);

    final bytes = Uint8List.fromList(excel.encode()!);
    final rows = BulkImportService.parseExcelBytes(bytes);
    expect(rows.length, 3);
    expect(rows.map((r) => r.barcode).toList(), containsAll(['893001', '893002', '893003']));
  });

  test('FirebaseConfigParser parses Node.js, Java, Python, Go, and JSON configs', () {
    // 1. Node.js Firestore snippet
    final node = FirebaseConfigParser.parse('''
      const { initializeApp } = require('firebase-admin/app');
      const { getFirestore } = require('firebase-admin/firestore');
      initializeApp({ projectId: 'pos-node-db' });
    ''');
    expect(node.projectId, 'pos-node-db');
    expect(node.preferFirestore, true);

    // 2. Java FirebaseOptions snippet
    final java = FirebaseConfigParser.parse('''
      FirebaseOptions options = FirebaseOptions.builder()
        .setProjectId("pos-java-db")
        .setDatabaseUrl("https://pos-java-db-default-rtdb.firebaseio.com")
        .build();
    ''');
    expect(java.projectId, 'pos-java-db');
    expect(java.databaseUrl, 'https://pos-java-db-default-rtdb.firebaseio.com');

    // 3. Python firebase_admin snippet
    final py = FirebaseConfigParser.parse('''
      import firebase_admin
      from firebase_admin import firestore
      firebase_admin.initialize_app(options={'projectId': 'pos-py-db'})
    ''');
    expect(py.projectId, 'pos-py-db');
    expect(py.preferFirestore, true);

    // 4. Go firebase.Config snippet
    final goCfg = FirebaseConfigParser.parse('''
      conf := &firebase.Config{ProjectID: "pos-go-db", DatabaseURL: "https://pos-go-db-default-rtdb.firebaseio.com"}
      app, err := firebase.NewApp(ctx, conf)
    ''');
    expect(goCfg.projectId, 'pos-go-db');
    expect(goCfg.databaseUrl, 'https://pos-go-db-default-rtdb.firebaseio.com');

    // 5. google-services.json
    final gsJson = FirebaseConfigParser.parse('''
      {
        "project_info": {
          "project_id": "pos-android-json",
          "firebase_url": "https://pos-android-json-default-rtdb.firebaseio.com"
        },
        "client": [
          { "api_key": [ { "current_key": "AIzaSyTestKey1234567890" } ] }
        ]
      }
    ''');
    expect(gsJson.projectId, 'pos-android-json');
    expect(gsJson.apiKey, 'AIzaSyTestKey1234567890');
    expect(gsJson.databaseUrl, 'https://pos-android-json-default-rtdb.firebaseio.com');

    // 6. serviceAccountKey.json (Firestore)
    final saJson = FirebaseConfigParser.parse('''
      {
        "type": "service_account",
        "project_id": "pos-service-acct",
        "client_email": "firebase-adminsdk@pos-service-acct.iam.gserviceaccount.com"
      }
    ''');
    expect(saJson.projectId, 'pos-service-acct');
    expect(saJson.preferFirestore, true);

    // 7. Exact user google-services_(1).json (asia-southeast1 + UTF-8 BOM)
    final realGs = FirebaseConfigParser.parse('''\uFEFF{
      "project_info": {
        "project_number": "188805903032",
        "firebase_url": "https://manage-database-stores-default-rtdb.asia-southeast1.firebasedatabase.app",
        "project_id": "manage-database-stores",
        "storage_bucket": "manage-database-stores.firebasestorage.app"
      },
      "client": [
        {
          "client_info": {
            "mobilesdk_app_id": "1:188805903032:android:bb75e6af1f5253823c7a4d",
            "android_client_info": { "package_name": "com.posandroid.pos_flutter" }
          },
          "api_key": [{ "current_key": "AIzaSyA4_FEOFmCDQ4rICUzbsEGfYuPmdjX2Wzc" }]
        }
      ],
      "configuration_version": "1"
    }''');
    expect(realGs.isValid, true);
    expect(realGs.detectedFormat, 'google-services.json');
    expect(realGs.projectId, 'manage-database-stores');
    expect(realGs.databaseUrl, 'https://manage-database-stores-default-rtdb.asia-southeast1.firebasedatabase.app');
    expect(realGs.apiKey, 'AIzaSyA4_FEOFmCDQ4rICUzbsEGfYuPmdjX2Wzc');
    expect(realGs.preferFirestore, false);
  });

  test('Lightweight .tsv.gz catalog codec merges multi-barcodes per SKU and roundtrips cleanly', () {
    final rows = <Map<String, String>>[
      {'sku': '386205', 'barcodes': '8934588062018', 'name': 'NTL STING DAU 320ML', 'unit': 'THUNG 24L'},
      {'sku': '386205', 'barcodes': '8934588062019, 8934588062018', 'name': 'NTL STING DAU 320ML', 'unit': 'THUNG 24L'},
      {'sku': '409403', 'barcodes': '8934588023057', 'name': 'TRA OLONG TEA+ 320ML', 'unit': 'THUNG 24CH'},
    ];
    final gzBytes = encodeCatalogRowsToTsvGz(rows);
    expect(gzBytes.isNotEmpty, true);
    // Gzip header magic bytes: 0x1f, 0x8b
    expect(gzBytes[0], 0x1f);
    expect(gzBytes[1], 0x8b);

    final decoded = decodeTsvGzToCatalogRows(gzBytes);
    expect(decoded.length, 2);
    final sting = decoded.firstWhere((e) => e['sku'] == '386205');
    expect(splitBarcodes(sting['barcodes'] ?? ''), ['8934588062018', '8934588062019']);
    expect(sting['name'], 'NTL STING DAU 320ML');
    expect(sting['unit'], 'THUNG 24L');

    final tea = decoded.firstWhere((e) => e['sku'] == '409403');
    expect(tea['barcodes'], '8934588023057');
  });

  test('BulkImportService auto-fills empty Barcode and Quy cach from Master Catalog by SKU', () async {
    const csv = 'Mã vạch,Mã hàng,Tên hàng,Số lượng,Quy cách\n'
        ',386205,NTL STING DAU,12,\n'
        '8939999999999,409403,TRA OLONG TEA+,5,THUNG 24\n';
    final parsed = BulkImportService.parseCsvBytes(Uint8List.fromList(utf8.encode(csv)));
    expect(parsed.length, 2);
    expect(parsed[0].barcode, '');
    expect(parsed[0].unit, '');

    final enriched = await BulkImportService.enrichRowsWithCatalog(
      parsed,
      lookupFn: (sku) async {
        if (sku == '386205') {
          return const MasterCatalogEntry(
            sku: '386205',
            name: 'NTL STING DAU SLEEK320ML*24L',
            unit: 'THUNG 24 LON',
            barcodes: ['8934588062018', '8934588062019'],
          );
        }
        return null;
      },
    );

    expect(enriched[0].sku, '386205');
    expect(enriched[0].barcode, '8934588062018,8934588062019');
    expect(enriched[0].unit, 'THUNG 24 LON');
    // Row 2 already had barcode and unit — must remain untouched
    expect(enriched[1].barcode, '8939999999999');
    expect(enriched[1].unit, 'THUNG 24');
  });

  test('ChatMessage generates symmetric 1-on-1 DM room IDs and parses group/request messages', () {
    expect(ChatMessage.dmRoomId('Admin', 'nv01'), ChatMessage.dmRoomId('nv01', 'admin'));
    expect(ChatMessage.dmRoomId('nv02', 'nv01'), 'dm:nv01__nv02');
    final msg = ChatMessage.fromMap({
      'id': 1,
      'room_id': ChatMessage.groupRoomId,
      'sender_username': 'nv01',
      'sender_name': 'Nhân viên 1',
      'sender_role': 'staff',
      'recipient_username': '',
      'message_type': 'update_request',
      'content': 'Nhờ Quản lý cập nhật giá sản phẩm Sting',
      'created_at': '2027-01-02 15:30',
      'is_read': 0,
    });
    expect(msg.isGroup, true);
    expect(msg.isUpdateRequest, true);
    expect(msg.isRead, false);
  });

  test('AppUpdateService.compareVersions detects newer semantic versions accurately', () {
    expect(AppUpdateService.compareVersions('5.9.0', '5.8.0') > 0, true);
    expect(AppUpdateService.compareVersions('v6.0.0', '5.9.0') > 0, true);
    expect(AppUpdateService.compareVersions('5.9.0', '5.9.0'), 0);
    expect(AppUpdateService.compareVersions('5.8.9', '5.9.0') < 0, true);
  });
}
