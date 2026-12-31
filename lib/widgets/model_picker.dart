import 'package:flutter/material.dart';
import 'package:ollama_dart/ollama_dart.dart' as llama;

import '../l10n/gen/app_localizations.dart';
import '../worker/host.dart';

typedef ModelChoice = ({String name, bool vision});

class ModelPicker extends StatefulWidget {
  const ModelPicker(
      {super.key,
      required this.client,
      required this.timeout,
      required this.selected,
      required this.showTags,
      required this.recommended});

  final llama.OllamaClient client;
  final Duration timeout;
  final String? selected;
  final bool showTags;
  final List<String> recommended;

  @override
  State<ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<ModelPicker> {
  Future<List<llama.Model>>? _models;
  String _query = '';
  String? _loading;

  Future<List<llama.Model>> _fetch() async {
    final response = await widget.client.listModels().timeout(widget.timeout);
    return (response.models ?? [])
        .where((m) => m.model?.trim().isNotEmpty == true)
        .toList();
  }

  // Start each retry when FutureBuilder can subscribe immediately. Otherwise
  // a fast failure before the next frame becomes an unhandled async error.
  void _retry() => setState(() => _models = null);

  Future<void> _choose(llama.Model entry) async {
    if (_loading != null) return;
    final name = entry.model!;
    setState(() => _loading = name);
    var vision = entry.details?.families?.contains('clip') ?? false;
    // Older servers may not implement /show. Only query the selected model
    // and keep the list usable if capability discovery fails.
    if (!vision) {
      try {
        final info = await widget.client
            .showModelInfo(request: llama.ModelInfoRequest(model: name))
            .timeout(widget.timeout);
        vision = info.capabilities?.contains(llama.Capability.vision) ?? false;
      } catch (_) {
        // A text-only model still works without /show.
      }
    }
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop<ModelChoice>(context, (name: name, vision: vision));
    }
  }

  Widget _entry(llama.Model entry, bool tags) {
    final name = entry.model!;
    final shortName = shortModelName(name);
    final selected = name == widget.selected;
    final meta = [
      entry.details?.parameterSize,
      entry.details?.quantizationLevel,
    ].whereType<String>().join(' · ');
    return ListTile(
      selected: selected,
      enabled: _loading == null,
      leading: Icon(entry.details?.families?.contains('clip') == true
          ? Icons.collections_outlined
          : widget.recommended.contains(shortName)
              ? Icons.star_outline_rounded
              : Icons.layers_outlined),
      title: Tooltip(
        message: name,
        child: Text(tags ? name : shortName,
            maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
      subtitle: meta.isEmpty
          ? null
          : Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: _loading == name
          ? const SizedBox.square(
              dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : selected
              ? const Icon(Icons.check_rounded)
              : null,
      onTap: () => _choose(entry),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final height = MediaQuery.sizeOf(context).height;
    // In landscape the keyboard can leave less than one row below the search
    // field. Keep the field mounted while the available viewport changes.
    final compact = keyboard > 0 && height - keyboard < 250;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: SizedBox(
          height: height * 0.58,
          child: FutureBuilder<List<llama.Model>>(
            future: _models ??= _fetch(),
            builder: (context, snapshot) {
              final all = snapshot.data ?? const <llama.Model>[];
              final names = all.map((m) => shortModelName(m.model!)).toSet();
              final tags = widget.showTags || names.length < all.length;
              final matches = _query.isEmpty
                  ? all
                  : all
                      .where((entry) =>
                          entry.model!.toLowerCase().contains(_query))
                      .toList();
              return CustomScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverToBoxAdapter(
                    child: compact
                        ? const SizedBox.shrink()
                        : ListTile(
                            title: Text(strings.selectModel,
                                style: Theme.of(context).textTheme.titleLarge),
                            trailing: TextButton.icon(
                              onPressed: _loading == null
                                  ? () => Navigator.pop<ModelChoice>(
                                      context, (name: '', vision: false))
                                  : null,
                              icon: const Icon(Icons.add_rounded),
                              label: Text(strings.modelDialogAddModel),
                            ),
                          ),
                  ),
                  if (snapshot.connectionState != ConnectionState.done)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (snapshot.hasError)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                          child: TextButton.icon(
                        onPressed: _retry,
                        icon: const Icon(Icons.refresh),
                        label: Text(strings.settingsHostInvalid(
                            connectionErrorType(snapshot.error!))),
                      )),
                    )
                  else ...[
                    if (all.length > 5)
                      PinnedHeaderSliver(
                        child: Material(
                          color:
                              Theme.of(context).colorScheme.surfaceContainerLow,
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                                horizontal: 16, vertical: compact ? 0 : 8),
                            child: TextField(
                              onChanged: (value) => setState(
                                  () => _query = value.trim().toLowerCase()),
                              decoration: InputDecoration(
                                isDense: compact,
                                hintText: strings.searchModels,
                                prefixIcon: const Icon(Icons.search),
                                filled: true,
                                border: const OutlineInputBorder(
                                    borderSide: BorderSide.none),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (matches.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: Text(strings.emptyModels)),
                      )
                    else
                      SliverList.builder(
                        itemCount: matches.length,
                        itemBuilder: (context, index) =>
                            _entry(matches[index], tags),
                      ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
