import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show Uint8List;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:http/http.dart' as http;
import 'package:google_sign_in/google_sign_in.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:flutter_tts/flutter_tts.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'l10n.dart';
import 'platform/platform.dart';

/// Update-Quelle: eine version.json in einem GitHub-Repository (über das
/// öffentliche Internet erreichbar, funktioniert also auch über Mobilfunk,
/// nicht nur im WLAN). Sie enthält die aktuelle Versionsnummer und die
/// Download-URL der zugehörigen APK (GitHub-Release-Asset).
const String kUpdateVersionUrl =
    'https://raw.githubusercontent.com/benjaminstockey-a11y/fahrplanorganizer-info/main/version.json';

/// Vergleicht zwei Versionsnummern wie "2.0.0" oder "2.1". Gibt >0 zurück,
/// wenn [a] neuer ist als [b].
int compareVersions(String a, String b) {
  final pa = a.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  final pb = b.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  for (var i = 0; i < (pa.length > pb.length ? pa.length : pb.length); i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va - vb;
  }
  return 0;
}

/// Web-Client-ID aus der Google Cloud Console (Projekt "Bachem Fachplaner").
/// google_sign_in verlangt diese auch auf Android, um Tokens auszustellen —
/// verwendet wird nur die ID, kein Secret.
const String kGoogleServerClientId =
    '1044038057589-kt4pv07nl6mll4j50gep45hp9qa820c4.apps.googleusercontent.com';

/// Zoomstufen für die Lupen-Schaltfläche in der App-Leiste.
const List<double> kZoomLevels = [0.85, 1.0, 1.15, 1.3, 1.45];

/// Globale, persistierte App-Einstellungen (Dark Mode, Ansichtsgröße).
class AppSettings extends ChangeNotifier {
  ThemeMode themeMode = ThemeMode.light;
  double zoom = 1.0;
  bool notificationsEnabled = true;
  String myAddress = '';
  String driverName = '';
  /// Sprachansage beim Antippen von "Mit Google Maps synchronisieren".
  bool syncVoiceEnabled = true;
  /// Begrüßung per Sprachausgabe direkt beim App-Start.
  bool startupGreetingEnabled = true;
  /// Sprache der App-Oberfläche und der Sprachausgabe.
  AppLanguage language = AppLanguage.de;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    themeMode = (prefs.getBool('dark_mode') ?? false) ? ThemeMode.dark : ThemeMode.light;
    zoom = prefs.getDouble('ui_zoom') ?? 1.0;
    notificationsEnabled = prefs.getBool('notifications_enabled') ?? true;
    myAddress = prefs.getString('my_address') ?? '';
    driverName = prefs.getString('driver_name') ?? '';
    syncVoiceEnabled = prefs.getBool('sync_voice_enabled') ?? true;
    startupGreetingEnabled = prefs.getBool('startup_greeting_enabled') ?? true;
    language = AppLanguageX.fromCode(prefs.getString('language'));
    currentLanguage = language;
    notifyListeners();
  }

  Future<void> setLanguage(AppLanguage lang) async {
    language = lang;
    currentLanguage = lang;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('language', lang.name);
  }

  Future<void> setMyAddress(String address) async {
    myAddress = address;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('my_address', address);
  }

  Future<void> setDriverName(String name) async {
    driverName = name;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('driver_name', name);
  }

  Future<void> toggleSyncVoice(bool enabled) async {
    syncVoiceEnabled = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('sync_voice_enabled', enabled);
  }

  Future<void> toggleStartupGreeting(bool enabled) async {
    startupGreetingEnabled = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('startup_greeting_enabled', enabled);
  }

  Future<void> toggleDarkMode(bool enabled) async {
    themeMode = enabled ? ThemeMode.dark : ThemeMode.light;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dark_mode', enabled);
  }

  Future<void> toggleNotifications(bool enabled) async {
    notificationsEnabled = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notifications_enabled', enabled);
  }

  Future<void> cycleZoom() async {
    final currentIndex = kZoomLevels.indexWhere((z) => (z - zoom).abs() < 0.01);
    final nextIndex = (currentIndex < 0 ? 1 : currentIndex + 1) % kZoomLevels.length;
    zoom = kZoomLevels[nextIndex];
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('ui_zoom', zoom);
  }
}

final appSettings = AppSettings();

/// Prüft, ob der Hinweis auf fehlenden Fahrernamen + "Meine Adresse" gezeigt
/// werden soll — nur wenn beide Felder leer sind, und höchstens einmal pro
/// Monat, damit er nicht bei jedem App-Start erneut nervt.
Future<bool> shouldShowSettingsReminder() async {
  if (appSettings.driverName.trim().isNotEmpty) return false;
  if (appSettings.myAddress.trim().isNotEmpty) return false;

  final prefs = await SharedPreferences.getInstance();
  final lastShownRaw = prefs.getString('settings_reminder_last_shown_v1');
  final now = DateTime.now();
  if (lastShownRaw != null) {
    final lastShown = DateTime.tryParse(lastShownRaw);
    if (lastShown != null && now.difference(lastShown).inDays < 30) return false;
  }
  await prefs.setString('settings_reminder_last_shown_v1', now.toIso8601String());
  return true;
}

/// Sprachausgabe (z. B. Begrüßung beim Google-Maps-Sync).
final _tts = FlutterTts();

Future<void> _speak(String text) async {
  try {
    await _tts.setLanguage(appSettings.language.ttsLocale);
    // 0.5 klang zu langsam/roboterhaft, 1.0 zu schnell/hektisch — 0.65 liegt
    // dazwischen und klingt auf Android am ehesten wie normales Sprechtempo.
    await _tts.setSpeechRate(0.65);
    await _tts.speak(text);
  } catch (_) {
    // Sprachausgabe ist ein Komfortfeature — falls das Gerät keine
    // deutsche TTS-Stimme hat oder etwas schiefgeht, bleibt die App
    // trotzdem normal bedienbar.
  }
}

/// -------------------- SUPPORT-TICKETS (anonyme Antworten) --------------------
///
/// Für Support-Nachrichten wird zusätzlich zur E-Mail ein anonymes "Ticket"
/// in einer öffentlich per REST erreichbaren Firestore-Datenbank angelegt
/// (kein natives Firebase-SDK nötig, nur normale HTTP-Aufrufe). So kann eine
/// Antwort über eine separate Webseite hinterlegt und von der App —ohne dass
/// Absender und Empfänger sich kennen müssen — automatisch abgeholt werden.
const String kSupportFirestoreProject = 'bachem-support';
const String kSupportTicketsUrl =
    'https://firestore.googleapis.com/v1/projects/$kSupportFirestoreProject/databases/(default)/documents/tickets';

/// Nachrichten, die der Support direkt an alle Nutzer schickt, ohne dass
/// vorher eine Frage gestellt wurde (z. B. Hinweis auf eine Störung). Werden
/// wie Ticket-Antworten im Burger-Menü unter "Support Antwort" gesammelt.
const String kBroadcastMessagesUrl =
    'https://firestore.googleapis.com/v1/projects/$kSupportFirestoreProject/databases/(default)/documents/broadcast_messages';

/// Legt ein neues Support-Ticket an und gibt dessen ID zurück (null bei
/// Fehler — die Support-Nachricht wird dann trotzdem per E-Mail verschickt,
/// nur eben ohne Antwortmöglichkeit in der App).
Future<String?> createSupportTicket({required String name, required String message}) async {
  try {
    final response = await http
        .post(
          Uri.parse(kSupportTicketsUrl),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'fields': {
              'name': {'stringValue': name},
              'message': {'stringValue': message},
              'createdAt': {'timestampValue': DateTime.now().toUtc().toIso8601String()},
            },
          }),
        )
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final path = data['name'] as String?; // ".../tickets/<id>"
    return path?.split('/').last;
  } catch (_) {
    return null;
  }
}

/// Fragt ein Ticket ab und gibt den Antworttext zurück, falls bereits
/// beantwortet wurde (sonst null).
Future<String?> _fetchSupportReply(String ticketId) async {
  try {
    final response = await http.get(Uri.parse('$kSupportTicketsUrl/$ticketId')).timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final fields = data['fields'] as Map<String, dynamic>?;
    return fields?['reply']?['stringValue'] as String?;
  } catch (_) {
    return null;
  }
}

/// Eine bereits eingetroffene Support-Antwort, dauerhaft gespeichert, damit
/// sie jederzeit im Burger-Menü unter "Support Antwort" nachgelesen werden
/// kann (nicht nur einmalig als Dialog direkt nach dem Abruf).
class SupportReply {
  final String id;
  final String question;
  final String reply;
  final String answeredAt;
  bool read;
  SupportReply({
    required this.id,
    required this.question,
    required this.reply,
    required this.answeredAt,
    this.read = false,
  });

  Map<String, dynamic> toJson() =>
      {'id': id, 'question': question, 'reply': reply, 'answeredAt': answeredAt, 'read': read};
  factory SupportReply.fromJson(Map<String, dynamic> j) => SupportReply(
        id: j['id'] ?? '',
        question: j['question'] ?? '',
        reply: j['reply'] ?? '',
        answeredAt: j['answeredAt'] ?? '',
        read: j['read'] as bool? ?? false,
      );
}

/// Dauerhafter Speicher aller Support-Antworten, unabhängig vom
/// Anlege-/Abfrage-Zustand des Tickets, damit sie im Burger-Menü nachlesbar
/// bleiben, bis sie manuell gelöscht werden.
class SupportReplyStore {
  static const _key = 'support_replies_v1';

  static Future<List<SupportReply>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List;
      return list.map((e) => SupportReply.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _saveAll(List<SupportReply> entries) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(entries.map((e) => e.toJson()).toList()));
  }

  static Future<void> add(SupportReply reply) async {
    final existing = await load();
    existing.insert(0, reply);
    await _saveAll(existing);
  }

  static Future<void> markAllRead() async {
    final existing = await load();
    for (final e in existing) {
      e.read = true;
    }
    await _saveAll(existing);
  }

  static Future<void> remove(String id) async {
    final existing = await load();
    existing.removeWhere((e) => e.id == id);
    await _saveAll(existing);
  }

  static Future<void> clear() async {
    await _saveAll([]);
  }
}

/// Globaler Status, ob eine ungelesene Support-Antwort vorliegt — treibt die
/// Badge im Burger-Menü, ohne dass die App neugestartet werden muss.
class SupportReplyStatus extends ChangeNotifier {
  bool hasUnread = false;

  Future<void> refresh() async {
    final entries = await SupportReplyStore.load();
    final unread = entries.any((e) => !e.read);
    if (unread != hasUnread) {
      hasUnread = unread;
      notifyListeners();
    }
  }
}

final supportReplyStatus = SupportReplyStatus();

/// Prüft alle noch offenen Support-Tickets darauf, ob inzwischen eine Antwort
/// hinterlegt wurde. Gefundene Antworten werden dauerhaft in
/// [SupportReplyStore] abgelegt (statt nur einmalig als Dialog gezeigt), und
/// die zugehörige Ticket-ID wird aus der Warteliste entfernt. Wird sowohl
/// beim App-Start als auch danach periodisch aufgerufen, damit neue
/// Antworten ohne Neustart der App sichtbar werden.
Future<bool> checkSupportReplies() async {
  final prefs = await SharedPreferences.getInstance();
  final rawPending = prefs.getStringList('support_pending_tickets_v1') ?? [];
  // Migration: alte Version speicherte nur die reinen Ticket-IDs ohne Frage.
  final legacyIds = prefs.getStringList('support_ticket_ids') ?? [];
  final pending = <Map<String, String>>[
    ...rawPending.map((s) => Map<String, String>.from(jsonDecode(s) as Map)),
    ...legacyIds.map((id) => {'id': id, 'question': ''}),
  ];
  if (legacyIds.isNotEmpty) await prefs.remove('support_ticket_ids');
  if (pending.isEmpty) return false;

  final stillPending = <Map<String, String>>[];
  var foundNew = false;
  for (final entry in pending) {
    final id = entry['id'] ?? '';
    if (id.isEmpty) continue;
    final reply = await _fetchSupportReply(id);
    if (reply == null || reply.trim().isEmpty) {
      stillPending.add(entry);
      continue;
    }
    await SupportReplyStore.add(SupportReply(
      id: id,
      question: entry['question'] ?? '',
      reply: reply,
      answeredAt: DateTime.now().toIso8601String(),
    ));
    foundNew = true;
  }
  await prefs.setStringList(
    'support_pending_tickets_v1',
    stillPending.map((e) => jsonEncode(e)).toList(),
  );
  if (foundNew) await supportReplyStatus.refresh();
  return foundNew;
}

/// Holt neue, direkt vom Support verschickte Nachrichten (ohne zugehöriges
/// Ticket) ab und legt sie wie Ticket-Antworten in [SupportReplyStore] ab.
/// Jede Nachricht wird pro Gerät nur einmal übernommen (Merkliste der
/// bereits gesehenen IDs in SharedPreferences).
Future<bool> checkBroadcastMessages() async {
  final prefs = await SharedPreferences.getInstance();
  final seen = (prefs.getStringList('support_broadcast_seen_v1') ?? []).toSet();

  List<dynamic> docs;
  try {
    final response = await http.get(Uri.parse(kBroadcastMessagesUrl)).timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) return false;
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    docs = data['documents'] as List<dynamic>? ?? [];
  } catch (_) {
    return false;
  }

  var foundNew = false;
  for (final doc in docs) {
    final map = doc as Map<String, dynamic>;
    final path = map['name'] as String? ?? '';
    final id = path.split('/').last;
    if (id.isEmpty || seen.contains(id)) continue;
    seen.add(id);

    final fields = map['fields'] as Map<String, dynamic>?;
    final message = fields?['message']?['stringValue'] as String?;
    if (message == null || message.trim().isEmpty) continue;
    final createdAt = fields?['createdAt']?['timestampValue'] as String?;

    await SupportReplyStore.add(SupportReply(
      id: 'broadcast_$id',
      question: '',
      reply: message,
      answeredAt: createdAt ?? DateTime.now().toUtc().toIso8601String(),
    ));
    foundNew = true;
  }

  await prefs.setStringList('support_broadcast_seen_v1', seen.toList());
  if (foundNew) await supportReplyStatus.refresh();
  return foundNew;
}

/// -------------------- NUTZUNGSZÄHLUNG (für den Administrator) --------------------
///
/// Damit der Betreiber erkennen kann, wer die App tatsächlich benutzt, legt
/// jede Person beim Start ein Nutzungs-Dokument an bzw. aktualisiert es — als
/// Schlüssel dient weiterhin ein Einweg-Hash der Google-E-Mail (stabile,
/// eindeutige ID), zusätzlich wird aber jetzt auch der unter Einstellungen
/// hinterlegte Name im Klartext gespeichert, damit er auf der
/// Nutzungsübersicht sichtbar ist (die E-Mail selbst bleibt nur gehasht).
/// Eine separate, nur dem Betreiber bekannte Webseite liest daraus die
/// Nutzerliste.
const String kUsageCollectionUrl =
    'https://firestore.googleapis.com/v1/projects/$kSupportFirestoreProject/databases/(default)/documents/usage';

String _hashForUsage(String input) => sha256.convert(utf8.encode(input)).toString();

Future<void> recordAppUsage({required String accountEmail, required String appVersion}) async {
  try {
    final id = _hashForUsage(accountEmail);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final docUrl = '$kUsageCollectionUrl/$id';

    // Erst prüfen, ob die Person schon einmal erfasst wurde, damit "zum
    // ersten Mal gesehen" nicht bei jedem Start überschrieben wird.
    final existing = await http.get(Uri.parse(docUrl)).timeout(const Duration(seconds: 8));
    final firstSeen = existing.statusCode == 200
        ? ((jsonDecode(existing.body) as Map<String, dynamic>)['fields']
                as Map<String, dynamic>?)?['firstSeen']?['timestampValue'] as String? ??
            nowIso
        : nowIso;

    final driverName = appSettings.driverName.trim();
    await http
        .patch(
          Uri.parse(docUrl),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'fields': {
              'firstSeen': {'timestampValue': firstSeen},
              'lastSeen': {'timestampValue': nowIso},
              'appVersion': {'stringValue': appVersion},
              'language': {'stringValue': appSettings.language.name},
              'name': {'stringValue': driverName},
            },
          }),
        )
        .timeout(const Duration(seconds: 8));
  } catch (_) {
    // Nutzungszählung ist rein informativ — schlägt sie fehl, bleibt die
    // App trotzdem normal nutzbar.
  }
}

/// Globaler, echter Update-Status — wird einmal beim Start geprüft und von
/// der Menü-Badge sowie dem Updates-Panel gemeinsam genutzt, statt eine
/// fest eingetragene Zahl anzuzeigen.
class UpdateStatus extends ChangeNotifier {
  bool? hasUpdate; // null = noch nicht geprüft
  String? latestVersion;
  String? apkUrl;
  String? notes;

