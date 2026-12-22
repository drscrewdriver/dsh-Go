import { newId } from '../hive/feed.js';
import { PeerError } from './peers.js';

const LONG = 4_000, KEPT = 32;

// Ordinary stream flow control leaves the small addressed mailbox free for stops and replies.
// A reference is valid only on the producing node, never resolved against a replacement host.
export class PeerBodies {
  #node;
  #answers = new Map();
  #uploads = new Map();
  #reads = new Set();

  constructor(node) {
    this.#node = node;
  }

  publish(node, text, request) {
    if (request ? Buffer.byteLength(text) <= 16 * 1024 : text.length <= LONG) return { text };
    const ref = newId(), name = `to/${node}/body/${ref}`;
    const feed = this.#node.feed(name);
    for (let pos = 0; pos < text.length;) {
      let end = Math.min(pos + LONG, text.length);
      if (end < text.length && /[\uD800-\uDBFF]/.test(text[end - 1])) end--;
      feed.append(text.slice(pos, end));
      pos = end;
    }
    const content = { ref, length: text.length };
    if (request) {
      this.#uploads.set(request, name);
      return { content };
    }
    this.#answers.set(ref, name);
    if (this.#answers.size > KEPT) this.#remove(this.#answers, this.#answers.keys().next().value);
    return { text: feed.entries.get(1)[1], content };
  }

  #remove(store, key) {
    this.#node.feeds.delete(store.get(key));
    store.delete(key);
  }

  release(request) {
    if (this.#uploads.has(request)) this.#remove(this.#uploads, request);
  }

  forget(node) {
    for (const store of [this.#uploads, this.#answers]) {
      for (const [key, name] of store) if (name.startsWith(`to/${node}/`)) this.#remove(store, key);
    }
    for (const read of this.#reads) if (read.node === node) read.abort();
  }

  dispose() {
    for (const read of this.#reads) read.abort();
    for (const store of [this.#uploads, this.#answers]) for (const key of store.keys()) this.#remove(store, key);
  }

  read(node, { ref, length }, signal) {
    signal?.throwIfAborted();
    if (!this.#node.reaches(node)) throw new PeerError('the host holding the full text is offline');
    if (typeof ref !== 'string' || !/^[\w-]+$/.test(ref)) throw new PeerError('invalid text reference');
    return new Promise((resolve, reject) => {
      const parts = [];
      let head;
      const finish = error => {
        clearTimeout(timer);
        signal?.removeEventListener('abort', read.abort);
        this.#reads.delete(read);
        sub.close();
        if (error) return reject(error);
        const text = parts.join('');
        if (text.length !== length) return reject(new PeerError('incomplete text from remote host'));
        resolve(text);
      };
      const read = { node, abort: () => finish(new PeerError('text transfer cancelled')) };
      this.#reads.add(read);
      signal?.addEventListener('abort', read.abort, { once: true });
      const timer = setTimeout(() => finish(new PeerError('text transfer timed out')), 30_000);
      const sub = this.#node.subscribe(`${node}/to/${this.#node.id}/body/${ref}`, {}, (entries, info) => {
        if (info.reset) parts.length = 0;
        head = info.head ?? head;
        for (const [, part] of entries) parts.push(part);
        if (parts.length >= head) finish();
      }, { onGone: () => finish(new PeerError('the remote host no longer has this text')) });
    });
  }
}
