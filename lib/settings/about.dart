import 'package:flutter/material.dart';
import 'package:simple_icons/simple_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/gen/app_localizations.dart';
import '../main.dart';
import '../screen_settings.dart';
import '../worker/haptic.dart';
import '../worker/update.dart';
import 'page.dart';

class ScreenSettingsAbout extends StatefulWidget {
  const ScreenSettingsAbout({super.key, this.updates});

  final UpdateChecker? updates;

  @override
  State<ScreenSettingsAbout> createState() => _ScreenSettingsAboutState();
}

class _ScreenSettingsAboutState extends State<ScreenSettingsAbout> {
  UpdateChecker get _updates => widget.updates ?? appUpdates;

  @override
  void initState() {
    super.initState();
    _updates.loadVersion();
  }

  Future<void> _open(Uri uri) async {
    selectionHaptic();
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } on Exception {
      // The App Store or browser can be unavailable on a restricted device.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(AppLocalizations.of(context)!.settingsUpdateIssue),
      showCloseIcon: true,
    ));
  }

  Future<void> _showRelease() async {
    final labels = AppLocalizations.of(context)!;
    final notes = _updates.notes;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(labels.settingsUpdateDialogTitle),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GetOAI v${_updates.latest} · App Store'),
            if (notes != null && notes.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(labels.settingsUpdateChangeLog,
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(notes),
            ]
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(labels.settingsUpdateDialogCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(labels.settingsUpdateDialogUpdate),
          ),
        ],
      ),
    );
    if (mounted && accepted == true) await _open(storePage);
  }

  Widget _updateAction(AppLocalizations labels) {
    final status = _updates.status;
    final label = switch (status) {
      UpdateStatus.idle => labels.settingsUpdateCheck,
      UpdateStatus.checking => labels.settingsUpdateChecking,
      UpdateStatus.current => labels.settingsUpdateLatest,
      UpdateStatus.available =>
        labels.settingsUpdateAvailable(_updates.latest!),
      UpdateStatus.rateLimited => labels.settingsUpdateRateLimit,
      UpdateStatus.failed => labels.settingsUpdateIssue,
    };
    final icon = switch (status) {
      UpdateStatus.available => Icons.system_update_rounded,
      UpdateStatus.failed || UpdateStatus.rateLimited => Icons.refresh_rounded,
      _ => Icons.update_rounded,
    };
    return button(
        label,
        icon,
        status == UpdateStatus.checking
            ? null
            : () {
                selectionHaptic();
                if (status == UpdateStatus.available) {
                  _showRelease();
                } else {
                  _updates.check();
                }
              });
  }

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: _updates,
      builder: (context, _) => SettingsPage(
        title: labels.settingsTitleAbout,
        children: [
          button(labels.settingsVersion(_updates.installed ?? '…'),
              Icons.verified_rounded, null),
          if (supportsUpdates) ...[
            button('GetOAI · App Store', Icons.open_in_new_rounded,
                () => _open(storePage)),
            _updateAction(labels),
            toggle(context, labels.settingsCheckForUpdates,
                prefs?.getBool(autoCheckKey) ?? false, (value) {
              selectionHaptic();
              prefs?.setBool(autoCheckKey, value);
              setState(() {});
            }),
          ],
          titleDivider(context: context),
          button(labels.settingsGithub, SimpleIcons.github,
              () => _open(Uri.parse(repoUrl))),
          button(labels.settingsReportIssue, Icons.report_rounded,
              () => _open(Uri.parse('$repoUrl/issues'))),
          button(labels.settingsLicenses, Icons.gavel_rounded, () {
            selectionHaptic();
            showLicensePage(
              context: context,
              applicationName: labels.appTitle,
              applicationVersion: _updates.installed,
              applicationIcon: const Padding(
                padding: EdgeInsets.all(16),
                child: ImageIcon(AssetImage('assets/logo512.png'), size: 48),
              ),
              applicationLegalese: 'Copyright 2024 JHubi1',
            );
          }),
        ],
      ),
    );
  }
}
