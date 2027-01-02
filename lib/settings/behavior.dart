import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import '../main.dart';
import '../worker/haptic.dart';
import 'page.dart';

class ScreenSettingsBehavior extends StatefulWidget {
  const ScreenSettingsBehavior({super.key});

  @override
  State<ScreenSettingsBehavior> createState() => _ScreenSettingsBehaviorState();
}

class _ScreenSettingsBehaviorState extends State<ScreenSettingsBehavior>
    with WidgetsBindingObserver {
  static const _defaultPrompt = 'You are a helpful assistant';
  final _prompt =
      TextEditingController(text: prefs?.getString('system') ?? _defaultPrompt);
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_debounce != null && state != AppLifecycleState.resumed) _savePrompt();
  }

  void _savePrompt() {
    _debounce?.cancel();
    _debounce = null;
    final text = _prompt.text.trim().isEmpty ? _defaultPrompt : _prompt.text;
    if (text != (prefs?.getString('system') ?? _defaultPrompt)) {
      prefs?.setString('system', text);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_debounce != null) _savePrompt();
    _prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    final enabled = prefs!.getBool('useSystem') ?? true;
    return SettingsPage(title: labels.settingsTitleBehavior, children: [
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(labels.settingsUseSystem),
        subtitle: Text(labels.settingsUseSystemDescription),
        value: enabled,
        onChanged: (value) {
          selectionHaptic();
          _savePrompt();
          prefs!.setBool('useSystem', value);
          setState(() {});
        },
      ),
      const SizedBox(height: 16),
      TextField(
        enabled: enabled,
        controller: _prompt,
        keyboardType: TextInputType.multiline,
        minLines: 3,
        maxLines: 8,
        onChanged: (_) {
          _debounce?.cancel();
          _debounce = Timer(const Duration(milliseconds: 350), _savePrompt);
        },
        decoration: InputDecoration(
          labelText: labels.settingsSystemMessage,
          alignLabelWithHint: true,
          hintText: _defaultPrompt,
          suffixIcon: IconButton(
            tooltip: labels.tooltipSave,
            onPressed: enabled
                ? () {
                    selectionHaptic();
                    _savePrompt();
                    if (_prompt.text.trim().isEmpty) {
                      _prompt.text = _defaultPrompt;
                    }
                    FocusScope.of(context).unfocus();
                  }
                : null,
            icon: const Icon(Icons.save_rounded),
          ),
          border: const OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 8),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(labels.settingsDisableMarkdown),
        value: enabled && (prefs!.getBool('noMarkdown') ?? false),
        onChanged: enabled
            ? (value) {
                selectionHaptic();
                prefs!.setBool('noMarkdown', value);
                setState(() {});
              }
            : null,
      ),
      const Divider(),
      Text(labels.settingsSavedAutomatically,
          style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}
