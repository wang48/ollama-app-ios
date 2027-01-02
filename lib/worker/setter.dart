import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/edit_sheet.dart';
import 'haptic.dart';
import '../main.dart';
import 'sender.dart';
import 'chat_store.dart';
import 'message_history.dart';
import '../widgets/model_picker.dart';
import 'clients.dart';

import 'package:ollama_app/l10n/gen/app_localizations.dart';

import 'package:dartx/dartx.dart';
import 'package:ollama_dart/ollama_dart.dart' as llama;
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:uuid/uuid.dart';
import 'package:http/http.dart' as http;

Future<void> setModel(BuildContext context, StateSetter setState) async {
  if (useModel || isGenerating || host == null) return;
  selectionHaptic();
  final address = host;
  final timeout = Duration(
      milliseconds:
          (10000 * (prefs!.getDouble('timeoutMultiplier') ?? 1.0)).round());
  final client = http.Client();
  final ModelChoice? choice;
  try {
    choice = await showModalBottomSheet<ModelChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => ModelPicker(
        client: createOllamaClient(client: client),
        timeout: timeout,
        selected: model,
        showTags: prefs!.getBool('modelTags') ?? false,
        recommended: recommendedModels,
      ),
    );
  } finally {
    client.close();
  }
  if (!context.mounted || choice == null || host != address || isGenerating) {
    return;
  }
  if (choice.name.isEmpty) {
    await addModel(context, setState);
    return;
  }
  final picked = choice;
  final changed = picked.name != model;
  setState(() {
    if (changed &&
        allowMultipleChats &&
        (prefs!.getBool('resetOnModelSelect') ?? true)) {
      messages = [];
      chatUuid = null;
    }
    model = picked.name;
    chatAllowed = true;
    multimodal = picked.vision;
  });
  prefs!.setString('model', choice.name);
  prefs!.setBool('multimodal', choice.vision);
  final keepAlive = int.tryParse(prefs!.getString('keepAlive') ?? '') ?? 300;
  if (!changed || keepAlive == 0 || !(prefs!.getBool('preloadModel') ?? true)) {
    return;
  }
  // Warm-up is optional and must never block the sheet or clear a selection.
  unawaited(_preload(address!, choice.name, keepAlive, timeout));
}

Future<void> _preload(
    String address, String name, int keepAlive, Duration timeout) async {
  final transport = http.Client();
  final client = OllamaHttpClient(transport);
  try {
    await client
        .post(
          Uri.parse('$address/api/generate'),
          headers: {'Content-Type': 'application/json', ...hostHeaders},
          body: jsonEncode({'model': name, 'keep_alive': keepAlive}),
        )
        .timeout(timeout);
  } on Exception {
    // The next message can load the model normally.
  } finally {
    client.close();
  }
}