  Future<void> check() async {
    // Die iPhone-Web-App lädt neue Versionen automatisch — kein APK-Hinweis.
    if (kIsWeb) return;
    try {
      final info = await PackageInfo.fromPlatform();
      final response = await http.get(Uri.parse(kUpdateVersionUrl)).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      latestVersion = data['version'] as String;
      apkUrl = data['apk_url'] as String?;
      notes = data['notes'] as String?;
      hasUpdate = compareVersions(latestVersion!, info.version) > 0;
      notifyListeners();
      if (hasUpdate == true) {
        await maybeNotifyUpdate(latestVersion!);
      }
    } catch (_) {
      // Kein Netz/Server nicht erreichbar — Badge bleibt einfach aus.
    }
  }
}

/// -------------------- BENACHRICHTIGUNGEN --------------------

Future<void> initNotifications() async {
  try {
    await platformInitNotifications();
  } catch (_) {
    // Benachrichtigungen sind optional.
  }
}

/// Zeigt eine Benachrichtigung, aber nur einmal je Version (nicht bei jedem
/// App-Start erneut), und nur wenn die Person Benachrichtigungen erlaubt hat.
Future<void> maybeNotifyUpdate(String version) async {
  if (!appSettings.notificationsEnabled) return;
  final prefs = await SharedPreferences.getInstance();
  final alreadyNotified = prefs.getString('notified_version');
  if (alreadyNotified == version) return;
  await prefs.setString('notified_version', version);

  await platformShowUpdateNotification(
    'Systemaktualisierung',
    'Version $version steht bereit — im Menü unter Updates installieren.',
  );
}

final updateStatus = UpdateStatus();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await appSettings.load();
  await initNotifications();
  unawaited(updateStatus.check().then((_) {
    if (appSettings.startupGreetingEnabled && updateStatus.hasUpdate == true) {
      _speak(tr('voice_update_available'));
    }
  }));
  if (appSettings.startupGreetingEnabled) {
    final driverName = appSettings.driverName.trim();
    final greetingText = driverName.isNotEmpty
        ? tr('voice_startup_greeting', {'name': driverName})
        : tr('voice_startup_greeting_noname');
    unawaited(_speak(greetingText));
  }
  runApp(const RestartWidget(child: BachemFachplanerApp()));
}

/// Ermöglicht einen "weichen" Neustart der App (kompletter Wiederaufbau des
/// Widget-Baums inkl. aller States), ohne den Android-Prozess zu beenden —
/// z. B. nach einem Sprachwechsel, damit wirklich alles neu aufgebaut wird.
class RestartWidget extends StatefulWidget {
  final Widget child;
  const RestartWidget({super.key, required this.child});

  static void restartApp(BuildContext context) {
    context.findAncestorStateOfType<_RestartWidgetState>()?._restart();
  }

  @override
  State<RestartWidget> createState() => _RestartWidgetState();
}

class _RestartWidgetState extends State<RestartWidget> {
  Key _key = UniqueKey();

  void _restart() => setState(() => _key = UniqueKey());

  @override
  Widget build(BuildContext context) => KeyedSubtree(key: _key, child: widget.child);
}

/// Jahreszeit anhand des aktuellen Monats (Nordhalbkugel/Deutschland):
/// Frühling (Mär–Mai), Sommer (Jun–Aug), Herbst (Sep–Nov), Winter (Dez–Feb).
enum _Season { spring, summer, autumn, winter }

_Season _currentSeason() {
  final month = DateTime.now().month;
  if (month >= 3 && month <= 5) return _Season.spring;
  if (month >= 6 && month <= 8) return _Season.summer;
  if (month >= 9 && month <= 11) return _Season.autumn;
  return _Season.winter;
}

/// Dezente, jahreszeitlich eingefärbte Variante des App-Hintergrunds — bleibt
/// nah an der Basisfarbe (#F4F1E9 hell / #12181A dunkel), damit die Marke
/// erkennbar bleibt und nur ein leichter saisonaler Unterton entsteht.
Color _seasonalScaffoldBackground({required bool dark}) {
  final season = _currentSeason();
  if (!dark) {
    return switch (season) {
      _Season.spring => const Color(0xFFEEF3E7), // frisches Grün
      _Season.summer => const Color(0xFFF8F1DE), // warmes Sonnengelb
      _Season.autumn => const Color(0xFFF5EAD9), // warmes Bernstein/Braun
      _Season.winter => const Color(0xFFEDF1F4), // kühles Blaugrau
    };
  }
  return switch (season) {
    _Season.spring => const Color(0xFF121A15),
    _Season.summer => const Color(0xFF1A170F),
    _Season.autumn => const Color(0xFF1C160F),
    _Season.winter => const Color(0xFF10171C),
  };
}

/// Markenfarben an EINER Stelle — für einen Firmenlook nur hier ändern.
const Color kBrandPrimary = Color(0xFF294778); // Auto-Bachem-Blau
const Color kBrandAccent = Color(0xFFC9622A);

/// Auto-Bachem-Logo (weiß, für farbigen Hintergrund).
class BrandLogo extends StatelessWidget {
  final double height;
  const BrandLogo({super.key, this.height = 24});

  @override
  Widget build(BuildContext context) => Image.asset(
        'assets/brand/auto_bachem_logo_white.png',
        height: height,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        semanticLabel: 'Auto-Bachem',
      );
}

/// -------------------- DESIGN (Farben & Stile) --------------------
///
/// Alle Farben der App an einer Stelle — jeweils für hell und dunkel. Die
/// Markenfarben: Auto-Bachem-Blau (kBrandPrimary) und Orange (kBrandAccent).
/// Zugriff in Widgets über `context.fp`.
@immutable
class FpColors extends ThemeExtension<FpColors> {
  final Color surface; // Karten, Dialoge, Menü
  final Color surfaceMuted; // Flächen innerhalb von Karten, Eingabefelder
  final Color line; // Rahmen, Trennlinien, Fahrtverlauf-Linie
  final Color ink; // Haupttext
  final Color inkMuted; // Nebentext (Adressen, Hinweise)
  final Color inkFaint; // sehr zurückhaltender Text, deaktivierte Stationen
  final Color brand; // Dunkelgrün als Fläche (gewählte Tage, Hin-/Rückweg)
  final Color brandText; // Dunkelgrün als Schrift (Liniennummer, Links)
  final Color accent; // Orange — nur für die Hauptaktion "Google Maps"

  const FpColors({
    required this.surface,
    required this.surfaceMuted,
    required this.line,
    required this.ink,
    required this.inkMuted,
    required this.inkFaint,
    required this.brand,
    required this.brandText,
    required this.accent,
  });

  static const light = FpColors(
    surface: Color(0xFFFFFFFF),
    surfaceMuted: Color(0xFFF1F4F8),
    line: Color(0xFFDFE4EC),
    ink: Color(0xFF151C2A),
    inkMuted: Color(0xFF566074),
    inkFaint: Color(0xFF98A1B2),
    brand: kBrandPrimary,
    brandText: kBrandPrimary,
    accent: kBrandAccent,
  );

  static const dark = FpColors(
    surface: Color(0xFF1A2130),
    surfaceMuted: Color(0xFF232C3D),
    line: Color(0xFF2F3A4E),
    ink: Color(0xFFE6EAF2),
    inkMuted: Color(0xFFA3AEC2),
    inkFaint: Color(0xFF6D788C),
    brand: Color(0xFF34548A),
    brandText: Color(0xFFA8BEE3),
    accent: Color(0xFFD26C34),
  );

  @override
  FpColors copyWith() => this;

  @override
  FpColors lerp(ThemeExtension<FpColors>? other, double t) => t < 0.5 ? this : (other as FpColors? ?? this);
}

extension FpContext on BuildContext {
  FpColors get fp => Theme.of(this).extension<FpColors>() ?? FpColors.light;
}

ThemeData buildFpTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final c = dark ? FpColors.dark : FpColors.light;
  final radius12 = BorderRadius.circular(12);

  final scheme = ColorScheme.fromSeed(seedColor: kBrandPrimary, brightness: brightness).copyWith(
    primary: dark ? c.brandText : c.brand,
    onPrimary: dark ? const Color(0xFF0F1626) : Colors.white,
    secondary: c.accent,
    onSecondary: Colors.white,
    surface: c.surface,
    onSurface: c.ink,
    onSurfaceVariant: c.inkMuted,
    outline: c.line,
    outlineVariant: c.line,
    surfaceContainerLowest: c.surface,
    surfaceContainerLow: c.surface,
    surfaceContainer: c.surface,
    surfaceContainerHigh: c.surfaceMuted,
    surfaceContainerHighest: c.surfaceMuted,
    surfaceTint: Colors.transparent,
  );

  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: 'Roboto',
  );

  return base.copyWith(
    scaffoldBackgroundColor: _seasonalScaffoldBackground(dark: dark),
    extensions: [c],
    textTheme: base.textTheme.apply(bodyColor: c.ink, displayColor: c.ink),
    dividerColor: c.line,
    appBarTheme: AppBarTheme(
      backgroundColor: dark ? const Color(0xFF172238) : kBrandPrimary,
      foregroundColor: Colors.white,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: const TextStyle(
        fontFamily: 'Roboto',
        fontSize: 19,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: Colors.white,
      ),
    ),
    cardTheme: CardThemeData(
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: c.line),
      ),
    ),
    dividerTheme: DividerThemeData(color: c.line, thickness: 1, space: 1),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: TextStyle(fontFamily: 'Roboto', fontSize: 18, fontWeight: FontWeight.w600, color: c.ink),
      contentTextStyle: TextStyle(fontFamily: 'Roboto', fontSize: 14.5, height: 1.45, color: c.inkMuted),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: c.surface,
    ),
    drawerTheme: DrawerThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: radius12, side: BorderSide(color: c.line)),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: c.inkMuted,
      textColor: c.ink,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      minLeadingWidth: 24,
      titleTextStyle: TextStyle(fontFamily: 'Roboto', fontSize: 15, fontWeight: FontWeight.w500, color: c.ink),
      subtitleTextStyle: TextStyle(fontFamily: 'Roboto', fontSize: 12, color: c.inkMuted),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: false,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
      border: OutlineInputBorder(borderRadius: radius12, borderSide: BorderSide(color: c.line)),
      enabledBorder: OutlineInputBorder(borderRadius: radius12, borderSide: BorderSide(color: c.line)),
      focusedBorder: OutlineInputBorder(borderRadius: radius12, borderSide: BorderSide(color: scheme.primary, width: 1.6)),
      labelStyle: TextStyle(color: c.inkMuted),
      hintStyle: TextStyle(color: c.inkFaint),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.brand,
        foregroundColor: Colors.white,
        minimumSize: const Size(64, 44),
        shape: RoundedRectangleBorder(borderRadius: radius12),
        textStyle: const TextStyle(fontFamily: 'Roboto', fontSize: 14.5, fontWeight: FontWeight.w600),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        elevation: 0,
        backgroundColor: c.brand,
        foregroundColor: Colors.white,
        minimumSize: const Size(64, 44),
        shape: RoundedRectangleBorder(borderRadius: radius12),
        textStyle: const TextStyle(fontFamily: 'Roboto', fontSize: 14.5, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.ink,
        side: BorderSide(color: c.line),
        minimumSize: const Size(64, 44),
        shape: RoundedRectangleBorder(borderRadius: radius12),
        textStyle: const TextStyle(fontFamily: 'Roboto', fontSize: 14, fontWeight: FontWeight.w500),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: dark ? c.brandText : kBrandPrimary,
        shape: RoundedRectangleBorder(borderRadius: radius12),
        textStyle: const TextStyle(fontFamily: 'Roboto', fontSize: 14.5, fontWeight: FontWeight.w600),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: dark ? c.brand : const Color(0xFFDDE5F2),
      height: 66,
      labelTextStyle: WidgetStatePropertyAll(
        TextStyle(fontFamily: 'Roboto', fontSize: 12.5, fontWeight: FontWeight.w600, color: c.inkMuted),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? (dark ? Colors.white : kBrandPrimary) : c.inkMuted,
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF2B3548) : const Color(0xFF151C2A),
      contentTextStyle: const TextStyle(fontFamily: 'Roboto', fontSize: 14, color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: radius12),
    ),
  );
}

class BachemFachplanerApp extends StatelessWidget {
  const BachemFachplanerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appSettings,
      builder: (context, _) {
        return MaterialApp(
          title: 'Fahrplanorganizer',
          debugShowCheckedModeBanner: false,
          themeMode: appSettings.themeMode,
          theme: buildFpTheme(Brightness.light),
          darkTheme: buildFpTheme(Brightness.dark),
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(appSettings.zoom)),
              child: child!,
            );
          },
          home: const RootGate(),
        );
      },
    );
  }
}

/// -------------------- ROOT / LOGIN-GATE --------------------

class RootGate extends StatefulWidget {
  const RootGate({super.key});
  @override
  State<RootGate> createState() => _RootGateState();
}

class _RootGateState extends State<RootGate> {
  String? _accountEmail;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadAccount();
  }

  Future<void> _loadAccount() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _accountEmail = prefs.getString('account_email');
      _loading = false;
    });
  }

  void _onSignedIn(String email) {
    setState(() => _accountEmail = email);
  }

  void _onSignOut() {
    setState(() => _accountEmail = null);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_accountEmail == null) {
      return kIsWeb ? WebNameLoginScreen(onSignedIn: _onSignedIn) : LoginScreen(onSignedIn: _onSignedIn);
    }
    return HomeScreen(accountEmail: _accountEmail!, onSignOut: _onSignOut);
  }
}

/// -------------------- LOGIN --------------------

class LoginScreen extends StatefulWidget {
  final void Function(String email) onSignedIn;
  const LoginScreen({super.key, required this.onSignedIn});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  bool _signingIn = false;
  String? _error;

