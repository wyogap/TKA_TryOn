import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import * as client from '../src/lib/student/virtualpet-client.js';
import { publicState, validPayload } from '../src/lib/server/virtualpet.js';

const require = createRequire(import.meta.url);
const user = '11111111-1111-4111-8111-111111111111';
const other = '22222222-2222-4222-8222-222222222222';
const read = path => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

// ---------- Server contract (validasi tanpa DB) ----------
test('finish batch payload validation is bounded and rejects forged fields', () => {
  const answers = [{ question_id: other, answer_payload: { option_codes: ['A'] } }];
  assert.equal(validPayload('finish', { attempt_id: user, answers }), true);
  // Batas atas lama dipertahankan: 1..15 jawaban unik sah (pool 5/10/15 legacy).
  assert.equal(validPayload('finish', { attempt_id: user, answers: Array.from({ length: 15 }, (_, i) => ({ question_id: `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`, answer_payload: { option_codes: ['A'] } })) }), true);
  for (const payload of [
    { attempt_id: user, answers: [{ question_id: other, answer_payload: { option_codes: ['A'] }, correct: true }] },
    { attempt_id: user, answers: [{ question_id: 'bad', answer_payload: { option_codes: ['A'] } }] },
    { attempt_id: user, answers: [{ question_id: other, answer_payload: {} }] },
    { attempt_id: user, answers: [{ question_id: other, answer_payload: { option_codes: ['A', 'A'] } }] },
    { attempt_id: user, answers: [] },
    { attempt_id: user, answers: Array.from({ length: 16 }, (_, i) => ({ question_id: `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`, answer_payload: { option_codes: ['A'] } })) },
    { attempt_id: user, answers: [answers[0], answers[0]] },
    { attempt_id: user, score: 100 },
    { attempt_id: user, answers, userId: user },
  ]) assert.equal(validPayload('finish', payload), false, JSON.stringify(payload));
});

test('public projection strips keys from active questions and only publishes review after finalize', () => {
  const base = { pet: null, inventory: {}, settings: {}, tip: null, profile_xp: 0 };
  const data = publicState({ ...base, session: {
    attempt_id: user, scenario: 'KUIZ', subject: 'Matematika', total: 2,
    questions: [
      { id: other, type: 'PG_TUNGGAL', text: 'Soal', answer_keys: { option_codes: ['B'] }, clue: 'secret', explanation: 'secret',
        options: [{ option_code: 'A', option_text: 'Satu', is_correct: false }], user_id: user },
      { id: user, type: 'PGK_KATEGORI', text: 'Kategori', answer_keys: { category_answers: { 1: 'Benar' } },
        category_items: [{ item_number: 1, item_text: 'X', category_label: 'Benar / Salah', correct_category: 'secret' }],
        answer_payload: { category_answers: { 1: 'Benar', bad: 'secret' } }, locked: false, is_timeout: false },
    ],
  } });
  assert.equal(data.session.questions.length, 2);
  assert.equal(data.session.questions[0].answer_keys, undefined);
  assert.deepEqual(data.session.questions[0].options, [{ option_code: 'A', option_text: 'Satu' }]);
  assert.deepEqual(data.session.questions[1].answer_payload, { category_answers: { 1: 'Benar' } });
  assert.deepEqual(data.session.questions[1].category_items, [{ item_number: 1, item_text: 'X', category_label: 'Benar / Salah' }]);
  assert.doesNotMatch(JSON.stringify(data), /secret|answer_keys|is_correct|correct_category|user_id/);
  // Tanpa proyeksi (respons lama tanpa array) questions tidak boleh dibuat-buat.
  assert.equal(publicState({ ...base, session: { attempt_id: user, scenario: 'KUIZ', total: 1 } }).session.questions, undefined);
  // Review hanya terbuka lewat result beku: kunci + pembahasan boleh muncul di sana.
  const done = publicState({ ...base, attempt_id: user, scenario: 'KUIZ', correct: 1, total: 1, passed: true,
    review: [{ question: { id: other, type: 'PG_TUNGGAL', text: 'Soal', answer_keys: { option_codes: ['B'] }, explanation: 'Pembahasan', clue: 'secret', options: [{ option_code: 'A', option_text: 'Satu', is_correct: false }] },
      answer_payload: { option_codes: ['A'] }, correct: false, is_timeout: false }] });
  assert.deepEqual(done.review[0].question.answer_keys, { option_codes: ['B'] });
  assert.equal(done.review[0].question.explanation, 'Pembahasan');
  assert.equal(done.review[0].correct, false);
  assert.doesNotMatch(JSON.stringify(done.review), /secret|is_correct|clue/);
});

