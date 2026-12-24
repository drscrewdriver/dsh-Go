// DSH sessions as peers (peers.js): other agents can ask them, and they get the same
// tools, registered in each session as it is created. A session that is a subagent's,
// or the companion's, is left out.
import { aboutOf, Asks } from './asks.js';
import { PEER_TOOLS } from './peer-tools.js';
import { isBypassMode } from './session-modes.js';

const CALLS = 8;
const textOf = content => (Array.isArray(content) ? content : []).filter(part => part.type === 'text').map(part => part.text).join('');

/** `getPeers` may open the hub; `wanted()` says whether there is anybody else to talk to. */
export function mountDshPeer(ctx, { getPeers, wanted, skips = () => false, peerDefaults, agentId = 'dsh' }) {
  const PREFIX = agentId + '/';
  const label = agentId === 'dsh-desktop' ? 'DSH Desktop' : 'DSH';
  const keyOf = session => PREFIX + session.id;
  let peers, numbered = 0;
  const asked = new Map(); // session key -> what it waits for the person to decide (asks.js)
  const held = new Map(); // ask id -> { key, kind, settle }
  const calls = new Map(); // session key -> call id -> what that call is about, for what a permission is about
  const modes = new Map(); // session key -> permission mode
  const desiredModels = new Map(); // session key -> pending model override for cold/lazy sessions
  const desiredEfforts = new Map(); // session key -> pending effort override (string | null) for cold/lazy sessions
  const modeOf = key => modes.get(key) ?? 'default';
  const defaultsOf = () => (typeof peerDefaults === 'function' ? peerDefaults() : peerDefaults);
  const asksOf = key => asked.get(key) ?? asked.set(key, new Asks(() => peers?.asking())).get(key);
  const agents = () => ctx.get('agents'), controller = () => ctx.get('sessionController');
  const liveAgent = key => agents()?.get(key.slice(PREFIX.length));
  const belongs = agent => agent.session.header.origin !== 'subagent' && !skips(agent);

  const ensureAgent = async key => {
    const existing = liveAgent(key);
    if (existing) return existing;
    if (typeof controller()?.resolveAgent === 'function') {
      const found = await controller().resolveAgent(key.slice(PREFIX.length)).catch(() => undefined);
      if (found?.agent) return found.agent;
    }
    return liveAgent(key);
  };

  const defaultSelection = () => {
    try { return ctx.get('agentDefaultModel')?.currentSelection?.(); }
    catch { return undefined; }
  };
  const currentSelectionOf = agent => agent?.model?.current?.() ?? defaultSelection();

  const resolveProvider = async (agent, modelId) => {
    const llm = ctx.get('llm') ?? (agent?.loopCtx ?? agent?.ctx)?.get?.('llm');
    const currentProvider = currentSelectionOf(agent)?.provider;
    const hasModel = async provider => {
      if (!provider || typeof llm?.listModels !== 'function') return false;
      try {
        const list = await llm.listModels(provider);
        return Array.isArray(list) && list.some(item => (typeof item === 'string' ? item : item?.id) === modelId);
      } catch {
        return false;
      }
    };
    if (currentProvider && await hasModel(currentProvider)) return currentProvider;
    if (typeof llm?.listProviders === 'function' && typeof llm?.listModels === 'function') {
      const providers = await Promise.resolve(llm.listProviders()).catch(() => []);
      for (const entry of providers ?? []) {
        const id = typeof entry === 'string' ? entry : entry?.id;
        if (!id || id === currentProvider) continue;
        if (await hasModel(id)) return id;
      }
    }
    return currentProvider;
  };

  const parseModel = async (agent, spec) => {
    const raw = typeof spec === 'string' ? spec.trim() : '';
    if (!raw) throw new Error('model is required');
    const slash = raw.indexOf('/');
    if (slash >= 0) {
      const provider = raw.slice(0, slash).trim();
      const model = raw.slice(slash + 1).trim();
      if (!provider || !model) throw new Error(`invalid DSH model "${spec}"`);
      return { provider, model };
    }
    const provider = await resolveProvider(agent, raw);
    if (!provider) throw new Error(`cannot resolve provider for DSH model "${raw}"`);
    return { provider, model: raw };
  };

  const applySelection = async (key, { model, effort } = {}, { agent } = {}) => {
    const hasModel = model !== undefined;
    const hasEffort = effort !== undefined;
    if (!hasModel && !hasEffort) return;
    const cleanModel = hasModel && typeof model === 'string' ? model.trim() : undefined;
    if (hasModel && !cleanModel) throw new Error('model is required');
    const cleanEffort = hasEffort ? (typeof effort === 'string' && effort.trim() ? effort.trim() : null) : undefined;
    const target = agent ?? await ensureAgent(key);
    if (!target || typeof target.model?.select !== 'function') {
      if (cleanModel) desiredModels.set(key, cleanModel);
      if (hasEffort) desiredEfforts.set(key, cleanEffort);
      return;
    }
    const cur = currentSelectionOf(target);
    let provider, modelId;
    if (cleanModel) {
      ({ provider, model: modelId } = await parseModel(target, cleanModel));
    } else if (cur?.provider && cur?.model) {
      provider = cur.provider;
      modelId = cur.model;
    } else if (desiredModels.has(key)) {
      ({ provider, model: modelId } = await parseModel(target, desiredModels.get(key)));
    } else {
      throw new Error('no model is selected for this DSH session');
    }
    // Re-read current selection after async model resolution so a concurrent setEffort is not overwritten.
    const latest = target.model.current?.() ?? cur;
    const nextEffort = hasEffort
      ? (cleanEffort ?? undefined)
      : (desiredEfforts.has(key) ? (desiredEfforts.get(key) ?? undefined) : latest?.reasoningEffort);
    await Promise.resolve(target.model.select({
      provider,
      model: modelId,
      ...(nextEffort ? { reasoningEffort: nextEffort } : {}),
    }));
    if (typeof target.model.current === 'function') {
      desiredModels.delete(key);
      desiredEfforts.delete(key);
    } else {
      if (cleanModel) desiredModels.set(key, `${provider}/${modelId}`);
      if (hasEffort) desiredEfforts.set(key, cleanEffort);
    }
    peers?.asking();
  };

  const equipped = new WeakSet();
  function equip(agent) {
    if (equipped.has(agent)) return;
    agent.ctx.plugin({ name: 'dsh-go-peers', inject: ['tools'], apply(scope) {
      for (const { name, description, inputSchema } of PEER_TOOLS) scope.tools.register({
        name: name === 'peers' ? name : `peers_${name}`, host: 'independent', description, parameters: inputSchema,
        output: { schema: { type: 'string' }, render: (_args, value) => [{ type: 'text', text: value }] },
        isConcurrencySafe: () => false,
        execute: (args, exec) => (peers ??= getPeers()).call(keyOf(exec.agent.session), name, args, exec.signal),
      });
    } });
    equipped.add(agent);
  }

  ctx.on('agent/created', ({ agent }) => {
    if (!belongs(agent)) return;
    const key = keyOf(agent.session);
    if (desiredModels.has(key) || desiredEfforts.has(key)) {
      const pending = {
        ...(desiredModels.has(key) ? { model: desiredModels.get(key) } : {}),
        ...(desiredEfforts.has(key) ? { effort: desiredEfforts.get(key) } : {}),
      };
      void applySelection(key, pending, { agent }).catch(error => ctx.logger?.warn?.(`dsh-peer: ${key} could not apply pending model/effort (${error?.message ?? error})`));
    }
    if (wanted()) equip(agent);
  });

  // `approval/request` and `user-questions/request` go down a chain of answerers (the clients of the
  // app, then a fallback). This one stands first and passes the request on, so the person's answer
  // here races theirs and either settles it; the chain is not told who won.
  const hold = (name, kind, tell) => ctx.on(name, (request, next) => {
    const { agent, signal } = request;
    if (!agent || !belongs(agent) || signal?.aborted || !(peers || wanted())) return next();
    const key = keyOf(agent.session);
    if (kind === 'permission' && isBypassMode(modeOf(key))) return 'allowed-once';
    const asks = asksOf(key), id = `r${++numbered}`;
    return new Promise((resolve, reject) => {
      const release = () => { held.delete(id); asks.settle(id); signal?.removeEventListener('abort', release); };
      const settle = (done, value) => { release(); done(value); };
      held.set(id, { key, kind, settle: outcome => settle(resolve, outcome) });
      signal?.addEventListener('abort', release, { once: true });
      tell(asks, id, request, key);
      next().then(outcome => settle(resolve, outcome), error => settle(reject, error));
    });
  }, true);
  hold('approval/request', 'permission', (asks, id, { toolName, callId, reason }, key) => asks.permission({
    id, title: toolName ?? 'tool', text: calls.get(key)?.get(callId) ?? reason,
    options: [{ id: 'allowed-once', kind: 'allow-once', label: 'Allow' }, { id: 'rejected', kind: 'reject', label: 'Reject' }],
  }));
  hold('user-questions/request', 'question', (asks, id, { questions }) => asks.question({ requestId: id, questions }));

  ctx.on('session/event', (session, event) => {
    const key = keyOf(session);
    if (event.type === 'tool/call') {
      const known = calls.get(key) ?? calls.set(key, new Map()).get(key);
      known.set(event.data.callId, aboutOf(event.data.arguments ?? ''));
      if (known.size > CALLS) known.delete(known.keys().next().value);
    } else if (event.type === 'turn/end') asked.get(key)?.clear();
    else if (event.type === 'model/selection') peers?.asking();
    if (!peers?.knows(key)) return;
    peers.alive(key);
    switch (event.type) {
      case 'turn/start': return peers.started(key);
      case 'user/message': return event.data.source?.kind === 'user' && event.data.source.rpcId ? peers.took(key, event.data.source.rpcId) : undefined;
      case 'assistant/message': return peers.said(key, textOf(event.data.message?.content));
      case 'tool/call': return peers.doing(key, event.data.name ?? '', event.data.arguments ?? '');
      case 'todo/write': return peers.planned(key, event.data.todos);
      case 'turn/end': {
        const { kind, error } = event.data.reason ?? {};
        return peers.ended(key, kind === 'completed' ? kind : kind === 'aborted' || kind === 'interrupted' ? 'stopped' : 'failed', error?.message ?? kind);
      }
    }
  });
  ctx.on('agent/status', ({ agent, status }) => { if (status === 'idle') peers?.rested(keyOf(agent.session)); });
  ctx.on('agent/disposed', ({ agent }) => {
    const key = keyOf(agent.session);
    asked.get(key)?.clear();
    asked.delete(key);
    calls.delete(key);
    modes.delete(key);
    desiredModels.delete(key);
    desiredEfforts.delete(key);
    peers?.gone(key);
  });

  const formatSelectedModel = selected => (selected?.model ? (selected.provider ? `${selected.provider}/${selected.model}` : selected.model) : undefined);

  const describe = agent => {
    const key = keyOf(agent.session), asks = asked.get(key)?.list() ?? [];
    const selected = agent.model?.current?.();
    const model = formatSelectedModel(selected) ?? desiredModels.get(key);
    const effort = desiredEfforts.has(key) ? (desiredEfforts.get(key) ?? undefined) : selected?.reasoningEffort;
    return {
      key, agent: agentId, label, title: null, cwd: agent.session.header.cwd,
      busy: agent.status !== 'idle', mode: modeOf(key),
      ...(model ? { model } : {}),
      ...(effort ? { effort } : {}),
      ...(asks.length > 0 ? { waiting: true, asks } : {}),
    };
  };
  const settleBypass = key => {
    for (const entry of [...held.values()]) {
      if (entry.key === key && entry.kind === 'permission') entry.settle('allowed-once');
    }
  };
  const driver = {
    owns: key => key.startsWith(PREFIX),
    agents: async () => (controller() ? [{ id: agentId, label: label + ', the DeepSeek agent of this host' }] : []),
    // A session that is not loaded is verified before reuse so a deleted handle opens afresh.
    open: async (_agent, cwd, sessionId, { mode, model, effort } = {}) => {
      let resolvedAgent;
      if (sessionId && !liveAgent(PREFIX + sessionId) && typeof controller()?.resolveAgent === 'function') {
        const found = await controller().resolveAgent(sessionId);
        if (!found?.agent && !found?.session && (!found?.error || /not[-_ ]?found/i.test(String(found.error.code ?? found.error.message ?? '')))) {
          throw new Error(`session "${sessionId}" not found`);
        }
        resolvedAgent = found?.agent;
      }
      const key = PREFIX + (sessionId ?? (await controller().create({ cwd })).sessionId);
      const defaults = !sessionId ? ((await defaultsOf()?.of?.(agentId)) ?? {}) : {};
      const targetMode = mode ?? defaults.mode;
      if (targetMode) {
        modes.set(key, targetMode);
        if (isBypassMode(targetMode)) settleBypass(key);
        peers?.asking();
      }
      const targetModel = model ?? defaults.model;
      const targetEffort = effort ?? defaults.effort;
      if (targetModel || targetEffort) {
        const target = liveAgent(key) ?? resolvedAgent;
        const cur = currentSelectionOf(target);
        const curModel = formatSelectedModel(cur);
        const needModel = Boolean(targetModel && (!sessionId || (curModel !== targetModel && cur?.model !== targetModel)));
        const needEffort = Boolean(targetEffort && (!sessionId || cur?.reasoningEffort !== targetEffort));
        if (needModel || needEffort) {
          await applySelection(key, {
            ...(needModel ? { model: targetModel } : {}),
            ...(needEffort ? { effort: targetEffort } : {}),
          }, { agent: target }).catch(error => ctx.logger?.warn?.(`dsh-peer: ${key} did not take model/effort (${error?.message ?? error})`));
        }
      }
      return key;
    },
    setMode: (key, mode) => {
      modes.set(key, mode);
      if (isBypassMode(mode)) settleBypass(key);
      peers?.asking();
      return { mode };
    },
    setModel: async (key, model) => {
      await applySelection(key, { model });
      const agent = liveAgent(key);
      return { model: (agent ? describe(agent).model : undefined) ?? desiredModels.get(key) ?? model };
    },
    setEffort: async (key, effort) => {
      await applySelection(key, { effort: effort ?? null });
      const agent = liveAgent(key);
      return { effort: (agent ? describe(agent).effort : undefined) ?? desiredEfforts.get(key) ?? null };
    },
    // Pictures go as image parts. A model that cannot take them refuses the prompt: it is sent again as words,
    // which name where the files are.
    deliver: async (key, requestId, text, pictures = []) => {
      const send = content => controller().prompt({ requestId, sessionId: key.slice(PREFIX.length), mode: 'queue', content }, AbortSignal.timeout(60_000));
      const words = { type: 'text', text };
      if (pictures.length === 0) await send([words]);
      else await send([words, ...pictures.map(({ name, mediaType, bytes }) => ({ type: 'image', mediaType, data: bytes.toString('base64'), name }))]).catch(() => send([words]));
      return { accepted: true };
    },
    stop: key => controller().cancel({ sessionId: key.slice(PREFIX.length) }),
    // The person's answer to a request that is still held; one that is gone is nothing to complain about.
    answer: (key, askId, answer) => {
      const taken = asked.get(key)?.answer(askId, answer);
      if (!taken) return { already: true };
      if (taken.option) held.get(taken.id)?.settle(taken.option.id);
      else if (taken.answers) held.get(taken.id)?.settle({ answers: taken.answers });
      return {};
    },
    idle: key => (liveAgent(key)?.status ?? 'idle') === 'idle',
    describe: key => { const agent = liveAgent(key); return agent && describe(agent); },
    sessions: () => (agents()?.list() ?? []).filter(belongs).map(describe),
    read: key => liveAgent(key)?.session.snapshotEvents().flatMap(event => {
      if (event.type === 'user/message' && event.data.source?.kind === 'user') return [{ id: String(event.seq), who: 'asked', text: textOf(event.data.content) }];
      const text = event.type === 'assistant/message' ? textOf(event.data.message?.content) : '';
      return text ? [{ id: String(event.seq), who: 'said', text }] : [];
    }),
  };
  // A Web user can opt an already open conversation into the hive.
  const join = async key => {
    const agent = await ensureAgent(key);
    if (!agent || agent.session.header.origin === 'subagent') throw new Error('DSH conversation is not available');
    equip(agent);
    return agent;
  };
  return { driver, join, use: value => { peers = value; } };
}