  Future<void> _signIn() async {
    setState(() {
      _signingIn = true;
      _error = null;
    });
    try {
      final googleSignIn = GoogleSignIn.instance;
      await googleSignIn.initialize(serverClientId: kGoogleServerClientId);
      final account = await googleSignIn.authenticate();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('account_email', account.email);
      if (!mounted) return;
      setState(() => _signingIn = false);
      widget.onSignedIn(account.email);
    } on GoogleSignInException catch (e) {
      setState(() {
        _signingIn = false;
        _error = e.code == GoogleSignInExceptionCode.canceled
            ? tr('login_cancelled')
            : tr('login_failed', {'error': '${e.description ?? e.code}'});
      });
    } catch (e) {
      setState(() {
        _signingIn = false;
        _error = tr('login_failed', {'error': '$e'});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBrandPrimary,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Center(child: BrandLogo(height: 44)),
              const SizedBox(height: 28),
              Text(
                tr('app_title'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                tr('login_subtitle'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFD3DDEE), fontSize: 13),
              ),
              const SizedBox(height: 40),
              ElevatedButton.icon(
                onPressed: _signingIn ? null : _signIn,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF182226),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                icon: _signingIn
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.g_mobiledata, size: 26),
                label: Text(_signingIn ? tr('login_button_loading') : tr('login_button')),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFF0A366), fontSize: 12)),
              ],
              const SizedBox(height: 14),
              Text(
                tr('login_footer'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFA9B8D2), fontSize: 11.5, height: 1.4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// -------------------- LOGIN (iPhone-Web-App) --------------------
///
/// In der Web-App gibt es keine Google-Anmeldung (auf dem iPhone als
/// Homescreen-App unzuverlässig). Stattdessen wird beim ersten Start nur der
/// Fahrername abgefragt. Für die Nutzerzählung dient eine zufällige, auf dem
/// Gerät gespeicherte ID anstelle der Google-E-Mail.
class WebNameLoginScreen extends StatefulWidget {
  final void Function(String email) onSignedIn;
  const WebNameLoginScreen({super.key, required this.onSignedIn});

  @override
  State<WebNameLoginScreen> createState() => _WebNameLoginScreenState();
}

class _WebNameLoginScreenState extends State<WebNameLoginScreen> {
  late final TextEditingController _controller = TextEditingController(text: appSettings.driverName);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Bitte gib deinen Namen ein.');
      return;
    }
    await appSettings.setDriverName(name);
    final prefs = await SharedPreferences.getInstance();
    var deviceId = prefs.getString('web_device_id');
    if (deviceId == null) {
      deviceId = 'web-${DateTime.now().microsecondsSinceEpoch}-${name.hashCode.abs()}';
      await prefs.setString('web_device_id', deviceId);
    }
    await prefs.setString('account_email', deviceId);
    if (!mounted) return;
    widget.onSignedIn(deviceId);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBrandPrimary,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: BrandLogo(height: 44)),
                const SizedBox(height: 28),
                Text(
                  tr('app_title'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Gib deinen Namen ein, um zu starten.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFFD3DDEE), fontSize: 13),
                ),
                const SizedBox(height: 32),
                TextField(
                  controller: _controller,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _start(),
                  style: const TextStyle(color: Color(0xFF182226)),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white,
                    hintText: 'Fahrername',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(height: 14),
                ElevatedButton(
                  onPressed: _start,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFC9622A),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Los geht\'s', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFF0A366), fontSize: 12)),
                ],
                const SizedBox(height: 18),
                const Text(
                  'Tipp: In Safari unten auf „Teilen“ und dann auf „Zum Home-Bildschirm“ tippen – dann startet der Fahrplanorganizer wie eine normale App.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFFA9B8D2), fontSize: 11.5, height: 1.4),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// -------------------- DATENMODELL (lokal, persistiert) --------------------

class Stop {
  String time;
  String name;
  String address;
  /// false = Station ist deaktiviert (z. B. Schüler krank) — zählt nicht zur
  /// Route bei "Mit Google Maps synchronisieren", bleibt aber in der Liste
  /// erhalten, damit sie am nächsten Tag einfach wieder aktiviert werden kann.
  bool active;
  /// true = diese Station ist die Schule selbst, kein Schüler — wird in der
  /// Schüler-Übersicht (Burger-Menü) nicht aufgeführt.
  bool isSchool;
  Stop({
    required this.time,
    required this.name,
    required this.address,
    this.active = true,
    this.isSchool = false,
  });

  Map<String, dynamic> toJson() =>
      {'time': time, 'name': name, 'address': address, 'active': active, 'isSchool': isSchool};
  factory Stop.fromJson(Map<String, dynamic> j) => Stop(
        time: j['time'] ?? '',
        name: j['name'] ?? '',
        address: j['address'] ?? '',
        active: j['active'] as bool? ?? true,
        isSchool: j['isSchool'] as bool? ?? false,
      );
}

class TourAttachment {
  final String fileName;
  final String sizeLabel;
  final String localPath;
  /// Bildpfad für die Vorschau: bei Fotos identisch mit localPath, bei PDFs
  /// ein separat erzeugtes Miniaturbild der ersten Seite. Null, falls die
  /// Vorschau (noch) nicht erzeugt werden konnte.
  final String? thumbnailPath;
  TourAttachment({
    required this.fileName,
    required this.sizeLabel,
    required this.localPath,
    this.thumbnailPath,
  });

  Map<String, dynamic> toJson() => {
        'fileName': fileName,
        'sizeLabel': sizeLabel,
        'localPath': localPath,
        'thumbnailPath': thumbnailPath,
      };
  factory TourAttachment.fromJson(Map<String, dynamic> j) => TourAttachment(
        fileName: j['fileName'] ?? '',
        sizeLabel: j['sizeLabel'] ?? '',
        localPath: j['localPath'] ?? '',
        thumbnailPath: j['thumbnailPath'] as String?,
      );
}

/// Wochentag-Kürzel in fester Reihenfolge, wie im Tourenplan üblich (Mo–Fr).
const List<String> kWeekdayLabels = ['Mo', 'Di', 'Mi', 'Do', 'Fr'];

class Tour {
  final String id;
  String regionCode;
  String validFrom;
  /// Stationen für den Hinweg (Zuhause -> Schule).
  List<Stop> stops;
  /// Stationen für den Rückweg (Schule -> Zuhause). Nur befüllt, wenn das
  /// Tourenplan-PDF sowohl "Ankunft Schule" als auch "Schulende" mit
  /// Uhrzeit enthält, also beide Richtungen abdeckt.
  List<Stop> stopsReturn;
  /// true = gerade wird der Rückweg angezeigt/bearbeitet/synchronisiert.
  bool showReturnRoute;
  List<TourAttachment> attachments;
  /// Indizes in kWeekdayLabels (0=Mo … 4=Fr), an denen die Tour fährt.
  Set<int> weekdays;
  Tour({
    required this.id,
    required this.regionCode,
    required this.validFrom,
    required this.stops,
    required this.attachments,
    List<Stop>? stopsReturn,
    this.showReturnRoute = false,
    Set<int>? weekdays,
  })  : stopsReturn = stopsReturn ?? [],
        weekdays = weekdays ?? {};

  /// Die gerade aktive Stationsliste (Hin- oder Rückweg, je nach Auswahl).
  List<Stop> get activeStops => showReturnRoute ? stopsReturn : stops;

  Map<String, dynamic> toJson() => {
        'id': id,
        'regionCode': regionCode,
        'validFrom': validFrom,
        'stops': stops.map((s) => s.toJson()).toList(),
        'stopsReturn': stopsReturn.map((s) => s.toJson()).toList(),
        'showReturnRoute': showReturnRoute,
        'attachments': attachments.map((a) => a.toJson()).toList(),
        'weekdays': weekdays.toList(),
      };

  factory Tour.fromJson(Map<String, dynamic> j) => Tour(
        id: j['id'] ?? DateTime.now().microsecondsSinceEpoch.toString(),
        regionCode: j['regionCode'] ?? '',
        validFrom: j['validFrom'] ?? '',
        stops: (j['stops'] as List? ?? []).map((s) => Stop.fromJson(s)).toList(),
        stopsReturn: (j['stopsReturn'] as List? ?? []).map((s) => Stop.fromJson(s)).toList(),
        showReturnRoute: j['showReturnRoute'] as bool? ?? false,
        attachments: (j['attachments'] as List? ?? []).map((a) => TourAttachment.fromJson(a)).toList(),
        weekdays: (j['weekdays'] as List? ?? []).map((e) => e as int).toSet(),
      );
}

class TourStore {
  static const _key = 'tours_v1';

  static Future<List<Tour>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return _defaultTours();
    try {
      final list = jsonDecode(raw) as List;
      return list.map((e) => Tour.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return _defaultTours();
    }
  }

  static Future<void> save(List<Tour> tours) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(tours.map((t) => t.toJson()).toList()));
    final allStops = <Stop>[];
    for (final t in tours) {
      allStops.addAll(t.stops);
      allStops.addAll(t.stopsReturn);
    }
    await StudentHistory.recordAll(allStops);
  }

  static List<Tour> _defaultTours() => [
        Tour(
          id: 'bzl03',
          regionCode: 'BZL 03',
          validFrom: '02.09.2026',
          stops: [
            Stop(time: '15:45', name: 'Schüler 1 · Fahrt 1', address: 'Loheide, 33609 Bielefeld'),
            Stop(time: '15:56', name: 'Schüler 2 · Fahrt 2', address: 'Grundstraße, 33729 Bielefeld'),
            Stop(time: '16:26', name: 'Schüler 3 · Fahrt 3 (nur Mo)', address: 'Lübbecker Straße, 32584 Löhne'),
          ],
          attachments: [],
        ),
      ];
}

/// Ein einzelner jemals in einer Tour gesehener Schüler-Eintrag (Name +
/// Adresse), unabhängig davon, ob die zugehörige Tour/Station inzwischen
/// gelöscht wurde. Dient nur der Übersicht im Burger-Menü.
class StudentEntry {
  final String name;
  final String address;
  StudentEntry({required this.name, required this.address});

  Map<String, dynamic> toJson() => {'name': name, 'address': address};
  factory StudentEntry.fromJson(Map<String, dynamic> j) =>
      StudentEntry(name: j['name'] ?? '', address: j['address'] ?? '');

  /// Zwei Einträge gelten als derselbe Person, wenn Name UND Adresse
  /// übereinstimmen (Groß-/Kleinschreibung und Leerzeichen egal).
  String get _dedupeKey => '${name.trim().toLowerCase()}|${address.trim().toLowerCase()}';
}

/// Historie aller jemals über Touren (PDF-Import oder manuell) erfassten
/// Schüler. Wird automatisch bei jedem [TourStore.save] aktualisiert und
/// bleibt auch nach Löschen einer Tour oder einzelner Stationen erhalten,
/// damit die "Übersicht" im Burger-Menü einen vollständigen Verlauf zeigt.
class StudentHistory {
  static const _key = 'student_history_v1';

  static Future<List<StudentEntry>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List;
      return list.map((e) => StudentEntry.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _saveAll(List<StudentEntry> entries) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(entries.map((e) => e.toJson()).toList()));
  }

  /// Nimmt jede Station mit ausgefülltem Namen in die Historie auf, sofern
  /// noch nicht vorhanden (Name+Adresse-Duplikate werden übersprungen).
  static Future<void> recordAll(List<Stop> stops) async {
    final existing = await load();
    final seen = existing.map((e) => e._dedupeKey).toSet();
    var changed = false;
    for (final s in stops) {
      if (s.name.trim().isEmpty) continue;
      if (s.isSchool) continue;
      if (s.name.trim().toLowerCase() == 'meine adresse') continue;
      final entry = StudentEntry(name: s.name, address: s.address);
      if (seen.add(entry._dedupeKey)) {
        existing.add(entry);
        changed = true;
      }
    }
    if (changed) await _saveAll(existing);
  }

  /// Entfernt genau die übergebenen Einträge (per Name+Adresse identifiziert,
  /// nicht per Index — die Übersicht zeigt die Liste sortiert an, während
  /// [load] die Speicherreihenfolge liefert, daher wären Indizes hier nicht
  /// zuverlässig).
  static Future<void> remove(List<StudentEntry> toRemove) async {
    final existing = await load();
    final keys = toRemove.map((e) => e._dedupeKey).toSet();
    existing.removeWhere((e) => keys.contains(e._dedupeKey));
    await _saveAll(existing);
  }

  static Future<void> clear() async {
    await _saveAll([]);
  }
}

/// -------------------- PDF-AUTO-AUSFÜLLEN --------------------

class PdfExtraction {
  final String? regionCode;
  final String? validFrom;
  final List<Stop> stops;
  /// true = Rückfahrt (Schüler werden von der Schule abgeholt und heimgebracht),
  /// false = Hinfahrt (Schüler werden zuhause abgeholt und zur Schule gebracht).
  final bool isRueckfahrt;
  /// Nur befüllt, wenn im PDF sowohl "Ankunft Schule" als auch "Schulende"
  /// mit Uhrzeit eingetragen sind (Formular deckt beide Richtungen ab):
  /// die jeweils andere Richtung zu [stops]/[isRueckfahrt], damit in der App
  /// zwischen Hinweg und Rückweg gewählt werden kann.
  final List<Stop>? stopsOtherDirection;
  PdfExtraction({
    this.regionCode,
    this.validFrom,
    required this.stops,
    required this.isRueckfahrt,
    this.stopsOtherDirection,
  });
}

/// Liest einen Tourenplan-PDF-Text (Format "Region/Linien-Nr.", "gültig ab",
/// nummerierte Zeilen mit Zeit/Name/Anschrift) und extrahiert die Felder
/// heuristisch. Funktioniert am zuverlässigsten mit dem Auto-Bachem-eigenen
/// Formular; abweichende Layouts liefern ggf. nur Teilergebnisse — die
/// Stationen bleiben danach normal editierbar.
/// Liest den PDF-Text nach Position auf der Seite (oben nach unten, links
/// nach rechts) statt in der internen Speicherreihenfolge der Datei — bei
/// Formularen mit Tabellen liefert das eine viel zuverlässigere, der
/// visuellen Anordnung entsprechende Zeilenfolge.
const List<String> kImageExtensions = ['.jpg', '.jpeg', '.png'];

/// Erzeugt ein Vorschaubild für einen Anhang: bei Fotos ist das schlicht die
/// Datei selbst, bei PDFs wird die erste Seite als PNG gerendert und daneben
/// gespeichert. Gibt null zurück, wenn keine Vorschau möglich ist.
Future<String?> generateAttachmentThumbnail(String sourcePath, String fileName) async {
  final lower = fileName.toLowerCase();
  if (kImageExtensions.any((ext) => lower.endsWith(ext))) {
    return sourcePath;
  }
  if (!lower.endsWith('.pdf')) return null;

  try {
    final bytes = await readStoredFile(sourcePath);
    if (bytes == null) return null;
    final doc = await pdfx.PdfDocument.openData(bytes);
    final page = await doc.getPage(1);
    final rendered = await page.render(
      width: page.width * 1.5,
      height: page.height * 1.5,
      format: pdfx.PdfPageImageFormat.png,
    );
    await page.close();
    await doc.close();
    if (rendered == null) return null;

    return await storeThumbnail(sourcePath, rendered.bytes);
  } catch (e, st) {
    // ignore: avoid_print
    print('THUMB ERROR: $e\n$st');
    return null;
  }
}

String extractPdfTextByPosition(PdfDocument document) {
  final buffer = StringBuffer();
  final extractor = PdfTextExtractor(document);
  for (var pageIndex = 0; pageIndex < document.pages.count; pageIndex++) {
    final textLines = extractor.extractTextLines(startPageIndex: pageIndex, endPageIndex: pageIndex);
    final sorted = [...textLines]..sort((a, b) {
        final topDiff = a.bounds.top - b.bounds.top;
        if (topDiff.abs() > 3) return topDiff < 0 ? -1 : 1;
        return a.bounds.left.compareTo(b.bounds.left);
      });
    for (final line in sorted) {
      buffer.writeln(line.text);
    }
  }
  return buffer.toString();
}

