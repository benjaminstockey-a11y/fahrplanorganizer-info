import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

/// -------------------- BENACHRICHTIGUNGEN --------------------

final _notifications = FlutterLocalNotificationsPlugin();

Future<void> platformInitNotifications() async {
  const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
  await _notifications.initialize(const InitializationSettings(android: androidInit));
  await _notifications
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.requestNotificationsPermission();
}

Future<void> platformShowUpdateNotification(String title, String body) async {
  const androidDetails = AndroidNotificationDetails(
    'updates',
    'Updates',
    channelDescription: 'Benachrichtigt, wenn eine neue App-Version verfügbar ist.',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
  );
  await _notifications.show(1, title, body, const NotificationDetails(android: androidDetails));
}

/// -------------------- DATEIEN (Anhänge) --------------------

/// Speichert einen Anhang dauerhaft im App-Ordner und gibt den Pfad zurück.
/// Wirft bei Fehlern eine Exception.
Future<String> storeAttachment({
  required String tourId,
  required String fileName,
  String? sourcePath,
  Uint8List? bytes,
}) async {
  final docsDir = await getApplicationDocumentsDirectory();
  final tourDir = Directory('${docsDir.path}/touren/$tourId');
  await tourDir.create(recursive: true);
  final destPath = '${tourDir.path}/${DateTime.now().millisecondsSinceEpoch}_$fileName';
  if (sourcePath != null) {
    await File(sourcePath).copy(destPath);
  } else if (bytes != null) {
    await File(destPath).writeAsBytes(bytes);
  } else {
    throw const NoFileContentException();
  }
  return destPath;
}

class NoFileContentException implements Exception {
  const NoFileContentException();
}

Future<Uint8List?> readStoredFile(String path) async {
  final f = File(path);
  if (!await f.exists()) return null;
  return f.readAsBytes();
}

Future<bool> storedFileExists(String path) => File(path).exists();

Future<int> storedFileLength(String path) => File(path).length();

Future<void> deleteStoredFile(String path) async {
  final f = File(path);
  if (await f.exists()) await f.delete();
}

/// Speichert ein Vorschaubild neben der Originaldatei.
Future<String> storeThumbnail(String sourcePath, Uint8List png) async {
  final thumbPath = '$sourcePath.thumb.png';
  await File(thumbPath).writeAsBytes(png);
  return thumbPath;
}

/// Öffnet einen Anhang mit der passenden App des Geräts. Gibt false zurück,
/// wenn das nicht ging.
Future<bool> openStoredFile(String path, String fileName) async {
  final result = await OpenFilex.open(path);
  return result.type == ResultType.done;
}

Widget storedImage(
  String path, {
  double? width,
  double? height,
  BoxFit? fit,
  Alignment alignment = Alignment.center,
  ImageErrorWidgetBuilder? errorBuilder,
}) {
  return Image.file(File(path), width: width, height: height, fit: fit, alignment: alignment, errorBuilder: errorBuilder);
}

/// -------------------- "TEILEN"/"ÖFFNEN MIT" EMPFANGEN --------------------

StreamSubscription<List<SharedMediaFile>>? _shareSub;

/// Ruft [onFiles] mit (Pfad, Dateiname) für jede von außen übergebene Datei auf.
void initShareListener(Future<void> Function(List<(String path, String name)> files) onFiles) {
  List<(String, String)> convert(List<SharedMediaFile> files) => files
      .map((f) => (f.path, f.path.split(Platform.pathSeparator).last.split('/').last))
      .toList();
  _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen(
        (files) => onFiles(convert(files)),
        onError: (_) {},
      );
  ReceiveSharingIntent.instance.getInitialMedia().then((files) {
    if (files.isNotEmpty) {
      onFiles(convert(files));
      ReceiveSharingIntent.instance.reset();
    }
  });
}

void disposeShareListener() {
  _shareSub?.cancel();
  _shareSub = null;
}

/// -------------------- UPDATE (APK) --------------------

/// Lädt die APK herunter und öffnet sie zur Installation. Gibt null bei
/// Erfolg zurück, sonst eine Fehlermeldung (Schlüssel + Parameter werden vom
/// Aufrufer übersetzt).
Future<(String key, Map<String, String> params)?> downloadAndInstallUpdate(
  String url,
  void Function(double progress) onProgress,
) async {
  final request = http.Request('GET', Uri.parse(url));
  final response = await request.send().timeout(const Duration(seconds: 20));
  if (response.statusCode != 200) {
    return ('download_failed_status', {'status': '${response.statusCode}'});
  }
  final total = response.contentLength ?? 0;
  var received = 0;
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/bachem_fachplaner_update.apk');
  final sink = file.openWrite();
  await response.stream.listen((chunk) {
    received += chunk.length;
    sink.add(chunk);
    if (total > 0) onProgress(received / total);
  }).asFuture();
  await sink.close();

  final result = await OpenFilex.open(file.path);
  if (result.type != ResultType.done) {
    return ('file_open_failed', {'message': result.message});
  }
  return null;
}
