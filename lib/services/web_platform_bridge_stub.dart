import 'dart:typed_data';

/// Non-web stub for browser-specific WebAuthn / Blob download / localStorage helpers.
Future<bool> webAuthnIsAvailable() async => false;

Future<String?> webAuthnRegister(String username) async => null;

Future<bool> webAuthnVerify(String credentialId) async => false;

bool webDownloadBytes(Uint8List bytes, String fileName, String mimeType) => false;

String? webStorageGet(String key) => null;

void webStorageSet(String key, String value) {}

void webStorageRemove(String key) {}

Future<String?> webScanImageBytes(Uint8List bytes, String mimeType) async => null;

Future<bool> webForceUpdate() async => false;

bool webOpenUrl(String url) => false;
