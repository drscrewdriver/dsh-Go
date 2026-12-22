import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { mkdtemp, mkdir, readFile, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { CATALOG, Config, HARD_LIMITS, catalogModel, resolveServiceModel, runtimeSnapshot } from '../src/config.js';
import { createDescriptor, createMediaClient } from '../src/adapters.js';
import { createHttpTransport } from '../src/http.js';
import { generateMedia } from '../src/media-engine.js';
import { selectedRequest } from '../src/index.js';

const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aZ6sAAAAASUVORK5CYII=', 'base64');

async function roundTripFixture(t, service, modelId, { status = 200, errorBody, refs = [], extra = {} } = {}) {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-media-channels-'));
  const workspace = join(dir, 'workspace');
  await mkdir(workspace);
  const wires = [];
  const server = createServer(async (req, res) => {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const body = chunks.length ? JSON.parse(Buffer.concat(chunks)) : undefined;
    wires.push({ method: req.method, path: req.url, body, headers: req.headers });
    if (req.url === '/out.png') { res.end(PNG); return; }
    res.writeHead(status, { 'content-type': 'application/json' });
    if (errorBody) { res.end(JSON.stringify(errorBody)); return; }
    const url = 'https://result.example/out.png';
    if (service.profile === 'ali-wan-image') {
      res.end(JSON.stringify({ output: { choices: [{ message: { content: [{ image: url }] } }] } }));
    } else if (service.responseFormat === 'b64_json') {
      res.end(JSON.stringify({ data: [{ b64_json: PNG.toString('base64') }] }));
    } else {
      res.end(JSON.stringify({ data: [{ url }] }));
    }
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const origin = `http://127.0.0.1:${server.address().port}`;
  const local = createHttpTransport({ allowLoopback: true });
  const transport = (url, options) => local(origin + new URL(url).pathname, options);
  t.after(async () => {
    server.closeAllConnections();
    await new Promise(resolve => server.close(resolve));
    await rm(dir, { recursive: true, force: true });
  });
  const model = resolveServiceModel(service, modelId);
  const refPaths = [];
  for (let i = 0; i < refs.length; i += 1) {
    const p = join(workspace, `ref-${i}.png`);
    await writeFile(p, PNG);
    refPaths.push(p);
  }
  const req = { prompt: '蓝色海豚', n: 1, refs: refPaths, service, model, ...extra };
  const context = {
    hostStateDir: join(dir, 'host-state'),
    sessionId: 'session-channel',
    keyRef: 'DSH_MEDIA_TEST_API_KEY',
    signal: new AbortController().signal,
    limits: { ...HARD_LIMITS },
    resolveCredential: async () => 'synthetic-channel-key',
    authorizeWorkspace: async () => ({ cwd: workspace, workspaceRoot: workspace, mode: 'workspace-write' }),
    transport,
    client: createMediaClient({ transport }),
  };
  return { wires, req, context };
}

test('Qwen Token Plan image & video descriptors match official OpenAPI schemas and enforce host/edit bounds', () => {
  // Host isolation: DashScope-only video models rejected on Token Plan; Token Plan video models rejected on DashScope.
  assert.throws(() => Config({
    services: [{
      id: 'qwen_bad', enabled: true, provider: 'qwen-token-plan', profile: 'ali-video',
      baseUrl: 'https://token-plan.maas.qianwenaiapi.com', models: 'wan2.7-t2v-2026-06-12', keyRef: 'DSH_MEDIA_QWEN_API_KEY',
    }],
  }));
  assert.throws(() => Config({
    services: [{
      id: 'ali_bad', enabled: true, provider: 'aliyun', profile: 'ali-video',
      baseUrl: 'https://dashscope.aliyuncs.com', models: 'wan3.0-video', keyRef: 'DSH_MEDIA_ALIYUN_API_KEY',
    }],
  }));
  // Alibaba workspace host suffix still allowed for DashScope models.
  assert.doesNotThrow(() => Config({
    services: [{
      id: 'ali_ws', enabled: true, provider: 'aliyun', profile: 'ali-video',
      baseUrl: 'https://ws-123.cn-beijing.maas.aliyuncs.com', models: 'wan2.7-t2v-2026-06-12', keyRef: 'DSH_MEDIA_ALIYUN_API_KEY',
    }],
  }));

  // Token Plan services validate cleanly.
  const cfg = Config({
    services: [
      {
        id: 'qwen_img', enabled: true, provider: 'qwen-token-plan', profile: 'ali-wan-image',
        baseUrl: 'https://token-plan.maas.qianwenaiapi.com',
        models: 'qwen-image-3.0-pro,wan2.7-image-pro,wan2.7-image', keyRef: 'DSH_MEDIA_QWEN_API_KEY',
      },
      {
        id: 'qwen_vid', enabled: true, provider: 'qwen-token-plan', profile: 'ali-video',
        baseUrl: 'https://token-plan.maas.qianwenaiapi.com',
        models: 'wan3.0-video,happyhorse-1.1-t2v,happyhorse-1.1-i2v,happyhorse-1.1-r2v,happywan', keyRef: 'DSH_MEDIA_QWEN_API_KEY',
      },
    ],
  });
  const snap = runtimeSnapshot(cfg);

  // qwen-image-3.0-pro omits enable_sequential; wan2.7-image-pro includes enable_sequential=false.
  const qwenImg = selectedRequest({ prompt: '海浪', serviceId: 'qwen_img', modelId: 'qwen-image-3.0-pro', aspect: '16:9', n: 2 }, snap, snap.services, 'generate_image').request;
  const qwenWire = createDescriptor(qwenImg);
  assert.equal(qwenWire.body.parameters.size, '1920*1080');
  assert.equal(qwenWire.body.parameters.n, 2);
  assert.equal(qwenWire.body.parameters.enable_sequential, undefined);

  // wan2.7-image-pro allows 4096x4096 for generate_image, rejects 4096x4096 for edit_image.
  const wanProGen = selectedRequest({ prompt: '海浪', serviceId: 'qwen_img', modelId: 'wan2.7-image-pro', size: '4096x4096' }, snap, snap.services, 'generate_image').request;
  assert.equal(createDescriptor(wanProGen).body.parameters.size, '4096*4096');
  assert.equal(createDescriptor(wanProGen).body.parameters.enable_sequential, false);
  assert.throws(() => selectedRequest({ prompt: '改蓝', serviceId: 'qwen_img', modelId: 'wan2.7-image-pro', size: '4096x4096', refs: ['/work/a.png'] }, snap, snap.services, 'edit_image'), { code: 'invalid_request' });
  assert.doesNotThrow(() => selectedRequest({ prompt: '改蓝', serviceId: 'qwen_img', modelId: 'wan2.7-image-pro', size: '2048x2048', refs: ['/work/a.png'] }, snap, snap.services, 'edit_image'));

  // happyhorse-1.1-r2v supports ratios, uses reference_image, watermark=false, no prompt_extend.
  const hhR2v = selectedRequest({ prompt: '[Image 1] 奔跑', serviceId: 'qwen_vid', modelId: 'happyhorse-1.1-r2v', aspect: '9:16', refs: ['/work/a.png'] }, snap, snap.services, 'generate_video').request;
  const hhR2vWire = createDescriptor(hhR2v, ['data:image/png;base64,AAA']);
  assert.equal(hhR2vWire.headers['X-DashScope-Async'], 'enable');
  assert.equal(hhR2vWire.body.input.media[0].type, 'reference_image');
  assert.equal(hhR2vWire.body.parameters.ratio, '9:16');
  assert.equal(hhR2vWire.body.parameters.watermark, false);
  assert.equal(hhR2vWire.body.parameters.prompt_extend, undefined);

  // happyhorse-1.1-i2v omits ratio and prompt_extend, sets watermark=false.
  const hhI2v = selectedRequest({ prompt: '微风', serviceId: 'qwen_vid', modelId: 'happyhorse-1.1-i2v', refs: ['/work/a.png'] }, snap, snap.services, 'generate_video').request;
  const hhI2vWire = createDescriptor(hhI2v, ['data:image/png;base64,AAA']);
  assert.equal(hhI2vWire.body.input.media[0].type, 'first_frame');
  assert.equal(hhI2vWire.body.parameters.ratio, undefined);
  assert.equal(hhI2vWire.body.parameters.watermark, false);

  // wan3.0-video & happywan preserve explicit aspect even with refs, and default to 'adaptive' with refs when aspect omitted.
  const wan3Explicit = selectedRequest({ prompt: '海浪', serviceId: 'qwen_vid', modelId: 'wan3.0-video', aspect: '4:3', refs: ['/work/a.png'] }, snap, snap.services, 'generate_video').request;
  assert.equal(createDescriptor(wan3Explicit, ['data:image/png;base64,AAA']).body.parameters.ratio, '4:3');
  const wan3Default = selectedRequest({ prompt: '海浪', serviceId: 'qwen_vid', modelId: 'wan3.0-video', refs: ['/work/a.png'] }, snap, snap.services, 'generate_video').request;
  assert.equal(createDescriptor(wan3Default, ['data:image/png;base64,AAA']).body.parameters.ratio, 'adaptive');
  assert.equal(createDescriptor(wan3Default, ['data:image/png;base64,AAA']).body.parameters.prompt_extend, false);

  const happywanExplicit = selectedRequest({ prompt: '海浪', serviceId: 'qwen_vid', modelId: 'happywan', aspect: '21:9', refs: ['/work/a.png'] }, snap, snap.services, 'generate_video').request;
  const hwWire = createDescriptor(happywanExplicit, ['data:image/png;base64,AAA']);
  assert.equal(hwWire.body.parameters.reference_task_type, 'auto');
  assert.equal(hwWire.body.parameters.ratio, '21:9');
  assert.equal(hwWire.body.parameters.watermark, false);
  assert.equal(hwWire.body.parameters.prompt_extend, undefined);
});

test('Zhipu BigModel, MiniMax H3-Image, xAI Grok Imagine, Seedream 5.5 and Gemini 3 work end-to-end', async t => {
  // Zhipu BigModel
  const zhipuService = { id: 'zhipu', provider: 'zhipu', profile: 'zhipu-image', baseUrl: 'https://open.bigmodel.cn' };
  const zhipu = await roundTripFixture(t, zhipuService, 'glm-image', { extra: { aspect: '16:9', quality: 'hd' } });
  const zhipuOut = await generateMedia(zhipu.req, zhipu.context);
  assert.deepEqual(await readFile(zhipuOut.meta.items[0].path), PNG);
  assert.equal(zhipu.wires[0].path, '/api/paas/v4/images/generations');
  assert.deepEqual(zhipu.wires[0].body, { model: 'glm-image', prompt: '蓝色海豚', size: '2048x1152', quality: 'hd' });

  // Zhipu policy code 1301
  const zhipuPolicy = await roundTripFixture(t, zhipuService, 'cogview-4-250304', { status: 400, errorBody: { error: { code: '1301', message: 'unsafe' } } });
  await assert.rejects(generateMedia(zhipuPolicy.req, zhipuPolicy.context), { code: 'policy' });

  // MiniMax H3-Image T2I & Edit
  const minimaxService = { id: 'minimax', provider: 'minimax', profile: 'minimax-image', baseUrl: 'https://api.minimaxi.com' };
  const mmGen = await roundTripFixture(t, minimaxService, 'MiniMax-H3-Image', { extra: { aspect: '16:9', quality: '2k' } });
  await generateMedia(mmGen.req, mmGen.context);
  assert.equal(mmGen.wires[0].path, '/v1/images/generations');
  assert.deepEqual(mmGen.wires[0].body, {
    model: 'MiniMax-H3-Image', prompt: '蓝色海豚', n: 1, response_format: 'url', aspect_ratio: '16:9', area: '2K',
  });

  const mmEdit = await roundTripFixture(t, { ...minimaxService, baseUrl: 'https://api.minimax.io' }, 'MiniMax-H3-Image-Highspeed', { refs: [1], extra: { quality: '4k' } });
  await generateMedia(mmEdit.req, mmEdit.context);
  assert.equal(mmEdit.wires[0].path, '/v1/images/edits');
  assert.equal(mmEdit.wires[0].body.area, '4K');
  assert.ok(mmEdit.wires[0].body.images[0].image_url.startsWith('data:image/png;base64,'));

  // MiniMax policy code 1026
  const mmPolicy = await roundTripFixture(t, minimaxService, 'MiniMax-H3-Image', { status: 400, errorBody: { error: { code: '1026', message: 'blocked' } } });
  await assert.rejects(generateMedia(mmPolicy.req, mmPolicy.context), { code: 'policy' });

  // xAI Grok Imagine T2I & Edit
  const xaiService = { id: 'xai', provider: 'xai', profile: 'xai-image', baseUrl: 'https://api.x.ai' };
  const xaiGen = await roundTripFixture(t, xaiService, 'grok-imagine-image-2.0', { extra: { aspect: '21:9', quality: '2k' } });
  await generateMedia(xaiGen.req, xaiGen.context);
  assert.equal(xaiGen.wires[0].path, '/v1/images/generations');
  assert.deepEqual(xaiGen.wires[0].body, {
    model: 'grok-imagine-image-2.0', prompt: '蓝色海豚', n: 1, response_format: 'url', aspect_ratio: '21:9', resolution: '2k',
  });

  const xaiEdit = await roundTripFixture(t, { ...xaiService, baseUrl: 'https://api.grok.com' }, 'grok-imagine-image', { refs: [1] });
  await generateMedia(xaiEdit.req, xaiEdit.context);
  assert.equal(xaiEdit.wires[0].path, '/v1/images/edits');
  assert.equal(xaiEdit.wires[0].body.image.type, 'image_url');
  assert.ok(xaiEdit.wires[0].body.image.url.startsWith('data:image/png;base64,'));

  // Ark Seedream 5.5
  const arkService = { id: 'ark', provider: 'ark', profile: 'ark-image', baseUrl: 'https://ark.cn-beijing.volces.com' };
  const arkWire = createDescriptor({ prompt: '鲸鱼', n: 1, aspect: '16:9', service: arkService, model: catalogModel('doubao-seedream-5-5-261028') });
  assert.deepEqual(arkWire.body, { model: 'doubao-seedream-5-5-261028', prompt: '鲸鱼', size: '2560x1440', response_format: 'url' });

  // Gemini 3 Pro Image
  const geminiCfg = runtimeSnapshot(Config({
    services: [{
      id: 'gemini', enabled: true, provider: 'gemini', profile: 'openai-compatible',
      baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai', responseFormat: 'b64_json',
      models: 'gemini-2.5-flash-image,gemini-3-pro-image-preview', keyRef: 'DSH_MEDIA_GEMINI_API_KEY',
    }],
  }));
  const g3 = selectedRequest({ prompt: '鲸鱼', serviceId: 'gemini', modelId: 'gemini-3-pro-image-preview' }, geminiCfg, geminiCfg.services, 'generate_image');
  assert.equal(g3.request.model.id, 'gemini-3-pro-image-preview');
});

test('openai-compatible supports custom model IDs while preserving strict profile isolation (#1363)', async t => {
  const cfg = Config({
    services: [{
      id: 'relay', enabled: true, provider: 'custom-relay', profile: 'openai-compatible',
      baseUrl: 'https://relay.example/v1', responseFormat: 'b64_json',
      models: 'black-forest-labs/FLUX.1-dev, imagen-4.0-generate-001', keyRef: 'DSH_MEDIA_RELAY_API_KEY',
    }],
  });
  const snap = runtimeSnapshot(cfg);
  assert.deepEqual(snap.services[0].modelIds, ['black-forest-labs/FLUX.1-dev', 'imagen-4.0-generate-001']);
  const sel = selectedRequest({ prompt: '星空', serviceId: 'relay', modelId: 'black-forest-labs/FLUX.1-dev' }, snap, snap.services, 'generate_image');
  assert.equal(sel.request.model.id, 'black-forest-labs/FLUX.1-dev');
  assert.equal(sel.request.model.custom, true);

  const customRun = await roundTripFixture(t, sel.request.service, 'black-forest-labs/FLUX.1-dev');
  const out = await generateMedia(customRun.req, customRun.context);
  assert.deepEqual(await readFile(out.meta.items[0].path), PNG);
  assert.equal(customRun.wires[0].path, '/v1/images/generations');
  assert.deepEqual(customRun.wires[0].body, {
    model: 'black-forest-labs/FLUX.1-dev', prompt: '星空'.length ? '蓝色海豚' : '', n: 1, response_format: 'b64_json',
  });

  // Header-breaking custom IDs, cross-profile catalog models, and unknown models on native profiles are still rejected.
  for (const svc of [
    { profile: 'openai-compatible', baseUrl: 'https://relay.example/v1', models: '1080p' },
    { profile: 'openai-compatible', baseUrl: 'https://relay.example/v1', models: 'bad model with space' },
    { profile: 'openai-compatible', baseUrl: 'https://relay.example/v1', models: 'gpt-image-2' },
    { profile: 'zhipu-image', baseUrl: 'https://open.bigmodel.cn', models: 'unknown-zhipu-model' },
    { profile: 'minimax-image', baseUrl: 'https://api.minimaxi.com', models: 'unknown-minimax-model' },
    { profile: 'xai-image', baseUrl: 'https://api.x.ai', models: 'unknown-xai-model' },
  ]) {
    assert.throws(() => Config({ services: [{ id: 'bad', enabled: true, provider: 'p', keyRef: 'KEY', ...svc }] }), JSON.stringify(svc));
  }
  assert.ok(CATALOG.presets.length <= 16);
});
