import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

class ParsedFirebaseConnection {
  final String databaseUrl;
  final String projectId;
  final String apiKey;
  final String storeId;
  final bool preferFirestore;
  final String detectedFormat;

  const ParsedFirebaseConnection({
    required this.databaseUrl,
    required this.projectId,
    required this.apiKey,
    required this.storeId,
    required this.preferFirestore,
    required this.detectedFormat,
  });

  bool get isValid => databaseUrl.isNotEmpty || projectId.isNotEmpty;
}

/// Multi-format Firebase & Firestore connection parser supporting:
/// - JSON files (google-services.json, serviceAccountKey.json, custom JSON)
/// - Node.js, Java, Python, Go snippets
class FirebaseConfigParser {
  static Future<({String fileName, ParsedFirebaseConnection parsed})?> pickAndParseJsonFile() async {
    // Use FileType.any on Android/iOS/Web so downloaded `.json` files (e.g. `google-services_(1).json`)
    // tagged as `application/octet-stream` are NEVER grayed out or rejected by the OS file picker!
    final files = await FilePicker.pickFiles(type: FileType.any);
    if (files.isEmpty) return null;
    final picked = files.first;

    Uint8List bytes = Uint8List(0);
    try {
      bytes = await picked.readAsBytes();
    } catch (_) {}

    if (!kIsWeb && bytes.isEmpty && picked.path != null && picked.path!.isNotEmpty) {
      try {
        final f = File(picked.path!);
        if (await f.exists()) {
          bytes = await f.readAsBytes();
        }
      } catch (_) {}
    }

    if (bytes.isEmpty) {
      throw Exception('Không đọc được nội dung file "${picked.name}". Vui lòng chọn lại file .json.');
    }

    final text = utf8.decode(bytes, allowMalformed: true).replaceFirst('\uFEFF', '');
    final parsed = parse(text);
    return (fileName: picked.name, parsed: parsed);
  }

