import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:idb_shim/idb_browser.dart';
import 'package:web/web.dart' as web;

/// -------------------- BENACHRICHTIGUNGEN --------------------
/// Im Browser gibt es keine lokalen Benachrichtigungen wie auf Android —
/// Updates kommen bei der Web-App ohnehin automatisch.

Future<void> platformInitNotifications() async {}

Future<void> platformShowUpdateNotification(String title, String body) async {}

/// -------------------- DATEIEN (Anhänge) --------------------
/// Anhänge werden im Browser-Speicher (IndexedDB) abgelegt. Als "Pfad" dient
/// ein Schlüssel der Form "idb:<tourId>/<zeit>_<dateiname>".

const String _dbName = 'fahrplanorganizer_dateien';
const String _storeName = 'files';
Database? _db;
final Map<String, Uint8List> _cache = {};

Future<Database> _open() async {
  return _db ??= await idbFactoryBrowser.open(
    _dbName,
    version: 1,
    onUpgradeNeeded: (VersionChangeEvent event) {
      final db = event.database;
      if (!db.objectStoreNames.contains(_storeName)) {
        db.createObjectStore(_storeName);
      }
    },
  );
}

Future<void> _put(String key, Uint8List bytes) async {
  final db = await _open();
  final txn = db.transaction(_storeName, idbModeReadWrite);
  // Als Base64-Text gespeichert — das ist in allen Browsern (auch Safari auf
  // dem iPhone) zuverlässig, egal wie Binärdaten intern umgewandelt werden.
  await txn.objectStore(_storeName).put(base64Encode(bytes), key);
  await txn.completed;
  _cache[key] = bytes;
}

class NoFileContentException implements Exception {
  const NoFileContentException();
}

Future<String> storeAttachment({
  required String tourId,
  required String fileName,
  String? sourcePath,
  Uint8List? bytes,
}) async {
  if (bytes == null) throw const NoFileContentException();
  final key = 'idb:$tourId/${DateTime.now().millisecondsSinceEpoch}_$fileName';
  await _put(key, bytes);
  return key;
}

Future<Uint8List?> readStoredFile(String path) async {
  final cached = _cache[path];
  if (cached != null) return cached;
  if (!path.startsWith('idb:')) return null;
  final db = await _open();
  final txn = db.transaction(_storeName, idbModeReadOnly);
  final value = await txn.objectStore(_storeName).getObject(path);
  await txn.completed;
  if (value is! String) return null;
  final bytes = base64Decode(value);
  _cache[path] = bytes;
  return bytes;
}

Future<bool> storedFileExists(String path) async => (await readStoredFile(path)) != null;

Future<int> storedFileLength(String path) async => (await readStoredFile(path))?.length ?? 0;

Future<void> deleteStoredFile(String path) async {
  _cache.remove(path);
  if (!path.startsWith('idb:')) return;
  final db = await _open();
  final txn = db.transaction(_storeName, idbModeReadWrite);
  await txn.objectStore(_storeName).delete(path);
  await txn.completed;
}

Future<String> storeThumbnail(String sourcePath, Uint8List png) async {
  final key = '$sourcePath.thumb.png';
  await _put(key, png);
  return key;
}

/// Im Browser gibt es keine "Öffnen mit"-App — der Aufrufer zeigt den Anhang
/// stattdessen in der App selbst an.
Future<bool> openStoredFile(String path, String fileName) async => false;

Widget storedImage(
  String path, {
  double? width,
  double? height,
  BoxFit? fit,
  Alignment alignment = Alignment.center,
  ImageErrorWidgetBuilder? errorBuilder,
}) {
  final cached = _cache[path];
  if (cached != null) {
    return Image.memory(cached, width: width, height: height, fit: fit, alignment: alignment, errorBuilder: errorBuilder);
  }
  return FutureBuilder<Uint8List?>(
    future: readStoredFile(path),
    builder: (context, snap) {
      final data = snap.data;
      if (data == null) {
        if (snap.connectionState == ConnectionState.done && errorBuilder != null) {
          return errorBuilder(context, 'not found', null);
        }
        return SizedBox(width: width, height: height);
      }
      return Image.memory(data, width: width, height: height, fit: fit, alignment: alignment, errorBuilder: errorBuilder);
    },
  );
}

/// -------------------- "TEILEN"/"ÖFFNEN MIT" EMPFANGEN --------------------
/// Gibt es für Web-Apps auf dem iPhone nicht — PDFs werden über "+" gewählt.

void initShareListener(Future<void> Function(List<(String path, String name)> files) onFiles) {}

void disposeShareListener() {}

/// -------------------- UPDATE --------------------
/// Die Web-App holt sich neue Versionen selbst: einfach neu laden.
Future<(String key, Map<String, String> params)?> downloadAndInstallUpdate(
  String url,
  void Function(double progress) onProgress,
) async {
  web.window.location.reload();
  return null;
}
