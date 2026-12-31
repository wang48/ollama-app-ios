import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';

class EditSheet extends StatefulWidget {
  const EditSheet(
      {super.key,
      required this.title,
      required this.initial,
      this.description,
      this.placeholder,
      this.maxLines = 1,
      this.suggestTitle,
      this.validate});

  final String title;
  final String initial;
  final String? description;
  final String? placeholder;
  final int maxLines;
  final Future<String> Function()? suggestTitle;
  final Future<String?> Function(String)? validate;

  @override
  State<EditSheet> createState() => _EditSheetState();
}

class _EditSheetState extends State<EditSheet> {
  late final _text = TextEditingController(text: widget.initial);
  var _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _apply({bool suggest = false}) async {
    if (_busy) return;
    final value = _text.text;
    if (!suggest && value.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (suggest) {
        final title = await widget.suggestTitle!();
        if (mounted && title.isNotEmpty) _text.text = title;
      } else {
        final error = await widget.validate?.call(value);
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        if (error != null) {
          _error = error;
        } else {
          Navigator.pop(context, value);
        }
      }
    } catch (_) {
      if (mounted) {
        _error = AppLocalizations.of(context)!.settingsHostInvalid('other');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    return SafeArea(
        child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          16, 0, 16, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
          if (widget.description != null) ...[
            const SizedBox(height: 8),
            Text(widget.description!),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _text,
            readOnly: _busy,
            autofocus: true,
            autocorrect: widget.validate == null,
            enableSuggestions: widget.validate == null,
            keyboardType: widget.maxLines == 1
                ? TextInputType.text
                : TextInputType.multiline,
            minLines: 1,
            maxLines: widget.maxLines,
            onSubmitted: (_) => _apply(),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: widget.placeholder,
              errorText: _error,
              errorMaxLines: 3,
              suffixIcon: IconButton(
                  tooltip: strings.tooltipSave,
                  onPressed: _busy ? null : _apply,
                  icon: const Icon(Icons.check_rounded)),
              prefixIcon: widget.suggestTitle == null
                  ? null
                  : IconButton(
                      tooltip: strings.tooltipLetAIThink,
                      onPressed: _busy ? null : () => _apply(suggest: true),
                      icon: const Icon(Icons.auto_awesome_rounded)),
            ),
          ),
          if (_busy) const LinearProgressIndicator(),
        ],
      ),
    ));
  }
}
