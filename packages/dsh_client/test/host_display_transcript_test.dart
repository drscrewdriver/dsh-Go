import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  test('host display snapshot is rendered directly through ChatTranscript.items', () {
    final snapshot = MobileMessagesResponse.fromJson({
      'items': [
        {
          'id': 'msg:0',
          'kind': 'message',
          'seq': 0,
          'revisionSeq': 0,
          'role': 'user',
          'text': 'Hello host fold',
        },
        {
          'id': 'msg:1',
          'kind': 'message',
          'seq': 1,
          'revisionSeq': 1,
          'role': 'assistant',
          'text': 'Answer from projection',
          'turn': 1,
          'step': 1,
        },
        {
          'id': 'tool:c1',
          'kind': 'tool',
          'seq': 2,
          'revisionSeq': 2,
          'tool': {'callId': 'c1', 'name': 'read_file', 'arguments': '{}', 'state': 'running'},
        },
        {
          'id': 'compaction:k1',
          'kind': 'compaction',
          'seq': 3,
          'revisionSeq': 3,
          'structural': true,
          'compaction': {'compactionId': 'k1', 'state': 'running'},
        },
        {
          'id': 'command:q1',
          'kind': 'command',
          'seq': 4,
          'revisionSeq': 4,
          'structural': true,
          'command': {'commandId': 'q1', 'name': 'compact', 'args': '--force'},
        },
      ],
      'lastSeq': 4,
      'oldestSeq': 0,
      'hasMore': true,
      'toolResults': [
        {
          'callId': 'c1',
          'itemId': 'tool:c1',
          'state': 'succeeded',
          'output': 'file body',
          'resultSeq': 5,
          'revisionSeq': 5,
        },
      ],
    });

    final transcript = ChatTranscript()..replaceHostDisplay(snapshot);
    expect(transcript.usesHostDisplay, isTrue);
    expect(transcript.cursor, 4);
    expect(transcript.hasMoreHistory, isTrue);
    final items = transcript.items;
    expect(items, hasLength(5));
    expect((items[0] as UserChatItem).text, 'Hello host fold');
    expect((items[1] as AssistantChatItem).text, 'Answer from projection');
    expect((items[2] as ToolChatItem).status, ToolStatus.succeeded);
    expect((items[2] as ToolChatItem).resultText, 'file body');
    expect((items[3] as NoticeChatItem).kind, 'compacted');
    expect((items[4] as NoticeChatItem).text, '/compact --force');
  });

  test('incremental host envelope updates rows by id, applies state-only tool patches and advances cursor', () {
    final transcript = ChatTranscript()
      ..replaceHostDisplay(
        MobileMessagesResponse.fromJson({
          'items': [
            {
              'id': 'msg:0',
              'kind': 'message',
              'seq': 0,
              'revisionSeq': 0,
              'role': 'user',
              'text': 'question',
            },
            {
              'id': 'tool:c1',
              'kind': 'tool',
              'seq': 1,
              'revisionSeq': 1,
              'tool': {'callId': 'c1', 'name': 'grep', 'arguments': '{}', 'state': 'running'},
            },
            {
              'id': 'compaction:k1',
              'kind': 'compaction',
              'seq': 2,
              'revisionSeq': 2,
              'structural': true,
              'compaction': {'compactionId': 'k1', 'state': 'running'},
            },
          ],
          'lastSeq': 2,
          'oldestSeq': 0,
          'hasMore': false,
        }),
      );

    final changed = transcript.applyHostDisplay(
      MobileMessagesResponse.fromJson({
        'items': [
          {
            'id': 'compaction:k1',
            'kind': 'compaction',
            'seq': 2,
            'revisionSeq': 4,
            'structural': true,
            'compaction': {'compactionId': 'k1', 'state': 'done', 'summary': 'condensed'},
          },
          {
            'id': 'msg:4',
            'kind': 'message',
            'seq': 4,
            'revisionSeq': 4,
            'role': 'assistant',
            'text': 'fresh answer',
          },
        ],
        'lastSeq': 4,
        'oldestSeq': 0,
        'hasMore': true,
        'toolResults': [
          {
            'callId': 'c1',
            'itemId': 'tool:c1',
            'state': 'failed',
            'resultSeq': 3,
            'revisionSeq': 3,
          },
        ],
      }),
    );
    expect(changed, isTrue);
    expect(transcript.cursor, 4);
    expect(transcript.hasMoreHistory, isTrue);
    expect(transcript.items, hasLength(4));
    expect((transcript.items[1] as ToolChatItem).status, ToolStatus.failed);
    expect((transcript.items[2] as NoticeChatItem).text, 'condensed');
    expect((transcript.items[3] as AssistantChatItem).text, 'fresh answer');

    // Replayed durable rows at or below the cursor are idempotent.
    final duplicate = MobileMessagesResponse.fromJson({
      'items': [
        {
          'id': 'msg:4',
          'kind': 'message',
          'seq': 4,
          'revisionSeq': 4,
          'role': 'assistant',
          'text': 'stale replay',
        },
      ],
      'lastSeq': 4,
      'hasMore': true,
    });
    expect(transcript.applyHostDisplay(duplicate), isFalse);
    expect((transcript.items[3] as AssistantChatItem).text, 'fresh answer');

    // resyncRequired leaves rows and cursor untouched and asks for a snapshot.
    final resync = MobileMessagesResponse.fromJson({
      'items': [],
      'lastSeq': 4,
      'hasMore': true,
      'resyncRequired': true,
    });
    expect(transcript.applyHostDisplay(resync), isFalse);
    expect(transcript.cursor, 4);
    expect(transcript.items, hasLength(4));
  });
}
