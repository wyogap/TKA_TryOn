import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { buildAnswers, missingVirtualpetAnswers, isVirtualpetAnswerComplete } from '../src/lib/student/virtualpet-client.js';

const questions = [
  { id: 's', type: 'PG_TUNGGAL', options: [{ option_code: 'A' }, { option_code: 'B' }] },
  { id: 'm', type: 'PGK_MA', options: [{ option_code: 'A' }, { option_code: 'B' }] },
  { id: 'c', type: 'PGK_KATEGORI', category_items: [{ item_number: 1, category_label: 'Ya/Tidak' }, { item_number: 2, category_label: 'Benar/Salah' }] },
];
const session = { attempt_id: 'attempt', questions };
const complete = () => ({ s: { option_codes: ['A'] }, m: { option_codes: ['B'] }, c: { category_answers: { 1: 'Ya', 2: 'Salah' } } });

// Kontrak jawaban lokal memakai sessionStorage; sediakan stub tanpa browser.
const store = new Map();
Object.defineProperty(globalThis, 'sessionStorage', { configurable: true, value: {
  getItem: key => (store.has(key) ? store.get(key) : null),
  setItem: (key, value) => store.set(key, String(value)),
  removeItem: key => store.delete(key),
} });

test('completeness validates selected codes, cardinality, duplicates and every category value', () => {
  for (const q of questions) assert.equal(isVirtualpetAnswerComplete(q, complete()[q.id]), true);
  for (const codes of [[], ['Z'], ['A', 'B'], ['A', 'A'], 'A', null]) assert.equal(isVirtualpetAnswerComplete(questions[0], { option_codes: codes }), false);
  for (const codes of [[], ['Z'], ['A', 'A'], true]) assert.equal(isVirtualpetAnswerComplete(questions[1], { option_codes: codes }), false);
  assert.equal(isVirtualpetAnswerComplete(questions[1], { option_codes: ['A', 'B'] }), true);
  for (const categories of [{}, { 1: 'Ya' }, { 1: true, 2: 'Salah' }, { 1: 'unknown', 2: 'Salah' }, { 1: 'Ya', 2: 'Salah', 3: 'Ya' }]) assert.equal(isVirtualpetAnswerComplete(questions[2], { category_answers: categories }), false);
  assert.deepEqual(missingVirtualpetAnswers(session, {}), [0, 1, 2]);
  assert.throws(() => buildAnswers(session, {}), /soal 1, 2, 3/);
});

// Execute the actual component's pre-JSX handlers with a minimal state/ref harness.
// This tests local drafts, navigation and batch submission without adding a DOM dependency.
const source = readFileSync(new URL('../src/components/student/virtualpet/VirtualpetQuiz.jsx', import.meta.url), 'utf8');
function harness(onFinish = async () => ({})) {
  const states = []; const refs = []; const notices = [];
  let cursor; let refCursor;
  const useState = initial => { const i = cursor++; if (!(i in states)) states[i] = typeof initial === 'function' ? initial() : initial; return [states[i], value => { states[i] = typeof value === 'function' ? value(states[i]) : value; }]; };
  const useRef = initial => { const i = refCursor++; return refs[i] ||= { current: initial }; };
  const useMemo = factory => factory();
  const media = source.slice(source.indexOf('function mediaUrl'), source.indexOf('export function VirtualpetAnswerReview'));
  const body = media + source.slice(source.indexOf('  const local = '), source.indexOf('  return ('));
  const renderHandlers = new Function('useState', 'useRef', 'useMemo', 'buildAnswers', 'missingVirtualpetAnswers', 'loadDrafts', 'mergeAnswers', 'saveDrafts', 'clearDrafts', 'session', 'busy', 'onFinish', 'onNotify',
    `${body}\nreturn { selectOption, navigate, finish, drafts, index, frozen, last, submitted };`);
  const client = () => import('../src/lib/student/virtualpet-client.js');
  return { notices, async render(busy = false) {
    const { loadDrafts, mergeAnswers, saveDrafts, clearDrafts } = await client();
    cursor = 0; refCursor = 0;
    return renderHandlers(useState, useRef, useMemo, buildAnswers, missingVirtualpetAnswers, loadDrafts, mergeAnswers, saveDrafts, clearDrafts, session, busy, onFinish, message => notices.push(message));
  }, states };
}

test('unanswered next/previous allowed; selection remains editable after navigation', async () => {
  store.clear();
  const h = harness();
  (await h.render()).navigate(1);
  assert.equal((await h.render()).index, 1);
  (await h.render()).selectOption('A');
  (await h.render()).navigate(0);
  (await h.render()).selectOption('A');
  (await h.render()).selectOption('B');
  assert.deepEqual((await h.render()).drafts.s.option_codes, ['B']);
  (await h.render()).navigate(1);
  (await h.render()).selectOption('B');
  (await h.render()).selectOption('A');
  assert.deepEqual((await h.render()).drafts.m.option_codes, ['B']);
  assert.equal((await h.render()).frozen, false);
});

