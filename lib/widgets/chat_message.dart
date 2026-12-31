import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../l10n/gen/app_localizations.dart';
import '../worker/reasoning.dart';

class ReasoningSection extends StatefulWidget {
  const ReasoningSection({
    super.key,
    required this.reasoning,
    required this.initiallyCollapsed,
    required this.durationMs,
    required this.canToggle,
  });

  final String reasoning;
  final bool initiallyCollapsed;
  final int? durationMs;
  final bool canToggle;

  @override
  State<ReasoningSection> createState() => _ReasoningSectionState();
}

class _ReasoningSectionState extends State<ReasoningSection> {
  late bool _collapsed;

  @override
  void initState() {
    super.initState();
    _collapsed = widget.initiallyCollapsed;
  }

  @override
  void didUpdateWidget(covariant ReasoningSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.initiallyCollapsed && widget.initiallyCollapsed) {
      _collapsed = true;
    }
    if (oldWidget.initiallyCollapsed && !widget.initiallyCollapsed) {
      _collapsed = false;
    }
    if (oldWidget.reasoning != widget.reasoning && !widget.initiallyCollapsed) {
      _collapsed = false;
    }
  }

  void _toggle() {
    if (!widget.canToggle) return;
    setState(() {
      _collapsed = !_collapsed;
    });
  }

  String? _durationLabel() {
    final durationMs = widget.durationMs;
    if (durationMs == null) return null;
    if (durationMs < 1000) {
      return "${durationMs}ms";
    }
    final seconds = durationMs / 1000;
    if (seconds >= 10) {
      return "${seconds.toStringAsFixed(0)}s";
    }
    return "${seconds.toStringAsFixed(1)}s";
  }

  @override
  Widget build(BuildContext context) {
    final baseColor = Theme.of(context).colorScheme.onSurface;
    final color = baseColor.withValues(alpha: 0.6);
    final labelStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
              color: color,
              fontSize: 13,
            ) ??
        TextStyle(color: color, fontSize: 13);
    final reasoningStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
              color: color,
              fontSize: 14,
              height: 1.35,
            ) ??
        TextStyle(color: color, fontSize: 14, height: 1.35);
    final durationLabel = _durationLabel();
    final title = AppLocalizations.of(context)!.reasoningLabel;
    final label = durationLabel == null ? title : '$title · $durationLabel';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.canToggle ? _toggle : null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.psychology_alt_outlined, size: 14, color: color),
              const SizedBox(width: 6),
              Flexible(child: Text(label, style: labelStyle)),
              if (widget.canToggle)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Icon(
                    _collapsed ? Icons.expand_more : Icons.expand_less,
                    size: 14,
                    color: color,
                  ),
                ),
            ],
          ),
        ),
        if (!_collapsed)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: SelectableText(
              widget.reasoning,
              style: reasoningStyle,
            ),
          ),
      ],
    );
  }
}

class ChatMessage extends StatelessWidget {
  const ChatMessage({super.key, required this.message, required this.fromUser});

  final types.TextMessage message;
  final bool fromUser;

  static final _extensions = md.ExtensionSet(
    md.ExtensionSet.gitHubFlavored.blockSyntaxes,
    [md.EmojiSyntax(), ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes],
  );

