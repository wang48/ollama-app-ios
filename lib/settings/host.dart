import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:ollama_app/l10n/gen/app_localizations.dart';

import '../main.dart';
import '../worker/draft_store.dart';
import '../worker/haptic.dart';
import '../worker/host.dart';

class HostField extends StatefulWidget {
  const HostField({super.key, this.createClient});

  final http.Client Function()? createClient;

  @override
  State<HostField> createState() => _HostFieldState();
}

class _HostFieldState extends State<HostField> {
  final _controller = TextEditingController(
      text: useHost ? fixedHost : prefs?.getString('host'));
  http.Client? _probe;
  Map<String, String>? _draftHeaders;
  String? _error;
  bool _verified = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (_controller.text.isNotEmpty) _check(save: false);
  }

  void _cancelProbe() {
    _probe?.close();
    _probe = null;
  }

  @override
  void dispose() {
    _cancelProbe();
    _controller.dispose();
    super.dispose();
  }

  void _edited(String _) {
    if (_probe == null &&
        _draftHeaders == null &&
        !_verified &&
        _error == null) {
      return;
    }
    _cancelProbe();
    setState(() {
      _draftHeaders = null;
      _verified = false;
      _error = null;
    });
  }

  Future<void> _check({bool save = true}) async {
    if (_saving) return;
    if (save) FocusManager.instance.primaryFocus?.unfocus();
    _cancelProbe();
    final address = normalizeHost(_controller.text);
    if (address == null) {
      setState(() => _error = 'url');
      return;
    }
    final headers = _draftHeaders ?? headersForHost(prefs!, address);
    final client = widget.createClient?.call() ?? http.Client();
    setState(() {
      _probe = client;
      _verified = false;
      _error = null;
    });
    final timeout = Duration(
        milliseconds:
            (5000 * (prefs!.getDouble('timeoutMultiplier') ?? 1.0)).round());
    var error = await checkOllamaHost(client, address, headers, timeout);
    // A different address, a retry or a dismissed route supersedes this check.
    if (!mounted || _probe != client) return;
    _cancelProbe();
    if (save && error == null) {
      setState(() => _saving = true);
      try {
        await _save(address, headers);
      } catch (_) {
        error = 'other';
      }
      if (!mounted) return;
      if (error == null) {
        _controller.text = address;
        _draftHeaders = null;
        selectionHaptic();
      }
    }
    setState(() {
      _saving = false;
      _error = error;
      _verified = error == null;
    });
  }

  Future<void> _save(String address, Map<String, String> headers) async {
    final settings = prefs!;
    final changed = normalizeHost(settings.getString('host')) != address;
    final before = {
      for (final key in ['host', 'hostHeaders', 'model', 'multimodal'])
        key: settings.get(key),
    };
    Future<void> commit() async {
      try {
        // Remove the previous credentials first so an interrupted save cannot
        // associate them with the new server.
        if (changed) {
          for (final key in ['hostHeaders', 'model', 'multimodal']) {
            if (settings.containsKey(key) && !await settings.remove(key)) {
              throw Exception('Could not clear previous host settings');
            }
          }
        }
        if (!await settings.setString('host', address) ||
            !await settings.setString('hostHeaders', jsonEncode(headers))) {
          throw Exception('Could not store host settings');
        }
      } catch (_) {
        // Disconnect first, then restore credentials and finally their host.
        await settings.remove('host');
        for (final key in ['hostHeaders', 'model', 'multimodal', 'host']) {
          final value = before[key];
          if (value is String) {
            await settings.setString(key, value);
          } else if (value is bool) {
            await settings.setBool(key, value);
          } else {
            await settings.remove(key);
          }
        }
        rethrow;
      }
    }

    if (changed && before['host'] != null) {
      await DraftStore(settings).replaceHistory(commit);
    } else {
      await commit();
    }
    host = address;
    if (changed && !useModel) {
      model = null;
      multimodal = false;
      chatAllowed = false;
    }
  }

  Future<void> _editHeaders() async {
    final address = normalizeHost(_controller.text);
    if (address == null) {
      setState(() => _error = 'url');
      return;
    }
    if (_probe != null) setState(_cancelProbe);
    final current = _draftHeaders ?? headersForHost(prefs!, address);
    final labels = AppLocalizations.of(context)!;
    var text = current.isEmpty ? '' : jsonEncode(current);
    var obscured = true;
    var invalid = false;
    final draft = await showDialog<Map<String, String>>(
        context: context,
        builder: (context) => StatefulBuilder(builder: (context, update) {
              void submit() {
                final parsed = parseHostHeaders(text);
                if (parsed == null) {
                  update(() => invalid = true);
                  return;
                }
                Navigator.of(context).pop(parsed);
              }

              return AlertDialog(
                scrollable: true,
                title: Text(labels.settingsHostHeaderTitle),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(address),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: text,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    smartQuotesType: SmartQuotesType.disabled,
                    smartDashesType: SmartDashesType.disabled,
                    obscureText: obscured,
                    onChanged: (value) {
                      text = value;
                      if (invalid) update(() => invalid = false);
                    },
                    onFieldSubmitted: (_) => submit(),
                    decoration: InputDecoration(
                        hintText: '{"Authorization": "Bearer ..."}',
                        errorText:
                            invalid ? labels.settingsHostHeaderInvalid : null,
                        errorMaxLines: 4,
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          onPressed: () => update(() => obscured = !obscured),
                          icon: Icon(obscured
                              ? Icons.visibility
                              : Icons.visibility_off),
                        )),
                  ),
                ]),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                        MaterialLocalizations.of(context).cancelButtonLabel),
                  ),
                  FilledButton(
                      onPressed: submit, child: Text(labels.tooltipSave)),
                ],
              );
            }));
    if (!mounted || draft == null) return;
    _draftHeaders = draft;
    await _check();
  }

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    final busy = _saving || _probe != null;
    final error = _error;
    return PopScope(
      canPop: !_saving,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) _cancelProbe();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            enableSuggestions: false,
            readOnly: useHost || _saving,
            onChanged: _edited,
            onSubmitted: (_) => _check(),
            decoration: InputDecoration(
              labelText: labels.settingsHost,
              hintText: 'http://192.168.1.100:11434',
              suffixIcon: IconButton(
                tooltip: labels.tooltipAddHostHeaders,
                onPressed: _saving ? null : _editHeaders,
                icon: const Icon(Icons.key_rounded),
              ),
              border: const OutlineInputBorder(),
              errorMaxLines: 4,
              errorText: error == null
                  ? null
                  : (error == 'host' || error == 'url')
                      ? labels.settingsHostInvalidDetailed(error)
                      : labels.settingsHostInvalid(error),
            ),
          ),
          const SizedBox(height: 12),
          if (_verified)
            FilledButton.tonalIcon(
              onPressed: _check,
              icon: const Icon(Icons.check_circle_outline_rounded),
              label: Text(labels.settingsHostValid),
            )
          else
            FilledButton.icon(
              onPressed: busy ? null : _check,
              icon: busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.link_rounded),
              label:
                  Text(busy ? labels.settingsHostChecking : labels.connectHost),
            ),
        ],
      ),
    );
  }
}