Future<void> addModel(BuildContext context, StateSetter setState) async {
  final strings = AppLocalizations.of(context)!;
  final address = host;
  final timeout = Duration(
      milliseconds:
          (10000 * (prefs!.getDouble('timeoutMultiplier') ?? 1.0)).round());
  final validation = http.Client();
  final server = createOllamaClient(client: validation);
  final String requested;
  try {
    requested = await prompt(
      context,
      title: strings.modelDialogAddPromptTitle,
      description: strings.modelDialogAddPromptDescription,
      placeholder: 'llama3:latest',
      validator: (input) async {
        final name = input.trim().removeSuffix(':latest');
        if (name.isEmpty || name.contains(RegExp(r'\s|://|[?#]'))) {
          return strings.modelDialogAddPromptInvalid;
        }
        try {
          final response = await server.listModels().timeout(timeout);
          if (response.models
                  ?.any((m) => m.model?.removeSuffix(':latest') == name) ==
              true) {
            return strings.modelDialogAddPromptAlreadyExists;
          }
          return null;
        } catch (error) {
          return strings.settingsHostInvalid(connectionErrorType(error));
        }
      },
    );
  } finally {
    validation.close();
  }
  if (!context.mounted || requested.trim().isEmpty || host != address) return;
  final name = requested.trim();
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: Text(strings.modelDialogAddAssuranceTitle(name)),
      content: Text(strings.modelDialogAddAssuranceDescription(name)),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(strings.modelDialogAddAssuranceCancel)),
        FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(strings.modelDialogAddAssuranceAdd)),
      ],
    ),
  );
  if (!context.mounted || confirmed != true || host != address) return;

  // The configured server handles the registry lookup. Do not disclose
  // private model names to a separate website or third-party validation proxy.
  final transport = http.Client();
  final client = createOllamaClient(client: transport);
  final progress = ValueNotifier<int?>(null);
  final cancelled = Completer<void>();
  void cancelDownload() {
    if (cancelled.isCompleted) return;
    cancelled.complete();
    transport.close();
  }

  final dialog = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(name),
          content: ValueListenableBuilder<int?>(
            valueListenable: progress,
            builder: (_, percent, __) =>
                Column(mainAxisSize: MainAxisSize.min, children: [
              Text(percent == null
                  ? strings.modelDialogAddDownloadPercentLoading
                  : strings.modelDialogAddDownloadPercent(percent.toString())),
              const SizedBox(height: 12),
              LinearProgressIndicator(
                  value: percent == null ? null : percent / 100),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: cancelDownload,
                child: Text(strings.modelDialogAddAssuranceCancel)),
          ],
        )),
  );
  final navigator = Navigator.of(context);
  unawaited(navigator.push(dialog));
  var result = strings.modelDialogAddDownloadFailed;
  try {
    final stream =
        client.pullModelStream(request: llama.PullModelRequest(model: name));
    final events = StreamIterator(stream);
    try {
      while (await Future.any([
        events.moveNext(),
        cancelled.future.then((_) => false),
      ]).timeout(timeout * 3)) {
        if (cancelled.isCompleted) return;
        final event = events.current;
        if (event.status == llama.PullModelStatus.success) break;
        final total = event.total ?? 0;
        if (total > 0 && event.completed != null) {
          progress.value =
              (100 * event.completed! / total).round().clamp(0, 100);
        }
      }
    } finally {
      unawaited(events.cancel());
    }
    if (cancelled.isCompleted) return;
    final response = await client.listModels().timeout(timeout);
    final entry = response.models?.firstWhere((item) =>
        item.model?.removeSuffix(':latest') == name.removeSuffix(':latest'));
    if (entry == null || entry.model == null) return;
    var vision = entry.details?.families?.contains('clip') ?? false;
    if (!vision) {
      try {
        final info = await client
            .showModelInfo(request: llama.ModelInfoRequest(model: entry.model!))
            .timeout(timeout);
        vision = info.capabilities?.contains(llama.Capability.vision) ?? false;
      } catch (_) {
        // Older servers do not expose model capabilities.
      }
    }
    if (cancelled.isCompleted ||
        !context.mounted ||
        address != host ||
        isGenerating) {
      return;
    }
    setState(() {
      if (allowMultipleChats &&
          (prefs!.getBool('resetOnModelSelect') ?? true)) {
        messages = [];
        chatUuid = null;
      }
      model = entry.model;
      multimodal = vision;
      chatAllowed = true;
    });
    prefs!.setString('model', entry.model!);
    prefs!.setBool('multimodal', vision);
    result = strings.modelDialogAddDownloadSuccess;
  } catch (error) {
    final key = connectionErrorType(error);
    if (key != 'other') result = strings.settingsHostInvalid(key);
  } finally {
    transport.close();
    if (navigator.mounted && dialog.isActive) navigator.removeRoute(dialog);
    progress.dispose();
    if (context.mounted && !cancelled.isCompleted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(result), showCloseIcon: true));
    }
  }
}

