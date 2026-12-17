import { readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { jakartaTime, effectiveStatus, canEditTryout, tryoutEditor, validateTryout, tryoutError } from '../src/lib/school/tryout-editor.mjs';
const now = Date.parse('2026-12-03T00:00:00Z');
const form = { title: 'Try Out Bersama', subject: 'M', question_count: 3, start_at: '2099-01-01T08:00', deadline_at: '2099-01-01T10:00', type: 'SET' };
const question = { id: 'q', question_version_id: 'v', set_code: 'A' };
function workspace() { return { subjects: [], tryouts: [{ ...form, tryout_id: 'a', status: 'DRAFT', effective_status: 'DRAFT', updated_at: '2099-01-01T00:00:00.123456' }], students: [], config: [], selected_questions: [{ ...question }] }; }
test('WIB parsing and exact deadline expiry fail closed', () => {
  assert.equal(jakartaTime('2026-12-03T07:00:00'), now);
  assert.equal(jakartaTime('2026-12-03T00:00:00Z'), now);
  assert.equal(effectiveStatus({ deadline_at: '2026-12-03T07:00', effective_status: 'ACTIVE' }, now), 'EXPIRED');
  assert.equal(effectiveStatus({ status: 'ARCHIVED' }, now), 'ARCHIVED');
  const w = workspace();
  assert.equal(canEditTryout(w.tryouts[0], w, now), true);
  for (const status of ['ACTIVE', 'EXPIRED', 'ARCHIVED', undefined]) assert.equal(canEditTryout({ ...w.tryouts[0], effective_status: status }, w, now), false);
  assert.equal(canEditTryout(w.tryouts[0], { students: [{ assigned: true }] }, now), false);
  assert.equal(canEditTryout(w.tryouts[0], w, null), false);
  for (const status of ['ACTIVE', 'EXPIRED']) assert.equal(canEditTryout({ ...w.tryouts[0], status }, w, now), true);
  assert.equal(canEditTryout({ ...w.tryouts[0], status: 'ARCHIVED' }, w, now), false);
  for (const clock of [null, undefined, NaN]) assert.throws(() => validateTryout(form, [], [question], clock), /WIB/);
});
test('detail keeps exact optimistic token and clones selected versions and set codes', () => {
  const w = workspace(), editor = tryoutEditor(w, 'a', now);
  assert.equal(editor.editing.updated_at, w.tryouts[0].updated_at);
  assert.deepEqual(editor.form, form);
  editor.questions[0].set_code = 'B';
  assert.equal(w.selected_questions[0].set_code, 'A');
  assert.throws(() => tryoutEditor(w, 'missing', now), /tidak ditemukan/);
});
test('global SET budget includes every set, duplicate question allowed only across sets', () => {
  assert.doesNotThrow(() => validateTryout(form, [], [question, { ...question, set_code: 'B' }], now));
  assert.throws(() => validateTryout({ ...form, question_count: 1 }, [], [question, { ...question, set_code: 'B' }], now), /seluruh set/);
  assert.throws(() => validateTryout(form, [], [question, question], now), /duplikat/);
  assert.throws(() => validateTryout(form, [], [{ ...question, set_code: ' ' }], now), /kode set/);
});
test('RANDOM validation rejects duplicate rows, decimals, empty and excessive totals', () => {
  const f = { ...form, type: 'RANDOM' }, row = { theme: 'T', topic: 'P', no_of_questions: 2 };
  assert.doesNotThrow(() => validateTryout(f, [row], [], now));
  for (const rows of [[], [row, row], [{ ...row, no_of_questions: 4 }], [{ ...row, no_of_questions: 1.5 }]]) assert.throws(() => validateTryout(f, rows, [], now));
});
test('invalid schedule, elapsed deadline, and invalid counts rejected', () => {
  for (const patch of [{ start_at: form.deadline_at }, { deadline_at: '2026-12-03T07:00' }, { start_at: 'bad' }, { question_count: 101 }, { question_count: 1.5 }, { title: '  ' }]) assert.throws(() => validateTryout({ ...form, ...patch }, [], [question], now));
});
test('missing deployment and conflict errors are actionable', () => {
  for (const code of ['PGRST202', '42P01', '42883']) {
    const message = tryoutError({ code });
    for (const text of ['administrator', 'public.tryouts', '01-schema.sql', '02-functions.sql', 'database baru', 'tryout_participants', 'jangan menjalankan ulang']) assert.ok(message.includes(text), text);
    assert.doesNotMatch(message, /source|in_place|reconciliation/);
  }
  assert.match(tryoutError({ code: '40001' }), /buka ulang Detail/);
});
test('UI contract: own RPC, start/deadline, multi-set keyboard tabs and school navigation', () => {
  const page = fs.readFileSync(new URL('../src/app/school/tryouts/page.js', import.meta.url), 'utf8');
  const dialog = fs.readFileSync(new URL('../src/components/school/tryout-row-dialog.js', import.meta.url), 'utf8');
  const tabs = fs.readFileSync(new URL('../src/components/school/tryout-sets.js', import.meta.url), 'utf8');
  for (const source of [page, dialog]) { assert.match(source, /school_tryouts_workspace/); assert.doesNotMatch(source, /school_assignments_/); }
  for (const text of ['Buat dan jadwalkan try out bersama untuk seluruh siswa.', 'name="start_at"', 'name="deadline_at"', 'p_expected_updated_at: editing.updated_at', '<SiteFooter', 'set_code: q.set_code.trim()', 'validateTryout(form, config, questions, Date.now())']) assert.ok(page.includes(text), text);
  assert.match(tabs, /ArrowRight/); assert.match(tabs, /aria-controls/); assert.match(tabs, /role="tabpanel"/);
  assert.ok(tabs.includes('c.trim() === next.trim()'));
  assert.ok(page.includes('!readOnly && !busy && addingRow'));
  assert.ok(page.includes('key={`${form.subject}:${form.type}:${activeSet}`}'));
  assert.match(fs.readFileSync(new URL('../src/app/school/page.js', import.meta.url), 'utf8'), /href="\/school\/tryouts"/);
});