PdfExtraction extractTourFromPdfText(String text) {
  final lines = text.split(RegExp(r'[\r\n]+')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

  // -------- Region/Linien-Nr. --------
  String? regionCode;
  final regionMatch = RegExp(
    r'Region\s*/\s*Linien-Nr\.?\s*:?\s*([A-Za-zÄÖÜäöü]+)\s*0*([0-9]{1,3})',
  ).firstMatch(text);
  if (regionMatch != null) {
    regionCode = '${regionMatch.group(1)} ${regionMatch.group(2)!.padLeft(2, '0')}';
  }

  // -------- gültig ab --------
  // Auf dem Formular steht das Datum oft als eigene, freistehende Zeile
  // (nicht direkt hinter "gültig ab :"), daher zusätzlich als Fallback
  // die erste Zeile suchen, die nur aus einem Datum besteht.
  String? validFrom;
  final dateOnlyRe = RegExp(r'^\d{1,2}\.\d{1,2}\.\d{4}$');
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].toLowerCase().contains('gültig ab')) {
      final m = RegExp(r'\d{1,2}\.\d{1,2}\.\d{4}').firstMatch(
        lines[i] + (i + 1 < lines.length ? ' ${lines[i + 1]}' : ''),
      );
      if (m != null) {
        validFrom = m.group(0);
        break;
      }
    }
  }
  if (validFrom == null) {
    final standaloneDate = lines.firstWhere((l) => dateOnlyRe.hasMatch(l), orElse: () => '');
    if (standaloneDate.isNotEmpty) validFrom = standaloneDate;
  }

  // -------- Stationen --------
  // Zeilenformen, die im Formular vorkommen:
  //   "1. 15:45 SH"                      -> neue Station, Zeit auf derselben Zeile wie die Nummer
  //   "Riepe, Lina"                      -> Name allein auf einer Zeile
  //   "33609 Bielefeld, Loheide 14"      -> Adresse allein (gehört zum zuletzt gesehenen Namen)
  //   "Colosi, Alessia 33729 Bielefeld…" -> Name UND Adresse in einer Zeile, PLZ trennt beide
  // Zeilennummer und Uhrzeit stehen je nach Extraktionsart mal zusammen
  // ("1. 15:45 SH"), mal in getrennten Zellen ("1." / "15:45" / "SH").
  final rowStartRe = RegExp(r'^\d{1,2}\.(\s|$)');
  final timeInRowRe = RegExp(r'\d{1,2}:\d{2}');
  final timeOnlyRe = RegExp(r'^\d{1,2}:\d{2}$');
  // Eine "PLZ" muss von einer Großschreibung gefolgt (Ortsname) und darf
  // nicht Teil einer längeren Ziffernfolge sein (z.B. mitten in einer
  // Telefonnummer) — sonst hält die Erkennung z.B. "…90647 (Vater)" aus
  // einer Telefonnummer fälschlich für eine Postleitzahl.
  final plzRe = RegExp(r'\d{5}\s+[A-ZÄÖÜ]');
  final nameOnlyRe = RegExp(
    r'^[A-ZÄÖÜ][\wÄÖÜäöüß\-]*(?:\s+[A-ZÄÖÜ][\wÄÖÜäöüß\-]*)*,\s*[A-ZÄÖÜ][\wÄÖÜäöüß\-]*(?:\s+[A-ZÄÖÜ][\wÄÖÜäöüß\-]*)*$',
  );

  Match? findPlz(String line) {
    for (final m in plzRe.allMatches(line)) {
      final prevChar = m.start > 0 ? line[m.start - 1] : '';
      if (prevChar == '/' || RegExp(r'\d').hasMatch(prevChar)) continue;
      return m;
    }
    return null;
  }

  // Zeit-Zeilen ("1. 15:45 SH") stehen je nach Tabellenlayout mal vor, mal
  // nach dem zugehörigen Namen/Adresse in der extrahierten Reihenfolge.
  // Deshalb werden Zeiten und Stationen zunächst getrennt mit ihrer
  // Zeilenposition gesammelt und danach nach Nähe zueinander zugeordnet,
  // statt strikt sequenziell "der letzten gesehenen Zeit".
  final timeEvents = <int, String>{};
  final rawStops = <(int lineIndex, String name, String address)>[];
  String? pendingName;

  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];

    if (rowStartRe.hasMatch(l)) {
      final t = timeInRowRe.firstMatch(l);
      if (t != null) timeEvents[i] = t.group(0)!;
      continue;
    }
    if (timeOnlyRe.hasMatch(l)) {
      timeEvents[i] = l;
      continue;
    }

    final plzMatch = findPlz(l);
    if (plzMatch != null) {
      final before = l
          .substring(0, plzMatch.start)
          .trim()
          .replaceFirst(RegExp(r'^\d{1,3}\.?\s+'), '')
          .replaceAll(RegExp(r',$'), '');
      final address = l.substring(plzMatch.start).trim();
      final name = nameOnlyRe.hasMatch(before) ? before : pendingName;
      if (name != null && address.isNotEmpty) {
        rawStops.add((i, name, address));
        pendingName = null;
      }
      continue;
    }

    final withoutRowNumber = l.replaceFirst(RegExp(r'^\d{1,3}\.?\s+'), '');
    if (nameOnlyRe.hasMatch(withoutRowNumber) && !l.toLowerCase().contains('vorname')) {
      pendingName = withoutRowNumber;
    }
  }

  final usedTimeLines = <int>{};
  final stops = <Stop>[];
  for (final (lineIndex, name, address) in rawStops) {
    String time = '';
    int? bestLine;
    var bestDistance = 1 << 30;
    for (final entry in timeEvents.entries) {
      if (usedTimeLines.contains(entry.key)) continue;
      final distance = (entry.key - lineIndex).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        bestLine = entry.key;
        time = entry.value;
      }
    }
    // Eine Zeit gehört nur dann zu dieser Station, wenn sie in der Nähe
    // steht (nicht irgendwo ganz woanders im Dokument).
    if (bestLine != null && bestDistance <= 6) {
      usedTimeLines.add(bestLine);
    } else {
      time = '';
    }
    stops.add(Stop(time: time, name: name, address: address));
  }

  // -------- Fahrtrichtung (Hinfahrt / Rückfahrt) --------
  // "Rückfahrt" = Schüler werden von der Schule abgeholt und heimgebracht
  // (Schule ist die erste Station), "Hinfahrt" = Schüler werden zuhause
  // abgeholt und zur Schule gebracht (Schule ist die letzte Station).
  // WICHTIG: Die Beschriftungen "Ankunft Schule" und "Schulende" stehen als
  // feste Feldnamen auf JEDEM Formular, unabhängig von der Richtung — ein
  // reiner Textvergleich auf "schulende" liefert deshalb immer dasselbe
  // Ergebnis. Verlässlicher sind die tatsächlichen Abhol-/Ankunftszeiten der
  // Schüler: Vormittagszeiten deuten auf eine Hinfahrt (zur Schule), Zeiten
  // ab Mittag auf eine Rückfahrt (von der Schule) hin. Nur wenn dafür keine
  // Uhrzeiten vorliegen, wird ersatzweise geprüft, ob nach "Ankunft Schule :"
  // bzw. "Schulende :" tatsächlich eine Uhrzeit eingetragen ist (statt das
  // Feld nur leer als Beschriftung zu enthalten).
  final lowerText = text.toLowerCase();
  bool hasTimeAfter(String label) {
    // Fenster nach dem Label nehmen statt "bis zum nächsten Doppelpunkt" —
    // eine Uhrzeit wie "07:45" enthält selbst einen Doppelpunkt und würde
    // die Erfassung sonst genau davor abschneiden.
    final m = RegExp('$label\\s*:\\s*', caseSensitive: false).firstMatch(lowerText);
    if (m == null) return false;
    final windowEnd = (m.end + 30).clamp(0, lowerText.length);
    return RegExp(r'\d{1,2}:\d{2}').hasMatch(lowerText.substring(m.end, windowEnd));
  }

  final ankunftHasTime = hasTimeAfter('ankunft schule');
  final schulendeHasTime = hasTimeAfter('schulende');
  // Beide Felder ausgefüllt = das Formular deckt Hin- UND Rückweg ab (z. B.
  // "Ankunft Schule : mo-fr 07:45 Uhr" und "Schulende : mo-fr 13:10 Uhr").
  final coversBothDirections = ankunftHasTime && schulendeHasTime;

  final hours = stops
      .map((s) => s.time)
      .where((t) => t.contains(':'))
      .map((t) => int.tryParse(t.split(':').first) ?? 0)
      .toList();
  bool isRueckfahrt;
  if (hours.isNotEmpty) {
    isRueckfahrt = (hours.reduce((a, b) => a + b) / hours.length) >= 12;
  } else {
    isRueckfahrt = schulendeHasTime && !ankunftHasTime;
  }

  // -------- Schule --------
  // Die Schule steht im Kopf des Formulars, vor "Unternehmer :" — z.B.
  //   LWL Förderschule, Förderschwerpunkt Sehen und Sprache
  //   Bökenkampstr. 14/15, 33613 Bielefeld (Schulhof - ...)
  // Schulnamen enthalten oft Kleinbuchstaben-Wörter wie "und"/"für", die
  // nameOnlyRe (das strikt für "Nachname, Vorname" gedacht ist) nicht
  // erfüllen — deshalb wird die Schule separat anhand ihrer Position vor
  // "Unternehmer :" erkannt, statt über das Namensmuster. Je nach
  // Fahrtrichtung steht sie als erste (Rückfahrt) oder letzte (Hinfahrt)
  // Station in der Liste.
  List<Stop>? otherDirectionStops;
  final unternehmerIndex = lines.indexWhere((l) => l.toLowerCase().startsWith('unternehmer'));
  if (unternehmerIndex > 0) {
    for (var i = 1; i < unternehmerIndex; i++) {
      final plzMatch = findPlz(lines[i]);
      if (plzMatch == null) continue;
      // Anders als bei den Schülern ("PLZ Ort, Straße") steht die Adresse der
      // Schule meist als "Straße, PLZ Ort" — deshalb hier die ganze Zeile
      // verwenden statt nur den Teil ab der PLZ.
      var schoolAddress = lines[i].trim();
      final parenIdx = schoolAddress.indexOf('(');
      if (parenIdx > 0) schoolAddress = schoolAddress.substring(0, parenIdx).trim();
      schoolAddress = schoolAddress.replaceAll(RegExp(r',\s*$'), '');
      // Manche Formulare weisen direkt darauf hin, dass die offizielle
      // Schuladresse fürs Navi ungeeignet ist (z. B. führt sie auf einen
      // Schulhof ohne Ein-/Ausstieg) und nennen stattdessen eine separate
      // Anfahrtsadresse — z. B. "Anfahrt über Bremerstraße, Einfahrt
      // zwischen Hausnr. 36 + 38 (für Navieingabe beachten !)". Falls
      // vorhanden, wird diese statt der offiziellen Adresse verwendet.
      final navMatch = RegExp(
        r'Anfahrt über\s+([^,]+),.*?Hausnr\.?\s*(\d+(?:\s*\+\s*\d+)*)',
        caseSensitive: false,
      ).firstMatch(text);
      if (navMatch != null) {
        var cityPart = lines[i].substring(plzMatch.start).trim();
        final cityParenIdx = cityPart.indexOf('(');
        if (cityParenIdx > 0) cityPart = cityPart.substring(0, cityParenIdx).trim();
        final street = navMatch.group(1)!.trim();
        final houseNr = navMatch.group(2)!.trim();
        schoolAddress = '$street $houseNr, $cityPart';
      }
      final schoolName = lines[i - 1].trim();
      if (schoolName.isNotEmpty && schoolAddress.isNotEmpty) {
        final schoolStop = Stop(time: '', name: schoolName, address: schoolAddress, isSchool: true);
        if (isRueckfahrt) {
          stops.insert(0, schoolStop);
        } else {
          stops.add(schoolStop);
        }
        if (coversBothDirections) {
          // Für die jeweils andere Richtung liegen keine separaten Zeiten pro
          // Schüler vor (das Formular nennt nur eine gemeinsame Ankunfts-/
          // Schulende-Zeit) — deshalb wird die Reihenfolge der Schüler
          // umgekehrt, die Schule ans jeweils andere Ende gesetzt und die
          // (sonst irreführenden) Einzeluhrzeiten der anderen Richtung
          // geleert.
          final otherStudents = stops
              .where((s) => s != schoolStop)
              .map((s) => Stop(time: '', name: s.name, address: s.address))
              .toList()
              .reversed
              .toList();
          final otherStop = Stop(time: '', name: schoolName, address: schoolAddress, isSchool: true);
          otherDirectionStops = isRueckfahrt ? [...otherStudents, otherStop] : [otherStop, ...otherStudents];
        }
      }
      break;
    }
  }

  return PdfExtraction(
    regionCode: regionCode,
    validFrom: validFrom,
    stops: stops,
    isRueckfahrt: isRueckfahrt,
    stopsOtherDirection: otherDirectionStops,
  );
}

/// -------------------- HOME / TOUREN --------------------

/// -------------------- COCKPIT (Startseite "Heute") --------------------

/// "06:50" → 410 (Minuten seit Mitternacht), sonst null.
int? _parseHm(String text) {
  final m = RegExp(r'^\s*(\d{1,2})[:.](\d{2})').firstMatch(text);
  if (m == null) return null;
  final h = int.parse(m.group(1)!);
  final min = int.parse(m.group(2)!);
  if (h > 23 || min > 59) return null;
  return h * 60 + min;
}

String _formatHm(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

/// Die nächste anstehende Fahrt über alle Touren hinweg.
class _NextRun {
  final Tour tour;
  final bool returnRoute;
  final Stop stop;
  final int stopNumber; // 1-basiert, nur Fahrgäste gezählt
  final int stopTotal;
  final int dayOffset; // 0 = heute, 1 = morgen, ...
  final int minutes;
  const _NextRun({
    required this.tour,
    required this.returnRoute,
    required this.stop,
    required this.stopNumber,
    required this.stopTotal,
    required this.dayOffset,
    required this.minutes,
  });
}

/// Sucht die nächste Abfahrt: heute ab jetzt, sonst an den folgenden
/// Wochentagen. Touren ohne eingestellte Wochentage gelten für Mo–Fr.
_NextRun? _findNextRun(List<Tour> tours, DateTime now) {
  for (var offset = 0; offset < 8; offset++) {
    final day = DateTime(now.year, now.month, now.day).add(Duration(days: offset));
    final idx = day.weekday - 1; // 0 = Montag
    final fromMinute = offset == 0 ? now.hour * 60 + now.minute : 0;
    _NextRun? best;
    for (final t in tours) {
      final days = t.weekdays.isEmpty ? const {0, 1, 2, 3, 4} : t.weekdays.toSet();
      if (!days.contains(idx)) continue;
      for (final ret in const [false, true]) {
        final list = ret ? t.stopsReturn : t.stops;
        final riders = list.where((s) => s.active && !s.isSchool).toList();
        for (final s in list) {
          if (!s.active) continue;
          final m = _parseHm(s.time);
          if (m == null || m < fromMinute) continue;
          if (best == null || m < best.minutes) {
            final pos = riders.indexOf(s);
            best = _NextRun(
              tour: t,
              returnRoute: ret,
              stop: s,
              stopNumber: pos < 0 ? riders.length : pos + 1,
              stopTotal: riders.length,
              dayOffset: offset,
              minutes: m,
            );
          }
          break; // nur die erste noch anstehende Station dieser Richtung
        }
      }
    }
    if (best != null) return best;
  }
  return null;
}

String _greeting(DateTime now) {
  if (now.hour < 11) return tr('greeting_morning');
  if (now.hour < 18) return tr('greeting_day');
  return tr('greeting_evening');
}

/// Begrüßung oben in der Kopfzeile, aktualisiert sich selbst.
class _GreetingTitle extends StatefulWidget {
  const _GreetingTitle();
  @override
  State<_GreetingTitle> createState() => _GreetingTitleState();
}

class _GreetingTitleState extends State<_GreetingTitle> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appSettings,
      builder: (context, _) {
        final name = appSettings.driverName.trim().split(' ').first;
        final text = name.isEmpty ? _greeting(DateTime.now()) : '${_greeting(DateTime.now())}, $name';
        return Text(text, overflow: TextOverflow.ellipsis);
      },
    );
  }
}

/// Die große Karte "Heute": nächste Abfahrt, Fortschritt, Route starten.
class _TodayHero extends StatefulWidget {
  final List<Tour> tours;
  final void Function(_NextRun run) onStart;
  final void Function(Tour tour) onShow;
  const _TodayHero({required this.tours, required this.onStart, required this.onShow});

  @override
  State<_TodayHero> createState() => _TodayHeroState();
}

