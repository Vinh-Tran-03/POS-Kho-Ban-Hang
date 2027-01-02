import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

@JS('posWebAuthnIsAvailable')
external JSPromise<JSBoolean> _posWebAuthnIsAvailable();

@JS('posWebAuthnRegister')
external JSPromise<JSString> _posWebAuthnRegister(JSString username);

@JS('posWebAuthnVerify')
external JSPromise<JSBoolean> _posWebAuthnVerify(JSString credIdB64);

@JS('posWebDownloadBytes')
external JSBoolean _posWebDownloadBytes(
  JSUint8Array bytes,
  JSString fileName,
  JSString mimeType,
);

@JS('posWebScanImageBytes')
external JSPromise<JSString> _posWebScanImageBytes(
  JSUint8Array bytes,
  JSString mimeType,
);

@JS('posWebForceUpdate')
external JSPromise<JSBoolean> _posWebForceUpdate();

@JS('posWebOpenUrl')
external JSBoolean _posWebOpenUrl(JSString url);

Future<bool> webAuthnIsAvailable() async {
  try {
    final res = await _posWebAuthnIsAvailable().toDart;
    return res.toDart;
  } catch (_) {
    return false;
  }
}

Future<String?> webAuthnRegister(String username) async {
  try {
    final res = await _posWebAuthnRegister(username.toJS).toDart;
    final str = res.toDart;
    return str.isEmpty ? null : str;
  } catch (_) {
    return null;
  }
}

Future<bool> webAuthnVerify(String credentialId) async {
  try {
    final res = await _posWebAuthnVerify(credentialId.toJS).toDart;
    return res.toDart;
  } catch (_) {
    return false;
  }
}

bool webDownloadBytes(Uint8List bytes, String fileName, String mimeType) {
  try {
    return _posWebDownloadBytes(bytes.toJS, fileName.toJS, mimeType.toJS).toDart;
  } catch (_) {
    return false;
  }
}

Future<String?> webScanImageBytes(Uint8List bytes, String mimeType) async {
  try {
    final res = await _posWebScanImageBytes(bytes.toJS, mimeType.toJS).toDart;
    final str = res.toDart.trim();
    return str.isEmpty ? null : str;
  } catch (_) {
    return null;
  }
}

Future<bool> webForceUpdate() async {
  try {
    final res = await _posWebForceUpdate().toDart;
    return res.toDart;
  } catch (_) {
    return false;
  }
}

bool webOpenUrl(String url) {
  try {
    return _posWebOpenUrl(url.toJS).toDart;
  } catch (_) {
    return false;
  }
}

String? webStorageGet(String key) {
  try {
    return web.window.localStorage.getItem(key);
  } catch (_) {
    return null;
  }
}

void webStorageSet(String key, String value) {
  try {
    web.window.localStorage.setItem(key, value);
  } catch (_) {}
}

void webStorageRemove(String key) {
  try {
    web.window.localStorage.removeItem(key);
  } catch (_) {}
}
