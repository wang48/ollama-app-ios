import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../l10n/gen/app_localizations.dart';
import '../main.dart' show prefs;
import '../worker/haptic.dart';
import '../worker/voice.dart';
import 'page.dart';

class ScreenSettingsVoice extends StatefulWidget {
  const ScreenSettingsVoice({super.key});

  @override
  State<ScreenSettingsVoice> createState() => _ScreenSettingsVoiceState();
}

class _ScreenSettingsVoiceState extends State<ScreenSettingsVoice>
    with WidgetsBindingObserver {
  bool _loading = false;
  bool _refreshPending = false;
  VoiceAccess _access = VoiceAccess.denied;
  List<LocaleName> _languages = const [];
  List<String> _voices = const [];
  LocaleName? _language;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_loading) {
      // A permission dialog can resume the app while a check is in progress.
      _refreshPending = true;
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _load({bool enable = false}) async {
    if (_loading) return;
    setState(() => _loading = true);
    var request = enable;
    do {
      _refreshPending = false;
      var access = await prepareVoice(
        request: request,
        canRequest: () => mounted && ModalRoute.of(context)?.isCurrent == true,
      );
      request = false;
      if (!mounted) return;
      List<LocaleName> languages = const [];
      List<String> voices = const [];
      LocaleName? selected;
      if (!_refreshPending && access == VoiceAccess.ready) {
        try {
          final locales = await voiceLocales(prefs!.getString('voiceLanguage'));
          languages = locales.languages;
          selected = locales.selected;
          voices = await spokenLanguages();
          if (selected == null) access = VoiceAccess.unavailable;
        } on Exception {
          access = VoiceAccess.unavailable;
        }
      }
      if (!mounted) return;
      if (_refreshPending) continue;
      if (enable &&
          access == VoiceAccess.ready &&
          ModalRoute.of(context)?.isCurrent == true) {
        prefs!.setBool('voiceModeEnabled', true);
      }
      setState(() {
        _access = access;
        _languages = languages;
        _language = selected;
        _voices = voices;
        _loading = false;
      });
    } while (_refreshPending);
  }

  Future<void> _enable() async {
    if (_loading) return;
    if (_access == VoiceAccess.settings) {
      try {
        if (await openAppSettings()) return;
      } on Exception {
        // A restricted device might not allow launching Settings.
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(AppLocalizations.of(context)!.settingsVoicePermissionNot),
          showCloseIcon: true,
        ));
      }
      return;
    }
    await _load(enable: true);
  }

  void _toggleVoice(bool value) {
    selectionHaptic();
    if (value) {
      _enable();
    } else {
      prefs!.setBool('voiceModeEnabled', false);
      setState(() {});
    }
  }

  Future<void> _selectLanguage() async {
    selectionHaptic();
    // Keep a stable snapshot if iOS refreshes the permission/locale list
    // while this sheet is open.
    final languages = _languages;
    final selected = await showModalBottomSheet<LocaleName>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => ListView.builder(
        itemCount: languages.length,
        itemBuilder: (context, index) {
          final language = languages[index];
          final selected = language == _language;
          return ListTile(
            title: Text(language.name),
            subtitle: Text(language.localeId),
            selected: selected,
            trailing: selected
                ? const Icon(Icons.check_rounded)
                : matchVoiceLocale(language.localeId, _voices) != null
                    ? const Icon(Icons.volume_up_outlined)
                    : null,
            onTap: () => Navigator.pop(context, language),
          );
        },
      ),
    );
    if (!mounted ||
        selected == null ||
        _loading ||
        _access != VoiceAccess.ready ||
        !_languages.contains(selected)) {
      return;
    }
    prefs!.setString('voiceLanguage', selected.localeId);
    setState(() => _language = selected);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final enabled = prefs!.getBool('voiceModeEnabled') ?? false;
    final disabled = _loading || !enabled || _access != VoiceAccess.ready;

    Widget setting(String title, String key) => SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(title),
          value: prefs!.getBool(key) ?? true,
          onChanged: disabled
              ? null
              : (value) {
                  selectionHaptic();
                  prefs!.setBool(key, value);
                  setState(() {});
                },
        );

    return SettingsPage(title: strings.settingsTitleVoice, children: [
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(strings.settingsVoiceEnable),
        value: enabled,
        onChanged: _loading ? null : _toggleVoice,
      ),
      if (_loading)
        LinearProgressIndicator(
            semanticsLabel: strings.settingsVoicePermissionLoading)
      else if (_access != VoiceAccess.ready)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.info_outline_rounded),
          title: Text(switch (_access) {
            VoiceAccess.settings => strings.voiceOpenSettings,
            VoiceAccess.unavailable => strings.settingsVoiceNotSupported,
            _ => strings.settingsVoicePermissionNot,
          }),
          subtitle: _access == VoiceAccess.settings
              ? Text(strings.settingsVoicePermissionNot)
              : null,
          onTap: _enable,
        )
      else if (enabled &&
          matchVoiceLocale(_language?.localeId, _voices) == null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.volume_off_rounded),
          title: Text(strings.settingsVoiceTtsNotSupported),
          subtitle: Text(strings.settingsVoiceTtsNotSupportedDescription),
          onTap: _selectLanguage,
        ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(_language?.name ?? strings.settingsVoiceNoLanguage),
        leading: const Icon(Icons.language_rounded),
        trailing: const Icon(Icons.chevron_right_rounded),
        enabled: !disabled,
        onTap: _selectLanguage,
      ),
      const Divider(),
      setting(strings.settingsVoiceLimitLanguage, 'voiceLimitLanguage'),
      setting(strings.settingsVoicePunctuation, 'aiPunctuation'),
      const Divider(),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.info_outline_rounded),
        title: Text(strings.settingsExperimentalBetaFeature),
        onLongPress: () {
          selectionHaptic();
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(strings.settingsExperimentalBetaDescription),
            showCloseIcon: true,
          ));
        },
      ),
    ]);
  }
}