class _TodayHeroState extends State<_TodayHero> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fp = context.fp;
    final now = DateTime.now();
    final run = _findNextRun(widget.tours, now);
    if (run == null) return const SizedBox.shrink();

    final isToday = run.dayOffset == 0;
    final dayLabel = isToday
        ? tr('today')
        : run.dayOffset == 1
            ? tr('tomorrow')
            : weekdayFullName(now.add(Duration(days: run.dayOffset)).weekday - 1);
    final direction = run.returnRoute ? tr('direction_return') : tr('direction_outbound');
    final minutesLeft = run.minutes - (now.hour * 60 + now.minute);

    const onHero = Colors.white;
    const onHeroMuted = Color(0xFFC6D3EA);

    return Container(
      margin: const EdgeInsets.only(bottom: 22),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF22365A) : fp.brand,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Tag + Richtung, rechts die Liniennummer
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: isToday ? fp.accent : Colors.white.withAlpha(36),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    dayLabel,
                    style: const TextStyle(color: onHero, fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),
                Text(direction, style: const TextStyle(color: onHeroMuted, fontSize: 13.5, fontWeight: FontWeight.w500)),
                const Spacer(),
                Text(
                  run.tour.regionCode,
                  style: const TextStyle(
                    color: onHero,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Text(isToday ? tr('next_departure') : tr('next_tour'), style: const TextStyle(color: onHeroMuted, fontSize: 13)),
            const SizedBox(height: 2),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  _formatHm(run.minutes),
                  style: const TextStyle(
                    color: onHero,
                    fontSize: 46,
                    height: 1.05,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -1,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 12),
                if (isToday && minutesLeft <= 120)
                  Text(
                    minutesLeft <= 0 ? tr('now_label') : tr('in_minutes', {'min': '$minutesLeft'}),
                    style: const TextStyle(color: onHeroMuted, fontSize: 15, fontWeight: FontWeight.w500),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              run.stop.name,
              style: const TextStyle(color: onHero, fontSize: 17, fontWeight: FontWeight.w600, height: 1.3),
            ),
            if (run.stop.address.trim().isNotEmpty)
              Text(
                run.stop.address,
                style: const TextStyle(color: onHeroMuted, fontSize: 14, height: 1.35),
              ),
            if (run.stopTotal > 0) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: (run.stopNumber - 1) / run.stopTotal,
                        minHeight: 6,
                        backgroundColor: Colors.white.withAlpha(40),
                        valueColor: AlwaysStoppedAnimation(fp.accent),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    tr('stop_x_of_y', {'x': '${run.stopNumber}', 'y': '${run.stopTotal}'}),
                    style: const TextStyle(color: onHeroMuted, fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 18),
            ElevatedButton.icon(
              onPressed: () => widget.onStart(run),
              icon: const Icon(Icons.navigation_outlined, size: 22),
              label: Text(tr('start_route')),
              style: ElevatedButton.styleFrom(
                backgroundColor: fp.accent,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(54),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 6),
            Center(
              child: TextButton(
                onPressed: () => widget.onShow(run.tour),
                style: TextButton.styleFrom(foregroundColor: onHero),
                child: Text(tr('show_tour')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  final String accountEmail;
  final VoidCallback onSignOut;
  const HomeScreen({super.key, required this.accountEmail, required this.onSignOut});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// Zeigt Datum + Uhrzeit im Banner und aktualisiert sich selbstständig jede
/// Sekunde — eigener kleiner Timer statt in _HomeScreenState, damit nicht
/// jede Sekunde die komplette Tourenliste neu gebaut wird, nur um die Uhr
/// mitlaufen zu lassen.
class _LiveDateTimeHeader extends StatefulWidget {
  final Color? color;
  const _LiveDateTimeHeader({this.color});

  @override
  State<_LiveDateTimeHeader> createState() => _LiveDateTimeHeaderState();
}

class _LiveDateTimeHeaderState extends State<_LiveDateTimeHeader> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      currentDateHeader(),
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.normal, color: widget.color ?? const Color(0xFFD3DDEE), fontFeatures: const [FontFeature.tabularFigures()]),
    );
  }
}

class _HomeScreenState extends State<HomeScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final Map<String, GlobalKey<_TourCardState>> _cardKeys = {};
  List<Tour> _tours = [];
  bool _loading = true;
  Timer? _supportReplyTimer;
  bool _updateHintShown = false;
  String? _lastKnownMyAddress;

  @override
  void initState() {
    super.initState();
    _lastKnownMyAddress = appSettings.myAddress.trim();
    appSettings.addListener(_onAppSettingsChanged);
    _load();
    _initShareListener();
    WidgetsBinding.instance.addPostFrameCallback((_) => _showWhatsNewIfJustUpdated());
    // Einmalig beim App-Start automatisch auf ein Update prüfen (bereits in
    // main() angestoßen) und, falls eines verfügbar ist, sofort als Hinweis
    // anzeigen statt nur die Badge im Burger-Menü zu setzen.
    updateStatus.addListener(_onUpdateStatusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onUpdateStatusChanged());
    unawaited(supportReplyStatus.refresh());
    unawaited(_checkSupportRepliesAndNotify());
    // Prüft regelmäßig weiter, solange die App geöffnet ist, damit eine neue
    // Support-Antwort auch ohne Neustart der App als Badge im Burger-Menü
    // und als Hinweis erscheint (statt nur einmalig beim Start).
    _supportReplyTimer = Timer.periodic(const Duration(seconds: 45), (_) => _checkSupportRepliesAndNotify());
    unawaited(_recordUsage());
    unawaited(_maybeShowSettingsReminder());
  }

  @override
  void dispose() {
    updateStatus.removeListener(_onUpdateStatusChanged);
    appSettings.removeListener(_onAppSettingsChanged);
    _supportReplyTimer?.cancel();
    disposeShareListener();
    super.dispose();
  }

  /// Übernimmt eine neu eingetragene oder geänderte "Meine Adresse" sofort in
  /// bereits vorhandene Touren, statt nur beim nächsten App-Start (oder erst,
  /// wenn die Tour erneut per PDF eingelesen wird).
  void _onAppSettingsChanged() {
    final addr = appSettings.myAddress.trim();
    if (addr == _lastKnownMyAddress) return;
    _lastKnownMyAddress = addr;
    if (addr.isEmpty || _loading) return;
    _backfillMyAddressAtEnd(_tours);
  }

  void _onUpdateStatusChanged() {
    if (!mounted || _updateHintShown) return;
    if (updateStatus.hasUpdate != true) return;
    _updateHintShown = true;
    _showUpdateDialog();
  }

  /// Großer, blockierender Hinweis statt einer schnell übersehenen SnackBar
  /// — ein neues Update soll direkt beim Start klar auffallen.
  void _showUpdateDialog() {
    final version = updateStatus.latestVersion ?? '';
    final notes = updateStatus.notes?.trim();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.system_update_alt, size: 40, color: Color(0xFFC9622A)),
        title: Text(
          tr('update_dialog_title'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              tr('update_dialog_message', {'version': version}),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 15),
            ),
            if (notes != null && notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(notes, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: Colors.grey)),
            ],
          ],
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('update_dialog_later'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFC9622A), minimumSize: const Size(140, 44)),
            onPressed: () {
              Navigator.pop(ctx);
              showModalBottomSheet(
                context: context,
                isScrollControlled: true,
                shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
                builder: (_) => const UpdatesSheet(),
              );
            },
            child: Text(tr('update_dialog_install')),
          ),
        ],
      ),
    );
  }

  /// Erinnert (höchstens einmal im Monat) daran, Fahrername und "Meine
  /// Adresse" in den Einstellungen einzutragen, falls beide noch leer sind —
  /// im selben auffälligen Stil wie der Update-Hinweis, damit es nicht
  /// übersehen wird. Wartet kurz, damit sich der Update-Hinweis (falls
  /// vorhanden) nicht mit diesem Dialog überschneidet.
  Future<void> _maybeShowSettingsReminder() async {
    await Future.delayed(const Duration(milliseconds: 1500));
    if (!mounted || _updateHintShown) return;
    final show = await shouldShowSettingsReminder();
    if (!show || !mounted || _updateHintShown) return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.info_outline, size: 40, color: Color(0xFFC9622A)),
        title: Text(
          tr('settings_reminder_title'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
        ),
        content: Text(
          tr('settings_reminder_message'),
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 15),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('update_dialog_later'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFC9622A), minimumSize: const Size(140, 44)),
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
            },
            child: Text(tr('settings_reminder_action')),
          ),
        ],
      ),
    );
  }

  Future<void> _checkSupportRepliesAndNotify() async {
    final foundReply = await checkSupportReplies();
    final foundBroadcast = await checkBroadcastMessages();
    if ((!foundReply && !foundBroadcast) || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(tr(foundReply ? 'support_reply_arrived_hint' : 'support_broadcast_arrived_hint')),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: tr('show'),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SupportReplyScreen())),
        ),
      ),
    );
  }

  Future<void> _recordUsage() async {
    final info = await PackageInfo.fromPlatform();
    await recordAppUsage(accountEmail: widget.accountEmail, appVersion: info.version);
  }

  /// Zeigt einmalig nach einem Update, was sich seit der zuletzt genutzten
  /// Version geändert hat — vergleicht die installierte Version mit der beim
  /// letzten Start gemerkten und holt die Release-Notes der dazwischen
  /// liegenden Versionen von GitHub.
  Future<void> _showWhatsNewIfJustUpdated() async {
    final info = await PackageInfo.fromPlatform();
    final prefs = await SharedPreferences.getInstance();
    final lastSeen = prefs.getString('last_seen_version');
    if (lastSeen == null || lastSeen == info.version) {
      await prefs.setString('last_seen_version', info.version);
      return;
    }

    List<String> changes = [];
    try {
      final response = await http
          .get(
            Uri.parse('https://api.github.com/repos/benjaminstockey-a11y/fahrplanorganizer-info/releases'),
            headers: {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final list = jsonDecode(response.body) as List;
        for (final e in list) {
          final map = e as Map<String, dynamic>;
          // Als Prerelease markierte Versionen sind interne/administrative
          // Änderungen ohne Nutzerrelevanz — bleiben sowohl hier als auch im
          // Verlauf verborgen.
          if (map['prerelease'] == true) continue;
          final tag = (map['tag_name'] as String? ?? '').replaceFirst(RegExp(r'^v'), '');
          if (tag.isEmpty) continue;
          if (compareVersions(tag, lastSeen) > 0 && compareVersions(tag, info.version) <= 0) {
            final body = (map['body'] as String? ?? '').trim();
            changes.add('Version $tag\n${body.isEmpty ? '—' : body}');
          }
        }
      }
    } catch (_) {
      // Kein Netz — dann eben ohne Details, aber die neue Version trotzdem merken.
    }

    await prefs.setString('last_seen_version', info.version);
    if (!mounted || changes.isEmpty) return;

    // Älteste zuerst, damit die Reihenfolge dem tatsächlichen Verlauf entspricht.
    changes = changes.reversed.toList();
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(tr('update_installed_title', {'version': info.version})),
        content: SingleChildScrollView(
          child: Text(changes.join('\n\n')),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('ok')))],
      ),
    );
  }

  /// Nimmt PDFs entgegen, die von außen an die App übergeben werden — z. B.
  /// über "Öffnen mit" oder "Teilen" bei einem PDF-Anhang in WhatsApp. Legt
  /// für jede übergebene PDF automatisch eine neue Tour an, genau wie beim
  /// "+"-Button.
  void _initShareListener() {
    initShareListener(_handleSharedFiles);
  }

  Future<void> _handleSharedFiles(List<(String path, String name)> files) async {
    for (final (path, fileName) in files) {
      if (!path.toLowerCase().endsWith('.pdf')) continue;
      await _createTourFromPickedFile(fileName: fileName, sourcePath: path);
    }
  }

  Future<void> _load() async {
    final tours = await TourStore.load();
    setState(() {
      _tours = tours;
      _loading = false;
    });
    unawaited(_backfillMissingThumbnails(tours));
    unawaited(_backfillReturnRoutes(tours));
    _backfillMyAddressAtEnd(tours);
    unawaited(_backfillStopAddresses(tours));
    unawaited(_backfillStudentHistory(tours));
  }

  /// Liest die Schüler aus bereits vorhandenen Touren (z. B. aus einer
  /// Version vor Einführung der Schüler-Übersicht) nachträglich in die
  /// Historie ein, damit sie sofort in der Übersicht erscheinen.
  Future<void> _backfillStudentHistory(List<Tour> tours) async {
    final allStops = <Stop>[];
    for (final t in tours) {
      allStops.addAll(t.stops);
      allStops.addAll(t.stopsReturn);
    }
    await StudentHistory.recordAll(allStops);
  }

  /// Liest bei jeder Tour mit PDF-Anhang die Datei erneut mit der aktuellen
  /// Erkennungslogik ein und aktualisiert Stationen, deren Adresse sich
  /// dadurch geändert hat (z. B. die Schule, wenn seitdem eine genauere
  /// Navigationsadresse aus dem PDF erkannt wird) — so wirken Verbesserungen
  /// an der PDF-Erkennung auch rückwirkend auf bereits angelegte Touren.
  Future<void> _backfillStopAddresses(List<Tour> tours) async {
    var changed = false;
    for (final tour in tours) {
      final pdfAttachments = tour.attachments.where((a) => a.fileName.toLowerCase().endsWith('.pdf'));
      if (pdfAttachments.isEmpty) continue;
      final bytes = await readStoredFile(pdfAttachments.first.localPath);
      if (bytes == null) continue;

      PdfExtraction extraction;
      try {
        final document = PdfDocument(inputBytes: bytes);
        final rawText = extractPdfTextByPosition(document);
        document.dispose();
        extraction = extractTourFromPdfText(rawText);
      } catch (_) {
        continue;
      }

      final extractedStops = [...extraction.stops, ...?extraction.stopsOtherDirection];
      for (final extractedStop in extractedStops) {
        for (final stops in [tour.stops, tour.stopsReturn]) {
          for (var i = 0; i < stops.length; i++) {
            final s = stops[i];
            if (s.name == extractedStop.name && s.address != extractedStop.address) {
              stops[i] = Stop(time: s.time, name: s.name, address: extractedStop.address);
              changed = true;
            }
          }
        }
      }
    }
    if (changed && mounted) {
      setState(() {});
      await _persist();
    }
  }

  /// „Meine Adresse" gehört jetzt immer ans Ende jeder Tour (die Route
  /// startet stattdessen immer per GPS) — bei Touren, die sie noch woanders
  /// (z. B. als erste Station beim Hinweg) stehen haben, wird sie hierhin
  /// verschoben. Fehlt sie noch komplett (z. B. weil die Tour angelegt wurde,
  /// bevor unter Einstellungen eine eigene Adresse hinterlegt war), wird sie
  /// nachträglich ergänzt, sobald eine Adresse eingetragen wird.
  void _backfillMyAddressAtEnd(List<Tour> tours) {
    var changed = false;
    final myAddress = appSettings.myAddress.trim();
    for (final tour in tours) {
      for (final stops in [tour.stops, tour.stopsReturn]) {
        final index = stops.indexWhere((s) => s.name == 'Meine Adresse');
        if (index != -1) {
          if (myAddress.isNotEmpty && stops[index].address != myAddress) {
            stops[index].address = myAddress;
            changed = true;
          }
          if (index != stops.length - 1) {
            final myStop = stops.removeAt(index);
            stops.add(myStop);
            changed = true;
          }
        } else if (myAddress.isNotEmpty && stops.isNotEmpty) {
          stops.add(Stop(time: '', name: 'Meine Adresse', address: myAddress));
          changed = true;
        }
      }
    }
    if (changed) {
      setState(() {});
      unawaited(_persist());
    }
  }

  /// Touren, deren PDF-Anhang vor Einführung der Hinweg/Rückweg-Auswahl
  /// hinzugefügt wurde, haben dauerhaft eine leere stopsReturn-Liste, weil
  /// sie bislang nur beim Hinzufügen des PDFs berechnet wurde. Liest den
  /// bereits gespeicherten PDF-Anhang nachträglich erneut ein und befüllt
  /// stopsReturn, falls der Plan tatsächlich beide Richtungen abdeckt.
  Future<void> _backfillReturnRoutes(List<Tour> tours) async {
    var changed = false;
    for (final tour in tours) {
      if (tour.stopsReturn.isNotEmpty) continue;
      final pdfAttachments = tour.attachments.where((a) => a.fileName.toLowerCase().endsWith('.pdf'));
      if (pdfAttachments.isEmpty) continue;
      final pdfAttachment = pdfAttachments.first;
      final bytes = await readStoredFile(pdfAttachment.localPath);
      if (bytes == null) continue;

      PdfExtraction extraction;
      try {
        final document = PdfDocument(inputBytes: bytes);
        final rawText = extractPdfTextByPosition(document);
        document.dispose();
        extraction = extractTourFromPdfText(rawText);
      } catch (_) {
        continue;
      }

      if (extraction.stopsOtherDirection == null) continue;

      final rueckStops =
          extraction.isRueckfahrt ? List<Stop>.from(extraction.stops) : List<Stop>.from(extraction.stopsOtherDirection!);
      final myAddress = appSettings.myAddress.trim();
      if (myAddress.isNotEmpty && rueckStops.isNotEmpty) {
        rueckStops.add(Stop(time: '', name: 'Meine Adresse', address: myAddress));
      }
      for (final s in rueckStops) {
        final exists = tour.stopsReturn.any((existing) => existing.address == s.address);
        if (!exists) {
          tour.stopsReturn.add(s);
          changed = true;
        }
      }
    }
    if (changed && mounted) {
      setState(() {});
      await _persist();
    }
  }

  /// Anhänge, die vor Einführung der Bildvorschau hinzugefügt wurden, haben
  /// dauerhaft thumbnailPath == null, weil Vorschaubilder bislang nur beim
  /// Hinzufügen erzeugt wurden. Erzeugt sie für vorhandene Anhänge nachträglich.
  Future<void> _backfillMissingThumbnails(List<Tour> tours) async {
    var changed = false;
    for (final tour in tours) {
      for (var i = 0; i < tour.attachments.length; i++) {
        final a = tour.attachments[i];
        if (a.thumbnailPath != null) continue;
        if (!await storedFileExists(a.localPath)) continue;
        final thumb = await generateAttachmentThumbnail(a.localPath, a.fileName);
        if (thumb == null) continue;
        tour.attachments[i] = TourAttachment(
          fileName: a.fileName,
          sizeLabel: a.sizeLabel,
          localPath: a.localPath,
          thumbnailPath: thumb,
        );
        changed = true;
      }
    }
    if (changed && mounted) {
      setState(() {});
      await _persist();
    }
  }

  Future<void> _persist() => TourStore.save(_tours);

  Future<void> _addAttachment(Tour tour) async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) {
      return;
    }
    final picked = result.files.first;

    late final String destPath;
    try {
      destPath = await storeAttachment(
        tourId: tour.id,
        fileName: picked.name,
        sourcePath: kIsWeb ? null : picked.path,
        bytes: picked.bytes,
      );
    } on NoFileContentException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('file_unreadable'))),
      );
      return;
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('file_save_failed', {'error': '$e'}))),
      );
      return;
    }

    final sizeKb = (picked.size / 1024).toStringAsFixed(1);
    final thumb = await generateAttachmentThumbnail(destPath, picked.name);
    setState(() {
      tour.attachments.add(
        TourAttachment(fileName: picked.name, sizeLabel: '$sizeKb KB', localPath: destPath, thumbnailPath: thumb),
      );
    });
    await _persist();

    if (picked.name.toLowerCase().endsWith('.pdf')) {
      await _autoFillFromPdf(tour, destPath);
    }
  }

  Future<void> _autoFillFromPdf(Tour tour, String pdfPath) async {
    String rawText = '';
    PdfExtraction extraction;
    try {
      final bytes = await readStoredFile(pdfPath);
      if (bytes == null) throw Exception(tr('file_unreadable'));
      final document = PdfDocument(inputBytes: bytes);
      rawText = extractPdfTextByPosition(document);
      document.dispose();
      extraction = extractTourFromPdfText(rawText);
    } catch (e) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(tr('pdf_unreadable_title')),
          content: Text('$e'),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('ok')))],
        ),
      );
      return;
    }

    var changed = false;
    if (extraction.regionCode != null && (tour.regionCode.isEmpty || tour.regionCode == 'Neue Tour')) {
      tour.regionCode = extraction.regionCode!;
      changed = true;
    }
    if (extraction.validFrom != null && (tour.validFrom.isEmpty || tour.validFrom == '—')) {
      tour.validFrom = extraction.validFrom!;
      changed = true;
    }
    // Hinweg- und Rückweg-Stationen bestimmen: extraction.stops ist die vom
    // PDF als primär erkannte Richtung, stopsOtherDirection (falls vorhanden,
    // weil "Ankunft Schule" UND "Schulende" beide mit Uhrzeit ausgefüllt
    // sind) die jeweils andere. Deckt das PDF nur EINE Richtung ab, landet
    // deren Inhalt immer in tour.stops (der normalen Stationsliste) — egal
    // ob Hin- oder Rückfahrt — damit sie nicht in der (dann unsichtbaren)
    // Rückweg-Liste verschwindet.
    List<Stop> hinStops;
    List<Stop> rueckStops;
    if (extraction.stopsOtherDirection != null) {
      if (extraction.isRueckfahrt) {
        hinStops = List<Stop>.from(extraction.stopsOtherDirection!);
        rueckStops = List<Stop>.from(extraction.stops);
      } else {
        hinStops = List<Stop>.from(extraction.stops);
        rueckStops = List<Stop>.from(extraction.stopsOtherDirection!);
      }
    } else {
      hinStops = List<Stop>.from(extraction.stops);
      rueckStops = [];
    }
    // Eigene Adresse einfügen: immer als letzte Station, egal ob Hin- oder
    // Rückweg — die Route beginnt stattdessen immer am aktuellen GPS-
    // Standort (siehe _syncToMaps), sodass „Meine Adresse" konsequent das
    // Ziel am Ende der Tour ist.
    final myAddress = appSettings.myAddress.trim();
    if (myAddress.isNotEmpty) {
      if (hinStops.isNotEmpty) {
        hinStops.add(Stop(time: '', name: 'Meine Adresse', address: myAddress));
      }
      if (rueckStops.isNotEmpty) {
        rueckStops.add(Stop(time: '', name: 'Meine Adresse', address: myAddress));
      }
    }

    var addedStops = 0;
    for (final s in hinStops) {
      final exists = tour.stops.any((existing) => existing.address == s.address);
      if (!exists) {
        tour.stops.add(s);
        addedStops++;
        changed = true;
      }
    }
    for (final s in rueckStops) {
      final exists = tour.stopsReturn.any((existing) => existing.address == s.address);
      if (!exists) {
        tour.stopsReturn.add(s);
        addedStops++;
        changed = true;
      }
    }

    if (changed) {
      setState(() {});
      await _persist();
    }

    if (!mounted) return;

    final success = addedStops > 0 || extraction.regionCode != null || extraction.validFrom != null;
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(success ? tr('pdf_imported_title') : tr('pdf_nothing_detected_title')),
        content: success
            ? Text(
                tr('pdf_imported_body', {
                  'region': extraction.regionCode ?? tr('not_found'),
                  'validFrom': extraction.validFrom ?? tr('not_found'),
                  'count': '$addedStops',
                }),
              )
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('pdf_nothing_detected_body')),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: context.fp.surfaceMuted, borderRadius: BorderRadius.circular(10)),
                      child: Text(
                        rawText.trim().isEmpty
                            ? tr('pdf_no_text_extracted')
                            : rawText.trim().substring(0, rawText.trim().length > 600 ? 600 : rawText.trim().length),
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                      ),
                    ),
                  ],
                ),
              ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('ok')))],
      ),
    );
  }

  Future<void> _removeAttachment(Tour tour, TourAttachment a) async {
    setState(() => tour.attachments.remove(a));
    await _persist();
    await deleteStoredFile(a.localPath);
    if (a.thumbnailPath != null && a.thumbnailPath != a.localPath) {
      await deleteStoredFile(a.thumbnailPath!);
    }
  }

  Future<void> _openAttachment(TourAttachment a) async {
    if (!kIsWeb && await openStoredFile(a.localPath, a.fileName)) return;
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => AttachmentViewerScreen(attachment: a)),
    );
  }

  Future<void> _syncToMaps(Tour tour) async {
    // Ausgesetzte Stationen (z. B. ein kranker Schüler) fließen nicht in die
    // Route ein, bleiben aber in der Liste erhalten.
    final activeStops = tour.activeStops.where((s) => s.active).toList();
    if (activeStops.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('tour_no_active_stops'))),
      );
      return;
    }
    final points = activeStops.map((s) => Uri.encodeComponent(s.address)).toList();
    // Jede Route startet am aktuellen GPS-Standort statt an einer festen
    // Adresse — dafür einfach keinen "origin" mitgeben: Google Maps nutzt
    // dann automatisch den aktuellen Standort als Startpunkt der Navigation.
    final destination = points.removeLast();
    final waypoints = points.join('|');
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=$destination'
      '${waypoints.isNotEmpty ? '&waypoints=$waypoints' : ''}',
    );

    // Im Browser (iPhone) muss Google Maps direkt beim Antippen geöffnet
    // werden — nach einer Wartezeit blockiert Safari das Öffnen.
    final Future<bool> launchFuture =
        kIsWeb ? launchUrl(uri, webOnlyWindowName: '_blank') : Future.value(true);

    try {
      await Clipboard.setData(ClipboardData(text: tour.regionCode));
    } catch (_) {}

    if (appSettings.syncVoiceEnabled) {
      final driverName = appSettings.driverName.trim();
      final greetingText = driverName.isNotEmpty
          ? tr('voice_sync_greeting', {'name': driverName})
          : tr('voice_sync_greeting_noname');
      unawaited(_speak(greetingText));
    }

    final ok = kIsWeb ? await launchFuture : await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('maps_open_failed'))),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(tr('maps_synced_snackbar', {'region': tour.regionCode})),
      ),
    );
  }

  Future<void> _addTour() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.first;
    await _createTourFromPickedFile(
      fileName: picked.name,
      sourcePath: picked.path,
      bytes: picked.bytes,
      sizeBytes: picked.size,
    );
  }

  /// Legt eine neue Tour an und befüllt sie aus einer PDF-Datei — genutzt
  /// sowohl vom "+"-Datei-Picker als auch von Dateien, die von außen (z. B.
  /// "Öffnen mit"/"Teilen" aus WhatsApp) an die App übergeben werden.
  Future<void> _createTourFromPickedFile({
    required String fileName,
    String? sourcePath,
    Uint8List? bytes,
    int? sizeBytes,
  }) async {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final tour = Tour(id: id, regionCode: 'Neue Tour', validFrom: '—', stops: [], attachments: []);

    late final String destPath;
    try {
      destPath = await storeAttachment(
        tourId: id,
        fileName: fileName,
        sourcePath: kIsWeb ? null : sourcePath,
        bytes: bytes,
      );
    } on NoFileContentException {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(tr('file_unreadable_title')),
          content: Text(tr('file_no_content_access')),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('ok')))],
        ),
      );
      return;
    } catch (e) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(tr('file_save_failed_title')),
          content: Text('$e'),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('ok')))],
        ),
      );
      return;
    }

    final effectiveSize = sizeBytes ?? await storedFileLength(destPath);
    final sizeKb = (effectiveSize / 1024).toStringAsFixed(1);
    final thumb = await generateAttachmentThumbnail(destPath, fileName);
    tour.attachments.add(
      TourAttachment(fileName: fileName, sizeLabel: '$sizeKb KB', localPath: destPath, thumbnailPath: thumb),
    );

    setState(() => _tours.insert(0, tour));
    await _persist();

    await _autoFillFromPdf(tour, destPath);
  }

  Future<void> _deleteTour(Tour tour) async {
    setState(() => _tours.removeWhere((t) => t.id == tour.id));
    await _persist();
  }

  Future<void> _renameTour(Tour tour) async {
    final regionCode = await _promptText(context, title: tr('region_line_no'), label: tr('designation'), initial: tour.regionCode);
    if (regionCode == null || regionCode.trim().isEmpty) return;
    setState(() => tour.regionCode = regionCode.trim());
    await _persist();
  }

  Future<void> _addStop(Tour tour) async {
    final stop = await _promptStop(context);
    if (stop == null) return;
    setState(() => tour.activeStops.add(stop));
    await _persist();
  }

  Future<void> _removeStop(Tour tour, Stop stop) async {
    setState(() => tour.activeStops.remove(stop));
    await _persist();
  }

  Future<void> _toggleStopActive(Stop stop) async {
    if (stop.active) {
      final confirmed = await _confirmSuspendStop(context, name: stop.name);
      if (!confirmed) return;
    }
    setState(() => stop.active = !stop.active);
    await _persist();
  }

  Future<void> _editStopTime(Stop stop) async {
    final newTime = await _promptText(
      context,
      title: tr('edit_stop_time_title'),
      label: tr('time_field'),
      hint: tr('time_field_hint'),
      initial: stop.time,
    );
    if (newTime == null) return;
    setState(() => stop.time = newTime.trim());
    await _persist();
  }

  Future<void> _toggleReturnRoute(Tour tour, bool showReturn) async {
    setState(() => tour.showReturnRoute = showReturn);
    await _persist();
  }

  Future<void> _toggleWeekday(Tour tour, int dayIndex) async {
    setState(() {
      if (tour.weekdays.contains(dayIndex)) {
        tour.weekdays.remove(dayIndex);
      } else {
        tour.weekdays.add(dayIndex);
      }
    });
    await _persist();
  }

  @override
  void _startRun(_NextRun run) {
    final tour = run.tour;
    if (tour.showReturnRoute != run.returnRoute) {
      // Direkt umstellen (ohne Warten), damit Safari auf dem iPhone das
      // Öffnen von Google Maps nicht blockiert.
      setState(() => tour.showReturnRoute = run.returnRoute);
      unawaited(_persist());
    }
    unawaited(_syncToMaps(tour));
  }

  void _showTour(Tour tour) {
    final key = _cardKeys[tour.id];
    key?.currentState?.expand();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = key?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
          alignment: 0.02,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final fp = context.fp;
    return Scaffold(
      key: _scaffoldKey,
      appBar: AppBar(
        toolbarHeight: 60,
        titleSpacing: 18,
        title: const BrandLogo(height: 24),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            onPressed: _addTour,
            tooltip: tr('new_tour_tooltip'),
          ),
          IconButton(
            icon: const Icon(Icons.text_increase),
            onPressed: () async {
              await appSettings.cycleZoom();
              if (!context.mounted) return;
              final percent = (appSettings.zoom * 100).round();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(tr('zoom_percent', {'percent': '$percent'})), duration: const Duration(seconds: 1)),
              );
            },
            tooltip: tr('zoom_tooltip'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      endDrawer: AppDrawer(accountEmail: widget.accountEmail, onSignOut: widget.onSignOut),
      bottomNavigationBar: NavigationBar(
        selectedIndex: 0,
        onDestinationSelected: (i) {
          if (i == 1) {
            Navigator.push(context, MaterialPageRoute(builder: (_) => const StudentOverviewScreen()));
          } else if (i == 2) {
            _scaffoldKey.currentState?.openEndDrawer();
          }
        },
        destinations: [
          NavigationDestination(icon: const Icon(Icons.route_outlined), label: tr('nav_tours')),
          NavigationDestination(icon: const Icon(Icons.groups_outlined), label: tr('nav_students')),
          NavigationDestination(
            icon: AnimatedBuilder(
              animation: Listenable.merge([updateStatus, supportReplyStatus]),
              builder: (context, _) {
                final hasNews = updateStatus.hasUpdate == true || supportReplyStatus.hasUnread;
                return Badge(isLabelVisible: hasNews, smallSize: 9, backgroundColor: fp.accent, child: const Icon(Icons.menu));
              },
            ),
            label: tr('nav_more'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _tours.isEmpty
              ? const _EmptyState()
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          DefaultTextStyle(
                            style: TextStyle(
                              fontFamily: 'Roboto',
                              fontSize: 23,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              color: fp.ink,
                            ),
                            child: const _GreetingTitle(),
                          ),
                          const SizedBox(height: 2),
                          _LiveDateTimeHeader(color: fp.inkMuted),
                        ],
                      ),
                    ),
                    _TodayHero(tours: _tours, onStart: _startRun, onShow: _showTour),
                    Padding(
                      padding: const EdgeInsets.only(left: 4, bottom: 10),
                      child: Text(
                        tr('all_tours'),
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: fp.ink),
                      ),
                    ),
                    for (final tour in _tours)
                      TourCard(
                        key: _cardKeys.putIfAbsent(tour.id, () => GlobalKey<_TourCardState>()),
                        tour: tour,
                        onAddAttachment: () => _addAttachment(tour),
                        onRemoveAttachment: (a) => _removeAttachment(tour, a),
                        onOpenAttachment: _openAttachment,
                        onSync: () => _syncToMaps(tour),
                        onRename: () => _renameTour(tour),
                        onDelete: () => _deleteTour(tour),
                        onAddStop: () => _addStop(tour),
                        onRemoveStop: (s) => _removeStop(tour, s),
                        onToggleStopActive: (s) => _toggleStopActive(s),
                        onEditStopTime: (s) => _editStopTime(s),
                        onToggleWeekday: (d) => _toggleWeekday(tour, d),
                        onToggleReturnRoute: (v) => _toggleReturnRoute(tour, v),
                      ),
                  ],
                ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();
  @override
  Widget build(BuildContext context) {
    final fp = context.fp;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(color: fp.surface, shape: BoxShape.circle, border: Border.all(color: fp.line)),
              child: Icon(Icons.route_outlined, size: 30, color: fp.brandText),
            ),
            const SizedBox(height: 16),
            Text(tr('empty_no_tours'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18, color: fp.ink)),
            const SizedBox(height: 6),
            Text(
              tr('empty_add_hint'),
              textAlign: TextAlign.center,
              style: TextStyle(color: fp.inkMuted, fontSize: 14, height: 1.4),
            ),
            const SizedBox(height: 22),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('empty_steps_title'),
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: fp.brandText),
                    ),
                    const SizedBox(height: 10),
                    for (final key in ['empty_step_1', 'empty_step_2', 'empty_step_3']) ...[
                      Text(tr(key), style: TextStyle(fontSize: 14, height: 1.5, color: fp.ink)),
                      const SizedBox(height: 6),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<String?> _promptText(
  BuildContext context, {
  required String title,
  required String label,
  String? hint,
  String? initial,
}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(labelText: label, hintText: hint),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: Text(tr('save'))),
      ],
    ),
  );
}

