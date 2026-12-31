import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../l10n/gen/app_localizations.dart';
import '../main.dart' show prefs;
import '../screen_settings.dart';
import '../worker/haptic.dart';
import '../worker/voice.dart';

class ScreenSettingsVoice extends StatefulWidget {
  const ScreenSettingsVoice({super.key});

  @override
  State<ScreenSettingsVoice> createState() => _ScreenSettingsVoiceState();
}

class _ScreenSettingsVoiceState extends State<ScreenSettingsVoice>
    with WidgetsBindingObserver {
  bool _loading = false;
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
    if (state == AppLifecycleState.resumed) _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _load({bool enable = false}) async {
    if (_loading) return;
    setState(() => _loading = true);
    var access = await prepareVoice(request: enable);
    List<LocaleName> languages = const [];
    List<String> voices = const [];
    LocaleName? selected;
    if (access == VoiceAccess.ready) {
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
    if (enable && access == VoiceAccess.ready) {
      prefs!.setBool('voiceModeEnabled', true);
    }
    setState(() {
      _access = access;
      _languages = languages;
      _language = selected;
      _voices = voices;
      _loading = false;
    });
  }

  Future<void> _enable() async {
    if (_loading) return;
    if (_access == VoiceAccess.settings) {
      await openAppSettings();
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
    final selected = await showModalBottomSheet<LocaleName>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => ListView.builder(
        itemCount: _languages.length,
        itemBuilder: (context, index) {
          final language = _languages[index];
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
    if (!mounted || selected == null) return;
    prefs!.setString('voiceLanguage', selected.localeId);
    setState(() => _language = selected);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final enabled = prefs!.getBool('voiceModeEnabled') ?? false;
    final disabled = _loading || !enabled || _access != VoiceAccess.ready;

    return WindowBorder(
      color: colors.surface,
      child: Scaffold(
        appBar: AppBar(
          title: Badge(
            label: Text(strings.settingsExperimentalBeta),
            offset: const Offset(20, -4),
            backgroundColor: colors.primary,
            textColor: colors.onPrimary,
            child: Text(strings.settingsTitleVoice),
          ),
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    children: [
                      if (_loading)
                        LinearProgressIndicator(
                          semanticsLabel:
                              strings.settingsVoicePermissionLoading,
                        )
                      else if (_access != VoiceAccess.ready)
                        button(
                          switch (_access) {
                            VoiceAccess.settings => strings.voiceOpenSettings,
                            VoiceAccess.unavailable =>
                              strings.settingsVoiceNotSupported,
                            _ => strings.settingsVoicePermissionNot,
                          },
                          Icons.info_outline_rounded,
                          _enable,
                        )
                      else if (enabled &&
                          matchVoiceLocale(_language?.localeId, _voices) ==
                              null)
                        button(
                          strings.settingsVoiceTtsNotSupported,
                          Icons.volume_off_rounded,
                          () => ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                strings.settingsVoiceTtsNotSupportedDescription,
                              ),
                              showCloseIcon: true,
                            ),
                          ),
                        ),
                      toggle(
                        context,
                        strings.settingsVoiceEnable,
                        enabled,
                        _toggleVoice,
                        disabled: _loading,
                      ),
                      button(
                        _language?.name ?? strings.settingsVoiceNoLanguage,
                        Icons.language_rounded,
                        _selectLanguage,
                        disabled: disabled,
                      ),
                      titleDivider(),
                      toggle(
                        context,
                        strings.settingsVoiceLimitLanguage,
                        prefs!.getBool('voiceLimitLanguage') ?? true,
                        (value) {
                          selectionHaptic();
                          prefs!.setBool('voiceLimitLanguage', value);
                          setState(() {});
                        },
                        disabled: disabled,
                      ),
                      toggle(
                        context,
                        strings.settingsVoicePunctuation,
                        prefs!.getBool('aiPunctuation') ?? true,
                        (value) {
                          selectionHaptic();
                          prefs!.setBool('aiPunctuation', value);
                          setState(() {});
                        },
                        disabled: disabled,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                button(
                  strings.settingsExperimentalBetaFeature,
                  Icons.warning_rounded,
                  null,
                  color: Colors.orange.harmonizeWith(colors.primary),
                  onLongTap: () {
                    selectionHaptic();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          strings.settingsExperimentalBetaDescription,
                        ),
                        showCloseIcon: true,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
