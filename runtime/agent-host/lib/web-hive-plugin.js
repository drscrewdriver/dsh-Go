// A Cordis host plugin. Only the Web process owns its sessions, tools and approval chain.
import { readFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { mountDshPeer } from './agents/dsh-peer.js';
import { createLink } from './web-hive-link.js';

export const name = 'dsh-go-hive';

function localEndpoint(ctx) {
  const web = ctx.get('webServer');
  if (!web || !ctx.get('webApp')) return;
  const origin = new URL(web.getOrigin());
  if (origin.protocol !== 'http:' || !['127.0.0.1', 'localhost', '0.0.0.0'].includes(origin.hostname)) return;
  const entries = [];
  ctx.emit(web, 'webserver/entry-url', origin.origin, entries);
  const entry = entries.find(item => item.label === 'dsh web');
  if (!entry) return;
  const token = new URL(entry.url).searchParams.get('token');
  if (token) return { port: Number(origin.port), token };
}

export function apply(ctx, config) {
  const agentId = config?.desktop ? 'dsh-desktop' : 'dsh';
  const dataRoot = config?.dataRoot ?? join(homedir(), '.dsh-go', 'agents');
  const file = join(dataRoot, 'dsh', 'hive.json');
  const joined = new Map();
  let socket, link, timer, disposed = false;
  const snapshot = () => link?.notify('sessions', driver.sessions());
  const offline = () => { throw new Error('DSH Go hive is offline'); };
  const reports = {
    knows: key => joined.has(key),
    asking: snapshot,
    alive: () => {},
    call: (key, tool, args, signal) => link ? link.request('call', [key, tool, args], signal) : offline(),
    gone(key) {
      if (joined.delete(key)) snapshot();
    },
  };
  for (const op of ['started', 'took', 'said', 'doing', 'planned', 'ended', 'rested']) {
    reports[op] = (key, ...args) => {
      if (!joined.has(key)) return;
      if (op === 'started' || op === 'ended' || op === 'rested') snapshot();
      link?.notify(op, key, ...args);
    };
  }
  const peer = mountDshPeer(ctx, {
    agentId,
    wanted: () => false,
    getPeers: () => reports,
    skips: agent => !link || !joined.has(agentId + '/' + agent.session.id),
  });
  const { driver } = peer;
  peer.use(reports);

  async function handle(op, args) {
    let [key] = args;
    if (op === 'open' || op === 'join') {
      if (op === 'open') key = await driver.open(...args);
      if (!joined.has(key)) {
        const agent = await peer.join(key);
        // An invitation shares future work, not the chat that preceded it.
        joined.set(key, agent.session.snapshotEvents().at(-1)?.seq ?? -1);
      }
      snapshot();
      return key;
    }
    if (!joined.has(key)) throw new Error('DSH conversation is not in the hive');
    if (op === 'read') return driver.read(key)?.filter(item => Number(item.id) > joined.get(key));
    if (op === 'deliver') {
      args[3] = args[3].map(image => ({ ...image, bytes: Buffer.from(image.bytes, 'base64') }));
    } else if (!['stop', 'answer', 'setMode', 'setModel', 'setEffort'].includes(op)) {
      throw new Error('Unknown hive operation');
    }
    const result = await driver[op](...args);
    snapshot();
    return result;
  }

  function later() {
    if (!disposed) timer = setTimeout(connect, 1500).unref();
  }

  async function connect() {
    let discovery;
    try {
      // The Web listener can already be bound while the login plugin is still loading.
      await ctx.get('loader')?.await();
      discovery = JSON.parse(await readFile(file, 'utf8'));
      if (disposed) return;
      socket = new WebSocket(`ws://127.0.0.1:${discovery.port}/`);
    } catch { return later(); }
    const ws = socket;
    const send = frame => ws.send(JSON.stringify(frame));
    ws.onopen = () => send({ v: 1, auth: discovery.client });
    ws.onmessage = event => {
      try {
        const frame = JSON.parse(event.data);
        if (link) return void link.receive(frame).catch(() => ws.close());
        // Never disclose an entry URL to a stale port reused by a different service.
        if (!discovery.host || frame.auth !== discovery.host) return ws.close();
        // Electron owns authentication for Desktop. Never advertise it as a browser endpoint.
        const endpoint = config?.desktop ? undefined : localEndpoint(ctx);
        link = createLink(send, handle);
        link.notify('ready', { agentId, pid: process.pid, endpoint }, driver.sessions());
      } catch { ws.close(); }
    };
    ws.onerror = () => ws.close();
    ws.onclose = () => {
      link?.close();
      link = undefined;
      later();
    };
  }

  ctx.inject(['agents', 'sessionController'], scope => {
    disposed = false;
    void connect();
    scope.effect(() => () => {
      disposed = true;
      clearTimeout(timer);
      socket?.close();
    }, 'dsh-go-hive: local agent host');
  });
}
