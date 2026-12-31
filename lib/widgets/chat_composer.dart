import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';

class ChatComposer extends StatelessWidget {
  const ChatComposer(
      {super.key,
      required this.controller,
      required this.onSend,
      this.onStop,
      this.onRetry,
      this.onAttach,
      this.voiceOnly = false});

  final TextEditingController controller;
  final ValueChanged<String> onSend;
  final VoidCallback? onStop;
  final VoidCallback? onRetry;
  final VoidCallback? onAttach;
  final bool voiceOnly;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (onRetry != null)
            TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(strings.retryResponse)),
          DecoratedBox(
            decoration: BoxDecoration(
              border:
                  Border.all(color: colors.onSurface.withValues(alpha: .12)),
              color: colors.onSurface.withValues(alpha: .045),
              borderRadius: BorderRadius.circular(26),
            ),
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                  onAttach != null ? 2 : 18, 2, 2, 2),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                if (onAttach != null)
                  IconButton(
                      onPressed: onStop == null ? onAttach : null,
                      tooltip: voiceOnly
                          ? strings.settingsTitleVoice
                          : strings.tooltipAttachment,
                      icon: Icon(voiceOnly
                          ? Icons.graphic_eq_rounded
                          : Icons.add_rounded)),
                Expanded(
                    child: TextField(
                  controller: controller,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  minLines: 1,
                  maxLines: 5,
                  decoration: InputDecoration(
                    hintText: strings.messageInputPlaceholder,
                    border: InputBorder.none,
                  ),
                )),
                if (onStop != null)
                  IconButton.filled(
                      tooltip: strings.stopResponse,
                      icon: const Icon(Icons.stop_rounded),
                      onPressed: onStop)
                else
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: controller,
                    builder: (context, value, _) {
                      final text = value.text.trim();
                      return IconButton.filled(
                        tooltip: strings.tooltipSend,
                        onPressed: text.isEmpty ? null : () => onSend(text),
                        icon: const Icon(Icons.arrow_upward_rounded),
                      );
                    },
                  ),
              ]),
            ),
          ),
        ]));
  }
}

class ChatWelcome extends StatelessWidget {
  const ChatWelcome(
      {super.key,
      required this.connected,
      required this.selected,
      required this.onSetup});

  final bool connected;
  final bool selected;
  final VoidCallback onSetup;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Center(
        child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ImageIcon(AssetImage('assets/logo512.png'), size: 64),
          const SizedBox(height: 16),
          Text(strings.appTitle,
              style: theme.textTheme.headlineMedium
                  ?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(
              !connected
                  ? strings.connectHint
                  : selected
                      ? strings.readyHint
                      : strings.noModelSelected,
              style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: .65)),
              textAlign: TextAlign.center),
          if (!connected || !selected) ...[
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onSetup,
              icon:
                  Icon(connected ? Icons.layers_outlined : Icons.dns_outlined),
              label:
                  Text(connected ? strings.selectModel : strings.connectHost),
            ),
          ],
        ]),
      ),
    ));
  }
}