  Future<void> _openLink(BuildContext context, String? href) async {
    final uri = Uri.tryParse(href ?? '');
    if (uri != null && _webLink(uri)) {
      try {
        if (await launchUrl(uri, mode: LaunchMode.inAppBrowserView)) return;
      } on Exception {
        // Use the same localized message as an unsupported URI.
      }
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AppLocalizations.of(context)!.settingsHostInvalid('url')),
        showCloseIcon: true,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = fromUser ? colors.onPrimary : colors.onSurface;
    final base = TextStyle(color: foreground, fontSize: 16, height: 1.42);
    final shade = foreground.withValues(alpha: .09);
    final content = message.text;
    final reasoning = fromUser
        ? null
        : decodeReasoningComment(content, metadata: message.metadata) ??
            parseRawAssistantText(content);
    final answer = reasoning?.answer ?? content;
    final hasReasoning = reasoning != null && reasoning.reasoning.isNotEmpty;
    final style = MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: base,
      listBullet: base,
      tableBody: base,
      tableHead: base.copyWith(fontWeight: FontWeight.bold),
      h1: base.copyWith(fontSize: 24, fontWeight: FontWeight.bold),
      h2: base.copyWith(fontSize: 22, fontWeight: FontWeight.bold),
      h3: base.copyWith(fontSize: 20, fontWeight: FontWeight.bold),
      h4: base,
      h5: base,
      h6: base,
      a: base.copyWith(
          decoration: TextDecoration.underline, decorationColor: foreground),
      code: base.copyWith(
          fontFamily: 'monospace', fontSize: 14, backgroundColor: shade),
      blockquoteDecoration:
          BoxDecoration(color: shade, borderRadius: BorderRadius.circular(8)),
      codeblockDecoration:
          BoxDecoration(color: shade, borderRadius: BorderRadius.circular(8)),
      tableBorder: TableBorder.all(color: foreground.withValues(alpha: .3)),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (hasReasoning)
          ReasoningSection(
            key: ValueKey('reasoning-${message.id}'),
            reasoning: reasoning.reasoning,
            initiallyCollapsed: reasoning.thinkClosed,
            durationMs: reasoning.durationMs,
            canToggle: reasoning.thinkClosed,
          ),
        if (hasReasoning && answer.isNotEmpty) const SizedBox(height: 8),
        if (answer.isNotEmpty || !hasReasoning)
          MarkdownBody(
            data: answer.isEmpty
                ? AppLocalizations.of(context)!.emptyResponse
                : answer,
            styleSheet: style,
            extensionSet: _extensions,
            onTapLink: (_, href, __) => _openLink(context, href),
            imageBuilder: (uri, title, alt) =>
                _RemoteImage(key: ValueKey(uri), uri: uri),
          ),
        if (!fromUser && answer.isNotEmpty)
          TextButton.icon(
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: Text(MaterialLocalizations.of(context).copyButtonLabel),
            style: TextButton.styleFrom(
              foregroundColor: foreground.withValues(alpha: .72),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: answer));
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(SnackBar(
                  content: Text(AppLocalizations.of(context)!.copiedAnswer),
                  duration: const Duration(seconds: 1),
                ));
            },
          ),
      ]),
    );
  }
}

bool _webLink(Uri uri) =>
    (uri.isScheme('https') || uri.isScheme('http')) &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty;

/// Messages can contain remote tracking images. Fetch them only on request.
class _RemoteImage extends StatefulWidget {
  const _RemoteImage({super.key, required this.uri});
  final Uri uri;
  @override
  State<_RemoteImage> createState() => _RemoteImageState();
}

class _RemoteImageState extends State<_RemoteImage> {
  var _load = false;
  @override
  Widget build(BuildContext context) {
    final uri = widget.uri;
    if (!_webLink(uri)) return const Icon(Icons.broken_image_outlined);
    if (_load) {
      return Image.network(uri.toString(),
          cacheWidth: 900,
          errorBuilder: (_, __, ___) =>
              const Icon(Icons.broken_image_outlined));
    }
    return TextButton.icon(
      onPressed: () => setState(() => _load = true),
      icon: const Icon(Icons.image_outlined),
      label: Text('${AppLocalizations.of(context)!.loadImage} · ${uri.host}'),
    );
  }
}

class ChatImage extends StatefulWidget {
  const ChatImage({super.key, required this.message});
  final types.ImageMessage message;

  @override
  State<ChatImage> createState() => _ChatImageState();
}

class _ChatImageState extends State<ChatImage> {
  // The URI is immutable for each keyed message. Decode once per visible image.
  late final _bytes = _decode();

  Uint8List? _decode() {
    try {
      return base64Decode(widget.message.uri.split(',').last);
    } on FormatException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    const error = Icon(Icons.broken_image_outlined);
    if (bytes == null) return error;
    return Image.memory(bytes,
        width: 200,
        fit: BoxFit.contain,
        cacheWidth: 600,
        semanticLabel: widget.message.name,
        errorBuilder: (_, __, ___) => error);
  }
}