// ---------- Client local-draft helpers ----------
test('sessionStorage draft helpers round-trip, sanitize, and clear per attempt', () => {
  const memory = new Map();
  const storage = { getItem: key => (memory.has(key) ? memory.get(key) : null), setItem: (key, value) => memory.set(key, String(value)), removeItem: key => memory.delete(key) };
  const previous = Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage');
  Object.defineProperty(globalThis, 'sessionStorage', { configurable: true, writable: true, value: storage });
  try {
    assert.equal(client.loadDrafts('missing'), null);
    client.saveDrafts('attempt-a', { answers: { q1: { option_codes: ['A'] } }, cursor: 1 });
    assert.deepEqual(client.loadDrafts('attempt-a'), { answers: { q1: { option_codes: ['A'] } }, cursor: 1 });
    memory.set(client.draftKey('broken'), '{invalid');
    assert.equal(client.loadDrafts('broken'), null);
    memory.set(client.draftKey('partial'), JSON.stringify({ answers: { q1: 5, q2: { category_answers: { 1: 'Benar' } } }, cursor: -2 }));
    assert.deepEqual(client.loadDrafts('partial'), { answers: { q2: { category_answers: { 1: 'Benar' } } }, cursor: null });
    client.clearDrafts('attempt-a');
    assert.equal(client.loadDrafts('attempt-a'), null);
  } finally {
    if (previous) Object.defineProperty(globalThis, 'sessionStorage', previous);
    else delete globalThis.sessionStorage;
  }
});
test('mergeAnswers keeps server authority for locked slots and local priority for open slots', () => {
  const session = { questions: [
    { id: 'locked', locked: true, answer_payload: { option_codes: ['X'] } },
    { id: 'timedout', is_timeout: true, answer_payload: {} },
    { id: 'open', answer_payload: { option_codes: ['OLD'] } },
    { id: 'empty', answer_payload: {} },
  ] };
  const merged = client.mergeAnswers(session, { answers: { locked: { option_codes: ['LOCAL'] }, open: { option_codes: ['NEW'] }, empty: { option_codes: ['E'] } } });
  assert.deepEqual(merged, { locked: { option_codes: ['X'] }, open: { option_codes: ['NEW'] }, empty: { option_codes: ['E'] } });
});
test('review adapter consumes finalized server records without regrading', () => {
  const question = { id: user, type: 'PGK_MA', text: 'Frozen', options: [{ option_code: 'X', option_text: 'Satu' }, { option_code: 'Z', option_text: 'Dua' }], answer_keys: { option_codes: ['Z'] } };
  const records = client.virtualpetReviewRecords([
    { question, correct: false, answer_payload: { option_codes: ['Z'] } },
    { question: { ...question, type: 'PGK_KATEGORI', answer_keys: { category_answers: { 1: 'Benar' } }, options: [] }, correct: true, answer_payload: { category_answers: { 1: 'Benar' } } },
    { question, correct: false, is_timeout: true, answer_payload: {} },
  ]);
  assert.equal(records[0].correct, false); assert.deepEqual(records[0].selected, [1]); assert.deepEqual(records[0].question.answer_keys.options, ['Z']);
  assert.deepEqual(records[1].selected, { 1: 'Benar' }); assert.deepEqual(records[1].question.answer_keys.categories, { 1: 'Benar' });
  assert.equal(records[2].selected, null); assert.equal(records[2].correct, false);
});

