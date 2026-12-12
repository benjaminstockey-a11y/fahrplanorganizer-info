/// Plattform-Weiche: Auf Android/Windows wird platform_io.dart verwendet
/// (echte Dateien, Benachrichtigungen, "Teilen"-Empfang, APK-Update), im
/// Browser (iPhone-Web-App) platform_web.dart (Dateien im Browser-Speicher
/// IndexedDB, Updates per Neuladen).
export 'platform_io.dart' if (dart.library.js_interop) 'platform_web.dart';
