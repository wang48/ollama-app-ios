import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import 'package:ollama_app/l10n/gen/app_localizations.dart';

import 'screen_settings.dart';
import 'screen_voice.dart';
import 'widgets/chat_message.dart';
import 'widgets/chat_sidebar.dart';
import 'widgets/chat_composer.dart';
import 'worker/setter.dart';
import 'worker/haptic.dart';
import 'worker/sender.dart';
import 'worker/desktop.dart';
import 'worker/theme.dart';
import 'worker/update.dart';
import 'worker/host.dart';
import 'worker/chat_store.dart';
import 'worker/draft_store.dart';
import 'worker/reasoning.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_chat_ui/flutter_chat_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:image_picker/image_picker.dart';
import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:pwa_install/pwa_install.dart' as pwa;
import 'package:universal_html/html.dart' as html;

// client configuration

// use host or not, if false dialog is shown
const bool useHost = false;
// host of ollama, must be accessible from the client, without trailing slash
const String fixedHost = "http://example.com:11434";
// use model or not, if false selector is shown
const bool useModel = false;
// model name as string, must be valid ollama model!
const String fixedModel = "gemma";
// recommended models, shown with a star in model selector
const List<String> recommendedModels = ["gemma", "llama3"];
// allow opening of settings
const bool allowSettings = true;
// allow multiple chats
const bool allowMultipleChats = true;

// client configuration end

SharedPreferences? prefs;

String? model;
String? host;

bool multimodal = false;

List<types.Message> messages = [];
String? chatUuid;
bool chatAllowed = false;

final user = types.User(id: const Uuid().v4());
final assistant = types.User(id: const Uuid().v4());

bool settingsOpen = false;

BuildContext? mainContext;
void Function(void Function())? setMainAppState;

void main() {
  pwa.PWAInstall().setup(installCallback: () {});

  runApp(const App());

  if (desktopFeature()) {
    doWhenWindowReady(() {
      appWindow.minSize = const Size(600, 450);
      appWindow.size = const Size(1200, 650);
      appWindow.alignment = Alignment.center;
      if (prefs?.getBool("maximizeOnStart") ?? false) {
        appWindow.maximize();
      }
      appWindow.show();
    });
  }
}

class App extends StatefulWidget {
  const App({
    super.key,
  });

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  @override
  void initState() {
    super.initState();

    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await FlutterDisplayMode.setHighRefreshRate();
      } on Exception {
        // Some devices only expose a single refresh rate.
      }
    }
    SharedPreferences.setPrefix("ollama.");
    final settings = await SharedPreferences.getInstance();
    if (mounted) setState(() => prefs = settings);
  }

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
        builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
      colorSchemeLight = lightDynamic;
      colorSchemeDark = darkDynamic;
      return StatefulBuilder(builder: (context, setState) {
        setMainAppState = setState;
        return MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            localeListResolutionCallback: (deviceLocales, supportedLocales) {
              if (deviceLocales != null) {
                for (final locale in deviceLocales) {
                  var newLocale = Locale(locale.languageCode);
                  if (supportedLocales.contains(newLocale)) {
                    return locale;
                  }
                }
              }
              return const Locale("en");
            },
            onGenerateTitle: (context) {
              return AppLocalizations.of(context)!.appTitle;
            },
            theme: themeLight(),
            darkTheme: themeDark(),
            themeMode: themeMode(),
            home: prefs == null
                ? const Scaffold(
                    body: Center(child: CircularProgressIndicator()))
                : const MainApp());
      });
    });
  }
}

class MainApp extends StatefulWidget {
  const MainApp({super.key});

  @override
  State<MainApp> createState() => _MainAppState();
}

