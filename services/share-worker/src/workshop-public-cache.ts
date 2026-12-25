import type { Env } from './env';
import type { Ctx } from './files';
import type { features } from './workshop-auth';
import { type PublicPreview, sha256 } from './workshop-common';
import { VALIDATOR_VERSION } from './workshop-pack';
import { catalog, loadState, type Snapshot } from './workshop-state';

type Flags = ReturnType<typeof features>;
interface PublicCatalog extends Pick<Snapshot, 'etag' | 'size'> {
  body: string;
  tag: string;
  flags: Flags;
  previews: Map<string, PublicPreview>;
}
const local = new WeakMap<R2Bucket, PublicCatalog>();

// Named cache, separate from HTTP responses. Only the public projection and
// approved PNG bytes go here, never the state, accounts or moderation records.
async function edge() {
  if (typeof caches === 'undefined' || !caches.open) return;
  return caches.open('workshop-public').catch(() => undefined);
}
function remember(ctx: Ctx, cache: Cache, key: Request, response: Response) {
  response.headers.set('Cache-Control', 'max-age=3600');
  ctx.waitUntil(cache.put(key, response).catch(() => {}));
}

export async function publicCatalog(env: Env, flags: Flags, ctx: Ctx, url: URL): Promise<PublicCatalog> {
  const previous = local.get(env.BUCKET);
  const hot = previous?.flags.uploads === flags.uploads && previous.flags.companion === flags.companion ? previous : undefined;
  const key = new Request(new URL(`/__edge/workshop/${VALIDATOR_VERSION}/${flags.uploads}/${flags.companion}`, url));
  const cache = hot ? undefined : await edge();
  const hit = await cache?.match(key).catch(() => undefined);
  const known = hot ?? (hit && { etag: hit.headers.get('X-State-ETag'), size: Number(hit.headers.get('X-State-Size')) });

  // A cache hit never grants access. R2 must confirm the exact state on
  // every request. Changes re-run all approval and withdrawal checks.
  const snapshot = await loadState(env, known);
  if (!snapshot && hot) return hot;
  if (snapshot && hit) void hit.body?.cancel().catch(() => {});
  const data = snapshot ? catalog(snapshot.state, flags) : await hit!.json<ReturnType<typeof catalog>>();
  const body = JSON.stringify(data), { etag, size } = snapshot ?? known!;
  if (snapshot && etag) {
    const target = cache ?? await edge();
    if (target) remember(ctx, target, key, new Response(body, { headers: { 'X-State-ETag': etag, 'X-State-Size': String(size) } }));
  }
  const previews = new Map<string, PublicPreview>();
  for (const row of [...data.entries, ...(data.largeEntries ?? [])]) {
    if (row.preview) previews.set(row.preview.path, row.preview);
  }
  const result = { etag, size, flags, body, tag: `"${await sha256(body)}"`, previews };
  local.set(env.BUCKET, result);
  return result;
}

export async function publicImage(ctx: Ctx, url: URL, preview: PublicPreview, read: () => Promise<Uint8Array>) {
  const cache = await edge();
  if (!cache) return read();
  const key = new Request(new URL(`/__edge/workshop/preview/${preview.sha256}`, url));
  const hit = await cache.match(key).catch(() => undefined);
  if (hit) {
    const bytes = new Uint8Array(await hit.arrayBuffer());
    if (bytes.length === preview.size && await sha256(bytes) === preview.sha256) return bytes;
  }
  const bytes = await read();
  remember(ctx, cache, key, new Response(bytes));
  return bytes;
}
