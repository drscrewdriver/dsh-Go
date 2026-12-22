import 'package:dsh_app/state/extension_dock_state.dart';
import 'package:dsh_app/ui/chat/dock/extension_dock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('progress snapshot keeps human rows and derives summary progress', () {
    final snapshot = parseProgressSnapshot('s1', {
      'ok': true,
      'summary': {'done': 2, 'total': 4, 'percent': 50},
      'items': [
        {'title': 'finished', 'status': 'done'},
        {'title': 'running task', 'status': 'doing'},
        {'title': 'queued task', 'status': 'todo'},
      ],
    });
    expect(snapshot.progressDone, 2);
    expect(snapshot.progressTotal, 4);
    expect(snapshot.progressPercent, 50);
    expect(snapshot.progressRows.map((row) => row.title), ['running task', 'queued task']);
  });

  test('taskboard state projects cards and tolerates missing fields', () {
    final cards = parseTaskboardState({
      'ok': true,
      'tasks': [
        {'title': 'First card', 'stage': 'doing'},
        {'name': 'Second card', 'status': 'done'},
        {'stage': 'todo'},
      ],
    });
    expect(cards.map((card) => card.title), ['First card', 'Second card']);
    expect(cards.first.stage, 'doing');
  });

  testWidgets('dock renders progress bar and task cards', (tester) async {
    const snapshot = ExtensionDockSnapshot(
      sessionId: 's1',
      progressDone: 1,
      progressTotal: 2,
      progressPercent: 50,
      progressRows: [ProgressPanelRow(title: 'ship panel', status: 'doing')],
      taskboardCards: [TaskboardPanelCard(title: 'Card A', stage: 'todo')],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          extensionDockProvider('s1').overrideWith((ref) => Stream.value(snapshot)),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ExtensionDockSlot(sessionId: 's1')),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.textContaining('ship panel'), findsOneWidget);
    expect(find.textContaining('Card A'), findsOneWidget);
  });
}
