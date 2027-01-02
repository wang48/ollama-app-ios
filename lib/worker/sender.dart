import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:http/http.dart' as http;
import 'package:ollama_dart/ollama_dart.dart' as llama;
import 'package:uuid/uuid.dart';

import '../l10n/gen/app_localizations.dart';
import '../main.dart';
import 'chat_store.dart';
import 'clients.dart';
import 'haptic.dart';
import 'message_history.dart';
import 'reasoning.dart';
import 'setter.dart';

int get _keepAlive => int.tryParse(prefs!.getString('keepAlive') ?? '') ?? 300;

Duration _timeout(int seconds) => Duration(
      seconds: (seconds * (prefs!.getDouble('timeoutMultiplier') ?? 1)).round(),
    );

Future<List<llama.Message>> getHistory([String? addToSystem]) {
  final system = [
    prefs!.getString('system') ?? 'You are a helpful assistant',
    if (prefs!.getBool('noMarkdown') ?? false)
      'You must not use markdown or any other formatting language in any way!',
    if (addToSystem != null) addToSystem,
  ].join('\n');
  return buildChatHistory(
    List.of(messages),
    userId: user.id,
    systemPrompt: (prefs!.getBool('useSystem') ?? true) ? system : null,
  );
}

List<Map<String, String>> getHistoryString([String? uuid]) {
  final id = uuid ?? chatUuid;
  if (id == null) return [];
  return titleTranscript(ChatStore(prefs!).history(id));
}

Future<String> getTitleAi(List history) async {
  final context = mainContext;
  final locale = context != null && context.mounted
      ? Localizations.localeOf(context)
      : WidgetsBinding.instance.platformDispatcher.locale;
  final transport = http.Client();
  try {
    final generated = await createOllamaClient(client: transport)
        .generateChatCompletion(
          request: llama.GenerateChatCompletionRequest(
            model: model!,
            messages: [
              const llama.Message(
                role: llama.MessageRole.system,
                content:
                    "You generate concise three to six word titles that summarise the conversation's main topic. Follow the locale provided by the user, never mention the assistant, and avoid markdown, emojis, or generic words like 'session'.",
              ),
              llama.Message(
                role: llama.MessageRole.user,
                content:
                    'Locale: ${locale.toLanguageTag()}\nConversation transcript:\n```\n${jsonEncode(history)}\n```',
              ),
            ],
            keepAlive: _keepAlive,
          ),
        )
        .timeout(_timeout(10));
    return assistantAnswer(generated.message.content)
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll(RegExp(r'["*_\x60]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  } finally {
    transport.close();
  }
}

/// A title request may finish after a rename, deletion or chat switch.
Future<void> setTitleAi(List history) async {
  final id = chatUuid;
  if (id == null || history.isEmpty) return;
  try {
    await ChatStore(prefs!).generateTitle(id, () => getTitleAi(history));
  } catch (_) {
    // Title generation is optional. A failed request must not undo the answer.
  }
}

_Generation? _generation;
bool get isGenerating => _generation != null;

int get _promptIndex => messages.isNotEmpty &&
        messages.first.author.id == assistant.id &&
        messages.first.metadata?['interrupted'] == true
    ? 1
    : 0;

bool get canRetryLastMessage {
  final index = _promptIndex;
  return !isGenerating &&
      index < messages.length &&
      messages[index] is types.TextMessage &&
      messages[index].author.id == user.id;
}

Future<String> retryLastMessage(BuildContext context, StateSetter setState) {
  if (!canRetryLastMessage) return Future.value('');
  final prompt = messages[_promptIndex] as types.TextMessage;
  return _send(prompt.text, context, setState, retry: true);
}

/// Each request owns its transport. Closing it interrupts a stalled response
/// without closing model discovery or a new conversation's connection.
class _Generation {
  _Generation(this.id, this._store, this.previous)
      : _revision = _store.importRevision;

  final ChatStore _store;
  final int _revision;
  final types.Message? previous;

  final String id;
  final _host = host;
  bool promptSaved = false;
  bool completed = false;
  final String replyId = const Uuid().v4();
  final client = http.Client();
  final buffer = ReplyBuffer();
  final stopped = Completer<void>();
  Timer? _refresh;

  bool get current =>
      _generation == this &&
      chatUuid == id &&
      host == _host &&
      !_store.importing &&
      _store.importRevision == _revision;

  // Coalesce bursts, but flush even if the server pauses between tokens.
  void schedule(VoidCallback update) {
    _refresh ??= Timer(const Duration(milliseconds: 40), () {
      _refresh = null;
      if (current) update();
    });
  }

  String render({required bool done, bool interrupted = false}) {
    if (done) _refresh?.cancel();
    final payload = buffer.snapshot(done: done);
    if (payload.reasoning.isEmpty && payload.answer.isEmpty) return '';
    // Ephemeral UI state can carry the object directly. Only encode the
    // backward-compatible comment once, before persistence or cancellation.
    final reply = types.TextMessage(
      author: assistant,
      id: replyId,
      text: done ? assistantMessageText(payload) : payload.answer,
      metadata: !done
          ? {'reasoning': payload}
          : interrupted
              ? {'interrupted': true}
              : null,
    );
    if (messages.isNotEmpty && messages.first.id == replyId) {
      messages[0] = reply;
    } else {
      messages.insert(0, reply);
    }
    return payload.answer;
  }

  void close() {
    _refresh?.cancel();
    client.close();
    stopped.complete();
    _generation = null;
    chatAllowed = model != null && host != null;
  }
}

void _apply(VoidCallback change) => change();

Future<void> _savePartialReply(_Generation request) async {
  final previous = request.previous;
  if (previous != null) {
    // A failed retry must not replace an already useful partial response.
    // No replacement was persisted before a complete answer arrived.
    if (messages.isNotEmpty && messages.first.id == request.replyId) {
      messages.removeAt(0);
    }
    messages.insert(0, previous);
    return;
  }
  request.render(done: true, interrupted: true);
  if (request.promptSaved &&
      (messages.isEmpty || messages.first.id != request.replyId)) {
    return;
  }
  // A stop can arrive while the first store.create is still in progress.
  await saveChat(request.id, _apply);
}

void cancelGeneration() {
  final request = _generation;
  if (request == null) return;
  if (request.current && !request.completed) {
    unawaited(_savePartialReply(request).catchError((Object _) {
      final context = mainContext;
      if (context != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AppLocalizations.of(context)!.historySaveError),
          showCloseIcon: true,
        ));
      }
    }));
  }
  request.close();
}

