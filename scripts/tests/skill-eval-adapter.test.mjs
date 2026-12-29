import assert from 'node:assert/strict';
import test from 'node:test';
import { buildContext, decodeAnswer, redactDiagnostic } from '../../skills/skill-diet/scripts/skill_eval_pi.mjs';

test('no-skill context has one user message and no tool or global-resource declarations', () => {
  const context = buildContext({ skill_text: '', prompt: 'Task', provider: 'not-context', model: 'not-context' });
  assert.equal(context.messages.length, 1);
  assert.equal(context.messages[0].content, 'Task');
  assert.match(context.systemPrompt, /No skill is supplied/);
  assert.equal('tools' in context, false);
  assert.equal('apiKey' in context, false);
  assert(!JSON.stringify(context).includes('not-context'));
});

test('only the supplied skill text is included', () => {
  const context = buildContext({ skill_text: 'UNIQUE-SKILL-CANARY', prompt: 'Task' });
  assert.match(context.systemPrompt, /UNIQUE-SKILL-CANARY/);
  assert(!context.systemPrompt.includes('No skill is supplied'));
  const next = buildContext({ skill_text: '', prompt: 'Next independent task' });
  assert(!JSON.stringify(next).includes('UNIQUE-SKILL-CANARY'));
  assert.equal(next.messages.length, 1);
});

test('structured answers remain data, including command-looking strings', () => {
  assert.deepEqual(decodeAnswer('{"answer":"echo example"}'), { answer: 'echo example' });
});

test('a single JSON code fence is accepted', () => {
  assert.deepEqual(decodeAnswer('```json\n{"ok":true}\n```'), { ok: true });
  assert.deepEqual(decodeAnswer('```\r\n{"ok":true}\r\n```\r\n'), { ok: true });
  assert.deepEqual(decodeAnswer('```JSON\n{\"ok\":true}\n```'), { ok: true });
});

test('prose or multiple fences do not count as JSON answers', () => {
  for (const text of [
    'I did the work',
    'Here is the answer:\n```json\n{"ok":true}\n```',
    '```json\n{"ok":true}\n```\nDone.',
    '```json\n{"ok":true}\n```\n```json\n{"ok":true}\n```',
    '```json\n{"ok":true}',
  ]) assert.throws(() => decodeAnswer(text));
});

test('failure diagnostics redact credentials and bound their length', () => {
  const text = redactDiagnostic(new Error(
    'Provider error: Bearer abc.def.ghi sk-live-1234567890 api_key=supersecret https://x.test?token=tok123 user@example.com ' + 'x'.repeat(60)));
  assert.match(text, /Bearer \[redacted\]/);
  assert.match(text, /api_key=\[redacted\]/);
  assert.match(text, /token=\[redacted\]/);
  assert(!text.includes('sk-live'));
  assert(!text.includes('supersecret'));
  assert(!text.includes('user@example.com'));
  assert(text.length <= 240);
  assert.equal(redactDiagnostic(''), 'unknown error');
});

test('null, scalar and array answers are rejected', () => {
  for (const text of ['null', 'true', '1', '[]', '"ok"']) assert.throws(() => decodeAnswer(text));
});
