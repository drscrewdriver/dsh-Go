// Catalog row normalization: timestamp cleanup, acp:dsh storage enrichment/filtering,
// and removal of all-projects ACP sessions whose temporary cwd no longer exists.
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

const TARGETS = [
  ['host', '../agent-host/'],
  ['bridge', '../bridge/dsh-go-bridge/'],
];

const writeJson = (file, value) => writeFileSync(file, JSON.stringify(value));

test('agent-host and dsh-go-bridge keep catalog-filter.js and hub.js byte-identical', () => {
  for (const rel of ['lib/agents/catalog-filter.js', 'lib/agents/dsh-history.js', 'lib/agents/hub.js']) {
    const hostBytes = readFileSync(new URL(`../agent-host/${rel}`, import.meta.url));
    const bridgeBytes = readFileSync(new URL(`../bridge/dsh-go-bridge/${rel}`, import.meta.url));
    assert.deepEqual(hostBytes, bridgeBytes, `${rel} diverged between agent-host and dsh-go-bridge`);
  }
});

for (const [name, base] of TARGETS) {
  const [{ isUnderTempRoot, normalizeCatalogRows, positiveTimestamp }, { AgentHub }] = await Promise.all([
    import(new URL(`${base}lib/agents/catalog-filter.js`, import.meta.url)),
    import(new URL(`${base}lib/agents/hub.js`, import.meta.url)),
  ]);

  test(`${name}: non-positive or non-finite timestamps normalize to undefined`, async () => {
    for (const bad of [0, -1, -1700000000000, NaN, Infinity, -Infinity, null, undefined, '1700000000000']) {
      assert.equal(positiveTimestamp(bad), undefined, `expected undefined for ${String(bad)}`);
    }
    assert.equal(positiveTimestamp(1700000000000), 1700000000000);

    const rows = await normalizeCatalogRows([
      { id: 's1', title: { text: 'Zero', source: 'auto' }, cwd: '/work/a', createdAt: 0, updatedAt: 0 },
      { id: 's2', title: { text: 'Bad', source: 'auto' }, cwd: '/work/b', createdAt: -5, updatedAt: Number.NaN },
      { id: 's3', title: { text: 'Valid', source: 'auto' }, cwd: '/work/c', createdAt: 1000, updatedAt: 2000, model: 'm1' },
    ], { backendId: 'codex' });

    assert.deepEqual(rows, [
      { id: 's1', title: 'Zero', cwd: '/work/a', createdAt: undefined, updatedAt: undefined, model: undefined },
      { id: 's2', title: 'Bad', cwd: '/work/b', createdAt: undefined, updatedAt: undefined, model: undefined },
      { id: 's3', title: 'Valid', cwd: '/work/c', createdAt: 1000, updatedAt: 2000, model: 'm1' },
    ]);
  });

  test(`${name}: acp:dsh filters archived/blank sessions, enriches metadata, and sorts by updatedAt desc`, async t => {
    const root = mkdtempSync(join(tmpdir(), 'dsh-catalog-filter-'));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const storages = join(root, 'storages');
    const projDir = join(storages, 'session_projcache', 'sessions');
    mkdirSync(projDir, { recursive: true });

    writeJson(join(storages, 'workspace.json'), {
      unit: { name: 'workspace', version: 2 },
      global: { archivedSessionIds: ['archived-1'] },
    });

    // Blank via sessionListMetadata.val.blank
    writeJson(join(projDir, 'blank-meta.json'), {
      version: 1,
      record: {
        identity: { createdAt: 100 },
        rows: {
          sessionListMetadata: { val: { blank: true, lastPromptAt: null } },
          title: { val: null },
          titleInput: { val: { first: null } },
        },
      },
    });

    // Blank via 0 turns + no first prompt
    writeJson(join(projDir, 'blank-turns.json'), {
      version: 1,
      record: {
        identity: { createdAt: 200 },
        rows: {
          sessionListMetadata: { val: { blank: false, lastPromptAt: null } },
          sessionStats: { val: { turns: 0 } },
          titleInput: { val: { first: null } },
        },
      },
    });

    // Enriched with title.val, lastPromptAt, and modelSelection.val.lastUsed object
    writeJson(join(projDir, 'titled.json'), {
      version: 1,
      record: {
        identity: { createdAt: 1000 },
        rows: {
          sessionListMetadata: { val: { blank: false, lastPromptAt: 5000 } },
          timeContext: { val: { lastMessageTime: 4000 } },
          title: { val: '  Fix ACP catalog  ' },
          titleInput: { val: { first: { seq: 1, text: 'ignored prompt' } } },
          modelSelection: { val: { lastUsed: { provider: 'deepseek', model: 'deepseek-chat' } } },
        },
      },
    });

    // Fallback to titleInput.val.first (multi-line & >80 chars), timeContext.lastMessageTime, compactionAnsweredRoute
    const longFirstLine = 'A'.repeat(100);
    writeJson(join(projDir, 'prompt-title.json'), {
      version: 1,
      record: {
        identity: { createdAt: 1500 },
        rows: {
          sessionListMetadata: { val: { blank: false, lastPromptAt: null } },
          sessionStats: { val: { turns: 0 } },
          timeContext: { val: { lastMessageTime: 7000 } },
          title: { val: null },
          titleInput: { val: { first: { seq: 1, text: `\n  ${longFirstLine}\nsecond line` } } },
          modelSelection: { val: { lastUsed: null } },
          compactionAnsweredRoute: { val: { provider: 'deepseek', model: 'deepseek-reasoner' } },
        },
      },
    });

    // Fallback to identity.createdAt, plain-string model and string titleInput.val.first
    writeJson(join(projDir, 'created-only.json'), {
      version: 1,
      record: {
        identity: { createdAt: 3000 },
        rows: {
          sessionListMetadata: { val: { blank: false, lastPromptAt: 0 } },
          title: { val: '   ' },
          titleInput: { val: { first: null } },
          modelSelection: { val: { lastUsed: 'custom-model' } },
        },
      },
    });

    // Plain-string titleInput.val.first with multi-line text
    writeJson(join(projDir, 'string-prompt.json'), {
      identity: { createdAt: 2500 },
      rows: {
        sessionListMetadata: { val: { blank: false, lastPromptAt: 2600 } },
        title: { val: null },
        titleInput: { val: { first: 'Plain string first line\nsecond line' } },
      },
    });

    // Malformed projcache JSON: gracefully skipped, fallback title still cleared
    writeFileSync(join(projDir, 'corrupt.json'), '{not-json');

    const raw = [
      { id: 'archived-1', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'blank-meta', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'blank-turns', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'missing-cache', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'created-only', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'string-prompt', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'titled', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'corrupt', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'explicit-upstream', title: { text: 'Upstream title', source: 'auto' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: 'prompt-title', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
      { id: '../workspace', title: { text: 'repo', source: 'fallback' }, cwd: '/work/repo', createdAt: 0, updatedAt: 0 },
    ];

    const rows = await normalizeCatalogRows(raw, { backendId: 'acp:dsh', dshHome: root, tempRoots: [] });
    assert.deepEqual(rows.map(r => r.id), [
      'prompt-title',
      'titled',
      'created-only',
      'string-prompt',
      'missing-cache',
      'corrupt',
      'explicit-upstream',
      '../workspace',
    ]);

    const byId = new Map(rows.map(r => [r.id, r]));
    assert.equal(byId.get('prompt-title').title, `${'A'.repeat(79)}…`);
    assert.equal(byId.get('prompt-title').updatedAt, 7000);
    assert.equal(byId.get('prompt-title').createdAt, 1500);
    assert.equal(byId.get('prompt-title').model, 'deepseek-reasoner');

    assert.equal(byId.get('titled').title, 'Fix ACP catalog');
    assert.equal(byId.get('titled').updatedAt, 5000);
    assert.equal(byId.get('titled').createdAt, 1000);
    assert.equal(byId.get('titled').model, 'deepseek-chat');

    assert.equal(byId.get('created-only').title, '');
    assert.equal(byId.get('created-only').updatedAt, 3000);
    assert.equal(byId.get('created-only').model, 'custom-model');

    assert.equal(byId.get('string-prompt').title, 'Plain string first line');
    assert.equal(byId.get('string-prompt').updatedAt, 2600);

    assert.equal(byId.get('missing-cache').title, '');
    assert.equal(byId.get('missing-cache').updatedAt, undefined);
    assert.equal(byId.get('corrupt').title, '');
    assert.equal(byId.get('corrupt').updatedAt, undefined);
    assert.equal(byId.get('explicit-upstream').title, 'Upstream title');
  });

  test(`${name}: temp root matching handles Windows/POSIX conventions without prefix false positives`, () => {
    assert.equal(isUnderTempRoot(join(tmpdir(), 'oil-agy-title-1')), true);
    assert.equal(isUnderTempRoot('C:\\Users\\sample\\AppData\\Local\\Temp\\oil-agy-title-1'), true);
    assert.equal(isUnderTempRoot('c:/users/sample/appdata/local/temp/claude/proj/scratchpad/1'), true);
    assert.equal(isUnderTempRoot('/tmp/oil-agy-title-1'), true);
    assert.equal(isUnderTempRoot('/private/tmp/oil-agy-title-1'), true);
    assert.equal(isUnderTempRoot('/var/folders/ab/cdef/T/oil-agy-title-1'), true);
    assert.equal(isUnderTempRoot('/private/var/folders/ab/cdef/T/oil-agy-title-1'), true);

    assert.equal(isUnderTempRoot('C:\\Users\\sample\\AppData\\Local\\Temporary\\proj'), false);
    assert.equal(isUnderTempRoot('/tmp-project/repo'), false);
    assert.equal(isUnderTempRoot('/var/folders-backup/repo'), false);
    assert.equal(isUnderTempRoot('/tmp/oil-1/../../home/dev/repo'), false);
    assert.equal(isUnderTempRoot('C:\\Projects\\dsh-go'), false);
    assert.equal(isUnderTempRoot('/home/dev/dsh-go'), false);
    assert.equal(isUnderTempRoot(''), false);

    assert.equal(isUnderTempRoot('/custom-temp/one', ['/custom-temp']), true);
    assert.equal(isUnderTempRoot('/tmp/one', ['/custom-temp']), false);
  });

  test(`${name}: all-projects ACP listing drops only missing temp dirs, never normal or existing dirs`, async t => {
    const sandbox = mkdtempSync(join(tmpdir(), 'acp-temp-filter-'));
    t.after(() => rmSync(sandbox, { recursive: true, force: true }));
    const fakeTemp = join(sandbox, 'temp');
    const existingTemp = join(fakeTemp, 'still-alive');
    const goneTemp = join(fakeTemp, 'oil-agy-title-gone');
    const goneScratch = join(fakeTemp, 'claude', 'proj', 'scratchpad', 'gone');
    const existingProject = join(sandbox, 'projects', 'real-repo');
    const missingProject = join(sandbox, 'projects', 'unmounted-repo');
    mkdirSync(existingTemp, { recursive: true });
    mkdirSync(existingProject, { recursive: true });

    const raw = [
      { id: 'gone-temp-1', title: { text: 't1', source: 'auto' }, cwd: goneTemp, updatedAt: 500 },
      { id: 'gone-temp-2', title: { text: 't2', source: 'auto' }, cwd: goneScratch, updatedAt: 400 },
      { id: 'alive-temp', title: { text: 't3', source: 'auto' }, cwd: existingTemp, updatedAt: 300 },
      { id: 'real-proj', title: { text: 't4', source: 'auto' }, cwd: existingProject, updatedAt: 200 },
      { id: 'missing-proj', title: { text: 't5', source: 'auto' }, cwd: missingProject, updatedAt: 100 },
    ];

    const allProjectsAcp = await normalizeCatalogRows(raw, { backendId: 'acp:agy', tempRoots: [fakeTemp] });
    assert.deepEqual(allProjectsAcp.map(r => r.id), ['alive-temp', 'real-proj', 'missing-proj']);

    // Project-scoped ACP query (cwd specified) must not filter.
    const scopedAcp = await normalizeCatalogRows(raw, { backendId: 'acp:agy', cwd: goneTemp, tempRoots: [fakeTemp] });
    assert.deepEqual(scopedAcp.map(r => r.id), raw.map(r => r.id));

    // Native backends must not filter.
    const nativeRows = await normalizeCatalogRows(raw, { backendId: 'claude', tempRoots: [fakeTemp] });
    assert.deepEqual(nativeRows.map(r => r.id), raw.map(r => r.id));
  });

  test(`${name}: AgentHub.sessions integrates timestamp cleanup, acp:dsh enrichment, and dead temp filtering`, async t => {
    const root = mkdtempSync(join(tmpdir(), 'hub-catalog-filter-'));
    const savedDshHome = process.env.DSH_HOME;
    const dshHome = join(root, 'dsh');
    const dataRoot = join(root, 'data');
    const aliveTempDir = join(root, 'alive-temp');
    const deadTempDir = join(root, 'dead-temp-dir');
    mkdirSync(join(dshHome, 'storages', 'session_projcache', 'sessions'), { recursive: true });
    mkdirSync(aliveTempDir, { recursive: true });
    process.env.DSH_HOME = dshHome;

    writeJson(join(dshHome, 'storages', 'workspace.json'), {
      global: { archivedSessionIds: ['dsh-archived'] },
    });
    writeJson(join(dshHome, 'storages', 'session_projcache', 'sessions', 'dsh-live.json'), {
      version: 1,
      record: {
        identity: { createdAt: 1000 },
        rows: {
          sessionListMetadata: { val: { blank: false, lastPromptAt: 9000 } },
          title: { val: 'DSH real title' },
          modelSelection: { val: { lastUsed: { provider: 'deepseek', model: 'deepseek-chat' } } },
        },
      },
    });
    writeJson(join(dshHome, 'storages', 'session_projcache', 'sessions', 'dsh-blank.json'), {
      version: 1,
      record: {
        identity: { createdAt: 2000 },
        rows: { sessionListMetadata: { val: { blank: true, lastPromptAt: null } } },
      },
    });

    const dshBackend = {
      id: 'acp:dsh',
      descriptor: { label: 'DSH' },
      catalog: {
        async list() {
          return [
            { id: 'dsh-archived', title: { text: 'proj', source: 'fallback' }, cwd: aliveTempDir, createdAt: 0, updatedAt: 0 },
            { id: 'dsh-blank', title: { text: 'proj', source: 'fallback' }, cwd: aliveTempDir, createdAt: 0, updatedAt: 0 },
            { id: 'dsh-live', title: { text: 'proj', source: 'fallback' }, cwd: aliveTempDir, createdAt: 0, updatedAt: 0 },
          ];
        },
      },
    };
    const agyBackend = {
      id: 'acp:agy',
      descriptor: { label: 'AGY' },
      catalog: {
        async list() {
          return [
            { id: 'agy-gone-temp', title: { text: 'tmp', source: 'auto' }, cwd: deadTempDir, createdAt: 0, updatedAt: 0 },
            { id: 'agy-alive-temp', title: { text: 'alive', source: 'auto' }, cwd: aliveTempDir, createdAt: 0, updatedAt: 0 },
            { id: 'agy-normal', title: { text: 'proj', source: 'auto' }, cwd: '/normal-project/repo', createdAt: 0, updatedAt: 4200 },
          ];
        },
      },
    };
    const stub = id => ({ id, descriptor: { label: id }, catalog: { async list() { return []; } } });
    const hub = new AgentHub({
      dataRoot,
      load: async () => ({
        claudeBackend: stub('claude'),
        codexBackend: stub('codex'),
        ACP_PRESETS: [dshBackend, agyBackend],
        createAcpBackend: spec => spec,
      }),
    });
    t.after(async () => {
      if (savedDshHome === undefined) delete process.env.DSH_HOME;
      else process.env.DSH_HOME = savedDshHome;
      await hub.dispose();
      rmSync(root, { recursive: true, force: true });
    });

    const dshRows = await hub.sessions('acp:dsh');
    assert.deepEqual(JSON.parse(JSON.stringify(dshRows)), [{
      id: 'dsh-live',
      title: 'DSH real title',
      cwd: aliveTempDir,
      createdAt: 1000,
      updatedAt: 9000,
      model: 'deepseek-chat',
    }]);

    const agyRows = await hub.sessions('acp:agy');
    assert.deepEqual(JSON.parse(JSON.stringify(agyRows)), [
      { id: 'agy-alive-temp', title: 'alive', cwd: aliveTempDir },
      { id: 'agy-normal', title: 'proj', cwd: '/normal-project/repo', updatedAt: 4200 },
    ]);
  });
}
