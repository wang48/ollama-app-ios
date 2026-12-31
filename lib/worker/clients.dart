import 'package:http/http.dart' as http;
import 'package:ollama_dart/ollama_dart.dart' as llama;

import '../main.dart';
import 'host.dart';

export 'host.dart' show connectionErrorType;

/// Custom request headers can include private tokens unknown to the HTTP
/// library. Do not let it automatically forward them to a redirect target.
class OllamaHttpClient extends http.BaseClient {
  OllamaHttpClient(this._client);

  final http.Client _client;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

final httpClient = http.Client();
final ollamaHttpClient = OllamaHttpClient(httpClient);

Map<String, String> get hostHeaders => headersForHost(prefs!, host);

llama.OllamaClient createOllamaClient({http.Client? client}) =>
    llama.OllamaClient(
      headers: hostHeaders,
      baseUrl: "$host/api",
      client: client == null ? ollamaHttpClient : OllamaHttpClient(client),
    );
