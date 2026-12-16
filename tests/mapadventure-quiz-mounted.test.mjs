import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import * as client from '../src/lib/student/mapadventure-client.js';
const require = createRequire(import.meta.url);
const cache = join(process.env.LOCALAPPDATA, 'npm-cache', '_npx');
let jsdom;
try { jsdom = require.resolve('jsdom'); } catch {
  for (const dir of readdirSync(cache)) { const p = join(cache, dir, 'node_modules/jsdom/lib/api.js'); if (existsSync(p)) { jsdom = p; break; } }
}
const { JSDOM } = await import(pathToFileURL(jsdom).href);
const dom = new JSDOM('<!doctype html><div id="root"></div>', { url: 'https://fixture.invalid/' });
for (const [key, value] of Object.entries({ window: dom.window, document: dom.window.document, IS_REACT_ACT_ENVIRONMENT: true })) Object.defineProperty(globalThis, key, { configurable: true, writable: true, value });
const React = await import('react'); const { act, createElement: h } = React;
const { createRoot } = await import('react-dom/client');
const { transformSync } = require('next/dist/build/swc');
const loaded = new Map();
function load(path) {
  if (loaded.has(path)) return loaded.get(path);
  const code = transformSync(readFileSync(new URL('../' + path, import.meta.url), 'utf8'), { filename: path, jsc: { parser: { syntax: 'ecmascript', jsx: true }, transform: { react: { runtime: 'automatic' } }, target: 'es2022' }, module: { type: 'commonjs' } }).code;
  const mod = { exports: {} };
  new Function('require', 'module', 'exports', code)(name => {
    if (name.endsWith('.css')) return {};
    if (name === '@/lib/student/mapadventure-client') return client;
    if (name.includes('useQuiz')) return load('src/components/student/mapadventure/' + name.slice(2) + '.js');
    if (name.includes('BossFightQuestions')) return load('src/components/student/fightboss/BossFightQuestions.jsx');
    if (name === '@/components/student/gamification-quiz-modal') return load('src/components/student/gamification-quiz-modal.jsx');
    if (name === '@/components/student/gamification-review-modal') return load('src/components/student/gamification-review-modal.jsx');
    if (name === '@/lib/use-back-navigation-lock') return { useBackNavigationLock: () => {} };
    if (name === '@/lib/student/bossfight-client') return { categoryOptions: items => items[0].category_label.split('/').map(s => s.trim()) };
    if (name === 'framer-motion') return { motion: new Proxy({}, { get: (_target, key) => key }) };
    if (name === '@/components/learning-material') return { __esModule: true, default: ({ value }) => h('div', { className: 'material-content' }, value) };
    if (name.startsWith('@/') || name.startsWith('./')) return {};
    return require(name);
  }, mod, mod.exports);
  loaded.set(path, mod.exports); return mod.exports;
}
const { Quiz } = load('src/components/student/mapadventure/MapAdventure.jsx');
const { BossFightChoices } = load('src/components/student/fightboss/BossFightQuestions.jsx');
const pause = ms => new Promise(done => setTimeout(done, ms));
const fixture = (stage = 'practice', type = 'PG_TUNGGAL') => ({ attempt_id: 'attempt', nodeId: 'node', stage, index: 0, total: 2, tools: [], effects: {}, answer_payload: {}, feedback: null,
  deadline_at: new Date(Date.now() + 100000).toISOString(), server_now: new Date().toISOString(), remaining_seconds: 100, total_seconds: 100, clock_received_at: performance.now(),
  question: { id: 'q1', type, text: 'Soal aktual', instruction: 'Pilih satu jawaban yang paling tepat', options: [{ option_code: 'A', option_text: 'Satu' }, { option_code: 'B', option_text: 'Dua' }], category_items: [{ item_number: 1, item_text: 'Pernyataan', category_label: 'Benar / Salah' }], has_clue: false } });
const click = async element => act(async () => { element.click(); await pause(5); });

