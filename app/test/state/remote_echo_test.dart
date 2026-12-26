import 'package:dsh_app/state/remote_echo.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

SyncDisplayItem user(int seq, String text, {String? requestId}) => SyncDisplayItem({
  'id': 'msg:$seq',
  'kind': 'message',
  'seq': seq,
  'revisionSeq': seq,
  'role': 'user',
  'text': text,
  'requestId': ?requestId,
});

void main() {
  const a = RemotePendingEcho(requestId: 'a', text: 'hello');
  const b = RemotePendingEcho(requestId: 'b', text: 'hello');
  const failed = RemotePendingEcho(requestId: 'f', text: 'failed', failed: true);

  test('requestId match settles one echo before or after a snapshot cursor', () {
    expect(
      settleRemotePendingEchoes(
        pending: [a, b],
        rows: [user(1, 'other', requestId: 'a')],
        previousCursor: 9,
        newCursor: 9,
      ),
      {'a'},
    );
  });

  test('duplicate text without ids settles at most one matching prompt per new row', () {
    expect(settleRemotePendingEchoes(pending: [a, b], rows: [user(2, 'hello')], previousCursor: 1, newCursor: 2), {
      'a',
    });
    expect(
      settleRemotePendingEchoes(
        pending: [a, b],
        rows: [user(2, 'hello'), user(3, 'hello')],
        previousCursor: 1,
        newCursor: 3,
      ),
      {'a', 'b'},
    );
  });

  test('old rows or unrelated text never settle pending prompts', () {
    expect(settleRemotePendingEchoes(pending: [a], rows: [user(1, 'hello')], previousCursor: 1, newCursor: 2), isEmpty);
    expect(settleRemotePendingEchoes(pending: [a], rows: [user(2, 'other')], previousCursor: 1, newCursor: 2), isEmpty);
  });

  test('failed prompt stays visible without authoritative requestId echo', () {
    expect(
      settleRemotePendingEchoes(pending: [failed], rows: [user(2, 'failed')], previousCursor: 1, newCursor: 2),
      isEmpty,
    );
    expect(
      settleRemotePendingEchoes(
        pending: [failed],
        rows: [user(2, 'failed', requestId: 'f')],
        previousCursor: 1,
        newCursor: 2,
      ),
      {'f'},
    );
  });

  test('assistant and tool rows never settle user prompts', () {
    final assistant = SyncDisplayItem({
      'id': 'msg:2',
      'kind': 'message',
      'seq': 2,
      'revisionSeq': 2,
      'role': 'assistant',
      'text': 'hello',
      'requestId': 'a',
    });
    expect(settleRemotePendingEchoes(pending: [a], rows: [assistant], previousCursor: 1, newCursor: 2), isEmpty);
  });
}
