#!/usr/bin/env node
/**
 * Contract for the machine-local Pi settings merge: what a pull can destroy,
 * and what the merge must not touch.
 */
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { findDrift, mergeSettings, smudgeSettings } from '../pi-settings-merge.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '../..');

const BASE = {
  packages: ['npm:pi-memory', 'git:github.com/x/y@abc', '../../../src/pi-graphs'],
  extensionChangelogVersions: { 'npm:pi-memory': '1.0.0' },
  theme: 'dark',
};

test('re-adds a local package that a pull removed', () => {
  const afterPull = { ...BASE, packages: ['npm:pi-memory', 'git:github.com/x/y@abc'] };
  const { next, added } = mergeSettings(afterPull, { packages: ['../../../src/pi-graphs'] });
  assert.deepEqual(added, ['../../../src/pi-graphs']);
  assert.ok(next.packages.includes('../../../src/pi-graphs'));
});

test('is idempotent', () => {
  const once = mergeSettings(BASE, { packages: ['../../../src/pi-graphs'] });
  assert.deepEqual(once.added, []);
  const twice = mergeSettings(once.next, { packages: ['../../../src/pi-graphs'] });
  assert.deepEqual(twice.added, []);
  assert.deepEqual(twice.next.packages, BASE.packages);
});

test('restores machine fields the clean filter deletes', () => {
  const stripped = { ...BASE };
  delete stripped.extensionChangelogVersions;
  const { next } = mergeSettings(stripped, {
    extensionChangelogVersions: { 'npm:pi-memory': '1.0.0' },
    deviceId: 'abc',
  });
  assert.deepEqual(next.extensionChangelogVersions, { 'npm:pi-memory': '1.0.0' });
  assert.equal(next.deviceId, 'abc');
});

test('refuses to smuggle a shared source into the overlay', () => {
  assert.throws(
    () => mergeSettings(BASE, { packages: ['npm:pi-vibe-acp'] }),
    /not a local path/,
  );
  assert.throws(
    () => mergeSettings(BASE, { packages: ['git:github.com/x/y'] }),
    /not a local path/,
  );
});

test('leaves unrelated settings alone', () => {
  const { next } = mergeSettings(BASE, { packages: ['../../../src/pi-vibe-acp'] });
  assert.equal(next.theme, 'dark');
  assert.deepEqual(next.packages.slice(0, 3), BASE.packages);
});

test('drift reports exactly the missing entries', () => {
  const afterPull = { ...BASE, packages: ['npm:pi-memory'], extensionChangelogVersions: {} };
  const drift = findDrift(afterPull, {
    packages: ['../../../src/pi-graphs'],
    extensionChangelogVersions: { 'npm:pi-memory': '1.0.0' },
  });
  assert.equal(drift.length, 2);
  assert.match(drift[0], /pi-graphs/);
  assert.match(drift[1], /extensionChangelogVersions/);
});

test('no drift when the file already matches', () => {
  assert.deepEqual(findDrift(BASE, { packages: ['../../../src/pi-graphs'] }), []);
});

test('smudge re-applies the overlay to a stripped blob', () => {
  const blob = `${JSON.stringify({ theme: 'dark', packages: ['npm:pi-memory'] }, null, 2)}\n`;
  const out = smudgeSettings(blob, {
    packages: ['../../../src/pi-graphs', '../../../src/pi-vibe-acp'],
    lastChangelogVersion: '0.0.0',
  });
  assert.deepEqual(JSON.parse(out), {
    theme: 'dark',
    packages: ['npm:pi-memory', '../../../src/pi-graphs', '../../../src/pi-vibe-acp'],
    lastChangelogVersion: '0.0.0',
  });
  assert.ok(out.endsWith('\n'));
});

test('smudge is idempotent, so a second checkout adds nothing', () => {
  const overlay = { packages: ['../../../src/pi-graphs'] };
  const once = smudgeSettings('{"packages":["npm:pi-memory"]}\n', overlay);
  assert.equal(smudgeSettings(once, overlay), once);
});

test('smudge passes the input through when there is no overlay', () => {
  const blob = '{"packages":["npm:pi-memory"]}\n';
  assert.equal(smudgeSettings(blob, null), blob);
});

test('smudge never aborts a checkout on bad input or a bad overlay', () => {
  const broken = '{not json';
  assert.equal(smudgeSettings(broken, { packages: ['../../../src/pi-graphs'] }), broken);
  const blob = '{"packages":["npm:pi-memory"]}\n';
  assert.equal(smudgeSettings(blob, { packages: ['npm:pi-vibe-acp'] }), blob);
});

test('the shipped smudge command survives a fresh clone', () => {
  // During clone checkout git writes pi/agent/settings.json before scripts/ is
  // on disk, and the filter is required = true: a smudge that fails here aborts
  // the whole checkout. Run the exact command each bootstrap writes, in a repo
  // whose scripts/ directory does not have the merge script yet.
  const work = mkdtempSync(join(tmpdir(), 'pi-smudge-'));
  try {
    execFileSync('git', ['init', '-q'], { cwd: work });
    for (const file of ['bootstrap.sh', 'bootstrap.ps1']) {
      const line = readFileSync(resolve(ROOT, file), 'utf8')
        .split('\n')
        .find((l) => l.includes('smudge') && l.includes('pi-settings-merge.mjs'));
      assert.ok(line, `${file} wires the smudge filter`);
      const command = line.match(/'(node [^']+)'/)[1];
      assert.match(command, /\|\|\s*cat/, `${file}: smudge must fall back to cat`);
      const blob = '{"theme":"dark"}\n';
      const out = execFileSync('sh', ['-c', command], { cwd: work, input: blob, encoding: 'utf8' });
      assert.equal(out, blob, `${file}: smudge must pass the blob through when scripts are absent`);
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});
