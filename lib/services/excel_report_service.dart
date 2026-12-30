import 'dart:io';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/models.dart';
import '../utils/business_logic.dart';
import 'web_platform_bridge_stub.dart'
    if (dart.library.js_interop) 'web_platform_bridge_web.dart' as web_bridge;

class ExcelReportService {
  /// Export 3 Excel sheets:
  ///   Sheet 1: Bao_Cao_Nhap_Hang
  ///   Sheet 2: Bao_Cao_Xuat_Hang
  ///   Sheet 3: Bao_Cao_Chuyen_Kho
  static Future<String> exportReportExcel({
    required String periodLabel,
    required List<StockTransaction> imports,
    required List<StockTransaction> exports,
    List<StockTransaction> transfers = const [],
    List<WarehouseStockEntry> stocks = const [],
  }) async {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet() ?? 'Sheet1';

    // Sheet 1: Báo cáo Nhập hàng (có cột Tên kho)
    excel.rename(defaultSheet, 'Bao_Cao_Nhap_Hang');
    final importSheet = excel['Bao_Cao_Nhap_Hang'];
    importSheet.appendRow([
      TextCellValue('Giờ nhập'),
      TextCellValue('Ngày nhập'),
      TextCellValue('Tên kho'),
      TextCellValue('Mã hàng'),
      TextCellValue('Tên hàng'),
      TextCellValue('Số lượng nhập'),
      TextCellValue('Ghi chú'),
      TextCellValue('Tên NV Bảo vệ'),
      TextCellValue('Tên NV Ngành hàng'),
      TextCellValue('Tên NV LP'),
      TextCellValue('Tên NV FM/Onduty'),
    ]);

    for (final tx in imports) {
      for (final item in tx.items) {
        final whName = (item.warehouseName != null && item.warehouseName!.isNotEmpty)
            ? item.warehouseName!
            : tx.warehouseName;
        importSheet.appendRow([
          TextCellValue(tx.txTime),
          TextCellValue(formatDateVn(tx.txDate)),
          TextCellValue(whName),
          TextCellValue(item.sku),
          TextCellValue(item.productName),
          (item.quantity - item.quantity.roundToDouble()).abs() < 0.0001
              ? IntCellValue(item.quantity.round())
              : DoubleCellValue(item.quantity),
          TextCellValue(tx.note),
          TextCellValue(tx.securityStaff),
          TextCellValue(tx.categoryStaff),
          TextCellValue(tx.lpStaff),
          TextCellValue(tx.fmOndutyStaff),
        ]);
      }
    }

    // Sheet 2: Báo cáo Xuất hàng (có cột Tên kho cho từng sản phẩm)
    final exportSheet = excel['Bao_Cao_Xuat_Hang'];
    exportSheet.appendRow([
      TextCellValue('Giờ xuất'),
      TextCellValue('Ngày xuất'),
      TextCellValue('Tên kho'),
      TextCellValue('Mã hàng'),
      TextCellValue('Tên hàng'),
      TextCellValue('Số lượng xuất'),
      TextCellValue('Ghi chú'),
      TextCellValue('Tên NV Bảo vệ'),
      TextCellValue('Tên NV Ngành hàng'),
      TextCellValue('Tên NV LP'),
      TextCellValue('Tên NV FM/Onduty'),
    ]);

    for (final tx in exports) {
      for (final item in tx.items) {
        final whName = (item.warehouseName != null && item.warehouseName!.isNotEmpty)
            ? item.warehouseName!
            : tx.warehouseName;
        exportSheet.appendRow([
          TextCellValue(tx.txTime),
          TextCellValue(formatDateVn(tx.txDate)),
          TextCellValue(whName),
          TextCellValue(item.sku),
          TextCellValue(item.productName),
          (item.quantity - item.quantity.roundToDouble()).abs() < 0.0001
              ? IntCellValue(item.quantity.round())
              : DoubleCellValue(item.quantity),
          TextCellValue(tx.note),
          TextCellValue(tx.securityStaff),
          TextCellValue(tx.categoryStaff),
          TextCellValue(tx.lpStaff),
          TextCellValue(tx.fmOndutyStaff),
        ]);
      }
    }

    // Sheet 3: Báo cáo Chuyển kho
    final transferSheet = excel['Bao_Cao_Chuyen_Kho'];
    transferSheet.appendRow([
      TextCellValue('Giờ chuyển'),
      TextCellValue('Ngày chuyển'),
      TextCellValue('Số phiếu'),
      TextCellValue('Từ kho'),
      TextCellValue('Đến kho'),
      TextCellValue('Mã hàng'),
      TextCellValue('Tên hàng'),
      TextCellValue('Số lượng chuyển'),
      TextCellValue('Người thực hiện'),
      TextCellValue('Ghi chú'),
    ]);

    for (final tx in transfers) {
      final fromWh = tx.categoryStaff.isNotEmpty ? tx.categoryStaff : tx.warehouseName;
      final toWh = tx.lpStaff.isNotEmpty
          ? tx.lpStaff
          : (tx.items.isNotEmpty && (tx.items.first.warehouseName ?? '').contains('→')
              ? tx.items.first.warehouseName!.split('→').last.trim()
              : '');
      for (final item in tx.items) {
        transferSheet.appendRow([
          TextCellValue(tx.txTime),
          TextCellValue(formatDateVn(tx.txDate)),
          TextCellValue(tx.invoiceNo),
          TextCellValue(fromWh),
          TextCellValue(toWh),
          TextCellValue(item.sku),
          TextCellValue(item.productName),
          (item.quantity - item.quantity.roundToDouble()).abs() < 0.0001
              ? IntCellValue(item.quantity.round())
              : DoubleCellValue(item.quantity),
          TextCellValue(tx.createdByName),
          TextCellValue(tx.note),
        ]);
      }
    }

    final bytes = excel.encode();
    if (bytes == null) throw Exception('Không thể tạo file Excel.');

    final safeName = 'Bao_cao_Nhap_Xuat_ChuyenKho_${toIsoDate()}.xlsx';
    if (kIsWeb) {
      web_bridge.webDownloadBytes(
        Uint8List.fromList(bytes),
        safeName,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
      return safeName;
    }

    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$safeName');
    await file.writeAsBytes(bytes, flush: true);

    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: 'Báo cáo Nhập - Xuất - Chuyển kho ($periodLabel)',
      ),
    );
    return file.path;
  }
}
