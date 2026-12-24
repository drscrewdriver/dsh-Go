// Web and Desktop can share a DSH_HOME and session IDs. Route each handle only to its own process.
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { existsSync } from 'node:fs';
import { mkdir, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { acceptUpgrade } from './ws.js';
import { createLink } from './web-hive-link.js';

const events = new Set(['started', 'took', 'said', 'doing', 'planned', 'ended', 'rested']);
const secret = () => randomBytes(32).toString('base64url');

export function createWebHive(dataRoot) {
  const dir = join(dataRoot, 'dsh');
  const discovery = join(dir, 'hive.json');
  const patch = join(dir, 'hive.yml');
  const sessions = new Map(), sockets = new Set();
  const server = createServer((_req, res) => res.writeHead(404).end());
  const sources = new Map();
  let hub;
  const discoveryWindow = Promise.withResolvers();

  async function request(op, ...args) {
    const id = op === 'open' ? args[0] : args[0].split('/', 1)[0];
    const current = sources.get(id)?.link;
    if (!current) throw new Error(id + ' is offline');
    return current.request(op, args, AbortSignal.timeout(65_000));
  }

  const driver = {
    owns: key => key.startsWith('dsh/') || key.startsWith('dsh-desktop/'),
    available: () => sources.has('dsh'),
    agents: async () => [
      ...(sources.has('dsh') ? [{ id: 'dsh', label: 'DSH' }] : []),
      ...(sources.has('dsh-desktop') ? [{ id: 'dsh-desktop', label: 'DSH Desktop' }] : []),
    ],
    sessions: () => [...sessions.values()],
    describe: key => sessions.get(key),
    idle: key => sessions.get(key)?.busy === false,
    join: key => request('join', key),
    async open(agent, cwd, id, options) {
      const defaults = id ? {} : await hub.peerDefaults.of(agent);
      return request('open', agent, cwd, id, { ...defaults, ...options });
    },
    deliver: (key, id, text, images) => request('deliver', key, id, text,
      images.map(({ name, mediaType, bytes }) => ({ name, mediaType, bytes: bytes.toString('base64') }))),
  };
  for (const op of ['read', 'stop', 'answer', 'setMode', 'setModel', 'setEffort']) {
    driver[op] = (...args) => request(op, ...args);
  }

  function update(id, rows) {
    const next = new Map(rows.map(row => [row.key, row]));
    for (const key of sessions.keys()) {
      if (key.startsWith(id + '/') && !next.has(key)) {
        sessions.delete(key);
        hub.peers.gone(key);
      }
    }
    for (const [key, row] of next) {
      if (!key.startsWith(id + '/') || row.agent !== id) throw new Error('Wrong DSH host');
      const fresh = !sessions.has(key);
      sessions.set(key, row);
      if (fresh) hub.rooms.resumed(key);
    }
    hub.rooms.look();
  }

  async function start(owner) {
    hub = owner;
    const client = secret(), host = secret();
    server.on('upgrade', (req, socket, head) => {
      if (req.headers.origin || req.url !== '/') return socket.destroy();
      const ws = acceptUpgrade(req, socket, head, { maxMessage: 64 * 1024 * 1024 });
      if (!ws) return;
      sockets.add(ws);
      const deadline = setTimeout(() => ws.close(), 5000).unref();
      let link, id;
      function handle(op, args, signal) {
        if (op === 'ready') {
          const [source, rows] = args;
          const agent = source.agentId ?? 'dsh';
          if (id || !['dsh', 'dsh-desktop'].includes(agent) || sources.has(agent)) return ws.close();
          clearTimeout(deadline);
          id = agent;
          sources.set(id, { link, source });
          if (id === 'dsh') discoveryWindow.resolve();
          return update(id, rows);
        }
        if (sources.get(id)?.link !== link) return ws.close();
        if (op === 'sessions') return update(id, args[0]);
        const [key, tool, input] = args;
        if (!key.startsWith(id + '/') || !sessions.has(key)) throw new Error('Unknown DSH conversation');
        if (op === 'call') return hub.peers.call(key, tool, input, signal);
        if (events.has(op)) return hub.peers[op](...args);
        throw new Error('Unknown WebDSH event');
      }
      const send = frame => ws.send(JSON.stringify(frame));
      ws.on('message', text => {
        try {
          const frame = JSON.parse(text);
          if (link) return void link.receive(frame).catch(() => ws.close());
          if (frame.v !== 1 || frame.auth !== client) return ws.close();
          link = createLink(send, handle);
          send({ auth: host });
        } catch { ws.close(); }
      });
      ws.on('close', () => {
        clearTimeout(deadline);
        sockets.delete(ws);
        link?.close();
        if (!id || sources.get(id)?.link !== link) return;
        sources.delete(id);
        update(id, []);
      });
    });
    await mkdir(dir, { recursive: true, mode: 0o700 });
    const installed = existsSync(patch);
    const plugin = fileURLToPath(new URL('./web-hive-plugin.js', import.meta.url)).replaceAll('\\', '/');
    const overlay = [{ insert: [{ id: 'dsh-go-hive', name: plugin, config: { dataRoot } }] }];
    await writeFile(patch, JSON.stringify(overlay) + '\n', { mode: 0o600 });
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    await rm(discovery, { force: true });
    await writeFile(discovery, JSON.stringify({ port: server.address().port, client, host }), { mode: 0o600, flag: 'wx' });
    // A previously launched Web process polls for a new host every 1.5 s.
    if (installed) setTimeout(discoveryWindow.resolve, 2000).unref();
    else discoveryWindow.resolve();
  }

  async function close() {
    for (const ws of sockets) ws.close();
    if (!server.listening) return;
    server.close();
    await rm(discovery, { force: true });
  }

  return {
    driver, start, close, patch, discovered: discoveryWindow.promise,
    running() {
      const instance = sources.get('dsh')?.source;
      return instance?.endpoint && { ...instance.endpoint, pid: instance.pid, managed: false };
    },
  };
}
