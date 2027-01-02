import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:version/version.dart';

import '../main.dart' show prefs;

const repoUrl = 'https://github.com/wang48/ollama-app-ios';
const _storeId = 6752573799;
final storePage = Uri.https('apps.apple.com', '/app/getoai/id$_storeId');
const autoCheckKey = 'checkUpdateOnSettingsOpen';
const _cacheKey = 'appStoreRelease';

enum UpdateStatus { idle, checking, current, available, rateLimited, failed }

final appUpdates = UpdateChecker();
bool get updateAvailable => appUpdates.status == UpdateStatus.available;
bool get supportsUpdates =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

Future<bool> checkUpdate() async {
  if (!supportsUpdates || !(prefs?.getBool(autoCheckKey) ?? false)) {
    return false;
  }
  return appUpdates.check(automatic: true);
}

/// One in-flight lookup shared by the launch badge and the About screen.
/// The checker never holds a page's BuildContext or setState callback.
class UpdateChecker extends ChangeNotifier {
  UpdateChecker({this.createClient, this.readVersion, this.timeout});

  final http.Client Function()? createClient;
  final Future<String> Function()? readVersion;
  final Duration? timeout;
  UpdateStatus status = UpdateStatus.idle;
  String? installed;
  String? latest;
  String? notes;

  Future<void>? _version;
  Future<bool>? _pending;

  Future<void> loadVersion() => _version ??= _loadVersion();

  Future<void> _loadVersion() async {
    try {
      final version = readVersion?.call() ??
          PackageInfo.fromPlatform().then((info) => info.version);
      installed = await version.timeout(const Duration(seconds: 5));
    } on Exception {
      _version = null;
    }
    notifyListeners();
  }

  Future<bool> check({bool automatic = false}) =>
      _pending ??= _check(automatic).whenComplete(() => _pending = null);

  Future<bool> _check(bool automatic) async {
    status = UpdateStatus.checking;
    notifyListeners();
    try {
      await loadVersion();
      final current = _parseVersion(installed);
      final country =
          WidgetsBinding.instance.platformDispatcher.locale.countryCode;
      if (automatic && _restoreCache(country)) {
        return _compare(current);
      }
      final url = Uri.https('itunes.apple.com', '/lookup', {
        'id': '$_storeId',
        if (country != null && country.length == 2) 'country': country,
      });
      final client = createClient?.call() ?? http.Client();
      final http.Response response;
      try {
        final multiplier = prefs?.getDouble('timeoutMultiplier') ?? 1;
        response = await client.get(url).timeout(timeout ??
            Duration(milliseconds: (5000 * multiplier.clamp(0.5, 10)).round()));
      } finally {
        client.close();
      }

      if (response.statusCode == 429 || response.statusCode == 403) {
        status = UpdateStatus.rateLimited;
        return false;
      }
      if (response.statusCode != 200) throw const FormatException();
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is! Map || data['results'] is! List) {
        throw const FormatException();
      }
      final entry = (data['results'] as List).whereType<Map>().firstWhere(
            (entry) => entry['trackId'] == _storeId,
            orElse: () => throw const FormatException(),
          );
      _readRelease(entry);
      final available = _compare(current);
      try {
        await prefs?.setString(
            _cacheKey,
            jsonEncode({
              'country': country,
              'checked': DateTime.now().millisecondsSinceEpoch,
              'version': latest,
              'releaseNotes': notes,
            }));
      } on Exception {
        // A failed cache write must not discard a valid response.
      }
      return available;
    } on Exception {
      status = UpdateStatus.failed;
      return false;
    } finally {
      notifyListeners();
    }
  }

  bool _compare(Version installed) {
    final available = _parseVersion(latest) > installed;
    status = available ? UpdateStatus.available : UpdateStatus.current;
    return available;
  }

  bool _restoreCache(String? country) {
    try {
      final raw = prefs?.getString(_cacheKey);
      if (raw == null) return false;
      final data = jsonDecode(raw);
      if (data is! Map || data['country'] != country) return false;
      final checked = data['checked'];
      if (checked is! int) return false;
      final age = DateTime.now().millisecondsSinceEpoch - checked;
      if (age < 0 || age >= const Duration(days: 1).inMilliseconds) {
        return false;
      }
      _readRelease(data);
      return true;
    } on FormatException {
      return false;
    }
  }

  void _readRelease(Map data) {
    final version = _parseVersion(data['version']);
    final changelog = data['releaseNotes'];
    latest = version.toString();
    notes = changelog is String ? changelog.trim() : null;
  }

  static Version _parseVersion(Object? value) {
    if (value is! String) throw const FormatException();
    final match = RegExp(r'^[vV]?(\d{1,9}(?:\.\d{1,9}){0,2})(?:\+[\w.-]+)?$')
        .firstMatch(value.trim());
    if (match == null) throw const FormatException();
    return Version.parse(match.group(1)!);
  }
}
