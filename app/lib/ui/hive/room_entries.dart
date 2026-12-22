import 'package:dsh_client/dsh_client.dart' show RoomTask, RoomTaskState;
import 'package:flutter/foundation.dart' show setEquals;

import '../../state/hive_state.dart';
import 'hive_bits.dart' show hiveEventListed;

/// What a room's talk is made of, a line of it each.
sealed class RoomEntry {
  const RoomEntry(this.id);

  final String id;
}

/// A while went by: when it goes on.
class RoomPause extends RoomEntry {
  const RoomPause(super.id, this.time);

  final int time;
}

/// Something said.
class RoomSaid extends RoomEntry {
  RoomSaid(this.event, {this.goesOn = false, this.settles = false, this.quote, this.under = false}) : super(event.id);

  final HiveEvent event;

  /// The same one goes on to the same ones: who speaks to whom need not be said again.
  final bool goesOn;

  /// What the task done right above came to, said to everybody.
  final bool settles;

  /// What it answers, and whether that is right above, or right above another answer to it.
  final HiveEvent? quote;
  final bool under;

  /// An answer stands right below.
  bool answered = false;
}

/// A choice about a task that was put to the person.
class RoomAsked extends RoomEntry {
  RoomAsked(this.event, {this.goesOn = false}) : super(event.id);

  final HiveEvent event;
  final bool goesOn;
}

/// What the person decided.
class RoomAnswered extends RoomEntry {
  const RoomAnswered(super.id, this.text);

  final String text;
}

/// A task done, the [count]th of [total].
class RoomFinished extends RoomEntry {
  RoomFinished(this.event, this.task, this.count, this.total) : super(event.id);

  final HiveEvent event;
  final RoomTask task;
  final int count;
  final int total;

  /// Whoever did it goes on to say what it came to: the task's own word for that would say it twice.
  bool told = false;
}

/// Something small that happened: a task taken or put down, a new conversation, a trouble.
class RoomNote extends RoomEntry {
  RoomNote(this.event) : super(event.id);

  final HiveEvent event;
}

const _while = 8 * 60_000;

/// [room] from its beginning, off everything that happened in the hive.
List<RoomEntry> roomEntries(HiveRoom room, List<HiveEvent> events) {
  final here = events.where((event) => event.room == room.id && hiveEventListed(event)).toList();
  // That somebody took a task says nothing more once it is done: the line that it is done says both.
  final finished = {
    for (final event in here)
      if (event.kind == HiveEventKind.done) (event.from, event.task?.id),
  };
  here.removeWhere((event) => event.kind == HiveEventKind.claim && finished.contains((event.from, event.task?.id)));

  final entries = <RoomEntry>[], tasks = room.view.tasks;
  // The room keeps what the person decided with the task it is about, not among what was said.
  final answers = [
    for (final record in room.view.records)
      if (record.change?['answer'] case final String text when text.trim().isNotEmpty)
        (id: record.id, time: record.time, text: text.trim()),
  ];
  // What still waits for an answer stands under the talk, with its choices.
  final open = room.source.watch == null
      ? const <String>{}
      : {
          for (final task in tasks.values)
            if (task.state == RoomTaskState.need)
              ?here.where((event) => event.kind == HiveEventKind.need && event.task?.id == task.id).lastOrNull?.id,
        };

  int? before;
  void goOn(String id, int time) {
    // Where it went quiet for long the talk starts afresh.
    if (before != null && time - before! >= _while) entries.add(RoomPause('$id when', time));
    before = time;
  }

  void answered(int until) {
    while (answers.isNotEmpty && answers.first.time <= until) {
      final answer = answers.removeAt(0);
      goOn(answer.id, answer.time);
      entries.add(RoomAnswered('${answer.id} answer', answer.text));
    }
  }

  for (final (index, event) in here.indexed) {
    if (open.contains(event.id)) continue;
    answered(event.time);
    goOn(event.id, event.time);
    final last = entries.lastOrNull;
    final same = switch (last) {
      RoomSaid(event: final before) || RoomAsked(event: final before) =>
        before.from == event.from &&
            before.all == event.all &&
            before.ask == event.ask &&
            setEquals({...before.to}, {...event.to}),
      _ => false,
    };
    switch (event.kind) {
      case HiveEventKind.say:
        final quote = event.ask || event.about == null
            ? null
            : here.take(index).where((each) => each.ask && each.about == event.about).lastOrNull;
        final told = quote == null && last is RoomFinished && last.event.from == event.from;
        if (told) last.told = true;
        final under = quote != null && last is RoomSaid && (last.event == quote || last.quote == quote);
        if (under) last.answered = true;
        final settles = told && event.all;
        entries.add(
          RoomSaid(event, quote: quote, under: under, goesOn: settles || quote == null && same, settles: settles),
        );
      case HiveEventKind.need:
        entries.add(RoomAsked(event, goesOn: same));
      case HiveEventKind.done:
        final task = tasks[event.task?.id] ?? event.task;
        entries.add(
          task == null
              ? RoomNote(event)
              : RoomFinished(
                  event,
                  task,
                  tasks.values.where((each) => each.state == RoomTaskState.done && each.time <= event.time).length,
                  tasks.length,
                ),
        );
      default:
        entries.add(RoomNote(event));
    }
  }
  answered(1 << 62);
  return entries;
}