/// Fragt vor jeder Löschaktion in der App einmal nach, egal wo (Tour,
/// Station oder Anhang) — gibt true zurück, wenn bestätigt wurde.
Future<bool> _confirmDelete(BuildContext context, {required String title, required String message}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('cancel'))),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(tr('delete')),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Fragt vor dem Aussetzen eines Fahrgasts einmal nach (nicht beim
/// Reaktivieren), damit ein versehentliches Antippen der Station nicht
/// unbemerkt einen Fahrgast von der Route nimmt.
Future<bool> _confirmSuspendStop(BuildContext context, {required String name}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('suspend_stop_title')),
      content: Text(tr('suspend_stop_message', {'name': name})),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('cancel'))),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(tr('suspend_action')),
        ),
      ],
    ),
  );
  return confirmed == true;
}

Future<Stop?> _promptStop(BuildContext context) {
  final timeCtrl = TextEditingController();
  final nameCtrl = TextEditingController();
  final addrCtrl = TextEditingController();
  return showDialog<Stop>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('add_stop_title')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: timeCtrl, decoration: InputDecoration(labelText: tr('time_field'), hintText: tr('time_field_hint'))),
          TextField(controller: nameCtrl, decoration: InputDecoration(labelText: tr('name_field'))),
          TextField(controller: addrCtrl, decoration: InputDecoration(labelText: tr('address_field'))),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('cancel'))),
        FilledButton(
          onPressed: () {
            if (addrCtrl.text.trim().isEmpty) return;
            Navigator.pop(
              ctx,
              Stop(time: timeCtrl.text.trim(), name: nameCtrl.text.trim(), address: addrCtrl.text.trim()),
            );
          },
          child: Text(tr('add')),
        ),
      ],
    ),
  );
}

Widget _attachmentFallbackIcon() {
  return Container(
    width: double.infinity,
    height: 150,
    color: const Color(0x14C9622A),
    child: const Icon(Icons.picture_as_pdf_outlined, size: 38, color: Color(0xFFC9622A)),
  );
}

class TourCard extends StatefulWidget {
  final Tour tour;
  final VoidCallback onAddAttachment;
  final void Function(TourAttachment) onRemoveAttachment;
  final void Function(TourAttachment) onOpenAttachment;
  final VoidCallback onSync;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final VoidCallback onAddStop;
  final void Function(Stop) onRemoveStop;
  final void Function(int) onToggleWeekday;
  final void Function(bool) onToggleReturnRoute;
  final void Function(Stop) onToggleStopActive;
  final void Function(Stop) onEditStopTime;

  const TourCard({
    super.key,
    required this.tour,
    required this.onAddAttachment,
    required this.onRemoveAttachment,
    required this.onOpenAttachment,
    required this.onSync,
    required this.onRename,
    required this.onDelete,
    required this.onAddStop,
    required this.onRemoveStop,
    required this.onToggleWeekday,
    required this.onToggleReturnRoute,
    required this.onToggleStopActive,
    required this.onEditStopTime,
  });

  @override
  State<TourCard> createState() => _TourCardState();
}

class _TourCardState extends State<TourCard> {
  bool _expanded = false;

  /// Von der Startseite ("Tour anzeigen") aufgerufen.
  void expand() {
    if (!_expanded) setState(() => _expanded = true);
  }

