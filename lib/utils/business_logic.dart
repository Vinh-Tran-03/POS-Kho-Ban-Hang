import 'package:intl/intl.dart';

enum ExpiryLevel { green, yellow, red, unknown }

class ExpiryCheckResult {
  final bool isComplete;
  final bool valid;
  final int totalDays;
  final int elapsedDays;
  final int remainingDays;
  final double lostPercent;
  final ExpiryLevel level;
  final String label;

  const ExpiryCheckResult({
    required this.isComplete,
    required this.valid,
    required this.totalDays,
    required this.elapsedDays,
    required this.remainingDays,
    required this.lostPercent,
    required this.level,
    required this.label,
  });
}

String toIsoDate([DateTime? dt]) {
  final d = dt ?? DateTime.now();
  return DateFormat('yyyy-MM-dd').format(d);
}

String toTimeHm([DateTime? dt]) {
  final d = dt ?? DateTime.now();
  return DateFormat('HH:mm').format(d);
}

String toIsoDateTime([DateTime? dt]) {
  final d = dt ?? DateTime.now();
  return DateFormat('yyyy-MM-dd HH:mm:ss').format(d);
}

String formatDateVn(String? isoDate) {
  if (isoDate == null || isoDate.trim().isEmpty) return '--/--/----';
  final clean = isoDate.trim().substring(0, isoDate.length >= 10 ? 10 : isoDate.length);
  final parts = clean.split('-');
  if (parts.length != 3) return isoDate;
  return '${parts[2]}/${parts[1]}/${parts[0]}';
}

String formatVnd(num amount) {
  final rounded = amount.round();
  final sign = rounded < 0 ? '-' : '';
  final formatted = NumberFormat('#,###', 'vi_VN').format(rounded.abs()).replaceAll(',', '.');
  return '$sign${formatted}đ';
}

/// Format quantity cleanly: integers show without decimals (100), kg decimals keep up to 3 decimals (1.5, 0.45)
String formatQty(num qty) {
  final d = qty.toDouble();
  if ((d - d.roundToDouble()).abs() < 0.0001) {
    return d.round().toString();
  }
  final s = d.toStringAsFixed(3).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  return s;
}

/// Parse a quantity string supporting decimals (1.5, 0.45, 2,5) and thousands (1,200)
double? parseQty(String raw) {
  var s = raw.trim().replaceAll(' ', '');
  if (s.isEmpty) return null;
  if (s.contains(',') && s.contains('.')) {
    // e.g. 1,200.5 -> 1200.5 or 1.200,5 -> 1200.5
    if (s.lastIndexOf(',') > s.lastIndexOf('.')) {
      s = s.replaceAll('.', '').replaceAll(',', '.');
    } else {
      s = s.replaceAll(',', '');
    }
  } else if (s.contains(',')) {
    // If comma has exactly 3 digits after it and > 0 digits before (e.g. 1,000), treat as thousands; else decimal (e.g. 1,5 / 0,45)
    final parts = s.split(',');
    if (parts.length == 2 && parts[1].length == 3 && parts[0] != '0') {
      s = s.replaceAll(',', '');
    } else {
      s = s.replaceAll(',', '.');
    }
  }
  return double.tryParse(s);
}

DateTime? parseIsoDate(String? iso) {
  if (iso == null || iso.trim().isEmpty) return null;
  final parts = iso.trim().split('-');
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  return DateTime.utc(y, m, d);
}

/// Deterministic unique 6-digit Mã hàng (SKU) derived from a Barcode.
/// Guarantees every unique barcode maps to exactly ONE Mã hàng across all warehouses.
String generateUniqueSkuFromBarcode(String barcode) {
  final clean = barcode.trim();
  if (clean.isEmpty) return '';
  int hash = 2166136261;
  for (int i = 0; i < clean.length; i++) {
    hash ^= clean.codeUnitAt(i);
    hash = (hash * 16777619) & 0x7fffffff;
  }
  final numPart = (hash % 900000) + 100000;
  return 'MH$numPart';
}

