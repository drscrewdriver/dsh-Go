import { PeerError } from './peers.js';

// Keep speaker claims separate from made (files the host actually located).
export function taskReport(report, done, maxLength) {
  if (report === undefined) return;
  if (done === undefined || !report || typeof report !== 'object' || Array.isArray(report)) {
    throw new PeerError('report needs a task result in done');
  }
  const { summary, changed, checks, remaining } = report;
  const strings = list => Array.isArray(list) && list.every(value => typeof value === 'string');
  if ((summary !== undefined && typeof summary !== 'string')
    || (changed !== undefined && !strings(changed)) || (remaining !== undefined && !strings(remaining))
    || (checks !== undefined && (!Array.isArray(checks) || checks.some(check => typeof check?.name !== 'string' || !['passed', 'failed', 'skipped'].includes(check.state))))) {
    throw new PeerError('invalid report: use text, file names, checks with name/state, and remaining items');
  }
  const result = {
    ...(summary && { summary }),
    ...(changed?.length && { changed }),
    ...(checks?.length && { checks: checks.map(({ name, state }) => ({ name, state })) }),
    ...(remaining?.length && { remaining }),
  };
  if (JSON.stringify(result).length > maxLength) throw new PeerError(`keep the report within ${maxLength} characters`);
  if (Object.keys(result).length) return result;
}

// Compare what this seat actually sees. Task revisions alone miss changes to
// offers, blocked dependencies, and answers revealed at the end of an each room.
export function renderBoard({ address, seat, header, rows, fresh, full, undo }) {
  const old = seat.lastBoard;
  const next = { key: seat.key, header, rows };
  seat.lastBoard = next;
  undo?.push(() => { if (seat.lastBoard === next) seat.lastBoard = old; });
  const changed = [...rows].filter(([id, row]) => old?.rows.get(id) !== row);
  const delta = !full && old && old.key === seat.key && old.header === header && changed.length < rows.size;
  return [
    ...(delta ? [`${address} changes (work without a change shows all tasks):`, ...changed.map(([, text]) => text)]
      : [header, ...(rows.size ? ['Tasks:', ...rows.values()] : ['No tasks yet.'])]),
    ...(delta && !changed.length ? ['No task changes.'] : []),
    ...(fresh.length ? ['New:', ...fresh] : []),
  ].join('\n');
}