Future<void> _readReply(
  _Generation generation,
  llama.GenerateChatCompletionRequest request,
  VoidCallback update,
) async {
  final client = createOllamaClient(client: generation.client);
  if ((prefs!.getString('requestType') ?? 'stream') != 'stream') {
    final response = await client
        .generateChatCompletion(request: request)
        .timeout(_timeout(30));
    generation.buffer.add(
      response.message.content,
      thinking: response.message.thinking,
    );
    return;
  }

  final chunks =
      StreamIterator(client.generateChatCompletionStream(request: request));
  final timeout = _timeout(30);
  try {
    while (await chunks.moveNext().timeout(timeout)) {
      if (!generation.current) return;
      final response = chunks.current;
      generation.buffer.add(
        response.message.content,
        thinking: response.message.thinking,
      );
      if (response.done) return;
      generation.schedule(update);
    }
    throw const FormatException('Incomplete assistant response');
  } finally {
    // The SDK stream can wait for EOF during cancellation. A done frame or
    // timeout is already terminal, so release the UI and close the transport.
    unawaited(chunks.cancel());
  }
}

Future<String> send(
  String value,
  BuildContext context,
  StateSetter setState, {
  void Function(String currentText, bool done)? onStream,
  String? addToSystem,
}) =>
    _send(
      value,
      context,
      setState,
      onStream: onStream,
      addToSystem: addToSystem,
    );

Future<String> _send(
  String value,
  BuildContext context,
  StateSetter setState, {
  void Function(String currentText, bool done)? onStream,
  String? addToSystem,
  bool retry = false,
}) async {
  final strings = AppLocalizations.of(context)!;
  final selectedModel = model;
  final prompt = value.trim();
  void showError(String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message), showCloseIcon: true));
  }

  if (host == null ||
      selectedModel == null ||
      !chatAllowed ||
      isGenerating ||
      prompt.isEmpty) {
    if (host == null) {
      showError(strings.noHostSelected);
    } else if (selectedModel == null) {
      showError(strings.noModelSelected);
    }
    onStream?.call('', true);
    return '';
  }

  // Acquire the lock before the first file read or preference write.
  selectionHaptic();
  final store = ChatStore(prefs!);
  if (store.importing) {
    onStream?.call('', true);
    return '';
  }
  final id = chatUuid ??= const Uuid().v4();
  final previous = retry && _promptIndex == 1 ? messages.removeAt(0) : null;
  final request = _generation = _Generation(id, store, previous);
  chatAllowed = false;
  if (!retry) {
    messages.insert(
      0,
      types.TextMessage(author: user, id: const Uuid().v4(), text: prompt),
    );
  }
  setState(() {});

  String answer = '';
  try {
    final newChat = store.summary(id) == null;
    if (newChat) await store.create(id, strings.newChatTitle);
    if (!request.current) return '';
    if (previous == null) await saveChat(id, _apply);
    request.promptSaved = true;
    if (!request.current) return '';
    final history = await getHistory(addToSystem);
    if (!request.current) return '';

    final completion = llama.GenerateChatCompletionRequest(
      model: selectedModel,
      messages: history,
      keepAlive: _keepAlive,
    );
    await Future.any([
      _readReply(request, completion, () {
        if (!context.mounted) return;
        final current = request.render(done: false);
        onStream?.call(current, false);
        setState(() {});
      }),
      request.stopped.future,
    ]);
    if (!request.current) return '';
    final result = request.render(done: true);
    if (result.isEmpty) throw const FormatException('Empty assistant reply');
    answer = result;
    request.completed = true;
    await saveChat(id, _apply);
    if (!request.current) return '';
    heavyHaptic();

    final firstTurn = newChat ||
        (retry &&
            history.where((m) => m.role == llama.MessageRole.user).length == 1);
    if (firstTurn &&
        (prefs!.getBool('generateTitles') ?? true) &&
        store.summary(id)?.title == strings.newChatTitle) {
      unawaited(
        setTitleAi(getHistoryString(id)).then((_) {
          if (context.mounted) setState(() {});
        }),
      );
    }
    return answer;
  } on ChatWriteException {
    // The model may have completed successfully before the platform rejected
    // the final save. Keep that answer visible instead of reporting a timeout.
    if (!request.current) return '';
    showError(strings.historySaveError);
    return answer;
  } catch (error) {
    if (request.current) {
      try {
        await _savePartialReply(request);
        if (request.current) {
          showError(strings.settingsHostInvalid(connectionErrorType(error)));
        }
      } catch (_) {
        if (request.current) showError(strings.historySaveError);
      }
    }
    return '';
  } finally {
    if (_generation == request) {
      final current = request.current;
      request.close();
      if (context.mounted) {
        setState(() {});
        if (current) onStream?.call(answer, true);
      }
    }
  }
}