class _MainAppState extends State<MainApp> with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _drawerKey = GlobalKey<ScaffoldState>();
  final _drafts = <String?, String>{};
  late final DraftStore _draftStore;
  Timer? _draftTimer;
  bool _restoringDraft = false;
  bool _disposing = false;
  bool _draftErrorShown = false;
  late int _draftRevision;
  // The visible composer may still belong to the previous chat while a voice
  // turn, model switch or deletion changes the global active ID.
  String? _inputChat;
  int _tip = Random().nextInt(5);

  ChatStore get _store => ChatStore(prefs!);
  bool get _canSend =>
      host != null && model != null && chatAllowed && !isGenerating;
  bool get _voiceEnabled => prefs!.getBool('voiceModeEnabled') ?? false;

  @override
  void initState() {
    super.initState();
    mainContext = context;
    WidgetsBinding.instance.addObserver(this);
    _draftStore = DraftStore(prefs!);
    _draftRevision = _draftStore.revision;
    final saved =
        _draftStore.read(_store.summaries.map((chat) => chat.uuid).toSet());
    _drafts.addAll(saved.drafts);
    if (kIsWeb) html.querySelector('.loader')?.remove();
    host = normalizeHost(useHost ? fixedHost : prefs!.getString('host'));
    model = useModel ? fixedModel : prefs!.getString('model');
    multimodal = prefs!.getBool('multimodal') ?? false;
    chatAllowed = host != null && model != null;
    if (saved.active != null) {
      loadChat(saved.active!, setState);
    } else if (!allowMultipleChats && _store.summaries.isNotEmpty) {
      loadChat(_store.summaries.first.uuid, setState);
    }
    _restoreDraft();
    _input.addListener(_draftChanged);
    if (prefs!.getBool('checkUpdateOnSettingsOpen') ?? false) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await checkUpdate();
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _disposing = true;
    WidgetsBinding.instance.removeObserver(this);
    _input.removeListener(_draftChanged);
    _rememberDraft();
    unawaited(_persistDrafts());
    cancelGeneration();
    if (mainContext == context) mainContext = null;
    _input.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _rememberDraft();
      unawaited(_persistDrafts());
    }
  }

  void _draftChanged() {
    if (_restoringDraft) return;
    _rememberDraft();
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 400), _persistDrafts);
  }

  void _discardReplacedDrafts() {
    if (_draftRevision == _draftStore.revision) return;
    _draftRevision = _draftStore.revision;
    _drafts.clear();
    messages = [];
    chatUuid = null;
    _restoreDraft();
  }

  Future<void> _persistDrafts() async {
    _draftTimer?.cancel();
    _discardReplacedDrafts();
    try {
      await _draftStore.save(_drafts, chatUuid);
      _draftErrorShown = false;
    } catch (_) {
      if (mounted && !_disposing && !_draftErrorShown) {
        _draftErrorShown = true;
        _notify(AppLocalizations.of(context)!.historySaveError);
      }
    }
  }

  void _closeDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    _drawerKey.currentState?.closeDrawer();
  }

  void _rememberDraft() {
    if (_input.text.trim().isEmpty) {
      _drafts.remove(_inputChat);
    } else {
      _drafts[_inputChat] = _input.text;
    }
  }

  void _restoreDraft() {
    _restoringDraft = true;
    _inputChat = chatUuid;
    _input.text = _drafts[_inputChat] ?? '';
    _restoringDraft = false;
  }

  void _newChat() {
    _closeDrawer();
    selectionHaptic();
    _rememberDraft();
    cancelGeneration();
    setState(() {
      messages = [];
      chatUuid = null;
      _restoreDraft();
    });
    unawaited(_persistDrafts());
  }

  void _selectChat(String id) {
    _closeDrawer();
    if (id == chatUuid) return;
    selectionHaptic();
    _rememberDraft();
    if (!loadChat(id, setState)) {
      _notify(AppLocalizations.of(context)!.historyError);
      return;
    }
    _restoreDraft();
    unawaited(_persistDrafts());
  }

  Future<void> _rename(ChatSummary chat) async {
    final title = await prompt(context,
        title: AppLocalizations.of(context)!.dialogEnterNewTitle,
        value: chat.title,
        uuid: chat.uuid);
    if (!mounted || title.trim().isEmpty || title == chat.title) return;
    try {
      await _store.rename(chat.uuid, title);
    } catch (_) {
      if (mounted) _notify(AppLocalizations.of(context)!.historySaveError);
    }
    if (mounted) setState(() {});
  }

  Future<bool> _delete(String? id) async {
    final bool deleted;
    try {
      deleted = await deleteChatDialog(context, setState, uuid: id);
    } catch (_) {
      if (mounted) _notify(AppLocalizations.of(context)!.historySaveError);
      return false;
    }
    if (deleted) {
      _drafts.remove(id);
      if (mounted && _inputChat == id) _restoreDraft();
      if (mounted) await _persistDrafts();
    }
    return deleted;
  }

  Future<void> _settings() async {
    if (!allowSettings || settingsOpen) return;
    _closeDrawer();
    cancelGeneration();
    setState(() => settingsOpen = true);
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => const ScreenSettings()));
    if (!mounted) return;
    setState(() {
      settingsOpen = false;
      _discardReplacedDrafts();
      chatAllowed = host != null && model != null;
    });
    await _persistDrafts();
  }

  Future<void> _setup() async {
    if (isGenerating) return;
    if (host == null) {
      await _settings();
      return;
    }
    if (!useModel) {
      final previous = chatUuid;
      _rememberDraft();
      await setModel(context, setState);
      if (mounted) {
        if (previous != chatUuid) _restoreDraft();
        await _persistDrafts();
      }
    }
  }

  Future<void> _voice() async {
    if (!_canSend || !_voiceEnabled) return;
    setState(() => settingsOpen = true);
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => const ScreenVoice()));
    if (!mounted) return;
    setState(() => settingsOpen = false);
    if (_inputChat != chatUuid) {
      _restoreDraft();
      await _persistDrafts();
    }
  }

  void _notify(String text) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text), showCloseIcon: true));
  }

  void _send(String text) {
    if (!_canSend) {
      _setup();
      return;
    }
    if (_store.importing) return;
    _input.clear();
    final pending = send(text, context, setState);
    _inputChat = chatUuid;
    unawaited(pending.whenComplete(() {
      if (mounted && !_disposing) return _persistDrafts();
    }));
  }

  Future<void> _attach() async {
    if (!_canSend) return;
    if (!multimodal) return _voice();
    final active = chatUuid;
    final strings = AppLocalizations.of(context)!;
    selectionHaptic();
    try {
      final Uint8List bytes;
      final String name;
      if (desktopFeature()) {
        final result = await FilePicker.platform
            .pickFiles(type: FileType.image, withData: true);
        if (result == null) return;
        bytes = result.files.single.bytes!;
        name = result.files.single.name;
      } else {
        final choice = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          builder: (sheet) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_voiceEnabled)
              ListTile(
                  leading: const Icon(Icons.graphic_eq_rounded),
                  title: Text(strings.settingsTitleVoice),
                  onTap: () => Navigator.pop(sheet, 'voice')),
            ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: Text(strings.takeImage),
                onTap: () => Navigator.pop(sheet, 'camera')),
            ListTile(
                leading: const Icon(Icons.image_outlined),
                title: Text(strings.uploadImage),
                onTap: () => Navigator.pop(sheet, 'gallery')),
          ])),
        );
        if (!mounted || choice == null) return;
        if (choice == 'voice') return _voice();
        final image = await ImagePicker().pickImage(
          source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
          maxWidth: 2048,
          maxHeight: 2048,
          imageQuality: 90,
          requestFullMetadata: false,
        );
        if (image == null) return;
        name = image.name;
        bytes = await image.readAsBytes();
      }
      if (!mounted || !_canSend || !multimodal || active != chatUuid) return;
      final encoded = base64Encode(bytes);
      setState(() => messages.insert(
          0,
          types.ImageMessage(
            author: user,
            id: const Uuid().v4(),
            name: name,
            size: bytes.length,
            uri: 'data:image/png;base64,$encoded',
          )));
    } on Exception {
      if (mounted) _notify(strings.notAValidImage);
    }
  }

  Future<void> _edit(types.Message message) async {
    if (isGenerating ||
        message is! types.TextMessage ||
        !(prefs!.getBool('enableEditing') ?? true)) {
      return;
    }
    final original = message.author.id == user.id
        ? message.text
        : assistantAnswer(message.text);
    final id = chatUuid;
    final input = await prompt(context,
        title: AppLocalizations.of(context)!.dialogEditMessageTitle,
        value: original,
        maxLines: original.length > 100 ? 8 : 3);
    if (!mounted ||
        id != chatUuid ||
        input.trim().isEmpty ||
        input == original) {
      return;
    }
    final index = messages.indexWhere((m) => m.id == message.id);
    if (index < 0) return;
    final previous = messages;
    final edited = List<types.Message>.of(messages)
      ..[index] = message.copyWith(text: input, metadata: {});
    setState(() => messages = edited);
    if (id != null) {
      try {
        await saveChat(id, setState);
      } catch (_) {
        if (!mounted) return;
        if (chatUuid == id && identical(messages, edited)) {
          setState(() => messages = previous);
        }
        _notify(AppLocalizations.of(context)!.historySaveError);
      }
    }
  }

  Future<void> _truncate(types.Message message) async {
    if (isGenerating || message.author.id != user.id) return;
    final id = chatUuid;
    if (!await confirmDeletion(context, truncate: true) ||
        !mounted ||
        isGenerating ||
        chatUuid != id) {
      return;
    }
    final index = messages.indexWhere((m) => m.id == message.id);
    if (index < 0) return;
    selectionHaptic();
    final previous = messages;
    final truncated = messages.sublist(index + 1);
    setState(() => messages = truncated);
    if (id != null) {
      try {
        await saveChat(id, setState);
        if (!mounted) return;
        if (truncated.isEmpty) {
          _drafts.remove(id);
          if (_inputChat == id) _restoreDraft();
        }
      } catch (_) {
        if (!mounted) return;
        if ((chatUuid == id || chatUuid == null) &&
            identical(messages, truncated)) {
          setState(() {
            chatUuid = id;
            messages = previous;
          });
        }
        _notify(AppLocalizations.of(context)!.historySaveError);
      }
    }
    await _persistDrafts();
  }

  Widget _sidebar() {
    final strings = AppLocalizations.of(context)!;
    final tips = [
      strings.tip0,
      strings.tip1,
      strings.tip2,
      strings.tip3,
      strings.tip4
    ];
    return ChatSidebar(
      chats: _store.summaries,
      current: chatUuid,
      onSelect: _selectChat,
      onRename: allowSettings ? _rename : null,
      onDelete: _delete,
      onNew: allowMultipleChats ? _newChat : null,
      onSettings: allowSettings ? _settings : null,
      onInstall: kIsWeb && pwa.PWAInstall().installPromptEnabled
          ? () {
              pwa.PWAInstall().onAppInstalled = () {
                pwa.setLaunchModePWA();
                if (mounted) setState(() {});
              };
              pwa.PWAInstall().promptInstall_();
            }
          : null,
      updateAvailable: updateAvailable,
      tip: prefs!.getBool('tips') ?? true ? tips[_tip] : null,
      onNextTip: () => setState(() => _tip = (_tip + 1) % tips.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 1000;
    final name = model == null
        ? strings.selectModel
        : (prefs!.getBool('modelTags') ?? false)
            ? model!
            : shortModelName(model!);
    final selector = TextButton(
      onPressed: useModel || isGenerating ? null : _setup,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
            child: Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w600))),
        if (!useModel) const Icon(Icons.keyboard_arrow_down_rounded),
      ]),
    );
    return WindowBorder(
      color: colors.surface,
      child: Scaffold(
        key: _drawerKey,
        appBar: AppBar(
          centerTitle: true,
          title: host == null && !desktopFeature()
              ? null
              : desktopFeature()
                  ? Row(children: [
                      Expanded(child: MoveWindow()),
                      Flexible(child: selector),
                      Expanded(child: MoveWindow())
                    ])
                  : selector,
          actions: desktopControlsActions(context, [
            if (allowMultipleChats && messages.isNotEmpty)
              IconButton(
                tooltip: strings.tooltipReset,
                onPressed: isGenerating ? null : () => _delete(chatUuid),
                icon: const Icon(Icons.restart_alt_rounded),
              )
            else if (allowSettings && !wide)
              IconButton(
                tooltip: strings.optionSettings,
                onPressed: _settings,
                icon: const Icon(Icons.settings_outlined),
              ),
          ]),
          bottom: isGenerating
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(2),
                  child: LinearProgressIndicator(minHeight: 2))
              : null,
          automaticallyImplyLeading: !wide,
        ),
        drawer: wide ? null : Drawer(child: _sidebar()),
        drawerEdgeDragWidth: (prefs!.getBool('fixCodeblockScroll') ?? false)
            ? null
            : MediaQuery.sizeOf(context).width,
        body: Row(children: [
          if (wide) ...[
            SizedBox(width: 304, child: _sidebar()),
            const VerticalDivider(width: 1),
          ],
          Expanded(
              child: Center(
                  child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Chat(
              messages: messages,
              user: user,
              disableImageGallery: true,
              hideBackgroundOnEmojiMessages: false,
              theme: DefaultChatTheme(
                backgroundColor: colors.surface,
                primaryColor: colors.primary,
                secondaryColor: colors.onSurface.withValues(alpha: .055),
                messageMaxWidth: 760,
              ),
              textMessageBuilder: (message,
                      {required messageWidth, required showName}) =>
                  ChatMessage(
                      message: message, fromUser: message.author.id == user.id),
              imageMessageBuilder: (message, {required messageWidth}) =>
                  ChatImage(key: ValueKey(message.id), message: message),
              emptyState: ChatWelcome(
                  connected: host != null,
                  selected: model != null,
                  onSetup: _setup),
              customBottomWidget: ChatComposer(
                controller: _input,
                onSend: _send,
                onStop: isGenerating ? () => setState(cancelGeneration) : null,
                onRetry: _canSend && canRetryLastMessage
                    ? () => retryLastMessage(context, setState)
                    : null,
                onAttach: host != null &&
                        model != null &&
                        (multimodal || _voiceEnabled)
                    ? _attach
                    : null,
                voiceOnly: !multimodal,
              ),
              onSendPressed: (message) => _send(message.text),
              onMessageDoubleTap: (_, message) => _truncate(message),
              onMessageLongPress: (_, message) => _edit(message),
            ),
          ))),
        ]),
      ),
    );
  }
}