test('finish only on last; multiple missing notify and return to first missing without API or freeze', async () => {
  store.clear();
  let calls = 0; const h = harness(async () => { calls++; });
  await (await h.render()).finish(); assert.equal(h.states[3], '');
  (await h.render()).navigate(2); await (await h.render()).finish();
  assert.equal(calls, 0);
  // Validasi kini lewat toast internal (states[3]=toast), ditampilkan modal sebagai role="status".
  assert.match(h.states[3], /soal 1, 2, 3/);
  assert.equal((await h.render()).index, 0); assert.equal((await h.render()).frozen, false);
});

test('complete final submit once while pending; busy blocks finish; retry retains exact final payload', async () => {
  store.clear();
  let release; const calls = [];
  const h = harness(payload => { calls.push(payload); return new Promise(resolve => { release = resolve; }); });
  await h.render(); h.states[0] = complete(); (await h.render()).navigate(2);
  await (await h.render(true)).finish(); assert.equal(calls.length, 0);
  const first = (await h.render()).finish(); const second = (await h.render()).finish();
  assert.equal(calls.length, 1); assert.equal((await h.render()).frozen, true);
  release(null); await Promise.all([first, second]);
  const retry = (await h.render()).finish(); assert.equal(calls.length, 2); assert.equal(calls[0], calls[1]);
  release({}); await retry;
});

test('local drafts persist to sessionStorage on every edit and cursor move (tahan refresh)', async () => {
  store.clear();
  const h = harness();
  await h.render();
  (await h.render()).selectOption('A');
  (await h.render()).navigate(1);
  const stored = JSON.parse(store.get('virtualpet-drafts:attempt'));
  assert.deepEqual(stored.answers.s, { option_codes: ['A'] });
  assert.equal(stored.cursor, 1);
});

test('remount resumes cursor and drafts from sessionStorage; confirmed finish clears, failure keeps drafts', async () => {
  store.clear();
  const h = harness();
  await h.render(); h.states[0] = complete(); (await h.render()).navigate(2);
  // Remount (simulasi refresh): kursor dan seluruh draft kembali dari storage lokal.
  const resumed = await (await harness().render());
  assert.equal(resumed.index, 2);
  assert.deepEqual(resumed.drafts, complete());
  // Gagal/ambiguous: draft tetap ada untuk dikirim ulang.
  const failing = harness(async () => null);
  await failing.render(); failing.states[0] = complete(); (await failing.render()).navigate(2);
  await (await failing.render()).finish();
  assert.ok(store.has('virtualpet-drafts:attempt'), 'drafts survive an unconfirmed finish');
  // Terkonfirmasi: draft lokal dibersihkan.
  const succeeding = harness(async () => ({}));
  await succeeding.render(); succeeding.states[0] = complete(); (await succeeding.render()).navigate(2);
  await (await succeeding.render()).finish();
  assert.equal(store.has('virtualpet-drafts:attempt'), false, 'confirmed finish clears local drafts');
});

test('active quiz has no per-question grading/confirmation and finish is not disabled for missing answers', () => {
  const modal = readFileSync(new URL('../src/components/student/gamification-quiz-modal.jsx', import.meta.url), 'utf8');
  const active = source.slice(source.indexOf('export default function'));
  assert.doesNotMatch(active + modal, /gradeVirtualpetAnswer|allConfirmed|Kirim Jawaban|Jawaban benar|Jawaban salah|function confirm/);
  // Kuis VirtualPet tidak bertimer; tombol finish hanya diblokir saat busy, bukan saat jawaban kurang.
  assert.match(active, /timed=\{false\}/);
  assert.match(active, /hasNext=\{!last\}/);
  assert.match(modal, /\{hasNext \? \([\s\S]*?<button[\s\S]*?disabled=\{busy\}/);
  // Notifikasi validasi ditangani toast internal modal (auto-dismiss), bukan callback terpisah.
  assert.match(active, /toastMessage=\{toast\}/);
  assert.match(modal, /role="status"[\s\S]*?\{visibleToast\}/);
  // Jawaban tidak pernah dikirim per-aksi: satu-satunya dispatch adalah onFinish (batch akhir).
  assert.doesNotMatch(active, /onFinish\((?!payload)/);
  assert.match(active, /saveDrafts\(session\.attempt_id/);
  assert.match(active, /clearDrafts\(session\.attempt_id\)/);
});