Future<void> saveChat(String uuid, Function setState) async {
  final store = ChatStore(prefs!);
  final snapshot = messages.reversed.toList();
  if (snapshot.isEmpty) {
    await store.delete(uuid);
    if (uuid == chatUuid) chatUuid = null;
  } else {
    final system = [
      prefs!.getString('system') ?? 'You are a helpful assistant',
      if (prefs!.getBool('noMarkdown') ?? false)
        'You must not use markdown or any other formatting language in any way!',
    ].join('\n');
    await store.save(uuid, model, () async {
      final entries = <Map<String, dynamic>>[];
      for (final message in snapshot) {
        final role = message.author.id == user.id ? 'user' : 'assistant';
        if (message is types.TextMessage) {
          entries.add({
            'role': role,
            'content': message.text,
            if (message.metadata?['interrupted'] == true) 'interrupted': true,
          });
        } else if (message is types.ImageMessage) {
          entries.add({
            'role': role,
            'type': 'image',
            'name': message.name,
            'size': message.size.toString(),
            'content': await imageBase64(message.uri),
          });
        }
      }
      return entries;
    }, system: (prefs!.getBool('useSystem') ?? true) ? system : null);
  }
  if (mainContext?.mounted == true && uuid == chatUuid) setState(() {});
}

bool loadChat(String uuid, StateSetter setState) {
  final store = ChatStore(prefs!);
  final chat = store.summary(uuid);
  if (chat == null) return false;
  final restored = <types.Message>[];
  try {
    for (final entry in store.history(uuid).reversed) {
      if (entry['role'] == 'system') continue;
      final author = entry['role'] == 'user' ? user : assistant;
      final id = const Uuid().v4();
      if (entry['type'] == 'image') {
        restored.add(types.ImageMessage(
          author: author,
          id: id,
          name: entry['name'],
          size: int.parse(entry['size'].toString()),
          uri: 'data:image/png;base64,${entry['content']}',
        ));
      } else {
        restored.add(types.TextMessage(
            author: author,
            id: id,
            text: entry['content'],
            metadata:
                entry['interrupted'] == true ? {'interrupted': true} : null));
      }
    }
  } on FormatException {
    return false;
  }
  cancelGeneration();
  setState(() {
    messages = restored;
    chatUuid = uuid;
    model = useModel ? fixedModel : chat.model ?? model;
    multimodal = model == prefs!.getString('model')
        ? (prefs!.getBool('multimodal') ?? false)
        : restored.any((message) => message is types.ImageMessage);
    chatAllowed = model != null && host != null;
  });
  return true;
}

Future<bool> confirmDeletion(BuildContext context,
    {bool truncate = false}) async {
  final strings = AppLocalizations.of(context)!;
  if (prefs!.getBool('askBeforeDeletion') ?? true) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: truncate ? null : Text(strings.deleteDialogTitle),
        content: Text(truncate
            ? strings.truncatePrompt
            : strings.deleteDialogDescription),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(strings.deleteDialogCancel)),
          TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              style: TextButton.styleFrom(
                  foregroundColor: Theme.of(dialog).colorScheme.error),
              child: Text(strings.deleteDialogDelete)),
        ],
      ),
    );
    if (!context.mounted || confirmed != true) return false;
  }
  return true;
}

Future<bool> deleteChatDialog(BuildContext context, StateSetter setState,
    {required String? uuid}) async {
  if (!await confirmDeletion(context) || !context.mounted) return false;
  selectionHaptic();
  if (chatUuid == uuid) cancelGeneration();
  if (uuid != null) await ChatStore(prefs!).delete(uuid);
  if (!context.mounted) return true;
  setState(() {
    if (chatUuid == uuid) {
      messages = [];
      chatUuid = null;
    }
  });
  return true;
}

Future<String> prompt(BuildContext context,
    {String? description,
    String value = '',
    required String title,
    int maxLines = 1,
    String? uuid,
    Future<String?> Function(String content)? validator,
    String? placeholder}) async {
  return await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: true,
          builder: (_) => EditSheet(
                title: title,
                description: description,
                placeholder: placeholder,
                initial: value,
                maxLines: maxLines,
                validate: validator,
                suggestTitle: uuid == null || model == null || host == null
                    ? null
                    : () => getTitleAi(getHistoryString(uuid)),
              )) ??
      value;
}
