import 'package:flutter_test/flutter_test.dart';
import 'package:ollama_app/worker/reasoning.dart';

void main() {
  test(
    'partial inline tags and unfinished thoughts never enter the answer',
    () {
      final reply = ReplyBuffer();
      for (final part in ['<thi', 'nk>', '推', '理', '</th', 'ink>']) {
        reply.add(part);
        expect(reply.snapshot(done: false).answer, isEmpty);
      }
      final closed = reply.snapshot(done: false);
      expect(closed.reasoning, '推理');
      expect(closed.thinkClosed, isTrue);
      expect(closed.durationMs, isNonNegative);
      reply.add('答案');
      expect(reply.snapshot(done: true).answer, '答案');
    },
  );

  test('native thinking closes when the answer begins', () {
    final reply = ReplyBuffer()..add('', thinking: 'one');
    expect(reply.snapshot(done: false).thinkClosed, isFalse);
    reply.add('', thinking: ' two');
    reply.add('answer');
    final result = reply.snapshot(done: false);
    expect(result.thinkClosed, isTrue);
    expect(result.reasoning, 'one two');
    expect(result.answer, 'answer');
    reply.add('!');
    expect(reply.snapshot(done: true).durationMs, result.durationMs);
  });

  test('inline parsing preserves surrounding text and literal suffixes', () {
    final result = parseRawAssistantText(
      'İ before <THINK> 思考 </Think> after <',
    );
    expect(result.reasoning, '思考');
    expect(result.answer, 'İ before\n\nafter <');
    expect(parseRawAssistantText('x <thi').answer, 'x <thi');
    expect(parseRawAssistantText('x < y').answer, 'x < y');
    expect(assistantAnswer('<think>unfinished'), isEmpty);
  });

  test('compact and legacy comments decode to the same payload', () {
    final payload = ReasoningPayload(
      reasoning: '🔎 计算中',
      answer: '长答案' * 100,
      thinkClosed: true,
      durationMs: 123,
    );
    final legacy = payload.answer + encodeReasoningComment(payload);
    final compact = assistantMessageText(payload);
    expect(compact.length, lessThan(legacy.length));
    for (final text in [legacy, compact]) {
      expect(decodeReasoningComment(text)?.toJson(), payload.toJson());
      expect(assistantAnswer(text), payload.answer);
    }
    expect(decodeReasoningComment('<!--reasoning:MQ==-->'), isNull);
    expect(decodeReasoningComment('<!--reasoning:x-->'), isNull);
    expect(decodeReasoningComment('hello'), isNull);
  });
  test('multiple thought blocks are independent of chunk boundaries', () {
    const source = 'first <THINK>one</THINK> middle <think>two</think> end <';
    final parsed = parseRawAssistantText(source);
    expect(parsed.reasoning, 'one\n\ntwo');
    expect(parsed.answer, 'first\n\nmiddle\n\nend <');
    for (var size = 1; size <= source.length; size++) {
      final reply = ReplyBuffer();
      for (var offset = 0; offset < source.length; offset += size) {
        reply.add(
            source.substring(offset, (offset + size).clamp(0, source.length)));
        final current = reply.snapshot(done: false);
        expect(current.answer, isNot(contains('one')));
        expect(current.answer, isNot(contains('two')));
      }
      final done = reply.snapshot(done: true);
      expect(done.reasoning, parsed.reasoning);
      expect(done.answer, parsed.answer);
    }
  });

  test('long answers reuse completed reasoning without trimming history', () {
    final thought = '思考 details ' * 10000;
    final reply = ReplyBuffer()..add('<think>$thought</think>');
    final initial = reply.snapshot(done: false);
    for (var i = 0; i < 100; i++) {
      reply.add('响应' * 200);
      final update = reply.snapshot(done: false);
      expect(identical(update.reasoning, initial.reasoning), isTrue);
    }
    final done = reply.snapshot(done: true);
    expect(done.reasoning, thought.trim());
    expect(done.answer, '响应' * 20000);
  });
}
