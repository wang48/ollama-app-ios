import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_test/flutter_test.dart';
import 'package:ollama_app/worker/message_history.dart';
import 'package:ollama_app/worker/reasoning.dart';
import 'package:ollama_dart/ollama_dart.dart' as llama;

void main() {
  const user = types.User(id: 'user');
  const assistant = types.User(id: 'assistant');

  types.ImageMessage image(String id) => types.ImageMessage(
        author: user,
        id: id,
        name: '$id.jpeg',
        uri: 'data:image/jpeg;base64,$id',
        size: 3,
      );

  test(
    'images belong to the following prompt, not to a previous turn',
    () async {
      final history = await buildChatHistory(
        [
          const types.TextMessage(author: user, id: '3', text: 'next'),
          image('YWFh'),
          image('YmJi'),
          const types.TextMessage(
            author: assistant,
            id: '2',
            text: '<think>hidden</think>reply',
          ),
          const types.TextMessage(
            author: user,
            id: '1',
            text: 'explain <think>',
          ),
          image('Y2Nj'),
        ],
        userId: user.id,
        systemPrompt: 'system prompt',
      );
      expect(history.map((m) => m.role), [
        llama.MessageRole.system,
        llama.MessageRole.user,
        llama.MessageRole.assistant,
        llama.MessageRole.user,
      ]);
      expect(history.map((m) => m.content), [
        'system prompt',
        'explain <think>',
        'reply',
        'next',
      ]);
      expect(history[1].images, ['Y2Nj']);
      expect(history[2].images, isNull);
      expect(history[3].images, ['YmJi', 'YWFh']);
    },
  );

  test('building different histories cannot leak attachments', () async {
    const question = types.TextMessage(author: user, id: '1', text: 'question');
    final results = await Future.wait([
      buildChatHistory([question, image('YWFh')], userId: user.id),
      buildChatHistory([question], userId: user.id),
    ]);
    expect(results.first.single.images, ['YWFh']);
    expect(results.last.single.images, isNull);
    await expectLater(
      imageBase64('data:image/jpeg,abc'),
      throwsFormatException,
    );
  });

  test('a title transcript excludes system, reasoning and image bytes', () {
    final text = assistantMessageText(
      ReasoningPayload(
        reasoning: 'private',
        answer: 'public',
        thinkClosed: true,
      ),
    );
    final transcript = titleTranscript([
      {'role': 'system', 'content': 'instructions'},
      {'role': 'user', 'type': 'image', 'content': 'YWFh'},
      {'role': 'user', 'content': 'question'},
      {'role': 'assistant', 'content': text},
    ]);
    expect(transcript, [
      {'role': 'user', 'content': '<user inserted an image>'},
      {'role': 'user', 'content': 'question'},
      {'role': 'assistant', 'content': 'public'},
    ]);
    expect(titleTranscript([]), isEmpty);
  });
}
