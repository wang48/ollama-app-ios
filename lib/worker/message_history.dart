import 'dart:convert';
import 'dart:io';

import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:ollama_dart/ollama_dart.dart' as llama;

import 'reasoning.dart';

/// Loaded conversations already contain base64 data. Only newly picked images
/// need a file read. Preserve the original bytes regardless of the image type.
Future<String> imageBase64(String uri) async {
  if (uri.startsWith('data:')) {
    const separator = ';base64,';
    final offset = uri.indexOf(separator);
    if (!uri.startsWith('data:image/') || offset < 0) {
      throw const FormatException('Expected a base64 image');
    }
    return uri.substring(offset + separator.length);
  }
  return base64Encode(await File(uri).readAsBytes());
}

/// The UI is newest-first, while Ollama expects chronological turns. In the
/// UI a user picks images first and then submits the accompanying prompt.
Future<List<llama.Message>> buildChatHistory(
  List<types.Message> newestFirst, {
  required String userId,
  String? systemPrompt,
}) async {
  final result = <llama.Message>[
    if (systemPrompt != null)
      llama.Message(role: llama.MessageRole.system, content: systemPrompt),
  ];
  var attachments = <String>[];
  for (final message in newestFirst.reversed) {
    final isUser = message.author.id == userId;
    if (message is types.ImageMessage && isUser) {
      attachments.add(await imageBase64(message.uri));
    } else if (message is types.TextMessage) {
      final text = isUser ? message.text : assistantAnswer(message.text);
      if (isUser || text.isNotEmpty) {
        result.add(
          llama.Message(
            role: isUser ? llama.MessageRole.user : llama.MessageRole.assistant,
            content: text,
            images: isUser && attachments.isNotEmpty ? attachments : null,
          ),
        );
      }
      attachments = <String>[];
    }
  }
  return result;
}

/// Titles only need a transcript, never image bytes or private reasoning.
List<Map<String, String>> titleTranscript(List<Map<String, dynamic>> history) {
  final transcript = <Map<String, String>>[];
  for (final entry in history) {
    final role = entry['role'];
    if (role != 'user' && role != 'assistant') continue;
    final content = entry['content'];
    if (entry['type'] == 'image') {
      transcript.add({'role': role, 'content': '<$role inserted an image>'});
    } else if (content is String) {
      final text = role == 'user' ? content : assistantAnswer(content);
      if (text.isNotEmpty) transcript.add({'role': role, 'content': text});
    }
  }
  return transcript;
}
