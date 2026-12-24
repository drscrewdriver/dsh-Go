import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { promisify } from 'node:util';
import { desktopHive } from '../agent-host/lib/desktop-hive.js';

const cli = fileURLToPath(new URL('../agent-host/bin/dsh-go-agents.js', import.meta.url));

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'dsh desktop '));
  t.after(() => rm(root, { recursive: true, force: true }));
  const profile = join(root, 'profiles', 'desktop');
  await mkdir(profile, { recursive: true });
  const file = join(profile, 'cordis.patch.yml'), data = join(root, 'host');
  return { file, data, root, read: () => readFile(file, 'utf8') };
}

test('Desktop CLI installs a self-contained plugin and restores the original profile exactly', async t => {
  const { root, data, file, read } = await fixture(t);
  const run = async action => (await promisify(execFile)(process.execPath,
    [cli, 'desktop-hive', action, '--data', data], { env: { ...process.env, DSH_HOME: root } })).stdout;
  const original = '# Desktop profile\r\n[]\r\n';
  await writeFile(file, original);
  assert.match(await run('status'), /off/);
  await run('on');
  assert.match(await run('status'), /on/);
  const installed = await read();
  const [entry] = JSON.parse(installed.split('\n')[1])[0].insert;
  assert.equal(entry.config.desktop, true);
  assert.equal(entry.config.dataRoot, data);
  assert.equal((await import(pathToFileURL(entry.name))).name, 'dsh-go-hive');
  await run('on');
  assert.equal(await read(), installed);
  await run('off');
  assert.equal(await read(), original);
});

test('Desktop installation preserves other plugins, comments and expressions, and declines ambiguous edits', async t => {
  const { root, data, file, read } = await fixture(t);
  for (const original of [
    '# personal\n- insert:\n  - name: local-plugin\n    config: !!js some.expression\n',
    '[{"id":"another","disabled":false}]',
    '\uFEFF# comment\r\n\r\n- id: a\r\n  disabled: true\r\n',
  ]) {
    await writeFile(file, original);
    await desktopHive('on', data, root);
    assert.equal(await desktopHive('status', data, root), true);
    await desktopHive('off', data, root);
    assert.equal(await read(), original);
  }
  for (const original of ['invalid: document', '- id: dsh-go-desktop-hive\n']) {
    await writeFile(file, original);
    await assert.rejects(desktopHive('on', data, root));
    assert.equal(await read(), original);
  }
});