/// Generates a 6-digit numeric SKU (100000..999999) from a barcode (or timestamp if blank),
/// supporting an optional salt so DatabaseHelper can guarantee 0 duplicates.
String generate6DigitSkuFromBarcode(String barcode, {int salt = 0}) {
  final seed = barcode.trim().isNotEmpty
      ? '${barcode.trim()}#$salt'
      : '${DateTime.now().microsecondsSinceEpoch}#$salt';
  int hash = 2166136261;
  for (int i = 0; i < seed.length; i++) {
    hash ^= seed.codeUnitAt(i);
    hash = (hash * 16777619) & 0x7fffffff;
  }
  final numPart = (hash % 900000) + 100000;
  return '$numPart';
}

/// Splits a multi-barcode field (comma/semicolon/pipe/newline separated) into clean unique barcodes.
List<String> splitBarcodes(String raw) {
  if (raw.trim().isEmpty) return const [];
  final parts = raw.split(RegExp(r'[,;|\r\n]+'));
  final seen = <String>{};
  final result = <String>[];
  for (final p in parts) {
    final clean = p.trim();
    if (clean.isEmpty) continue;
    if (seen.add(clean.toLowerCase())) {
      result.add(clean);
    }
  }
  return result;
}

/// Merges one or more incoming barcodes into an existing multi-barcode string without duplicates.
String mergeBarcodes(String existing, String incoming) {
  final all = <String>[];
  final seen = <String>{};
  for (final b in [...splitBarcodes(existing), ...splitBarcodes(incoming)]) {
    if (seen.add(b.toLowerCase())) {
      all.add(b);
    }
  }
  return all.join(',');
}

/// Detects whether a product belongs to the Strong Liquor (Rượu mạnh) catalog
/// based on explicit flag, category, or common spirit/liquor keywords.
bool isLikelyLiquorProduct({
  required String name,
  String category = '',
  bool isLiquorFlag = false,
}) {
  if (isLiquorFlag) return true;
  final text = '${name.toLowerCase()} ${category.toLowerCase()}';
  const keywords = [
    'rượu',
    'ruou',
    'whisky',
    'whiskey',
    'vodka',
    'cognac',
    'hennessy',
    'chivas',
    'macallan',
    'johnnie',
    'martell',
    'remy',
    'ballantine',
    'glenfiddich',
    'glenlivet',
    'singleton',
    'jack daniel',
    'absolut',
    'smirnoff',
    'bacardi',
    'tequila',
    'brandy',
    'bourbon',
    'gin ',
    ' rum ',
    'soju',
    'sake',
    'champagne',
    'rượu mạnh',
    'ruou manh',
    'liquor',
    'spirits',
  ];
  for (final kw in keywords) {
    if (text.contains(kw)) return true;
  }
  return false;
}

/// Kiểm tra quy tắc cận Hạn Sử Dụng 60% khi nhập kho
ExpiryCheckResult evaluateImportShelfLife(
  String? mfgDate,
  String? expDate,
  String? importDate,
) {
  final mfg = parseIsoDate(mfgDate);
  final exp = parseIsoDate(expDate);
  final imp = parseIsoDate(importDate);

  if (mfg == null || exp == null || imp == null) {
    return const ExpiryCheckResult(
      isComplete: false,
      valid: true,
      totalDays: 0,
      elapsedDays: 0,
      remainingDays: 0,
      lostPercent: 0,
      level: ExpiryLevel.unknown,
      label: 'Chọn đủ Ngày nhập, NSX và HSD để kiểm tra quy tắc 60% HSD.',
    );
  }

  final totalDays = exp.difference(mfg).inDays;
  final elapsedDays = imp.difference(mfg).inDays;
  final remainingDays = exp.difference(imp).inDays;

  if (totalDays <= 0) {
    return ExpiryCheckResult(
      isComplete: true,
      valid: false,
      totalDays: totalDays,
      elapsedDays: elapsedDays,
      remainingDays: remainingDays,
      lostPercent: 100,
      level: ExpiryLevel.red,
      label: 'HSD phải lớn hơn NSX!',
    );
  }

  final rawPct = (elapsedDays / totalDays) * 100.0;
  final pct = (rawPct * 10).round() / 10.0;

  if (remainingDays <= 0) {
    return ExpiryCheckResult(
      isComplete: true,
      valid: false,
      totalDays: totalDays,
      elapsedDays: elapsedDays,
      remainingDays: remainingDays,
      lostPercent: pct < 100 ? 100 : pct,
      level: ExpiryLevel.red,
      label: 'CẢNH BÁO: Hàng đã hết hạn sử dụng!',
    );
  }

  if (rawPct > 60.0) {
    return ExpiryCheckResult(
      isComplete: true,
      valid: false,
      totalDays: totalDays,
      elapsedDays: elapsedDays,
      remainingDays: remainingDays,
      lostPercent: pct,
      level: ExpiryLevel.red,
      label: 'CẢNH BÁO: Hàng cận date (Đã mất ${pct.toStringAsFixed(1)}% HSD > 60%)',
    );
  }

  return ExpiryCheckResult(
    isComplete: true,
    valid: true,
    totalDays: totalDays,
    elapsedDays: elapsedDays < 0 ? 0 : elapsedDays,
    remainingDays: remainingDays,
    lostPercent: pct < 0 ? 0 : pct,
    level: ExpiryLevel.green,
    label: 'Hợp lệ: Đã mất ${(pct < 0 ? 0 : pct).toStringAsFixed(1)}% HSD (còn $remainingDays ngày)',
  );
}