  @override
  Widget build(BuildContext context) {
    final tour = widget.tour;
    final onAddAttachment = widget.onAddAttachment;
    final onRemoveAttachment = widget.onRemoveAttachment;
    final onOpenAttachment = widget.onOpenAttachment;
    final onSync = widget.onSync;
    final onRename = widget.onRename;
    final onDelete = widget.onDelete;
    final onAddStop = widget.onAddStop;
    final onRemoveStop = widget.onRemoveStop;
    final onToggleWeekday = widget.onToggleWeekday;
    final onToggleReturnRoute = widget.onToggleReturnRoute;
    final onToggleStopActive = widget.onToggleStopActive;
    final onEditStopTime = widget.onEditStopTime;

    final fp = context.fp;
    final stops = tour.activeStops;
    final timed = stops.where((s) => s.time.trim().isNotEmpty).map((s) => s.time.trim()).toList();
    final timeSpan = timed.isEmpty ? null : (timed.length == 1 ? timed.first : '${timed.first} – ${timed.last}');
    final stopCount = stops.where((s) => !s.isSchool).length;

    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ---------- Kopf: Liniennummer groß, darunter gültig ab ----------
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 6, 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InkWell(
                          onTap: onRename,
                          borderRadius: BorderRadius.circular(6),
                          child: Text(
                            tour.regionCode,
                            style: TextStyle(
                              fontSize: 24,
                              height: 1.15,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              color: fp.brandText,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          tr('valid_from', {'date': tour.validFrom}),
                          style: TextStyle(fontSize: 12.5, color: fp.inkMuted),
                        ),
                        if (!_expanded && (stopCount > 0 || timeSpan != null)) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 14,
                            runSpacing: 4,
                            children: [
                              if (stopCount > 0) _MetaItem(icon: Icons.place_outlined, text: '$stopCount'),
                              if (timeSpan != null) _MetaItem(icon: Icons.schedule, text: timeSpan),
                              if (tour.weekdays.isNotEmpty)
                                _MetaItem(
                                  icon: Icons.event_outlined,
                                  text: (tour.weekdays.toList()..sort()).map((d) => kWeekdayLabels[d]).join(' '),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert, size: 20, color: fp.inkMuted),
                    onSelected: (v) async {
                      if (v != 'delete') return;
                      final confirmed = await _confirmDelete(
                        context,
                        title: tr('delete_tour_title'),
                        message: tr('delete_tour_message', {'region': tour.regionCode}),
                      );
                      if (confirmed) onDelete();
                    },
                    itemBuilder: (ctx) => [
                      PopupMenuItem(value: 'delete', child: Text(tr('delete_tour_menu'))),
                    ],
                  ),
                  IconButton(
                    icon: AnimatedRotation(
                      turns: _expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Icon(Icons.expand_more, size: 24, color: fp.inkMuted),
                    ),
                    onPressed: () => setState(() => _expanded = !_expanded),
                    tooltip: _expanded ? tr('collapse') : tr('expand'),
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...[
            Divider(height: 1, color: fp.line),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ---------- Wochentage ----------
                  _SectionLabel(tr('weekdays')),
                  Row(
                    children: List.generate(kWeekdayLabels.length, (i) {
                      final active = tour.weekdays.contains(i);
                      return Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(right: i < kWeekdayLabels.length - 1 ? 6 : 0),
                          child: Material(
                            color: active ? fp.brand : fp.surfaceMuted,
                            borderRadius: BorderRadius.circular(10),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () async {
                                if (active) {
                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (ctx) => AlertDialog(
                                      title: Text(tr('remove_weekday_title')),
                                      content: Text(
                                        tr('remove_weekday_message', {'day': kWeekdayLabels[i]}),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(ctx, false),
                                          child: Text(tr('cancel')),
                                        ),
                                        FilledButton(
                                          onPressed: () => Navigator.pop(ctx, true),
                                          child: Text(tr('remove')),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirmed != true) return;
                                }
                                onToggleWeekday(i);
                              },
                              child: Container(
                                height: 38,
                                alignment: Alignment.center,
                                child: Text(
                                  kWeekdayLabels[i],
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: active ? Colors.white : fp.inkMuted,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 22),

                  // ---------- Anhänge ----------
                  _SectionLabel(tr('attachments')),
                  ...tour.attachments.map(
                    (a) => Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: fp.surfaceMuted,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: fp.line),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          InkWell(
                            onTap: () => onOpenAttachment(a),
                            child: Container(
                              color: Colors.white,
                              child: a.thumbnailPath != null
                                  ? storedImage(
                                      a.thumbnailPath!,
                                      width: double.infinity,
                                      height: 150,
                                      fit: BoxFit.cover,
                                      alignment: Alignment.topCenter,
                                      errorBuilder: (_, __, ___) => _attachmentFallbackIcon(),
                                    )
                                  : _attachmentFallbackIcon(),
                            ),
                          ),
                          Divider(height: 1, color: fp.line),
                          Padding(
                            padding: const EdgeInsets.only(left: 12),
                            child: Row(
                              children: [
                                Icon(
                                  a.fileName.toLowerCase().endsWith('.pdf')
                                      ? Icons.picture_as_pdf_outlined
                                      : Icons.image_outlined,
                                  size: 18,
                                  color: fp.inkMuted,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: InkWell(
                                    onTap: () => onOpenAttachment(a),
                                    child: Text(
                                      a.fileName,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 13.5, color: fp.ink),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(a.sizeLabel, style: TextStyle(fontSize: 12, color: fp.inkFaint)),
                                IconButton(
                                  icon: Icon(Icons.close, size: 18, color: fp.inkFaint),
                                  tooltip: tr('delete'),
                                  onPressed: () async {
                                    final confirmed = await _confirmDelete(
                                      context,
                                      title: tr('delete_attachment_title'),
                                      message: tr('delete_attachment_message', {'name': a.fileName}),
                                    );
                                    if (confirmed) onRemoveAttachment(a);
                                  },
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: onAddAttachment,
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(tr('insert_file')),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                  ),
                  const SizedBox(height: 22),

                  // ---------- Stationen ----------
                  Row(
                    children: [
                      Expanded(child: _SectionLabel(tr('stops'), bottom: 0)),
                      TextButton(
                        onPressed: onAddStop,
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                        child: Text(tr('add_stop')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (tour.stopsReturn.isNotEmpty) ...[
                    _DirectionToggle(
                      outboundLabel: tr('direction_outbound'),
                      returnLabel: tr('direction_return'),
                      showReturn: tour.showReturnRoute,
                      onChanged: onToggleReturnRoute,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (stops.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text(tr('no_stops_yet'), style: TextStyle(fontSize: 13.5, color: fp.inkMuted)),
                    ),
                  for (var i = 0; i < stops.length; i++)
                    _RouteStopRow(
                      stop: stops[i],
                      isFirst: i == 0,
                      isLast: i == stops.length - 1,
                      onEditTime: () => onEditStopTime(stops[i]),
                      onToggleActive: () => onToggleStopActive(stops[i]),
                      onRemove: () async {
                        final s = stops[i];
                        final confirmed = await _confirmDelete(
                          context,
                          title: tr('delete_stop_title'),
                          message: tr('delete_stop_message', {'name': s.name}),
                        );
                        if (confirmed) onRemoveStop(s);
                      },
                    ),
                  const SizedBox(height: 16),

                  // ---------- Hauptaktion ----------
                  ElevatedButton.icon(
                    onPressed: onSync,
                    icon: const Icon(Icons.map_outlined, size: 20),
                    label: Text(tr('sync_with_maps')),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: fp.accent,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(50),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    tr('sync_hint', {'region': tour.regionCode}),
                    style: TextStyle(fontSize: 12, color: fp.inkMuted, height: 1.4),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Kleine Info im zugeklappten Tour-Kopf (Anzahl Stationen, Uhrzeit, Tage).
class _MetaItem extends StatelessWidget {
  final IconData icon;
  final String text;
  const _MetaItem({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final fp = context.fp;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: fp.inkFaint),
        const SizedBox(width: 4),
        Text(
          text,
          style: TextStyle(
            fontSize: 12.5,
            color: fp.inkMuted,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

/// Überschrift eines Bereichs innerhalb der Tourkarte.
class _SectionLabel extends StatelessWidget {
  final String text;
  final double bottom;
  const _SectionLabel(this.text, {this.bottom = 8});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: Text(
        text,
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: context.fp.inkMuted),
      ),
    );
  }
}

/// Umschalter Hinweg / Rückweg als zusammenhängender Schalter.
class _DirectionToggle extends StatelessWidget {
  final String outboundLabel;
  final String returnLabel;
  final bool showReturn;
  final void Function(bool) onChanged;
  const _DirectionToggle({
    required this.outboundLabel,
    required this.returnLabel,
    required this.showReturn,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final fp = context.fp;
    Widget half(String label, bool selected, bool value) => Expanded(
          child: Material(
            color: selected ? fp.brand : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            child: InkWell(
              borderRadius: BorderRadius.circular(9),
              onTap: () => onChanged(value),
              child: Container(
                height: 36,
                alignment: Alignment.center,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : fp.inkMuted,
                  ),
                ),
              ),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: fp.surfaceMuted, borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          half(outboundLabel, !showReturn, false),
          const SizedBox(width: 3),
          half(returnLabel, showReturn, true),
        ],
      ),
    );
  }
}

/// Eine Station im Fahrtverlauf: Uhrzeit links, Punkt auf der Linie,
/// rechts Name und Anschrift. Die Schule bekommt ein eigenes Symbol.
class _RouteStopRow extends StatelessWidget {
  final Stop stop;
  final bool isFirst;
  final bool isLast;
  final VoidCallback onEditTime;
  final VoidCallback onToggleActive;
  final VoidCallback onRemove;

  const _RouteStopRow({
    required this.stop,
    required this.isFirst,
    required this.isLast,
    required this.onEditTime,
    required this.onToggleActive,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final fp = context.fp;
    final s = stop;
    final hasTime = s.time.trim().isNotEmpty;

    Widget marker;
    if (s.isSchool) {
      marker = Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(color: s.active ? fp.brand : fp.surfaceMuted, borderRadius: BorderRadius.circular(6)),
        child: Icon(Icons.school_outlined, size: 14, color: s.active ? Colors.white : fp.inkFaint),
      );
    } else {
      marker = Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: s.active ? fp.brandText : fp.surface,
          border: Border.all(color: s.active ? fp.brandText : fp.inkFaint, width: 2),
        ),
      );
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Uhrzeit (antippen = ändern)
          SizedBox(
            width: 52,
            child: InkWell(
              onTap: onEditTime,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.only(top: 11),
                child: Text(
                  hasTime ? s.time : '––:––',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: !hasTime || !s.active ? fp.inkFaint : fp.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
          // Fahrtverlauf-Linie mit Punkt
          SizedBox(
            width: 26,
            child: Column(
              children: [
                SizedBox(
                  height: s.isSchool ? 9 : 14,
                  child: Center(child: Container(width: 2, color: isFirst ? Colors.transparent : fp.line)),
                ),
                marker,
                Expanded(
                  child: Center(child: Container(width: 2, color: isLast ? Colors.transparent : fp.line)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Name + Anschrift (antippen = Station aussetzen/aktivieren)
          Expanded(
            child: InkWell(
              onTap: onToggleActive,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.only(top: 9, bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.name,
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.3,
                              fontWeight: FontWeight.w600,
                              color: s.active ? fp.ink : fp.inkFaint,
                              decoration: s.active ? null : TextDecoration.lineThrough,
                            ),
                          ),
                        ),
                        if (!s.active)
                          Container(
                            margin: const EdgeInsets.only(left: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: fp.surfaceMuted,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: fp.line),
                            ),
                            child: Text(
                              tr('stop_suspended'),
                              style: TextStyle(fontSize: 11, color: fp.inkMuted, fontWeight: FontWeight.w600),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.address,
                      style: TextStyle(fontSize: 13, height: 1.35, color: s.active ? fp.inkMuted : fp.inkFaint),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            icon: Icon(Icons.close, size: 18, color: fp.inkFaint),
            tooltip: tr('delete'),
            onPressed: onRemove,
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}

/// -------------------- BURGER-MENÜ --------------------

Future<void> _showLanguagePicker(BuildContext context) async {
  final chosen = await showDialog<AppLanguage>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('choose_language')),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView(
          shrinkWrap: true,
          children: AppLanguage.values
              .map(
                (lang) => RadioListTile<AppLanguage>(
                  value: lang,
                  groupValue: appSettings.language,
                  title: Text(lang.nativeName),
                  onChanged: (v) => Navigator.pop(ctx, v),
                ),
              )
              .toList(),
        ),
      ),
    ),
  );
  if (chosen == null || chosen == appSettings.language) return;
  if (!context.mounted) return;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('change_language_title')),
      content: Text(tr('change_language_message', {'language': chosen.nativeName})),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('confirm'))),
      ],
    ),
  );
  if (confirmed != true) return;

  await appSettings.setLanguage(chosen);
  if (!context.mounted) return;
  RestartWidget.restartApp(context);
}

class AppDrawer extends StatelessWidget {
  final String accountEmail;
  final VoidCallback onSignOut;
  const AppDrawer({super.key, required this.accountEmail, required this.onSignOut});

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Builder(builder: (context) {
              final fp = context.fp;
              final name = appSettings.driverName.trim();
              // In der iPhone-Web-App gibt es kein Google-Konto — dort steht
              // der beim Start eingegebene Name oben.
              final title = kIsWeb ? (name.isEmpty ? tr('app_title') : name) : accountEmail;
              final subtitle = kIsWeb ? tr('app_title') : tr('own_google_account');
              final initial = (kIsWeb ? title : (name.isNotEmpty ? name : accountEmail)).trim();
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 21,
                      backgroundColor: fp.brand,
                      child: Text(
                        initial.isEmpty ? '?' : initial.substring(0, 1).toUpperCase(),
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 17),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5, color: fp.ink)),
                          const SizedBox(height: 2),
                          Text(subtitle, style: TextStyle(fontSize: 12, color: fp.inkMuted)),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.settings_outlined),
              title: Text(tr('settings')),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
              },
            ),
            ListTile(
              leading: const Icon(Icons.system_update_alt),
              title: Text(tr('updates')),
              trailing: AnimatedBuilder(
                animation: updateStatus,
                builder: (context, _) {
                  if (updateStatus.hasUpdate != true) return const SizedBox.shrink();
                  return const _Badge(text: '1');
                },
              ),
              onTap: () {
                Navigator.pop(context);
                showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
                  builder: (_) => const UpdatesSheet(),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.help_outline),
              title: Text(tr('help')),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const HelpScreen()));
              },
            ),
            ListTile(
              leading: const Icon(Icons.support_agent_outlined),
              title: Text(tr('support_title')),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const SupportScreen()));
              },
            ),
            ListTile(
              leading: const Icon(Icons.mark_email_read_outlined),
              title: Text(tr('support_replies_menu')),
              trailing: AnimatedBuilder(
                animation: supportReplyStatus,
                builder: (context, _) {
                  if (!supportReplyStatus.hasUnread) return const SizedBox.shrink();
                  return const _Badge(text: '1');
                },
              ),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const SupportReplyScreen()));
              },
            ),
            ListTile(
              leading: const Icon(Icons.groups_outlined),
              title: Text(tr('student_overview_title')),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const StudentOverviewScreen()));
              },
            ),
            AnimatedBuilder(
              animation: appSettings,
              builder: (context, _) => ListTile(
                leading: const Icon(Icons.language_outlined),
                title: Text(tr('language')),
                subtitle: Text(appSettings.language.nativeName, style: const TextStyle(fontSize: 11)),
                onTap: () => _showLanguagePicker(context),
              ),
            ),
            if (!kIsWeb) AnimatedBuilder(
              animation: appSettings,
              builder: (context, _) {
                final enabled = appSettings.notificationsEnabled;
                return ListTile(
                  leading: Icon(enabled ? Icons.notifications_active_outlined : Icons.notifications_off_outlined),
                  title: Text(tr('notifications')),
                  subtitle: Text(
                    enabled ? tr('notifications_on') : tr('off'),
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: Switch(
                    value: enabled,
                    onChanged: (v) => appSettings.toggleNotifications(v),
                  ),
                  onTap: () => appSettings.toggleNotifications(!enabled),
                );
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.ios_share_outlined),
              title: Text(tr('share_hint_menu')),
              onTap: () {
                Navigator.pop(context);
                showDialog(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(tr('share_hint_title')),
                    content: Text(tr('share_hint_body')),
                    actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('ok')))],
                  ),
                );
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.logout),
              title: Text(tr('sign_out')),
              onTap: () async {
                final prefs = await SharedPreferences.getInstance();
                await prefs.remove('account_email');
                onSignOut();
              },
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FutureBuilder<PackageInfo>(
                future: PackageInfo.fromPlatform(),
                builder: (context, snap) {
                  final v = snap.hasData ? snap.data!.version : '…';
                  return Text(tr('app_version_footer', {'version': v}), style: TextStyle(fontSize: 11.5, color: context.fp.inkFaint));
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final String text;
  const _Badge({required this.text});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: const Color(0xFFC9622A), borderRadius: BorderRadius.circular(999)),
      child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 10)),
    );
  }
}

/// -------------------- SCHÜLER-ÜBERSICHT --------------------

class StudentOverviewScreen extends StatefulWidget {
  const StudentOverviewScreen({super.key});
  @override
  State<StudentOverviewScreen> createState() => _StudentOverviewScreenState();
}

class _StudentOverviewScreenState extends State<StudentOverviewScreen> {
  List<StudentEntry> _entries = [];
  bool _loading = true;
  bool _selectMode = false;
  final Set<int> _selected = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final entries = await StudentHistory.load();
    entries.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
      _selected.clear();
      _selectMode = false;
    });
  }

