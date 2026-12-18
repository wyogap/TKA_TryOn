import { readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import * as client from '../src/lib/student/mapadventure-client.js';
import { createMapadventureActions, publicState, validPayload } from '../src/lib/server/mapadventure.js';

const require = createRequire(import.meta.url);
const user = '11111111-1111-4111-8111-111111111111';
const other = '22222222-2222-4222-8222-222222222222';
const read = path => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

// ---------- Server contract (validasi tanpa DB) ----------
test('submit batch payload validation is bounded and rejects forged fields', () => {
  assert.equal(validPayload('submit', { attempt_id: user, answers: [{ question_id: other, answer_payload: { option_codes: ['A'] } }] }), true);
  assert.equal(validPayload('submit', { attempt_id: user, answers: [{ question_id: other, answer_payload: { category_answers: { 1: 'Benar' } } }], timeouts: [other] }), true);
  assert.equal(validPayload('submit', { attempt_id: user }), true);
  // Pemakaian tool lokal ikut kontrak submit: whitelist ketat tanpa field tambahan.
  assert.equal(validPayload('submit', { attempt_id: user, tools: [{ question_id: other, tool: 'fiftyfifty' }, { question_id: other, tool: 'clue' }] }), true);
  for (const payload of [
    { attempt_id: user, answers: [{ question_id: other, answer_payload: { option_codes: ['A'] }, correct: true }] },
    { attempt_id: user, answers: [{ question_id: 'bad', answer_payload: { option_codes: ['A'] } }] },
    { attempt_id: user, answers: [{ question_id: other, answer_payload: {} }] },
    { attempt_id: user, answers: [{ question_id: other, answer_payload: { option_codes: ['A', 'A'] } }] },
    { attempt_id: user, answers: { 0: { question_id: other, answer_payload: { option_codes: ['A'] } } } },
    { attempt_id: user, answers: Array.from({ length: 11 }, () => ({ question_id: other, answer_payload: { option_codes: ['A'] } })) },
    { attempt_id: user, timeouts: ['bad'] },
    { attempt_id: user, score: 100 },
    { attempt_id: user, answers: [{ question_id: other, answer_payload: { option_codes: ['A'] } }], userId: user },
    { attempt_id: user, tools: [{ question_id: other, tool: 'secondchance' }] },
    { attempt_id: user, tools: [{ question_id: other, tool: 'clue', count: 5 }] },
    { attempt_id: user, tools: [{ question_id: 'bad', tool: 'clue' }] },
    { attempt_id: user, tools: 'clue' },
    { attempt_id: user, tools: Array.from({ length: 11 }, () => ({ question_id: other, tool: 'clue' })) },
  ]) assert.equal(validPayload('submit', payload), false, JSON.stringify(payload));
});

test('public projection whitelists frozen questions with answer_keys, clue, explanation and strips audit fields', () => {
  const base = { settings: {}, islands: [], nodes: [], status: {}, wallet: {}, inventory: {}, sessions: [] };
  const data = publicState({ ...base, session: {
    attempt_id: user, nodeId: other, stage: 'practice', index: 0, total: 2, answered: 1,
    question: { id: other }, feedback: null, tools: [], effects: {},
    questions: [
      { id: other, type: 'PG_TUNGGAL', text: 'Soal', answer_keys: { option_codes: ['B'] }, clue: 'clue-text', explanation: 'expl-text',
        options: [{ option_code: 'A', option_text: 'Satu', is_correct: true }], user_id: user,
        answer_payload: { option_codes: ['A'] }, locked: false, is_timeout: false, effects: { eliminated: ['C'], first_answer: 'secret' } },
      { id: user, type: 'PGK_KATEGORI', text: 'Kategori', category_items: [{ item_number: 1, item_text: 'X', category_label: 'Benar / Salah', correct_category: 'secret' }],
        answer_payload: { category_answers: { 1: 'Benar', bad: 'secret' } }, locked: true, is_timeout: true, total_seconds: 120, deadline_at: '2026-01-01T00:00:00Z' },
    ],
  } });
  assert.equal(data.session.questions.length, 2);
  assert.deepEqual(data.session.questions[0].answer_keys, { option_codes: ['B'] });
  assert.equal(data.session.questions[0].clue, 'clue-text');
  assert.equal(data.session.questions[0].explanation, 'expl-text');
  assert.deepEqual(data.session.questions[0].answer_payload, { option_codes: ['A'] });
  assert.deepEqual(data.session.questions[0].effects, { eliminated: ['C'] });
  assert.equal(data.session.questions[0].locked, false);
  assert.equal(data.session.questions[1].is_timeout, true);
  assert.equal(data.session.questions[1].total_seconds, 120);
  assert.equal(data.session.questions[1].deadline_at, '2026-01-01T00:00:00Z');
  assert.deepEqual(data.session.questions[1].category_items, [{ item_number: 1, item_text: 'X', category_label: 'Benar / Salah' }]);
  assert.doesNotMatch(JSON.stringify(data), /secret|is_correct|correct_category|user_id|first_answer/);
  // Proyeksi tool_effect read-only (use_tool lokal): aman untuk klien, tanpa field asing.
  const toolState = publicState({ ...base, session: null, tool_effect: { tool: 'fiftyfifty', question_id: other, eliminated: ['C', 'D'], clue: 'x', frozen: true, answer_keys: ['secret'] } });
  assert.deepEqual(toolState.tool_effect, { tool: 'fiftyfifty', question_id: other, clue: 'x', frozen: true, eliminated: ['C', 'D'] });
  assert.doesNotMatch(JSON.stringify(toolState), /secret/);
  // Tanpa proyeksi (server lama) questions tidak boleh dibuat-buat.
  assert.equal(publicState({ ...base, session: { attempt_id: user, question: { id: other }, tools: [], effects: {} } }).session.questions, undefined);
});

function actionFixture(options = {}) {
  const calls = [];
  const getUser = async () => ({ user: { id: user }, supabase: { rpc: async (name, args) => {
    calls.push([name, args]);
    return options.rpc ? options.rpc(args) : { data: { session: null } };
  } } });
  const cookies = async () => ({ get: () => ({ value: 'private-token' }) });
  return { calls, ...createMapadventureActions({ getUser, cookies }) };
}
test('submitNode bootstraps the target attempt once then sends one batch submit RPC with tool usage', async () => {
  const session = { attempt_id: other, nodeId: user, stage: 'practice', index: 2, total: 3, answered: 0, question: { id: other }, tools: [], effects: {} };
  const f = actionFixture({ rpc: async args => ({ data: { settings: {}, islands: [], nodes: [], status: {}, wallet: {}, inventory: {}, sessions: [],
    session: args.p_action === 'bootstrap' ? session : null,
    ...(args.p_action === 'submit' ? { result: { attempt_id: other, nodeId: user, passed: true, correct: 3, total: 3, score: 100, stars: 3, tools: [], review: [] } } : {}) } }) });
  const answers = [{ question_id: other, answer_payload: { option_codes: ['A'] } }];
  const tools = [{ question_id: other, tool: 'fiftyfifty' }];
  const result = await f.submitNode(user, user, other, answers, [other], tools);
  assert.equal(result.ok, true);
  assert.equal(result.data.result.attempt_id, other);
  assert.deepEqual(f.calls.map(([, args]) => args.p_action), ['bootstrap', 'submit']);
  assert.deepEqual(f.calls[1][1], { p_action: 'submit', p_payload: { attempt_id: other, answers, timeouts: [other], tools } });
});
test('submitNode rejects malformed tool usage before any RPC reaches the server', async () => {
  const f = actionFixture();
  assert.equal((await f.submitNode(user, user, other, [], [], [{ question_id: other, tool: 'secondchance' }])).ok, false);
  assert.equal((await f.submitNode(user, user, other, [], [], [{ question_id: other, tool: 'clue', score: 100 }])).ok, false);
  assert.equal(f.calls.length, 0);
});
test('submitNode refuses mismatched node/attempt, unknown batches, and foreign accounts before any submit RPC', async () => {
  const session = { attempt_id: other, nodeId: other, stage: 'practice', total: 3, answered: 3, question: null, tools: [], effects: {} };
  const f = actionFixture({ rpc: async () => ({ data: { settings: {}, islands: [], nodes: [], status: {}, wallet: {}, inventory: {}, sessions: [], session } }) });
  assert.equal((await f.submitNode(user, user, other, [], [])).ok, false);
  assert.deepEqual(f.calls.map(([, args]) => args.p_action), ['bootstrap']);
  const empty = actionFixture();
  assert.equal((await empty.submitNode(other, user, other, [], [])).code, 'ACCOUNT_CHANGED');
  assert.equal((await empty.submitNode(user, user, 'bad', [], [])).ok, false);
  assert.equal((await empty.submitNode(user, user, other, [{ question_id: 'bad', answer_payload: { option_codes: ['A'] } }], [])).ok, false);
  assert.equal(empty.calls.length, 0);
});
test('legacy un-migrated server maps Invalid action to actionable manual-migration copy', async () => {
  const f = actionFixture({ rpc: async () => ({ error: { message: 'Invalid action', code: 'P0001' } }) });
  const result = await f.submitNode(user, user, other, [], []);
  assert.equal(result.ok, false);
  assert.match(result.error, /migrasi manual/i);
});

// ---------- Client local-draft helpers ----------
test('sessionStorage draft helpers round-trip, sanitize tool usage/effects, and clear per attempt', () => {
  const memory = new Map();
  const storage = { getItem: key => (memory.has(key) ? memory.get(key) : null), setItem: (key, value) => memory.set(key, String(value)), removeItem: key => memory.delete(key) };
  const previous = Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage');
  Object.defineProperty(globalThis, 'sessionStorage', { configurable: true, writable: true, value: storage });
  try {
    assert.equal(client.loadDrafts('missing'), null);
    client.saveDrafts('attempt-a', { answers: { q1: { option_codes: ['A'] } }, timeouts: ['q2'], started: { q1: 1 }, elapsed: {}, cursor: 1,
      tools: [{ question_id: 'q1', tool: 'fiftyfifty' }], effects: { q1: { eliminated: ['C'], answer_keys: ['secret'] } } });
    assert.deepEqual(client.loadDrafts('attempt-a'), { answers: { q1: { option_codes: ['A'] } }, timeouts: ['q2'], started: { q1: 1 }, elapsed: {}, cursor: 1,
      tools: [{ question_id: 'q1', tool: 'fiftyfifty' }], effects: { q1: { eliminated: ['C'] } } });
    memory.set(client.draftKey('broken'), '{invalid');
    assert.equal(client.loadDrafts('broken'), null);
    memory.set(client.draftKey('partial'), JSON.stringify({ answers: { q1: 5 }, timeouts: ['ok', 7, 'x'], started: { q1: 'soon' }, cursor: -2,
      tools: [{ question_id: 'q1', tool: 'secondchance' }, { tool: 'clue' }, 'x'], effects: { q1: { eliminated: 'C' }, q2: null, q3: { frozen: true, clue: 'ok', evil: 1 } } }));
    assert.deepEqual(client.loadDrafts('partial'), { answers: {}, timeouts: ['ok', 'x'], started: {}, elapsed: {}, cursor: null,
      tools: [], effects: { q3: { frozen: true, clue: 'ok' } } });
    // Sanitizers berdiri sendiri (dipakai juga hook saat resume).
    assert.deepEqual(client.sanitizeToolUsage([{ question_id: 'q1', tool: 'clue' }, { question_id: 5, tool: 'clue' }]), [{ question_id: 'q1', tool: 'clue' }]);
    assert.deepEqual(client.sanitizeToolEffects({ q1: { eliminated: ['A', 7] } }), { q1: { eliminated: ['A'] } });
    client.clearDrafts('attempt-a');
    assert.equal(client.loadDrafts('attempt-a'), null);
  } finally {
    if (previous) Object.defineProperty(globalThis, 'sessionStorage', previous);
    else delete globalThis.sessionStorage;
  }
});
test('buildAnswer skips PGK_KATEGORI statements eliminated by 50:50 (server counts them correct)', () => {
  const kategori = { type: 'PGK_KATEGORI', category_items: [
    { item_number: 1, category_label: 'Benar / Salah' }, { item_number: 2, category_label: 'Benar / Salah' }, { item_number: 3, category_label: 'Benar / Salah' }] };
  // Tanpa efek: semua pernyataan wajib terisi (perilaku lama tetap).
  assert.throws(() => client.buildAnswer(kategori, { category_answers: { 1: 'Benar', 2: 'Salah' } }), /Lengkapi/);
  // Pernyataan "3" tereliminasi: tidak wajib diisi dan tidak dikirim sebagai jawaban.
  assert.deepEqual(client.buildAnswer(kategori, { category_answers: { 1: 'Benar', 2: 'Salah' } }, { eliminated: ['3'] }),
    { category_answers: { 1: 'Benar', 2: 'Salah' } });
  assert.equal(client.eliminatedStatements(kategori, { eliminated: ['3'] }).length, 1);
  assert.deepEqual(client.eliminatedStatements({ type: 'PG_TUNGGAL' }, { eliminated: ['A'] }), []);
});
test('computeLocalToolEffect fiftyfifty: PG_TUNGGAL (50% total opsi), PGK_MA (max 50% / semua salah jika <50%), dan PGK_KATEGORI (50% pernyataan)', () => {
  const opts4 = ['A', 'B', 'C', 'D'].map(option_code => ({ option_code, option_text: option_code }));
  const pg4 = { type: 'PG_TUNGGAL', options: opts4, answer_keys: { option_codes: ['B'] } };
  assert.deepEqual(client.computeLocalToolEffect('fiftyfifty', pg4, 'practice'), { eliminated: ['A', 'C'] });

  const opts5 = ['A', 'B', 'C', 'D', 'E'].map(option_code => ({ option_code, option_text: option_code }));
  const pg5 = { type: 'PG_TUNGGAL', options: opts5, answer_keys: { option_codes: ['B'] } };
  assert.deepEqual(client.computeLocalToolEffect('fiftyfifty', pg5, 'practice'), { eliminated: ['A', 'C'] });

  const ma1Wrong = { type: 'PGK_MA', options: opts4, answer_keys: { option_codes: ['A', 'B', 'C'] } };
  assert.deepEqual(client.computeLocalToolEffect('fiftyfifty', ma1Wrong, 'practice'), { eliminated: ['D'] });

  const ma3Wrong = { type: 'PGK_MA', options: opts4, answer_keys: { option_codes: ['B'] } };
  assert.deepEqual(client.computeLocalToolEffect('fiftyfifty', ma3Wrong, 'practice'), { eliminated: ['A', 'C'] });

  const kat4 = {
    type: 'PGK_KATEGORI',
    category_items: [{ item_number: 1 }, { item_number: 2 }, { item_number: 3 }, { item_number: 4 }],
  };
  assert.deepEqual(client.computeLocalToolEffect('fiftyfifty', kat4, 'practice'), { eliminated: ['1', '2'] });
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
test('uncertain submit reconciles once without replaying the batch', async () => {
  let down = true;
  const calls = [];
  const request = client.createMapadventureClient({
    getSession: async () => ({ data: { session: { access_token: 'token', user: { id: user } } } }),
    fetcher: async () => ({ ok: true, json: async () => ({ userId: user }) }),
    actions: new Proxy({}, { get: (_, name) => async payload => {
      calls.push([name, payload]);
      if (name === 'submit' && down) throw Error('network');
      return { ok: true, userId: user, data: { session: null, result: { attempt_id: other } } };
    } }),
  });
  const payload = { attempt_id: other, nodeId: user, answers: [{ question_id: other, answer_payload: { option_codes: ['A'] } }] };
  const result = await request('submit', payload);
  assert.match(result.notice, /dimuat ulang|terputus/);
  assert.equal(calls.filter(([name]) => name === 'submit').length, 1);
  assert.deepEqual(calls.filter(([name]) => name === 'bootstrap').map(([, p]) => p), [{ attempt_id: other }]);
});
test('useMapAdventure wires the batch submit server action (with tool usage) without token arguments', () => {
  const hook = read('src/components/student/mapadventure/useMapAdventure.js');
  const actions = read('src/app/actions/mapadventure.js');
  assert.match(hook, /submit: \(p, userId\) => mapadventure_submit_node\(userId, p\.nodeId, p\.answers, p\.timeouts, p\.tools, p\.attempt_id\)/);
  assert.match(actions, /export async function mapadventure_submit_node\(userId, nodeId, answers, timeouts, tools, attemptId\)/);
  assert.match(actions, /service\.submitNode\(userId, nodeId, attemptId, answers, timeouts, tools\)/);
  assert.doesNotMatch(actions, /accessToken|service_role/);
});
test('tool consumption is client-local: no per-use RPC debit, one batch submit, and crash restores stock', () => {
  const persistence = read('src/components/student/mapadventure/useQuizPersistence.js');
  const ui = read('src/components/student/mapadventure/MapAdventure.jsx');
  // Mode lokal memakai applyTool (proyeksi read-only) alih-alih RPC debit per pemakaian.
  assert.match(persistence, /async function consumeTool\(toolId, questionId\)/);
  assert.match(ui, /persistence\.local\s*\?\s*void persistence\.applyTool\(tool\.id, q\.id\)/);
  // Pemakaian tool ikut payload submit (satu-satunya titik persistensi stok).
  assert.match(persistence, /\.\.\.\(toolList\.length \? \{ tools: toolList \} : \{\}\)/);
  // Draft lokal (sessionStorage) adalah satu-satunya catatan pemakaian selama sesi.
  assert.match(persistence, /persist\(\{ tools: nextTools, effects: nextEffects \}\)/);
  assert.match(persistence, /clearDrafts\(current\.attempt_id\)/);
  // Stok efektif = stok server - pemakaian lokal (belum dikurangi di server).
  assert.match(persistence, /Math\.max\(0, \(Number\(inventory\[key\]\) \|\| 0\) - toolUses\.filter/);
});
test('untimed nodes never time out or lock: clock, draft, and submit guards stay sidequest-only', () => {
  const clock = read('src/components/student/mapadventure/useQuizClock.js');
  const persistence = read('src/components/student/mapadventure/useQuizPersistence.js');
  assert.match(clock, /if \(!timed \|\| session\.stage !== "sidequest" \|\| seconds !== 0/);
  assert.match(persistence, /if \(!local \|\| !timedStage \|\| !questionId\) return;/);
  assert.match(persistence, /const slotLocked = local && timedStage/);
  assert.match(persistence, /const slotDeadline = local && timedStage/);
  // Draft timeout lama dari node tanpa timer dibuang saat resume.
  assert.match(persistence, /if \(!timedStage\) return current\.length \? \[\] : current;/);
});

test('actual node inventory and SQL session constraint exhaustively identify the only timed stage', () => {
  assert.deepEqual(client.STAGES.map(stage => stage.id), ['material', 'practice', 'sidequest', 'mysterychest', 'gatekeeper']);
  const sql = readConsolidatedSql();
  assert.match(sql, /CHECK\(stage IN\('practice','sidequest','gatekeeper'\)\)/);
  assert.match(sql, /IF s\.stage<>'sidequest' THEN/);
  for (const stage of client.STAGES.map(item => item.id)) {
    const session = { stage, deadline_at: new Date(Date.now() + 60000).toISOString(), remaining_seconds: 60 };
    assert.equal(client.questionSecondsLeft(session) !== null, stage === 'sidequest', stage);
  }
});

// ---------- Mounted Quiz: no per-answer network, single batch submit ----------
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
    if (name === '@/lib/student/competency-session') return { markRefreshCache: () => {}, markCacheLoaded: () => {}, shouldSkipWeakCompetencyLoad: () => false, saveSubjectOverallScore: () => {}, getSubjectOverallScore: () => null };
    if (name === '@/lib/student/bossfight-client') return { categoryOptions: items => items[0].category_label.split('/').map(s => s.trim()) };
    if (name === 'framer-motion') return { motion: new Proxy({}, { get: (_target, key) => key }) };
    if (name === '@/components/learning-material') return { __esModule: true, default: ({ value }) => h('div', { className: 'material-content' }, value) };
    if (name.startsWith('@/') || name.startsWith('./')) return {};
    return require(name);
  }, mod, mod.exports);
  loaded.set(path, mod.exports); return mod.exports;
}
const { Quiz } = load('src/components/student/mapadventure/MapAdventure.jsx');
const pause = ms => new Promise(done => setTimeout(done, ms));
const click = async element => act(async () => { element.click(); await pause(5); });
const pg = id => ({ id, type: 'PG_TUNGGAL', text: `Soal ${id}`, has_clue: false, options: [{ option_code: 'A', option_text: 'Satu' }, { option_code: 'B', option_text: 'Dua' }], category_items: [] });
const localSession = (overrides = {}) => ({
  attempt_id: 'attempt-local', nodeId: 'node-local', stage: 'practice', index: 0, total: 3, answered: 0,
  tools: [], effects: {}, feedback: null, answer_payload: {},
  questions: [pg('q1'), pg('q2'), pg('q3')],
  ...overrides,
});

for (const type of ['PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI']) test(`sidequest/${type}: displayed-slot pause/resume, unopened timer and terminal timeout completion`, async () => {
  dom.window.sessionStorage.clear();
  let root = createRoot(document.getElementById('root'));
  const calls = [];
  const questions = [
    { ...pg('q1'), type, category_items: type === 'PGK_KATEGORI' ? [{ item_number: 1, item_text: 'Pernyataan', category_label: 'Benar / Salah' }] : [], total_seconds: 1.8 },
    { ...pg('q2'), total_seconds: 1.8 },
    { ...pg('q3'), total_seconds: 1.8 },
  ];
  const session = localSession({ stage: 'sidequest', questions });
  const game = { busy: false, state: { inventory: {} }, closeQuiz() {}, run: async (...args) => { calls.push(args); return { result: { attempt_id: session.attempt_id } }; } };
  const render = async () => act(async () => { root.render(h(React.StrictMode, null, h(Quiz, { session, game }))); await pause(5); });
  const stored = () => JSON.parse(dom.window.sessionStorage.getItem('mapadventure-drafts:attempt-local'));
  try {
    await render();
    await act(async () => { await pause(350); });
    await click(document.querySelector('[aria-label="Lanjut"]'));
    const spent = stored().elapsed.q1;
    assert.ok(spent >= 300 && spent < 1000);
    assert.equal(stored().elapsed.q3, undefined, 'unseen slot has no clock');
    await act(async () => { await pause(350); });
    await click(document.querySelector('[aria-label="Sebelum"]'));
    assert.equal(stored().elapsed.q1, spent, 'inactive slot spends no time');
    await act(async () => root.unmount());
    const paused = stored().elapsed.q1;
    await pause(500);
    assert.equal(stored().elapsed.q1, paused, 'closed popup spends no time');
    root = createRoot(document.getElementById('root')); await render();
    assert.ok(stored().elapsed.q1 - paused < 100, 'remount only spends newly displayed time');
    await act(async () => { await pause(1900); });
    assert.match(document.body.textContent, /Waktu habis/);
    assert.ok(stored().timeouts.includes('q1'));
    assert.deepEqual(calls, [], 'navigation, pause and timeout never send runtime state');
    assert.equal(stored().elapsed.q3, undefined);
    await click(document.querySelector('[aria-label="Lanjut"]'));
    assert.equal(document.querySelector('fieldset').disabled, false, 'previous zero cannot expire the newly shown question');
    await click(document.querySelector('[aria-pressed]'));
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await click(document.querySelector('[aria-pressed]'));
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.equal(calls.length, 1);
    assert.equal(calls[0][0], 'submit');
    assert.deepEqual(calls[0][1].timeouts, ['q1']);
    assert.doesNotMatch(JSON.stringify(calls[0][1]), /elapsed|remaining|deadline|started|pending|answered/);
    assert.deepEqual(calls[0][1].answers.map(a => a.question_id), ['q2', 'q3']);
  } finally { await act(async () => root.unmount()); }
  assert.equal(dom.window.sessionStorage.getItem('mapadventure-drafts:attempt-local'), null, 'cleanup cannot recreate finalized drafts');
});

test('mounted local mode: answers and navigation never hit the network; finish sends one batch submit with every answer', async () => {
  dom.window.sessionStorage.clear();
  const root = createRoot(document.getElementById('root'));
  const calls = [];
  let submitResult;
  const game = {
    busy: false, state: { inventory: {} }, closeQuiz() {},
    run: async (action, payload) => { calls.push([action, payload]); if (action === 'submit') return submitResult; return null; },
  };
  try {
    await act(async () => { root.render(h(Quiz, { session: localSession(), game })); await pause(5); });
    await click(document.querySelector('[aria-pressed]'));
    assert.deepEqual(calls, [], 'answering must not dispatch any server action');
    await click(document.querySelector('[aria-label="Lanjut"]'));
    assert.deepEqual(calls, [], 'navigation must stay client-side');
    assert.match(document.body.textContent, /Soal 2\/3/);
    assert.match(document.body.textContent, /Soal q2/);
    const stored = JSON.parse(dom.window.sessionStorage.getItem('mapadventure-drafts:attempt-local'));
    assert.deepEqual(stored.answers.q1, { option_codes: ['A'] });
    assert.equal(stored.cursor, 1);
    // Belum lengkap: submit ditahan lokal dengan pesan status, tanpa request.
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.deepEqual(calls, []);
    assert.match(document.body.textContent, /Lengkapi jawaban soal 2/);
    // Kursor dipindah ke soal 2: isi jawaban, lanjut ke soal 3, lengkapi, baru submit.
    await click(document.querySelectorAll('[aria-pressed]')[1]);
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.deepEqual(calls, []);
    assert.match(document.body.textContent, /Lengkapi jawaban soal 3/);
    await click(document.querySelectorAll('[aria-pressed]')[0]);
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.equal(calls.length, 1);
    assert.equal(calls[0][0], 'submit');
    assert.deepEqual(calls[0][1], {
      attempt_id: 'attempt-local', nodeId: 'node-local',
      answers: [
        { question_id: 'q1', answer_payload: { option_codes: ['A'] } },
        { question_id: 'q2', answer_payload: { option_codes: ['B'] } },
        { question_id: 'q3', answer_payload: { option_codes: ['A'] } },
      ],
    });
    assert.match(document.body.textContent, /Pengiriman gagal/);
    assert.ok(dom.window.sessionStorage.getItem('mapadventure-drafts:attempt-local'), 'drafts persist until server confirmation');
    submitResult = { result: { attempt_id: 'attempt-local', nodeId: 'node-local', passed: true, correct: 3, total: 3, score: 100, stars: 3, review: [], tools: [] }, session: null };
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.equal(calls.length, 2);
    assert.equal(dom.window.sessionStorage.getItem('mapadventure-drafts:attempt-local'), null, 'confirmed submit clears local drafts');
  } finally { await act(async () => root.unmount()); }
});

test('mounted sidequest resumes server-locked slots and ignores stale server drafts; timed slot expiry stays local', async () => {
  dom.window.sessionStorage.clear();
  const root = createRoot(document.getElementById('root'));
  const calls = [];
  const questions = [
    { ...pg('q1'), locked: true, is_timeout: true, answer_payload: {} },
    { ...pg('q2'), answer_payload: { option_codes: ['A'] } },
    { ...pg('q3') },
  ];
  const game = { busy: false, state: { inventory: {} }, closeQuiz() {}, run: async (action, payload) => { calls.push([action, payload]); return null; } };
  try {
    // Draft lokal q2 terbaru harus menang atas jawaban server lama; q1 tetap read-only (sidequest).
    dom.window.sessionStorage.setItem('mapadventure-drafts:attempt-local', JSON.stringify({ answers: { q2: { option_codes: ['B'] } }, timeouts: [], started: {}, cursor: 0 }));
    await act(async () => { root.render(h(Quiz, { session: localSession({ stage: 'sidequest', questions }), game })); await pause(5); });
    assert.match(document.body.textContent, /dikunci|Waktu habis/);
    await click(document.querySelector('[aria-label="Lanjut"]'));
    assert.equal(document.querySelectorAll('[aria-pressed]')[1].getAttribute('aria-pressed'), 'true', 'local draft wins over stale server answer');
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await click(document.querySelectorAll('[aria-pressed]')[0]);
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0][1].answers, [
      { question_id: 'q2', answer_payload: { option_codes: ['B'] } },
      { question_id: 'q3', answer_payload: { option_codes: ['A'] } },
    ], 'locked timeout slot is not resubmitted from the client');
    // Sidequest lokal: deadline lewat => read-only dan timeout tidak memanggil server.
    calls.length = 0;
    const expired = new Date(Date.now() - 1000).toISOString();
    const timed = localSession({ stage: 'sidequest', questions: questions.map(q => ({ ...q, locked: false, is_timeout: false, answer_payload: {}, deadline_at: expired, total_seconds: 0.1 })) });
    dom.window.sessionStorage.clear();
    await act(async () => { root.render(h(Quiz, { key: 'timed', session: { ...timed, questions: timed.questions }, game })); await pause(5); });
    await act(async () => { await pause(320); });
    assert.deepEqual(calls, [], 'expired local slot must not dispatch timeout to the server');
    assert.match(document.body.textContent, /Waktu habis/);
  } finally { await act(async () => root.unmount()); }
});
for (const stage of ['practice', 'gatekeeper']) test(`${stage}: mounted untimed stale timeout never locks on close/reopen or next/back`, async () => {
  dom.window.sessionStorage.clear();
  const root = createRoot(document.getElementById('root'));
  const calls = [];
  const game = { busy: false, state: { inventory: { clue: 1 } }, closeQuiz() {}, run: async (action, payload) => { calls.push([action, payload]); return null; } };
  // State lama meniru bug: slot latihan terkunci timeout + deadline palsu + draft timeout tersimpan.
  const questions = [
    { ...pg('q1'), locked: true, is_timeout: true, answer_payload: {}, deadline_at: new Date(Date.now() - 5000).toISOString(), total_seconds: 60 },
    { ...pg('q2'), deadline_at: new Date(Date.now() - 5000).toISOString(), total_seconds: 60 },
    { ...pg('q3') },
  ];
  dom.window.sessionStorage.setItem('mapadventure-drafts:attempt-local', JSON.stringify({ answers: {}, timeouts: ['q2'], started: {}, cursor: 0 }));
  try {
    await act(async () => { root.render(h(Quiz, { session: localSession({ stage, questions }), game })); await pause(5); });
    // Tidak boleh ada pesan timeout/kunci dan jawaban tetap dapat dipilih.
    assert.doesNotMatch(document.body.textContent, /time out|Waktu habis|dikunci/i);
    assert.equal(document.querySelector('fieldset').disabled, false);
    await click(document.querySelector('[aria-pressed]'));
    assert.deepEqual(calls, [], 'answering an untimed node never dispatches anything');
    const stored = JSON.parse(dom.window.sessionStorage.getItem('mapadventure-drafts:attempt-local'));
    assert.deepEqual(stored.timeouts, [], 'stale fake timeout draft is purged for untimed nodes');
    // Maju ke slot "ber-deadline" lalu kembali: tetap tidak pernah timeout/lock.
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await act(async () => { await pause(320); });
    assert.deepEqual(calls, [], 'no timeout dispatch even after a fake deadline elapses');
    assert.doesNotMatch(document.body.textContent, /time out|Waktu habis|dikunci/i);
    assert.equal(document.querySelector('fieldset').disabled, false);
    await click(document.querySelector('[aria-label="Sebelum"]'));
    assert.doesNotMatch(document.body.textContent, /time out|Waktu habis|dikunci/i);
  } finally { await act(async () => root.unmount()); dom.window.close(); }
});
test('mounted local tools: fiftyfifty/clue stay client-side until batch submit; PGK_KATEGORI hides eliminated statements', async () => {
  dom.window.sessionStorage.clear();
  const root = createRoot(document.getElementById('root'));
  const calls = [];
  const kategori = { id: 'k1', type: 'PGK_KATEGORI', text: 'Soal kategori', has_clue: true, options: [],
    category_items: [{ item_number: 1, item_text: 'P1', category_label: 'Benar / Salah' }, { item_number: 2, item_text: 'P2', category_label: 'Benar / Salah' }, { item_number: 3, item_text: 'P3', category_label: 'Benar / Salah' }] };
  const questions = [{ ...kategori, effects: { eliminated: ['2'] } }, pg('q2'), pg('q3')];
  let toolEffect = { tool: 'fiftyfifty', question_id: 'q2', eliminated: ['B'] };
  const game = { busy: false, state: { inventory: { clue: 2, fiftyfifty: 1, freezetime: 0 } }, closeQuiz() {},
    run: async (action, payload) => { calls.push([action, payload]); if (action === 'use_tool') return { tool_effect: toolEffect }; return null; } };
  try {
    await act(async () => { root.render(h(Quiz, { session: localSession({ questions }), game })); await pause(5); });
    // Pernyataan tereliminasi disembunyikan; dua lainnya tetap dapat dijawab.
    assert.doesNotMatch(document.body.textContent, /P2/);
    assert.match(document.body.textContent, /P1/);
    assert.match(document.body.textContent, /P3/);
    await click(document.querySelectorAll('input[type="radio"]')[0]);
    await click(document.querySelectorAll('input[type="radio"]')[2]);
    // Pakai 50:50 di soal 2 (PG_TUNGGAL): efek + pemakaian hanya lokal, stok tas berkurang.
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.match(document.body.textContent, /Lengkapi jawaban soal 2/);
    const fiftyButton = [...document.querySelectorAll('button')].find(el => el.getAttribute('aria-label')?.startsWith('50 : 50'));
    assert.ok(fiftyButton, 'fiftyfifty button rendered');
    await click(fiftyButton);
    assert.deepEqual(calls.map(([action]) => action), ['use_tool'], 'use_tool is a read-only projection request');
    assert.deepEqual(calls[0][1], { attempt_id: 'attempt-local', question_id: 'q2', tool: 'fiftyfifty' });
    assert.match(document.body.textContent, /Stok: 0/, 'backpack stock reflects unsubmitted local usage');
    const stored = JSON.parse(dom.window.sessionStorage.getItem('mapadventure-drafts:attempt-local'));
    assert.deepEqual(stored.tools, [{ question_id: 'q2', tool: 'fiftyfifty' }]);
    assert.deepEqual(stored.effects.q2, { eliminated: ['B'] });
    // Opsi tereliminasi tidak ditampilkan dan tidak dapat dipilih.
    assert.equal(document.querySelectorAll('[aria-pressed]').length, 1);
    // Lengkapi q2 lalu maju ke q3, lengkapi, submit: satu request memuat jawaban + tool.
    await click(document.querySelector('[aria-pressed]'));
    await click(document.querySelector('[aria-label="Lanjut"]'));
    await click(document.querySelectorAll('[aria-pressed]')[0]);
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.equal(calls.length, 2);
    assert.equal(calls[1][0], 'submit');
    assert.deepEqual(calls[1][1].tools, [{ question_id: 'q2', tool: 'fiftyfifty' }]);
    assert.deepEqual(calls[1][1].answers.map(item => item.question_id), ['k1', 'q2', 'q3']);
    assert.deepEqual(calls[1][1].answers[0].answer_payload, { category_answers: { 1: 'Benar', 3: 'Benar' } }, 'eliminated statement is not answered by the client');
  } finally { await act(async () => root.unmount()); }
});