/// Đánh giá trạng thái HSD hiện tại (Xanh / Vàng / Đỏ)
ExpiryCheckResult evaluateCurrentExpiry(
  String? mfgDate,
  String? expDate, [
  String? todayIso,
]) {
  final exp = parseIsoDate(expDate);
  final today = parseIsoDate(todayIso ?? toIsoDate());
  if (exp == null || today == null) {
    return const ExpiryCheckResult(
      isComplete: false,
      valid: true,
      totalDays: 0,
      elapsedDays: 0,
      remainingDays: 0,
      lostPercent: 0,
      level: ExpiryLevel.unknown,
      label: 'Chưa có HSD',
    );
  }

  final remainingDays = exp.difference(today).inDays;
  final mfg = parseIsoDate(mfgDate);
  final totalDays = mfg != null ? exp.difference(mfg).inDays : 0;
  final elapsedDays = mfg != null ? today.difference(mfg).inDays : 0;
  final hasRange = totalDays > 0;
  final rawPct = hasRange ? (elapsedDays / totalDays) * 100.0 : 0.0;
  final pct = rawPct < 0 ? 0.0 : (rawPct * 10).round() / 10.0;

  if (remainingDays <= 0) {
    return ExpiryCheckResult(
      isComplete: true,
      valid: false,
      totalDays: totalDays,
      elapsedDays: elapsedDays,
      remainingDays: remainingDays,
      lostPercent: 100,
      level: ExpiryLevel.red,
      label: 'Hết hạn (${remainingDays.abs()} ngày)',
    );
  }

  if (hasRange && rawPct > 60.0) {
    return ExpiryCheckResult(
      isComplete: true,
      valid: false,
      totalDays: totalDays,
      elapsedDays: elapsedDays,
      remainingDays: remainingDays,
      lostPercent: pct,
      level: ExpiryLevel.red,
      label: 'Cận date (${pct.toStringAsFixed(0)}% HSD • còn ${remainingDays}n)',
    );
  }

  if ((hasRange && rawPct >= 45.0) || remainingDays <= 30) {
    return ExpiryCheckResult(
      isComplete: true,
      valid: true,
      totalDays: totalDays,
      elapsedDays: elapsedDays,
      remainingDays: remainingDays,
      lostPercent: pct,
      level: ExpiryLevel.yellow,
      label: 'Lưu ý (còn $remainingDays ngày)',
    );
  }

  return ExpiryCheckResult(
    isComplete: true,
    valid: true,
    totalDays: totalDays,
    elapsedDays: elapsedDays,
    remainingDays: remainingDays,
    lostPercent: pct,
    level: ExpiryLevel.green,
    label: 'Date tốt (còn $remainingDays ngày)',
  );
}