// ---------- Mounted Quiz: no per-answer network, single batch finish ----------
const cache = join(process.env.LOCALAPPDATA || 'C:/Users/Yoga 7/AppData/Local', 'npm-cache', '_npx');
let jsdom;
try { jsdom = require.resolve('jsdom'); } catch {
  if (existsSync(cache)) for (const dir of readdirSync(cache)) {
    const candidate = join(cache, dir, 'node_modules/jsdom/lib/api.js');
    if (existsSync(candidate)) { jsdom = candidate; break; }
  }
}
assert.ok(jsdom, 'Existing jsdom required; no installs or live services.');
const { JSDOM } = await import(pathToFileURL(jsdom).href);
const dom = new JSDOM('<!doctype html><div id="root"></div>', { url: 'https://fixture.invalid/' });
for (const [key, value] of Object.entries({ window: dom.window, document: dom.window.document, sessionStorage: dom.window.sessionStorage, IS_REACT_ACT_ENVIRONMENT: true }))
  Object.defineProperty(globalThis, key, { configurable: true, writable: true, value });
const React = await import('react');
const { act, createElement: h } = React;
const { createRoot } = await import('react-dom/client');
const { transformSync } = require('next/dist/build/swc');
const materialContent = await import('../src/lib/material-content.mjs');
const materialMath = await import('../src/lib/admin/material-math.mjs');
const loaded = new Map();
function load(path) {
  if (loaded.has(path)) return loaded.get(path);
  const code = transformSync(readFileSync(new URL('../' + path, import.meta.url), 'utf8'), { filename: path, jsc: { parser: { syntax: 'ecmascript', jsx: true }, transform: { react: { runtime: 'automatic' } }, target: 'es2022' }, module: { type: 'commonjs' } }).code;
  const mod = { exports: {} };
  new Function('require', 'module', 'exports', code)(name => {
    if (name.endsWith('.css')) return {};
    if (name === '@/lib/student/virtualpet-client') return client;
    if (name === '@/components/learning-material') return load('src/components/learning-material.js');
    if (name === '@/lib/material-content.mjs') return materialContent;
    if (name === '@/lib/admin/material-math.mjs') return materialMath;
    if (name.includes('BossFightQuestions')) return load('src/components/student/fightboss/BossFightQuestions.jsx');
    if (name === '@/components/student/gamification-quiz-modal') return load('src/components/student/gamification-quiz-modal.jsx');
    if (name === '@/lib/use-back-navigation-lock') return { useBackNavigationLock: () => {} };
    if (name === '@/lib/student/bossfight-client') return { categoryOptions: items => items[0].category_label.split('/').map(s => s.trim()) };
    if (name === 'framer-motion') return { motion: new Proxy({}, { get: (_target, key) => key }) };
    if (name.startsWith('@/') || name.startsWith('./')) return {};
    return require(name);
  }, mod, mod.exports);
  loaded.set(path, mod.exports); return mod.exports;
}
const VirtualpetQuiz = load('src/components/student/virtualpet/VirtualpetQuiz.jsx').default;
const pause = ms => new Promise(done => setTimeout(done, ms));
const click = async element => act(async () => { element.click(); await pause(5); });
const finishBtn = () => [...document.querySelectorAll('button')].find(b => /Selesaikan kuis|Kirim ulang/.test(b.textContent));
const pg = id => ({ id, type: 'PG_TUNGGAL', text: `Soal ${id}`, subject: 'Matematika', options: [{ option_code: 'A', option_text: 'Satu' }, { option_code: 'B', option_text: 'Dua' }], category_items: [] });
const localSession = (overrides = {}) => ({
  attempt_id: 'attempt-local', scenario: 'KUIZ', subject: 'Matematika', total: 3,
  questions: [pg('q1'), pg('q2'), pg('q3')],
  ...overrides,
});
const DRAFT = 'virtualpet-drafts:attempt-local';

