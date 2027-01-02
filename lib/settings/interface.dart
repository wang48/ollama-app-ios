import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/gen/app_localizations.dart';
import '../main.dart';
import '../worker/desktop.dart';
import '../worker/haptic.dart';
import '../worker/theme.dart';
import 'page.dart';

class ScreenSettingsInterface extends StatefulWidget {
  const ScreenSettingsInterface({super.key});

  @override
  State<ScreenSettingsInterface> createState() =>
      _ScreenSettingsInterfaceState();
}

class _ScreenSettingsInterfaceState extends State<ScreenSettingsInterface> {
  int get _keepAlive {
    final value = int.tryParse(prefs!.getString('keepAlive') ?? '');
    if (value == -1 || value == 0) return value!;
    if (value == null || value < 60 || value > 3600) return 300;
    return value;
  }

  Future<void> _chooseDuration() async {
    final labels = AppLocalizations.of(context)!;
    final current = _keepAlive;
    var mode = current > 0 ? 1 : current;
    var minutes = current > 0 ? current ~/ 60 : 5;
    selectionHaptic();
    final seconds = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, refresh) {
        Widget option(int value, String text) => RadioListTile<int>(
              contentPadding: EdgeInsets.zero,
              title: Text(text),
              value: value,
              groupValue: mode,
              onChanged: (_) => refresh(() => mode = value),
            );
        return AlertDialog(
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            option(-1, labels.settingsKeepModelLoadedAlways),
            option(0, labels.settingsKeepModelLoadedNever),
            option(1, labels.settingsKeepModelLoadedSet('$minutes')),
            Slider(
              value: minutes.toDouble(),
              min: 1,
              max: 60,
              divisions: 59,
              label: '$minutes',
              onChanged: (value) => refresh(() {
                mode = 1;
                minutes = value.round();
              }),
            ),
          ]),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(context, mode == 1 ? minutes * 60 : mode),
              child: Text(labels.tooltipSave),
            ),
          ],
        );
      }),
    );
    if (!mounted || seconds == null || seconds == current) return;
    prefs!.setString('keepAlive', '$seconds');
    setState(() {});
  }

  Widget _switch(String label, String key,
      {bool initial = true, bool enabled = true}) {
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      value: enabled && (prefs!.getBool(key) ?? initial),
      onChanged: enabled
          ? (value) {
              prefs!.setBool(key, value);
              selectionHaptic();
              setState(() {});
            }
          : null,
    );
  }

  Widget _choices(
      Map<String, String> options, String selected, ValueChanged<String> save) {
    return SegmentedButton<String>(
      segments: [
        for (final option in options.entries)
          ButtonSegment(
              value: option.key,
              label: Text(option.value, textAlign: TextAlign.center)),
      ],
      selected: {options.containsKey(selected) ? selected : options.keys.first},
      showSelectedIcon: false,
      onSelectionChanged: (values) {
        selectionHaptic();
        save(values.single);
        setState(() {});
      },
    );
  }

  Future<void> _openIssue() async {
    try {
      if (await launchUrl(
          Uri.https('github.com', '/JHubi1/ollama-app/issues/26'))) {
        return;
      }
    } on Exception {
      // A browser may not be available on a restricted device.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AppLocalizations.of(context)!.settingsUpdateIssue),
        showCloseIcon: true,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    final seconds = _keepAlive;
    return SettingsPage(title: labels.settingsTitleInterface, children: [
      _switch(labels.settingsShowModelTags, 'modelTags', initial: false),
      _switch(labels.settingsPreloadModels, 'preloadModel',
          enabled: seconds != 0),
      _switch(labels.settingsResetOnModelChange, 'resetOnModelSelect'),
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(switch (seconds) {
          -1 => labels.settingsKeepModelLoadedAlways,
          0 => labels.settingsKeepModelLoadedNever,
          _ => labels.settingsKeepModelLoadedSet('${seconds ~/ 60}'),
        }),
        trailing: const Icon(Icons.snooze_rounded),
        onTap: _chooseDuration,
      ),
      const Divider(height: 32),
      _choices({
        'stream': labels.settingsRequestTypeStream,
        'request': labels.settingsRequestTypeRequest,
      }, prefs!.getString('requestType') ?? 'stream', (value) {
        prefs!.setString('requestType', value);
      }),
      const SizedBox(height: 8),
      _switch(labels.settingsGenerateTitles, 'generateTitles'),
      _switch(labels.settingsEnableEditing, 'enableEditing'),
      _switch(labels.settingsAskBeforeDelete, 'askBeforeDeletion'),
      _switch(labels.settingsShowTips, 'tips'),
      const Divider(height: 32),
      const _TimeoutSlider(),
      const Divider(height: 32),
      _switch(labels.settingsEnableHapticFeedback, 'enableHaptic'),
      if (desktopFeature())
        _switch(labels.settingsMaximizeOnStart, 'maximizeOnStart',
            initial: false),
      const SizedBox(height: 8),
      _choices({
        'dark': labels.settingsBrightnessDark,
        'system': labels.settingsBrightnessSystem,
        'light': labels.settingsBrightnessLight,
      }, themeMode().name, (value) {
        prefs!.setString('brightness', value);
        setMainAppState?.call(() {});
      }),
      if (colorSchemeLight != null && colorSchemeDark != null) ...[
        const SizedBox(height: 8),
        _choices({
          'device': labels.settingsThemeDevice,
          'ollama': labels.settingsThemeOllama,
        }, (prefs!.getBool('useDeviceTheme') ?? false) ? 'device' : 'ollama',
            (value) {
          prefs!.setBool('useDeviceTheme', value == 'device');
          setMainAppState?.call(() {});
        }),
      ],
      const Divider(height: 32),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(labels.settingsTemporaryFixes),
        children: [
          Text(labels.settingsTemporaryFixesInstructions),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(labels.settingsCodeBlockScroll),
            secondary: IconButton(
              tooltip: labels.settingsGithub,
              icon: const Icon(Icons.open_in_new_rounded),
              onPressed: _openIssue,
            ),
            value: prefs!.getBool('fixCodeblockScroll') ?? false,
            onChanged: (value) {
              selectionHaptic();
              prefs!.setBool('fixCodeblockScroll', value);
              setState(() {});
            },
          ),
        ],
      ),
    ]);
  }
}

// Keep drag updates local and perform one preference write per gesture.
class _TimeoutSlider extends StatefulWidget {
  const _TimeoutSlider();

  @override
  State<_TimeoutSlider> createState() => _TimeoutSliderState();
}

class _TimeoutSliderState extends State<_TimeoutSlider> {
  double _multiplier = (prefs!.getDouble('timeoutMultiplier') ?? 1.0)
      .clamp(0.5, 10.0)
      .toDouble();

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    final style = Theme.of(context).textTheme;
    final value = _multiplier.toStringAsFixed(1);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(labels.settingsTimeoutMultiplier, style: style.titleMedium),
      Text(labels.settingsTimeoutMultiplierDescription, style: style.bodySmall),
      Slider(
        value: _multiplier,
        min: 0.5,
        divisions: 19,
        max: 10,
        label: '$value×',
        onChanged: (value) => setState(() => _multiplier = value),
        onChangeEnd: (value) {
          selectionHaptic();
          prefs!.setDouble('timeoutMultiplier', value);
        },
      ),
      Text(
          '${labels.settingsTimeoutMultiplierExample} $value × 30s = ${(_multiplier * 30).round()}s',
          style: style.bodySmall),
    ]);
  }
}
