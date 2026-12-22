// A replica can fill gaps even after the writer disappears. The live stream skips
// records whose writer is already reachable. Both streams use the same positions,
// so an append racing the switch from history to live cannot fall in between.
export class RoomStreams {
  constructor(node, room, self) {
    this.self = self;
    this.log = node.feed(`t/${room.id}/log`);
    this.live = node.feed(`t/${room.id}/live`, { epoch: this.log.epoch });
    for (const record of room.log.records.values()) this.append(record);
  }

  append(record, others) {
    const pos = this.log.append(record), writer = record.at[1];
    if (writer === this.self || !others?.reaches(writer)) {
      this.live.accept([this.log.entries.get(pos)]);
    }
  }
}

// The old feed stays available to older hosts and to the app. Its last 500
// ordinary messages are a presentation window, not a replication checkpoint.
export function followRoom(node, owner, id, upgraded, batch, gone) {
  const path = `${owner}/t/${id}`;
  let sub, checkpoint = {}, closed = false;
  const reader = {
    synced: false,
    close() { closed = true; sub?.close(); },
    catchUp() {
      if (closed || !upgraded || !reader.synced) return;
      sub.close();
      reader.synced = false;
      start('log', checkpoint);
    },
  };

  function start(part, from) {
    let head;
    sub = node.subscribe(part ? `${path}/${part}` : path, from, (entries, info) => {
      if (info.head !== undefined) head = info.head;
      const caught = head !== undefined && sub.after >= head;
      // Advance only through the contiguous part. A skipped foreign entry
      // might have been received on another route or might still be missing.
      if (part === 'log') checkpoint = { epoch: info.epoch, after: sub.after };
      else if (part === 'live') {
        for (const [pos] of entries) {
          if (pos !== checkpoint.after + 1) break;
          checkpoint.after = pos;
        }
      }
      if (caught && part === 'log') {
        sub.close();
        start('live', checkpoint);
      }
      batch(entries, () => { if (caught) reader.synced = true; });
    }, { onGone: () => {
      if (!part) return gone();
      upgraded = false;
      start('', {});
    } });
  }

  start(upgraded ? 'log' : '', {});
  return reader;
}
