// Requests never outlive a socket. In particular, a lost prompt acknowledgement
// is not permission to submit the prompt again when the plugin reconnects.
export function createLink(send, handle) {
  let seq = 0, closed = false;
  const pending = new Map(), active = new Map();
  const disconnected = () => new Error('WebDSH hive link disconnected');

  function notify(op, ...args) {
    if (!closed) send({ op, args });
  }

  async function request(op, args, signal) {
    if (closed) throw disconnected();
    signal?.throwIfAborted();
    const id = ++seq;
    const result = Promise.withResolvers();
    pending.set(id, result);
    const cancel = () => {
      result.reject(signal.reason);
      if (!closed) send({ cancel: id });
    };
    signal?.addEventListener('abort', cancel, { once: true });
    try {
      send({ id, op, args });
      return await result.promise;
    } finally {
      signal?.removeEventListener('abort', cancel);
      pending.delete(id);
    }
  }

  async function receive(frame) {
    if (closed) return;
    if (frame.cancel) return active.get(frame.cancel)?.abort();
    if (frame.reply) {
      const result = pending.get(frame.reply);
      if (frame.error) result?.reject(new Error(frame.error));
      else result?.resolve(frame.value);
      return;
    }
    const { id, op, args } = frame;
    if (!id) return handle(op, args);
    const controller = new AbortController();
    active.set(id, controller);
    try {
      const value = await handle(op, args, controller.signal);
      if (!closed) send({ reply: id, value });
    } catch (error) {
      if (!closed) send({ reply: id, error: error.message || 'WebDSH call failed' });
    } finally {
      active.delete(id);
    }
  }

  function close() {
    closed = true;
    for (const controller of active.values()) controller.abort();
    for (const result of pending.values()) result.reject(disconnected());
    pending.clear();
    active.clear();
  }
  return { notify, request, receive, close };
}