test('legacy fallback: without questions projection the per-answer queue still saves and blocks navigation until confirmed', async () => {
  const root = createRoot(document.getElementById('root'));
  const calls = [];
  const legacy = { attempt_id: 'attempt-legacy', nodeId: 'node', stage: 'practice', index: 1, total: 2, answered: 1, tools: [], effects: {}, feedback: null,
    answer_payload: {}, question: pg('q1') };
  let server = { ...legacy };
  const game = { busy: false, state: { inventory: {} }, closeQuiz() {}, run: async (action, payload) => {
    calls.push([action, payload]);
    if (action === 'answer') { server = { ...server, answer_payload: payload.answer_payload }; return { session: server }; }
    return { session: server };
  } };
  try {
    await act(async () => { root.render(h(Quiz, { key: 'legacy', session: legacy, game })); await pause(5); });
    await click(document.querySelector('[aria-pressed]'));
    assert.deepEqual(calls.map(([action]) => action), ['answer'], 'legacy server keeps per-answer persistence');
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.deepEqual(calls.map(([action]) => action), ['answer', 'complete_node']);
  } finally { await act(async () => root.unmount()); }
});

test('mounted zero-network tools: clue, fiftyfifty, and freezetime run locally without server calls until submit', async () => {
  dom.window.sessionStorage.clear();
  const root = createRoot(document.getElementById('root'));
  const calls = [];
  const q1 = { ...pg('q1'), has_clue: true, clue: 'Petunjuk lokal q1', answer_keys: { option_codes: ['A'] } };
  const game = {
    busy: false,
    state: { inventory: { clue: 1, fiftyfifty: 1, freezetime: 1 } },
    closeQuiz() {},
    run: async (action, payload) => { calls.push([action, payload]); return { result: { attempt_id: 'attempt-local' } }; },
  };
  try {
    await act(async () => {
      root.render(h(Quiz, { session: localSession({ stage: 'sidequest', total: 1, questions: [q1] }), game }));
      await pause(5);
    });
    const clueButton = [...document.querySelectorAll('button')].find(el => el.getAttribute('aria-label')?.startsWith('Petunjuk'));
    const fiftyButton = [...document.querySelectorAll('button')].find(el => el.getAttribute('aria-label')?.startsWith('50 : 50'));
    const freezeButton = [...document.querySelectorAll('button')].find(el => el.getAttribute('aria-label')?.startsWith('Freeze Time'));
    await click(clueButton);
    await click(fiftyButton);
    await click(freezeButton);
    assert.equal(calls.length, 0, 'no network calls when using clue, fiftyfifty, or freezetime');
    assert.match(document.body.textContent, /Petunjuk lokal q1/);
    assert.equal(document.querySelectorAll('[aria-pressed]').length, 1);
    await click(document.querySelector('[aria-pressed]'));
    await click(document.querySelector('[aria-label="Selesaikan sesi"]'));
    assert.equal(calls.length, 1);
    assert.equal(calls[0][0], 'submit');
    assert.deepEqual(calls[0][1].tools, [
      { question_id: 'q1', tool: 'clue' },
      { question_id: 'q1', tool: 'fiftyfifty' },
      { question_id: 'q1', tool: 'freezetime' },
    ]);
  } finally { await act(async () => root.unmount()); }
});

test('useMapAdventure menolak sesi tanpa session.questions dan menampilkan error migrasi tanpa fallback', () => {
  const hook = readFileSync(new URL('../src/components/student/mapadventure/useMapAdventure.js', import.meta.url), 'utf8');
  assert.match(hook, /const hasLocalQuestions = Array\.isArray\(data\.session\?\.questions\) && data\.session\.questions\.length > 0;/);
  assert.match(hook, /if \(data\.session && !hasLocalQuestions\)/);
  assert.match(hook, /setQuizOpen\(false\)/);
  assert.match(hook, /migration-mapadventure-local-answers\.sql/);
});