test('mounted local mode: answers and navigation never hit the network; finish sends one batch with every answer', async () => {
  dom.window.sessionStorage.clear();
  const root = createRoot(document.getElementById('root'));
  const calls = [];
  let finishResult = null;
  const notices = [];
  try {
    await act(async () => { root.render(h(VirtualpetQuiz, { session: localSession(), busy: false, error: '', onFinish: async payload => { calls.push(payload); return finishResult; }, onNotify: message => notices.push(message) })); await pause(5); });
    assert.equal(document.querySelector('#vp-question-title .material-content').textContent, 'Soal q1');
    assert.deepEqual([...document.querySelectorAll('[aria-pressed] .material-content')].map(node => node.textContent), ['Satu', 'Dua']);
    await click(document.querySelector('[aria-pressed]'));
    assert.deepEqual(calls, [], 'answering must not dispatch any server action');
    await click(document.querySelector('[aria-label="Lanjut"]'));
    assert.deepEqual(calls, [], 'navigation must stay client-side');
    assert.match(document.body.textContent, /Soal 2\/3/);
    assert.match(document.body.textContent, /Soal q2/);
    const stored = JSON.parse(dom.window.sessionStorage.getItem(DRAFT));
    assert.deepEqual(stored.answers.q1, { option_codes: ['A'] });
    assert.equal(stored.cursor, 1);
    // Lanjut ke soal 3 lalu finish tanpa melengkapi: ditahan lokal dengan toast modal, tanpa request.
    await click(document.querySelectorAll('[aria-pressed]')[1]); // q2 = B
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await click(finishBtn());
    assert.deepEqual(calls, []);
    assert.match(document.body.textContent, /Lengkapi jawaban soal 3/);
    assert.match(document.body.textContent, /Soal 3\/3/);
    await click(document.querySelector('[aria-pressed]')); // q3 = A
    await click(finishBtn());
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0], {
      attempt_id: 'attempt-local',
      answers: [
        { question_id: 'q1', answer_payload: { option_codes: ['A'] } },
        { question_id: 'q2', answer_payload: { option_codes: ['B'] } },
        { question_id: 'q3', answer_payload: { option_codes: ['A'] } },
      ],
    });
    // Server belum mengonfirmasi (null): draft lokal tetap untuk kirim ulang.
    assert.ok(dom.window.sessionStorage.getItem(DRAFT), 'drafts persist until server confirmation');
    assert.match(document.body.textContent, /Kirim ulang/);
    finishResult = { passed: true };
    await click(finishBtn());
    assert.equal(calls.length, 2);
    assert.deepEqual(calls[1], calls[0], 'retry reuses the identical frozen batch');
    assert.equal(dom.window.sessionStorage.getItem(DRAFT), null, 'confirmed finish clears local drafts');
  } finally { await act(async () => root.unmount()); }
});

test('mounted local mode resumes cursor and drafts after refresh; locked server slots keep authority', async () => {
  const root = createRoot(document.getElementById('root'));
  const calls = [];
  try {
    // Sesi refresh: kursor dan draft kembali dari storage ter-scoped attempt.
    dom.window.sessionStorage.setItem(DRAFT, JSON.stringify({ answers: { q1: { option_codes: ['B'] }, q2: { option_codes: ['A'] } }, cursor: 2 }));
    await act(async () => { root.render(h(VirtualpetQuiz, { key: 'resume', session: localSession(), busy: false, error: '', onFinish: async payload => { calls.push(payload); return null; }, onNotify: () => {} })); await pause(5); });
    assert.match(document.body.textContent, /Soal 3\/3/, 'cursor resumes from storage');
    await click(document.querySelector('[aria-label="Sebelum"]'));
    await click(document.querySelector('[aria-label="Sebelum"]'));
    assert.match(document.body.textContent, /Soal 1\/3/);
    assert.equal(document.querySelectorAll('[aria-pressed]')[1].getAttribute('aria-pressed'), 'true', 'stored draft restored after navigation');
    // Slot terkunci server (future-proof): draft lokal lama tidak menimpa record server.
    dom.window.sessionStorage.setItem(DRAFT, JSON.stringify({ answers: { q1: { option_codes: ['B'] } }, cursor: 0 }));
    await act(async () => { root.unmount(); });
    const locked = createRoot(document.getElementById('root'));
    const session = localSession({ questions: [{ ...pg('q1'), locked: true, answer_payload: { option_codes: ['A'] } }, pg('q2'), pg('q3')] });
    await act(async () => { locked.render(h(VirtualpetQuiz, { key: 'locked', session, busy: false, error: '', onFinish: async payload => { calls.push(payload); return null; }, onNotify: () => {} })); await pause(5); });
    assert.equal(document.querySelectorAll('[aria-pressed]')[0].getAttribute('aria-pressed'), 'true', 'server locked answer wins over stale local draft');
    await act(async () => { locked.unmount(); });
  } finally { dom.window.sessionStorage.clear(); }
});
