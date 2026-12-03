// No filesystem access here: only the bundled engine's fenced lifecycle seam may delete.
const ROOT = "/dsh-go/v1/sessions";
const STATUS = { "session-active": 409, "session-related": 409, "writer-held": 409,
  "not-found": 404, unavailable: 503, failed: 500 };
const errorBody = (code, message) => ({ error: { code, message } });

export function sessionDeletionUnavailable(req) {
  try {
    const path = new URL(req.url ?? "/", "http://dsh-go.invalid").pathname;
    if (path === `${ROOT}/deletion` || path === `${ROOT}/delete`)
      return errorBody("unavailable", "Safe session deletion is unavailable.");
  } catch {}
}

export function createSessionDeletion(ctx, { readBody, send }) {
  const bundledSeam = async () => {
    const persistence = ctx.get("sessionPersistence");
    const lifecycle = ctx.get("agentLoop");
    const cache = ctx.get("sessionProjectionCache");
    const query = ctx.get("sessionQuery");
    const schedule = ctx.get("schedule");
    const workspace = ctx.get("workspaceRegistry");
    if (persistence?.dshGoDeletion?.version !== 2 || lifecycle?.dshGoDeletionVersion !== 2
      || cache?.dshGoDeletionVersion !== 1 || query?.dshGoDeletionVersion !== 1
      || schedule?.dshGoDeletionVersion !== 1 || workspace?.dshGoDeletionVersion !== 1) return;
    if (process.platform === "win32") return;
    try { if (!await schedule.dshGoCanDelete()) return; } catch { return; }
    return { persistence, lifecycle, cache, query, schedule, workspace };
  };
  // Plugin providers are the second implementation seam. The bundled engine patch
  // ships only with this app's runtime, so a host running stock DSH offers the same
  // capability through named services instead. Discovery is deliberately additive —
  // no single plugin owns the capability:
  //   sessionDeletionProviders — registry { version: 1, list(): Provider[] }
  //   sessionDeletionProvider  — the legacy single-provider name (still honoured)
  // Only `version` is trusted; the implementation name is diagnostic, never a
  // selection criterion.
  const providerProtocol = 1;
  const isProvider = (value) => value !== null && typeof value === "object"
    && value.version === providerProtocol && typeof value.delete === "function";
  const discoveredProviders = () => {
    const found = [];
    const seen = new Set();
    const add = (value) => {
      if (!isProvider(value) || seen.has(value)) return;
      seen.add(value);
      found.push(value);
    };
    try {
      const registry = ctx.get("sessionDeletionProviders");
      if (registry?.version === providerProtocol && typeof registry.list === "function") {
        const listed = registry.list();
        if (Array.isArray(listed)) for (const entry of listed) add(entry);
      } else if (Array.isArray(registry)) {
        for (const entry of registry) add(entry);
      }
    } catch { /* a throwing registry must not mask the legacy name */ }
    try { add(ctx.get("sessionDeletionProvider")); } catch { /* absent */ }
    return found;
  };
  const isUsable = async (candidate) => {
    try {
      return typeof candidate.available !== "function" || await candidate.available() !== false;
    } catch {
      return false;
    }
  };
  // Optional scoping: a provider that does not own this session steps aside so the
  // next one is asked, instead of answering for a host it cannot see.
  const claims = async (candidate, id) => {
    if (typeof candidate.handles !== "function") return true;
    try { return (await candidate.handles(id)) === true; } catch { return false; }
  };
  const providersFor = async (id) => {
    const usable = [];
    for (const candidate of discoveredProviders()) {
      if (!await isUsable(candidate)) continue;
      if (!await claims(candidate, id)) continue;
      usable.push(candidate);
    }
    return usable;
  };
  const available = async () => {
    if (await bundledSeam() !== undefined) return true;
    for (const candidate of discoveredProviders()) if (await isUsable(candidate)) return true;
    return false;
  };
  // The seam walks the chat's whole subagent tree and calls these once per session.
  // Every session is validated before any agent is disposed; disposal and deletion
  // then go leaves first, so a refusal never leaves a partly torn-down chat.
  const hooks = (services) => ({
    validate: async (sessionId) => {
      const activity = await ctx.waterfall("workspace/session-activity", { sessionId }, () => Promise.resolve([]));
      if (activity.length) throw Object.assign(new Error("Session has active work."), { code: "session-active" });
    },
    dispose: async (sessionId, { cascade = false } = {}) => {
      await services.lifecycle.dshGoDisposeForDeletion(sessionId, { cascade });
    },
    inspectTasks: (sessionId) => services.schedule.dshGoInspectDeletion(sessionId),
    cleanup: async (sessionId) => {
      await services.cache.dshGoForget(sessionId);
      await services.query.dshGoForget(sessionId);
      await services.workspace.dshGoForget(sessionId);
    },
  });
  return {
    async handle(req, res, path) {
      if (path !== `${ROOT}/deletion` && path !== `${ROOT}/delete`) return false;
      if (path === `${ROOT}/deletion`) {
        if (req.method !== "GET") send(res, 405, errorBody("unavailable", "Use GET."));
        else send(res, 200, { supported: await available(), version: 1 });
        return true;
      }
      if (req.method !== "POST") {
        req.resume();
        send(res, 405, errorBody("unavailable", "Use POST."));
        return true;
      }
      if (String(req.headers["content-type"]).split(";", 1)[0].trim().toLowerCase() !== "application/json") {
        req.resume();
        send(res, 415, errorBody("failed", "Content-Type must be application/json."));
        return true;
      }
      let id;
      try {
        const body = JSON.parse((await readBody(req, 4096)).toString("utf8"));
        if (body === null || typeof body !== "object" || Array.isArray(body)
          || Object.keys(body).length !== 1 || typeof body.sessionId !== "string"
          || body.sessionId.length === 0 || body.sessionId.length > 256
          || /[\u0000-\u001f\u007f]/.test(body.sessionId)) throw new Error("Invalid sessionId.");
        id = body.sessionId;
      } catch (error) {
        send(res, error?.status === 413 ? 413 : 400, errorBody("failed", "Expected {sessionId: string}."));
        return true;
      }
      // The bundled engine stays the single preferred path; plugin providers are an
      // ordered fallback (registration order). Only `unavailable` moves on to the
      // next provider — every other code is a decision and surfaces as-is.
      const services = await bundledSeam();
      try {
        if (services !== undefined) {
          await services.persistence.dshGoDeletion.delete(id, hooks(services));
        } else {
          let deleted = false;
          let refusal;
          for (const candidate of await providersFor(id)) {
            try {
              await candidate.delete(id);
              deleted = true;
              break;
            } catch (error) {
              if (error?.code !== "unavailable") throw error;
              refusal = error;
            }
          }
          if (!deleted) {
            throw refusal ?? Object.assign(
              new Error("No plugin provider can delete this session."), { code: "unavailable" });
          }
        }
        send(res, 200, { deleted: true, sessionId: id });
      } catch (error) {
        const code = Object.hasOwn(STATUS, error?.code) ? error.code
          : error?.name === "SessionAlreadyOwnedError" ? "writer-held" : "failed";
        // Never send filesystem paths, transcript fragments, or engine stacks to clients.
        const messages = { "session-active": "Session has active work.", "session-related": "Session has related scheduled tasks.",
          "writer-held": "Session is owned by another writer. Try again after it closes.", "not-found": "Session was not found.",
          unavailable: "Safe session deletion is unavailable.", failed: "Session deletion failed. Retry to finish cleanup." };
        ctx.logger?.warn?.(`session deletion: ${code}`);
        send(res, STATUS[code], errorBody(code, messages[code]));
      }
      return true;
    },
  };
}