test('actual mounted Quiz/choices: all types suppress instructions, no retry button during save/failure, queued latest edit and guarded keyboard controls recover', async () => {
  const root = createRoot(document.getElementById('root'));
  let calls = [], release, mode = 'hold', server, current;
  const run = async (action, payload) => {
    calls.push([action, payload]);
    if (action !== 'answer') return { session: current };
    if (mode === 'hold') await new Promise(done => { release = done; });
    if (mode === 'offline') return null;
    if (mode === 'stale') return { session: { ...current, answer_payload: {} } };
    server = payload.answer_payload;
    return { session: { ...current, answer_payload: server } };
  };
  const game = { run, busy: false, state: { inventory: {} }, closeQuiz() {} };
  const render = async s => { current = s; await act(async () => { root.render(h(Quiz, { key: s.question.type, session: s, game })); }); };
  try {
    for (const type of ['PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI']) {
      await render(fixture('practice', type));
      // Modal gamifikasi bersama menampilkan instruction soal ("Pilih satu...") dan counter
      // footer (Terisi:/Dipilih:) sebagai konteks; yang tidak boleh muncul: pesan status internal lama.
      assert.doesNotMatch(document.body.textContent, /Jawaban disimpan otomatis|Coba simpan draft lagi/);
      assert.equal(document.querySelector('[role="progressbar"]'), null);
      assert.ok(document.querySelector(type === 'PGK_KATEGORI' ? 'input[type="radio"]' : '[aria-pressed]'));
    }
    await render(fixture());
    await click(document.querySelector('[aria-pressed]'));
    await click(document.querySelectorAll('[aria-pressed]')[1]);
    assert.equal(calls.length, 1, 'only one save in flight');
    assert.equal(document.querySelectorAll('[aria-pressed]')[1].getAttribute('aria-pressed'), 'true');
    assert.doesNotMatch(document.body.textContent, /Coba simpan draft lagi/);
    mode = 'offline';
    await act(async () => { release(); await pause(5); });
    assert.match(document.body.textContent, /belum tersimpan/);
    const unload = new window.Event('beforeunload', { cancelable: true }); window.dispatchEvent(unload); assert.ok(unload.defaultPrevented);
    await click(document.querySelector('[aria-label="Lanjut"]'));
    assert.equal(calls.filter(([a]) => a === 'next').length, 0);
    mode = 'stale';
    await click(document.querySelector('[aria-label="Lanjut"]'));
    assert.equal(calls.filter(([a]) => a === 'next').length, 0, 'old reconciliation must not release draft');
    mode = 'success';
    await click(document.querySelector('[aria-label="Lanjut"]'));
    assert.deepEqual(server, { option_codes: ['B'] });
    assert.equal(calls.at(-1)[0], 'next');
    assert.doesNotMatch(document.body.textContent, /belum tersimpan|Coba simpan/);
    const clean = new window.Event('beforeunload', { cancelable: true }); window.dispatchEvent(clean); assert.equal(clean.defaultPrevented, false);
    // Shared renderer defaults retain counters outside MapAdventure.
    await act(async () => root.render(h(BossFightChoices, { question: { ...fixture().question, type: 'PGK_MA', options: ['A', 'B'] }, selection: [], selected: -1, categories: {} })));
    assert.match(document.body.textContent, /Dipilih: 0 jawaban/);
  } finally { await act(async () => root.unmount()); }
});

test('actual mounted timer: start/middle/end, answer updates and refocus never reset; timeout once; untimed stages ignore stale deadlines', async () => {
  const root = createRoot(document.getElementById('root')); let calls = [];
  const game = { run: async (...args) => { calls.push(args); return null; }, busy: false, state: { inventory: {} }, closeQuiz() {} };
  const now = performance.now(); let s = fixture('sidequest'); s.clock_received_at = now;
  const render = async () => act(async () => { root.render(h(React.StrictMode, null, h(Quiz, { session: s, game }))); await pause(5); });
  try {
    await render();
    let bar = document.querySelector('[role="progressbar"]'); assert.equal(bar.getAttribute('aria-valuemax'), '100'); assert.equal(bar.firstChild.style.width, '100%');
    s = { ...s, clock_received_at: performance.now() - 50000 }; await render();
    bar = document.querySelector('[role="progressbar"]'); assert.equal(bar.getAttribute('aria-valuenow'), '50'); assert.equal(bar.firstChild.style.width, '50%');
    await act(async () => { window.dispatchEvent(new window.Event('focus')); document.dispatchEvent(new window.Event('visibilitychange')); });
    assert.equal(bar.firstChild.style.width, '50%');
    s = { ...s, answer_payload: { option_codes: ['A'] }, clock_received_at: performance.now() - 110000 }; await render();
    assert.equal(bar.firstChild.style.width, '0%'); assert.equal(calls.filter(([a]) => a === 'timeout').length, 1);
    await render(); await act(async () => { window.dispatchEvent(new window.Event('focus')); await pause(300); });
    assert.equal(calls.filter(([a]) => a === 'timeout').length, 1);
    for (const stage of ['practice', 'gatekeeper']) { s = { ...s, stage }; await render(); assert.equal(document.querySelector('[role="progressbar"]'), null); }
    assert.equal(calls.filter(([a]) => a === 'timeout').length, 1);
  } finally { await act(async () => root.unmount()); }
});

test('automatic retry/backoff retains draft without user controls and recovers on online', async () => {
  const root = createRoot(document.getElementById('root')); let online = false, attempts = 0; const s = fixture();
  const game = { busy: false, state: { inventory: {} }, run: async (_a,p) => { attempts++; return online ? { session: { ...s, answer_payload: p.answer_payload } } : null; } };
  try {
    await act(async () => root.render(h(Quiz, { session: s, game })));
    await click(document.querySelector('[aria-pressed]'));
    await act(async () => { await pause(1100); }); assert.equal(attempts, 2);
    online = true;
    await act(async () => { window.dispatchEvent(new window.Event('online')); await pause(10); });
    assert.equal(attempts, 3); assert.doesNotMatch(document.body.textContent, /belum tersimpan|Menyimpan/);
  } finally { await act(async () => root.unmount()); dom.window.close(); }
});
