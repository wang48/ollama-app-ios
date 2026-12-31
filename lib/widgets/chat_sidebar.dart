import 'package:flutter/material.dart';
import '../l10n/gen/app_localizations.dart';
import '../worker/chat_store.dart';

class ChatSidebar extends StatefulWidget {
  const ChatSidebar(
      {super.key,
      required this.chats,
      required this.current,
      required this.onSelect,
      required this.onRename,
      required this.onDelete,
      required this.onNew,
      required this.onSettings,
      required this.tip,
      required this.onNextTip,
      this.onInstall,
      this.updateAvailable = false});

  final Iterable<ChatSummary> chats;
  final String? current;
  final ValueChanged<String> onSelect;
  final ValueChanged<ChatSummary>? onRename;
  final Future<bool> Function(String) onDelete;
  final VoidCallback? onNew;
  final VoidCallback? onSettings;
  final VoidCallback? onInstall;
  final bool updateAvailable;
  final String? tip;
  final VoidCallback onNextTip;

  @override
  State<ChatSidebar> createState() => _ChatSidebarState();
}

class _ChatSidebarState extends State<ChatSidebar> {
  String _filter = '';

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final items = widget.chats
        .where((chat) =>
            chat.title.toLowerCase().contains(_filter) ||
            (chat.model?.toLowerCase().contains(_filter) ?? false))
        .toList();

    return SafeArea(
        child: Column(children: [
      if (widget.onNew != null)
        ListTile(
          leading: const Icon(Icons.edit_square),
          title: Text(strings.optionNewChat),
          onTap: widget.onNew,
        ),
      if (widget.chats.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          child: TextField(
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              filled: true,
              isDense: true,
              hintText: strings.searchChats,
              prefixIcon: const Icon(Icons.search_rounded),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none),
            ),
            onChanged: (text) =>
                setState(() => _filter = text.trim().toLowerCase()),
          ),
        ),
      Expanded(
          child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount: items.isEmpty ? 1 : items.length,
        itemBuilder: (context, index) {
          if (items.isEmpty) {
            return Column(children: [
              ListTile(title: Text(strings.optionNoChatFound)),
              if (widget.chats.isEmpty && widget.tip != null)
                ListTile(
                    leading: const Icon(Icons.lightbulb_outline_rounded),
                    title: Text(widget.tip!, style: theme.textTheme.bodyMedium),
                    onTap: widget.onNextTip),
            ]);
          }
          final chat = items[index];
          final selected = widget.current == chat.uuid;
          return Dismissible(
            key: ValueKey(chat.uuid),
            direction: DismissDirection.startToEnd,
            background: ColoredBox(
                color: theme.colorScheme.errorContainer,
                child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Icon(Icons.delete_outline_rounded,
                            color: theme.colorScheme.onErrorContainer)))),
            confirmDismiss: (_) async {
              // The store removes the row when confirmed, including deletes
              // from the overflow menu. Do not remove it a second time.
              await widget.onDelete(chat.uuid);
              return false;
            },
            child: ListTile(
              contentPadding: const EdgeInsetsDirectional.only(start: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              selectedTileColor:
                  theme.colorScheme.primary.withValues(alpha: 0.10),
              selected: selected,
              leading: Icon(
                  selected
                      ? Icons.chat_bubble_rounded
                      : Icons.chat_bubble_outline_rounded,
                  size: 20),
              title: Text(chat.title,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: chat.model == null
                  ? null
                  : Text(chat.model!,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => widget.onSelect(chat.uuid),
              onLongPress:
                  widget.onRename == null ? null : () => widget.onRename!(chat),
              trailing: PopupMenuButton<String>(
                tooltip: strings.tooltipOptions,
                icon: const Icon(Icons.more_horiz_rounded),
                onSelected: (action) {
                  if (action == 'rename') {
                    widget.onRename?.call(chat);
                  } else {
                    widget.onDelete(chat.uuid);
                  }
                },
                itemBuilder: (context) => [
                  if (widget.onRename != null)
                    PopupMenuItem(
                        value: 'rename', child: Text(strings.renameChat)),
                  PopupMenuItem(
                      value: 'delete',
                      child: Text(strings.deleteChat,
                          style: TextStyle(color: theme.colorScheme.error))),
                ],
              ),
            ),
          );
        },
      )),
      const Divider(height: 1),
      if (widget.onInstall != null)
        ListTile(
            leading: const Icon(Icons.install_mobile_rounded),
            title: Text(strings.optionInstallPwa),
            onTap: widget.onInstall),
      if (widget.onSettings != null)
        ListTile(
            leading: Badge(
                isLabelVisible: widget.updateAvailable,
                child: const Icon(Icons.settings_outlined)),
            title: Text(strings.optionSettings),
            onTap: widget.onSettings),
    ]));
  }
}