  Future<void> _confirmAndDelete({
    List<StudentEntry> entries = const [],
    bool deleteAll = false,
    required String message,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('student_overview_delete_title')),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('cancel'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('delete'), style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (deleteAll) {
      await StudentHistory.clear();
    } else {
      await StudentHistory.remove(entries);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('student_overview_title')),
        actions: [
          if (_entries.isNotEmpty && !_selectMode)
            IconButton(
              icon: const Icon(Icons.checklist_outlined),
              tooltip: tr('student_overview_select'),
              onPressed: () => setState(() => _selectMode = true),
            ),
          if (_selectMode)
            IconButton(
              icon: const Icon(Icons.close),
              tooltip: tr('cancel'),
              onPressed: () => setState(() {
                _selectMode = false;
                _selected.clear();
              }),
            ),
          if (_entries.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: tr('student_overview_delete_all'),
              onPressed: () => _confirmAndDelete(
                deleteAll: true,
                message: tr('student_overview_delete_all_confirm'),
              ),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _entries.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      tr('student_overview_empty'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey),
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: _entries.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final e = _entries[i];
                    final selected = _selected.contains(i);
                    return ListTile(
                      leading: _selectMode
                          ? Checkbox(
                              value: selected,
                              onChanged: (v) => setState(() {
                                if (v == true) {
                                  _selected.add(i);
                                } else {
                                  _selected.remove(i);
                                }
                              }),
                            )
                          : const Icon(Icons.person_outline),
                      title: Text(e.name),
                      subtitle: e.address.isNotEmpty ? Text(e.address) : null,
                      onTap: _selectMode
                          ? () => setState(() {
                                if (selected) {
                                  _selected.remove(i);
                                } else {
                                  _selected.add(i);
                                }
                              })
                          : null,
                      trailing: _selectMode
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () => _confirmAndDelete(
                                entries: [e],
                                message: tr('student_overview_delete_one_confirm', {'name': e.name}),
                              ),
                            ),
                    );
                  },
                ),
      bottomNavigationBar: _selectMode && _selected.isNotEmpty
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: ElevatedButton.icon(
                  onPressed: () => _confirmAndDelete(
                    entries: _selected.map((i) => _entries[i]).toList(),
                    message: tr('student_overview_delete_selected_confirm', {'count': '${_selected.length}'}),
                  ),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(tr('student_overview_delete_selected', {'count': '${_selected.length}'})),
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                ),
              ),
            )
          : null,
    );
  }
}

/// -------------------- EINSTELLUNGEN --------------------

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _addressController;
  late final TextEditingController _nameController;

  @override
  void initState() {
    super.initState();
    _addressController = TextEditingController(text: appSettings.myAddress);
    _nameController = TextEditingController(text: appSettings.driverName);
  }

  @override
  void dispose() {
    _addressController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('settings'))),
      body: AnimatedBuilder(
        animation: appSettings,
        builder: (context, _) {
          return ListView(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                child: Text(tr('design'), style: const TextStyle(fontSize: 11, color: Colors.grey, letterSpacing: 0.6)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.dark_mode_outlined),
                title: Text(tr('dark_mode')),
                subtitle: Text(tr('dark_mode_subtitle')),
                value: appSettings.themeMode == ThemeMode.dark,
                onChanged: (v) => appSettings.toggleDarkMode(v),
              ),
              ListTile(
                leading: const Icon(Icons.language_outlined),
                title: Text(tr('language')),
                subtitle: Text(appSettings.language.nativeName),
                onTap: () => _showLanguagePicker(context),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
                child: Text(tr('tours_section'), style: const TextStyle(fontSize: 11, color: Colors.grey, letterSpacing: 0.6)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _nameController,
                  decoration: InputDecoration(
                    labelText: tr('driver_name_label'),
                    helperText: tr('driver_name_helper'),
                    helperMaxLines: 2,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (v) => appSettings.setDriverName(v),
                ),
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _addressController,
                  decoration: InputDecoration(
                    labelText: tr('my_address_label'),
                    helperText: tr('my_address_helper'),
                    helperMaxLines: 3,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (v) => appSettings.setMyAddress(v),
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: Text(tr('voice_section'), style: const TextStyle(fontSize: 11, color: Colors.grey, letterSpacing: 0.6)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.record_voice_over_outlined),
                title: Text(tr('sync_voice_title')),
                subtitle: Text(tr('sync_voice_subtitle')),
                value: appSettings.syncVoiceEnabled,
                onChanged: (v) => appSettings.toggleSyncVoice(v),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.waving_hand_outlined),
                title: Text(tr('startup_greeting_title')),
                subtitle: Text(tr('startup_greeting_subtitle')),
                value: appSettings.startupGreetingEnabled,
                onChanged: (v) => appSettings.toggleStartupGreeting(v),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// -------------------- HILFE --------------------

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('help'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _HelpSection(
            icon: Icons.route_outlined,
            title: tr('help_new_tour_title'),
            body: tr('help_new_tour_body'),
          ),
          _HelpSection(
            icon: Icons.edit_calendar_outlined,
            title: tr('help_edit_tour_title'),
            body: tr('help_edit_tour_body'),
          ),
          _HelpSection(
            icon: Icons.upload_file_outlined,
            title: tr('help_attachments_title'),
            body: tr('help_attachments_body'),
          ),
          _HelpSection(
            icon: Icons.sync,
            title: tr('help_maps_title'),
            body: tr('help_maps_body'),
          ),
          _HelpSection(
            icon: Icons.system_update_alt,
            title: tr('help_updates_title'),
            body: tr('help_updates_body'),
          ),
          _HelpSection(
            icon: Icons.dark_mode_outlined,
            title: tr('help_appearance_title'),
            body: tr('help_appearance_body'),
          ),
          _HelpSection(
            icon: Icons.language_outlined,
            title: tr('help_language_title'),
            body: tr('help_language_body'),
          ),
        ],
      ),
    );
  }
}

/// -------------------- SUPPORT --------------------

class SupportScreen extends StatefulWidget {
  const SupportScreen({super.key});

  @override
  State<SupportScreen> createState() => _SupportScreenState();
}

class _SupportScreenState extends State<SupportScreen> {
  final _supportController = TextEditingController();
  bool _sendingSupport = false;

  @override
  void dispose() {
    _supportController.dispose();
    super.dispose();
  }

  Future<void> _rememberSupportTicket(String ticketId, String question) async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getStringList('support_pending_tickets_v1') ?? [];
    pending.add(jsonEncode({'id': ticketId, 'question': question}));
    await prefs.setStringList('support_pending_tickets_v1', pending);
  }

  Future<void> _sendSupportMessage() async {
    final message = _supportController.text.trim();
    if (message.isEmpty || _sendingSupport) return;
    setState(() => _sendingSupport = true);

    // Wird still im Hintergrund per E-Mail verschickt (kein WhatsApp/keine
    // App öffnet sich, keine Telefonnummer wird preisgegeben). Der Name aus
    // den Einstellungen wird mitgeschickt, damit klar ist, von wem die
    // Nachricht stammt. Zusätzlich wird ein anonymes "Ticket" in einer
    // Cloud-Datenbank angelegt, über das eine Antwort zurück in diese App
    // geliefert werden kann, ohne dass Absender und Empfänger sich kennen
    // müssen.
    final driverName = appSettings.driverName.trim();
    try {
      // Die Support-Nachricht selbst (Name-Platzhalter, Antwort-Hinweis,
      // Betreff) wird bewusst immer auf Deutsch verschickt, unabhängig von
      // der in der App gewählten Sprache — unabhängig davon, wer schreibt.
      const noNameGerman = '(kein Name hinterlegt)';
      final ticketId = await createSupportTicket(
        name: driverName.isNotEmpty ? driverName : noNameGerman,
        message: message,
      );
      final replyHint = ticketId != null
          ? '\n\nAntworten: https://benjaminstockey-a11y.github.io/fahrplanorganizer-info/support-reply.html?id=$ticketId'
          : '';
      final response = await http
          .post(
            Uri.parse('https://formspree.io/f/xgaezgpb'),
            headers: {'Accept': 'application/json'},
            body: {
              'name': driverName.isNotEmpty ? driverName : noNameGerman,
              'message': '$message$replyHint',
              '_subject': 'Fahrplanorganizer – Frage/Anregung',
            },
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200 || response.statusCode == 202) {
        if (ticketId != null) await _rememberSupportTicket(ticketId, message);
      }
      if (!mounted) return;
      if (response.statusCode == 200 || response.statusCode == 202) {
        _supportController.clear();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('message_sent'))),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('message_send_failed_retry'))),
        );
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('message_send_failed_network'))),
      );
    } finally {
      if (mounted) setState(() => _sendingSupport = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('support_title'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            tr('support_intro'),
            style: const TextStyle(fontSize: 13, color: Colors.grey, height: 1.5),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _supportController,
            maxLines: 4,
            decoration: InputDecoration(
              hintText: tr('your_message_hint'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _sendingSupport ? null : _sendSupportMessage,
            icon: _sendingSupport
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.send, size: 18),
            label: Text(_sendingSupport ? tr('sending') : tr('send')),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC9622A),
              minimumSize: const Size.fromHeight(44),
            ),
          ),
        ],
      ),
    );
  }
}

/// -------------------- SUPPORT-ANTWORTEN --------------------

class SupportReplyScreen extends StatefulWidget {
  const SupportReplyScreen({super.key});
  @override
  State<SupportReplyScreen> createState() => _SupportReplyScreenState();
}

class _SupportReplyScreenState extends State<SupportReplyScreen> {
  List<SupportReply> _entries = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    unawaited(checkSupportReplies());
    unawaited(checkBroadcastMessages());
    final entries = await SupportReplyStore.load();
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
    });
    await SupportReplyStore.markAllRead();
    await supportReplyStatus.refresh();
  }

  Future<void> _delete(SupportReply entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('student_overview_delete_title')),
        content: Text(tr('support_reply_delete_confirm')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('cancel'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('delete'), style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await SupportReplyStore.remove(entry.id);
    await _load();
  }

  String _formatDate(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return '';
    final local = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.day)}.${two(local.month)}.${local.year} ${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('support_replies_menu'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _entries.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      tr('support_replies_empty'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: _entries.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (context, i) {
                    final e = _entries[i];
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _formatDate(e.answeredAt),
                                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 20),
                                  onPressed: () => _delete(e),
                                ),
                              ],
                            ),
                            if (e.question.isNotEmpty) ...[
                              Text(
                                tr('support_reply_your_question'),
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.grey),
                              ),
                              const SizedBox(height: 2),
                              Text(e.question, style: const TextStyle(fontSize: 13, color: Colors.grey)),
                              const SizedBox(height: 10),
                            ],
                            Text(
                              tr(e.question.isEmpty ? 'support_broadcast_title' : 'support_reply_title'),
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 2),
                            Text(e.reply, style: const TextStyle(fontSize: 14)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}

class _HelpSection extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  const _HelpSection({required this.icon, required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            childrenPadding: const EdgeInsets.fromLTRB(58, 0, 16, 16),
            expandedAlignment: Alignment.centerLeft,
            leading: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: const Color(0x1F294778),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, size: 17, color: context.fp.brandText),
            ),
            title: Text(title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(body, style: TextStyle(fontSize: 13.5, height: 1.5, color: context.fp.inkMuted)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// -------------------- UPDATES --------------------

class UpdatesSheet extends StatefulWidget {
  const UpdatesSheet({super.key});
  @override
  State<UpdatesSheet> createState() => _UpdatesSheetState();
}

class _UpdatesSheetState extends State<UpdatesSheet> {
  bool _checking = false;
  bool _found = false;
  bool _checkedOnce = false;
  bool _downloading = false;
  double _progress = 0;
  String? _error;
  String _installedVersion = '…';
  String? _latestVersion;
  String? _apkUrl;

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => _installedVersion = info.version);
    });
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final response = await http.get(Uri.parse(kUpdateVersionUrl)).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw Exception('Status ${response.statusCode}');
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final latest = data['version'] as String;
      final apkUrl = data['apk_url'] as String?;
      final found = compareVersions(latest, _installedVersion) > 0;
      setState(() {
        _checking = false;
        _checkedOnce = true;
        _latestVersion = latest;
        _apkUrl = apkUrl;
        _found = found;
      });
      updateStatus.latestVersion = latest;
      updateStatus.apkUrl = apkUrl;
      updateStatus.hasUpdate = found;
      updateStatus.notifyListeners();
    } catch (e) {
      setState(() {
        _checking = false;
        _checkedOnce = true;
        _found = false;
        _error = tr('update_server_unreachable');
      });
    }
  }

  Future<void> _downloadAndInstall() async {
    setState(() {
      _downloading = true;
      _progress = 0;
      _error = null;
    });

    try {
      // Hinweis: Der Vorab-Check über permission_handler ist auf manchen
      // Android-Versionen unzuverlässig (Future löst nie auf). Android
      // fragt beim Öffnen der APK-Datei ohnehin automatisch nach der
      // Installationserlaubnis, falls nötig — deshalb hier kein Vorab-Check.
      if (_apkUrl == null) {
        setState(() {
          _downloading = false;
          _error = tr('no_download_url');
        });
        return;
      }

      final error = await downloadAndInstallUpdate(_apkUrl!, (progress) {
        if (mounted) setState(() => _progress = progress);
      });
      if (!mounted) return;
      setState(() {
        _downloading = false;
        if (error != null) _error = tr(error.$1, error.$2);
      });
    } catch (e) {
      setState(() {
        _downloading = false;
        _error = tr('download_failed_generic', {'error': '$e'});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: DraggableScrollableSheet(
        initialChildSize: 0.7,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) => ListView(
          controller: scrollController,
          padding: const EdgeInsets.all(20),
          children: [
            Text(tr('updates'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: context.fp.surfaceMuted,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.fp.line),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr('version_label', {'version': _installedVersion}),
                          style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(tr('installed'), style: const TextStyle(fontSize: 10.5, color: Colors.grey)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: _found ? const Color(0x29C9622A) : const Color(0x293F7D4F),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      _found
                          ? tr('update_available_badge')
                          : (_checkedOnce ? tr('up_to_date_badge') : tr('not_checked_badge')),
                      style: TextStyle(color: _found ? const Color(0xFFC9622A) : const Color(0xFF3F7D4F), fontSize: 10),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: _checking ? null : _check,
              icon: _checking
                  ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.sync, size: 16),
              label: Text(_checking ? tr('checking_updates') : (_found ? tr('check_again') : tr('check_for_updates'))),
              style: ElevatedButton.styleFrom(
                backgroundColor: kBrandPrimary,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            if (_found) ...[
              const SizedBox(height: 14),
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _downloading ? null : _downloadAndInstall,
                child: Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: const Color(0x1AC9622A),
                    border: Border.all(color: const Color(0xFFC9622A)),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(color: const Color(0xFFC9622A), borderRadius: BorderRadius.circular(9)),
                        child: _downloading
                            ? const Padding(
                                padding: EdgeInsets.all(8),
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.arrow_downward, color: Colors.white, size: 17),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _downloading ? tr('downloading') : tr('version_available', {'version': _latestVersion ?? ''}),
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                            ),
                            Text(
                              _downloading
                                  ? tr('download_progress', {'percent': (_progress * 100).toStringAsFixed(0)})
                                  : tr('new_major_version'),
                              style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                      if (!_downloading) const Icon(Icons.chevron_right, color: Color(0xFFC9622A)),
                    ],
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
              ],
            ] else if (_checkedOnce && !_checking) ...[
              const SizedBox(height: 14),
              if (_error != null)
                Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12))
              else
                Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: const Color(0x1A3F7D4F),
                    border: Border.all(color: const Color(0xFF3F7D4F)),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(color: const Color(0xFF3F7D4F), borderRadius: BorderRadius.circular(9)),
                        child: const Icon(Icons.check, color: Colors.white, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(tr('up_to_date_badge'), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                            Text(tr('up_to_date_body'), style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}


/// -------------------- ANHANG ANZEIGEN (Web-App) --------------------
///
/// Im Browser gibt es keine "Öffnen mit"-App wie auf Android — PDFs und
/// Fotos werden deshalb direkt in der App angezeigt (mit Zoom per Fingern).
class AttachmentViewerScreen extends StatefulWidget {
  final TourAttachment attachment;
  const AttachmentViewerScreen({super.key, required this.attachment});

  @override
  State<AttachmentViewerScreen> createState() => _AttachmentViewerScreenState();
}

class _AttachmentViewerScreenState extends State<AttachmentViewerScreen> {
  pdfx.PdfControllerPinch? _pdfController;
  Uint8List? _imageBytes;
  String? _error;

  bool get _isPdf => widget.attachment.fileName.toLowerCase().endsWith('.pdf');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await readStoredFile(widget.attachment.localPath);
      if (bytes == null) throw Exception(tr('file_unreadable'));
      if (!mounted) return;
      setState(() {
        if (_isPdf) {
          _pdfController = pdfx.PdfControllerPinch(document: pdfx.PdfDocument.openData(bytes));
        } else {
          _imageBytes = bytes;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _pdfController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_error != null) {
      body = Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)));
    } else if (_pdfController != null) {
      body = pdfx.PdfViewPinch(controller: _pdfController!);
    } else if (_imageBytes != null) {
      body = InteractiveViewer(maxScale: 6, child: Center(child: Image.memory(_imageBytes!)));
    } else {
      body = const Center(child: CircularProgressIndicator());
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.attachment.fileName, overflow: TextOverflow.ellipsis)),
      backgroundColor: const Color(0xFF2A2A2A),
      body: body,
    );
  }
}
