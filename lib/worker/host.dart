import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ollama_dart/ollama_dart.dart' as llama;
import 'package:shared_preferences/shared_preferences.dart';

/// A registry may have a port before the path. Only a trailing colon after
/// the last slash starts an Ollama model tag.
String shortModelName(String name) {
  final separator = name.lastIndexOf(':');
  return separator > name.lastIndexOf('/')
      ? name.substring(0, separator)
      : name;
}

/// Accept the server URL, a reverse-proxy prefix, or a LAN host:port.
/// All callers append /api themselves, so strip it if the user pasted it.
String? normalizeHost(String? input) {
  var value = input?.trim() ?? '';
  if (value.isEmpty || value.contains(RegExp(r'[\s\\]'))) return null;
  if (!value.contains('://')) {
    if (!RegExp(r'^(?:\[[^\]]+\]|[\w.-]+):\d+(?:/|$)').hasMatch(value)) {
      return null;
    }
    value = 'http://$value';
  }
  final authority = value.substring(value.indexOf('://') + 3).split('/').first;
  if (authority.contains('@') || authority.endsWith(':')) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty ||
      uri.host.contains('%') ||
      uri.port < 1 ||
      uri.port > 65535 ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  final path = uri.path.split('/');
  while (path.isNotEmpty && (path.last.isEmpty || path.last == 'api')) {
    path.removeLast();
  }
  return '${uri.origin}${path.join('/')}';
}

final _headerName = RegExp(r"^[!#\$%&'*+.^_`|~a-zA-Z0-9-]+$");
final _invalidHeaderValue = RegExp(r'[\x00-\x08\x0a-\x1f\x7f]|[^\x00-\xff]');

/// An empty field clears the headers. Invalid input must never reach the client.
Map<String, String>? parseHostHeaders(String? input) {
  if (input == null || input.trim().isEmpty) return {};
  try {
    final data = jsonDecode(input);
    if (data is! Map<String, dynamic>) return null;
    final names = <String>{};
    final result = <String, String>{};
    for (final entry in data.entries) {
      final value = entry.value;
      if (!_headerName.hasMatch(entry.key) ||
          !names.add(entry.key.toLowerCase()) ||
          value is! String ||
          _invalidHeaderValue.hasMatch(value)) {
        return null;
      }
      result[entry.key] = value;
    }
    return result;
  } on FormatException {
    return null;
  }
}

/// Never forward a stored token when testing a different host or proxy prefix.
Map<String, String> headersForHost(SharedPreferences prefs, String? address) {
  final saved = normalizeHost(prefs.getString('host'));
  if (saved == null || saved != normalizeHost(address)) return {};
  return parseHostHeaders(prefs.getString('hostHeaders')) ?? {};
}

String connectionErrorType(Object error) {
  if (error is TimeoutException) return 'timeout';
  if (error is llama.OllamaClientException) {
    final code = error.code;
    if (code != null) return hostStatusError(code);
    final cause = error.body;
    if (cause is Exception) return connectionErrorType(cause);
  }
  if (error is http.BaseResponse) return hostStatusError(error.statusCode);
  if (error is http.ClientException) return 'host';
  return 'other';
}

String hostStatusError(int status, {String fallback = 'other'}) =>
    switch (status) {
      401 || 403 => 'auth',
      408 || 504 => 'timeout',
      429 => 'ratelimit',
      _ => fallback,
    };

/// Return a localization key on failure. The caller owns and closes the client.
Future<String?> checkOllamaHost(http.Client client, String address,
    Map<String, String> headers, Duration timeout) async {
  Future<String?> probe() async {
    final request = http.Request('GET', Uri.parse('$address/api/tags'))
      ..followRedirects = false
      ..headers.addAll(headers);
    final response = await client.send(request);
    if (response.statusCode != 200) {
      return hostStatusError(response.statusCode, fallback: 'host');
    }
    final body = await response.stream
        .transform(utf8.decoder)
        .transform(json.decoder)
        .single;
    return body is Map && body['models'] is List ? null : 'host';
  }

  try {
    return await probe().timeout(timeout);
  } on TimeoutException {
    return 'timeout';
  } on Exception {
    return 'host';
  }
}