  static ParsedFirebaseConnection parse(String rawInput, {String defaultStoreId = 'STORES_001'}) {
    final raw = rawInput.replaceFirst('\uFEFF', '').trim();
    if (raw.isEmpty) {
      return ParsedFirebaseConnection(
        databaseUrl: '',
        projectId: '',
        apiKey: '',
        storeId: defaultStoreId,
        preferFirestore: false,
        detectedFormat: 'Trống',
      );
    }

    String databaseUrl = '';
    String projectId = '';
    String apiKey = '';
    String storeId = defaultStoreId;
    bool preferFirestore = false;
    String format = 'Tự nhận diện';

    // 1. Try strict JSON first (supports google-services.json, serviceAccountKey.json, web config JSON)
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        format = 'JSON';
        // google-services.json format
        if (decoded['project_info'] is Map) {
          format = 'google-services.json';
          final pInfo = Map<String, dynamic>.from(decoded['project_info'] as Map);
          projectId = (pInfo['project_id'] ?? '').toString().trim();
          databaseUrl = (pInfo['firebase_url'] ?? '').toString().trim();
          if (decoded['client'] is List && (decoded['client'] as List).isNotEmpty) {
            final clients = (decoded['client'] as List).whereType<Map>().toList();
            Map? matchedClient;
            for (final c in clients) {
              final pkg = (c['client_info'] is Map &&
                      (c['client_info'] as Map)['android_client_info'] is Map)
                  ? ((c['client_info'] as Map)['android_client_info'] as Map)['package_name']
                      ?.toString()
                  : null;
              if (pkg == 'com.posandroid.pos_flutter') {
                matchedClient = c;
                break;
              }
            }
            final targetClient = matchedClient ?? (clients.isNotEmpty ? clients.first : null);
            if (targetClient != null &&
                targetClient['api_key'] is List &&
                (targetClient['api_key'] as List).isNotEmpty) {
              final k0 = (targetClient['api_key'] as List).first;
              if (k0 is Map) {
                apiKey = (k0['current_key'] ?? '').toString().trim();
              }
            }
          }
        } else {
          // serviceAccountKey.json or flat Firebase JSON
          if (decoded['type'] == 'service_account') {
            format = 'Service Account JSON (Firestore/Admin)';
            preferFirestore = true;
          }
          projectId = (decoded['projectId'] ?? decoded['project_id'] ?? '').toString().trim();
          databaseUrl = (decoded['databaseURL'] ??
                  decoded['databaseUrl'] ??
                  decoded['database_url'] ??
                  decoded['firebase_url'] ??
                  '')
              .toString()
              .trim();
          apiKey = (decoded['apiKey'] ?? decoded['api_key'] ?? '').toString().trim();
          final sId = (decoded['storeId'] ?? decoded['store_id'] ?? '').toString().trim();
          if (sId.isNotEmpty) storeId = sId;
          if (decoded['preferFirestore'] == true || decoded['mode'] == 'firestore') {
            preferFirestore = true;
          }
        }
      }
    } catch (_) {
      // Not pure JSON -> parse Node.js / Java / Python / Go code snippets!
    }

    // 2. Detect language format from snippet keywords
    if (format == 'Tự nhận diện') {
      if (raw.contains('FirebaseOptions') || raw.contains('setProjectId') || raw.contains('setDatabaseUrl')) {
        format = 'Java (Firebase/Firestore)';
      } else if (raw.contains('firebase_admin') || raw.contains('firestore.client') || raw.contains('credentials.Certificate')) {
        format = 'Python (Firebase/Firestore)';
      } else if (raw.contains('firebase.Config') || raw.contains('firestore.NewClient') || raw.contains('ProjectID:')) {
        format = 'Go (Firebase/Firestore)';
      } else if (raw.contains('initializeApp') || raw.contains('getFirestore') || raw.contains('firebaseConfig')) {
        format = 'Node.js (Firebase/Firestore)';
      }
    }

    // 3. Extract fields via resilient regexes covering Node.js, Java, Python, Go
    if (databaseUrl.isEmpty) {
      final urlMatch = RegExp(
        r'''https://[a-zA-Z0-9\-._]+\.(?:firebaseio\.com|firebasedatabase\.app)''',
      ).firstMatch(raw);
      if (urlMatch != null) databaseUrl = urlMatch.group(0)!.trim();
    }

    if (projectId.isEmpty) {
      final projPatterns = [
        RegExp(r'''(?:projectId|project_id|ProjectID)["']?\s*[:=]\s*["']([a-zA-Z0-9\-_]+)["']'''),
        RegExp(r'''setProjectId\(\s*["']([a-zA-Z0-9\-_]+)["']\s*\)'''),
        RegExp(r'''firestore\.NewClient\([^,]+,\s*["']([a-zA-Z0-9\-_]+)["']'''),
        RegExp(r'''firestore\.Client\(\s*project\s*=\s*["']([a-zA-Z0-9\-_]+)["']'''),
      ];
      for (final re in projPatterns) {
        final m = re.firstMatch(raw);
        if (m != null && m.group(1) != null) {
          projectId = m.group(1)!.trim();
          break;
        }
      }
    }

    if (apiKey.isEmpty) {
      final keyPatterns = [
        RegExp(r'''(?:apiKey|api_key|ApiKey)["']?\s*[:=]\s*["']([^"'\s]+)["']'''),
        RegExp(r'''setApiKey\(\s*["']([^"'\s]+)["']\s*\)'''),
      ];
      for (final re in keyPatterns) {
        final m = re.firstMatch(raw);
        if (m != null && m.group(1) != null) {
          apiKey = m.group(1)!.trim();
          break;
        }
      }
    }

    final storeMatch = RegExp(
      r'''(?:storeId|store_id|StoreID)["']?\s*[:=]\s*["']([^"'\s]+)["']''',
    ).firstMatch(raw);
    if (storeMatch != null && storeMatch.group(1) != null) {
      storeId = storeMatch.group(1)!.trim();
    }

    // Infer Firestore preference when snippet explicitly mentions Firestore and has no RTDB URL
    final lower = raw.toLowerCase();
    if (lower.contains('firestore') && databaseUrl.isEmpty) {
      preferFirestore = true;
    }

    // Derive default RTDB URL from projectId if RTDB is preferred and URL was omitted
    if (databaseUrl.isEmpty && projectId.isNotEmpty && !preferFirestore) {
      databaseUrl = 'https://$projectId-default-rtdb.firebaseio.com';
    }
    if (projectId.isEmpty && databaseUrl.isNotEmpty) {
      final hostMatch = RegExp(r'https://([a-zA-Z0-9\-]+?)(?:-default-rtdb)?\.').firstMatch(databaseUrl);
      if (hostMatch != null && hostMatch.group(1) != null) {
        projectId = hostMatch.group(1)!;
      }
    }

    return ParsedFirebaseConnection(
      databaseUrl: databaseUrl.replaceAll(RegExp(r'/+$'), ''),
      projectId: projectId,
      apiKey: apiKey,
      storeId: storeId.isEmpty ? defaultStoreId : storeId,
      preferFirestore: preferFirestore,
      detectedFormat: format,
    );
  }
}
