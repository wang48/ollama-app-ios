import 'dart:convert';

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:universal_html/html.dart' as html;

import '../l10n/gen/app_localizations.dart';
import '../main.dart' show allowMultipleChats, chatUuid, messages, prefs;
import '../worker/chat_store.dart';
import '../worker/desktop.dart';
import '../worker/haptic.dart';
import '../worker/sender.dart' show isGenerating;

const _jsonFiles = [
  XTypeGroup(
    label: 'JSON',
    extensions: ['json'],
    mimeTypes: ['application/json'],
    uniformTypeIdentifiers: ['public.json'],
  ),
];

Future<XFile?> _pickBackup() => openFile(acceptedTypeGroups: _jsonFiles);

bool get _mobile =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);

Future<bool> _saveBackup(String name, Uint8List bytes) async {
  if (_mobile) {
    // iOS exports a copy through UIDocumentPicker. The returned path is not a
    // writable desktop path, so the data must be supplied to the picker.
    final path = await FilePicker.platform.saveFile(
      fileName: name,
      type: FileType.custom,
      allowedExtensions: ['json'],
      bytes: bytes,
    );
    return path != null;
  }

  final destination = await getSaveLocation(
    acceptedTypeGroups: _jsonFiles,
    suggestedName: name,
  );
  if (destination == null) return false;
  final file = XFile.fromData(bytes, name: name, mimeType: 'application/json');
  try {
    // On the web XFile downloads a browser blob using the supplied name.
    await file.saveTo(destination.path);
    return true;
  } finally {
    if (kIsWeb) html.Url.revokeObjectUrl(file.path);
  }
}

class ScreenSettingsExport extends StatefulWidget {
  const ScreenSettingsExport({
    super.key,
    this.pickBackup = _pickBackup,
    this.saveBackup = _saveBackup,
  });

  final Future<XFile?> Function() pickBackup;
  final Future<bool> Function(String name, Uint8List bytes) saveBackup;

  @override
  State<ScreenSettingsExport> createState() => _ScreenSettingsExportState();
}

class _ScreenSettingsExportState extends State<ScreenSettingsExport> {
  bool _busy = false;

  bool get _active => mounted && ModalRoute.of(context)?.isCurrent == true;

  void _notify(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), showCloseIcon: true));
  }

  Future<void> _run(Future<void> Function(AppLocalizations) operation) async {
    if (_busy) return;
    selectionHaptic();
    final strings = AppLocalizations.of(context)!;
    setState(() => _busy = true);
    try {
      await operation(strings);
    } catch (_) {
      // Invalid data, denied file access and a failed preference write must
      // all leave the original conversation selected.
      if (_active) _notify(strings.backupError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export(AppLocalizations strings) async {
    final chats = prefs!.getStringList('chats') ?? [];
    if (chats.isEmpty) {
      _notify(strings.optionNoChatFound);
      return;
    }
    final timestamp = DateFormat('yyyy-MM-dd-HH-mm-ss').format(DateTime.now());
    final saved = await widget.saveBackup(
      'ollama-export-$timestamp.json',
      utf8.encode(jsonEncode(chats)),
    );
    if (_active && saved) _notify(strings.settingsExportChatsSuccess);
  }

  Future<void> _import(AppLocalizations strings) async {
    final file = await widget.pickBackup();
    if (!mounted || !_active || file == null) return;
    final replace = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(strings.settingsImportChatsTitle),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(file.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 12),
            Text(strings.settingsImportChatsDescription),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.settingsImportChatsCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error),
            child: Text(strings.settingsImportChatsImport),
          ),
        ],
      ),
    );
    if (!_active || replace != true) return;

    final bytes = await file.readAsBytes();
    if (!_active) return;
    if (isGenerating) {
      _notify(strings.backupError);
      return;
    }
    await ChatStore(prefs!).importBackup(utf8.decode(bytes));
    messages = [];
    chatUuid = null;
    if (!mounted || !_active) return;
    _notify(strings.settingsImportChatsSuccess);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final desktop = !_mobile && desktopFeature();
    return WindowBorder(
      color: theme.colorScheme.surface,
      child: Scaffold(
        appBar: AppBar(
          title: Row(
            children: [
              Flexible(child: Text(strings.settingsTitleExport)),
              if (desktop)
                Expanded(
                    child:
                        SizedBox(height: kToolbarHeight, child: MoveWindow())),
            ],
          ),
          actions: desktop ? desktopControlsActions(context) : null,
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                children: [
                  Text(strings.settingsExportInfo,
                      style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 16),
                  if (_busy && _active) const LinearProgressIndicator(),
                  ListTile(
                    leading: const Icon(Icons.upload_file_rounded),
                    title: Text(strings.settingsExportChats),
                    enabled: !_busy,
                    onTap: () => _run(_export),
                  ),
                  if (allowMultipleChats) ...[
                    const Divider(),
                    ListTile(
                      leading: const Icon(Icons.file_download_outlined),
                      title: Text(strings.settingsImportChats),
                      enabled: !_busy && !isGenerating,
                      onTap: () => _run(_import),
                    ),
                    const SizedBox(height: 8),
                    Text(strings.settingsExportWarning,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: theme.colorScheme.error)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
