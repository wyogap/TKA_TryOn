import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import * as client from '../src/lib/student/bossfight-client.js';

const read = path => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const pgQuestion = (id, keys = ['B']) => ({ id, type: 'PG_TUNGGAL', text: `Soal ${id}`,
  options: [{ option_code: 'A', option_text: 'salah' }, { option_code: 'B', option_text: 'benar' }],
  answer_keys: { options: keys, categories: {} } });

// ---------- Verifikasi klien dengan kunci jawaban (kontrak user) ----------
test('gradeBossfightAnswer mirrors the frozen server grader for all three types', () => {
  const single = pgQuestion('q1');
  assert.equal(client.gradeBossfightAnswer(single, { option_codes: ['B'] }), true);
  assert.equal(client.gradeBossfightAnswer(single, { option_codes: ['A'] }), false);
  assert.equal(client.gradeBossfightAnswer(single, { option_codes: ['A', 'B'] }), false);
  assert.equal(client.gradeBossfightAnswer(single, {}), false);
  assert.equal(client.gradeBossfightAnswer({ ...single, answer_keys: undefined }, { option_codes: ['B'] }), null);
  const multi = { id: 'q2', type: 'PGK_MA', options: [{ option_code: 'A' }, { option_code: 'B' }, { option_code: 'C' }],
    answer_keys: { options: ['C', 'A'] } };
  assert.equal(client.gradeBossfightAnswer(multi, { option_codes: ['A', 'C'] }), true);
  assert.equal(client.gradeBossfightAnswer(multi, { option_codes: ['C', 'A', 'A'] }), false, 'duplicate codes rejected');
  assert.equal(client.gradeBossfightAnswer(multi, { option_codes: ['A'] }), false);
  const kategori = { id: 'q3', type: 'PGK_KATEGORI', options: [],
    category_items: [{ item_number: 1 }, { item_number: 2 }],
    answer_keys: { options: [], categories: { 1: 'Benar', 2: 'Salah' } } };
  assert.equal(client.gradeBossfightAnswer(kategori, { category_answers: { 1: 'benar', 2: ' SALAH ' } }), true, 'case/trim-insensitive');
  assert.equal(client.gradeBossfightAnswer(kategori, { category_answers: { 1: 'Benar' } }), false, 'incomplete is wrong');
  assert.equal(client.gradeBossfightAnswer(kategori, { category_answers: { 1: 'Benar', 2: 'Benar' } }), false);
});

// ---------- Proyeksi deterministic HP/kombo (identik aturan SQL) ----------
test('stepBossfightBattle reproduces server damage, combo, heal, and terminal rules', () => {
  const fresh = { hp: [100, 100], combo: [0, 0], correct: 0, healed: [false, false] };
  let step = client.stepBossfightBattle(fresh, { ok: true, heal: false, actor: 0 });
  assert.deepEqual(step.hp, [100, 80]); assert.deepEqual(step.combo, [1, 0]);
  assert.equal(step.correct, 1); assert.equal(step.terminal, false); assert.equal(step.target, 1); assert.equal(step.damage, 20);
  step = client.stepBossfightBattle(fresh, { ok: false, heal: false, actor: 0 });
  assert.deepEqual(step.hp, [80, 100]); assert.equal(step.target, 0); assert.equal(step.damage, 20);
  // Kombo 3 → 30 damage + critical.
  const three = { ...fresh, combo: [2, 0], correct: 2 };
  step = client.stepBossfightBattle(three, { ok: true, heal: false, actor: 0 });
  assert.deepEqual(step.hp, [100, 70]); assert.equal(step.critical, true); assert.equal(step.damage, 30);
  // Heal +20 maks 100, sekali per pemain; salah tetap self-damage setelah heal.
  step = client.stepBossfightBattle(three, { ok: false, heal: true, actor: 0 });
  assert.deepEqual(step.hp, [80, 100]); assert.deepEqual(step.healed, [true, false]);
  step = client.stepBossfightBattle({ ...fresh, healed: [true, false] }, { ok: true, heal: true, actor: 0 });
  assert.deepEqual(step.hp, [100, 80]); assert.equal(step.healed[0], true, 'second heal ignored');
  // Terminal: KO atau pool habis pada mode limited.
  step = client.stepBossfightBattle({ ...fresh, hp: [100, 20] }, { ok: true, heal: false, actor: 0 });
  assert.equal(step.terminal, true);
  step = client.stepBossfightBattle(fresh, { ok: true, heal: false, actor: 0, lastInPool: true, limited: true });
  assert.equal(step.terminal, true);
  step = client.stepBossfightBattle(fresh, { ok: true, heal: false, actor: 0, lastInPool: true, limited: false });
  assert.equal(step.terminal, false, 'death mode refills instead of ending');
});

// ---------- Draft lokal ter-scoped attempt ----------
test('draft helpers round-trip per attempt, sanitize corrupt storage, and scope by user', () => {
  const memory = new Map();
  const storage = {
    getItem: key => (memory.has(key) ? memory.get(key) : null),
    setItem: (key, value) => memory.set(key, String(value)),
    removeItem: key => memory.delete(key),
    key: index => [...memory.keys()][index] ?? null,
    get length() { return memory.size; },
  };
  const previous = Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage');
  Object.defineProperty(globalThis, 'sessionStorage', { configurable: true, writable: true, value: storage });
  try {
    assert.equal(client.loadBossfightDraft('missing'), null);
    const records = [{ question_id: 'q1', payload: { option_codes: ['B'] }, is_timeout: false, heal: false,
      correct: true, selected: 1, player: 0, question: pgQuestion('q1') }];
    client.saveBossfightDraft('attempt-a', { user: 'user-a', attempt_id: 'attempt-a',
      battle: { hp: [100, 80], combo: [1, 0], correct: 1, healed: [false, false] }, records, sent: 0, pending_heal: true });
    const loaded = client.loadBossfightDraft('attempt-a');
    assert.equal(loaded.user, 'user-a'); assert.equal(loaded.records.length, 1);
    assert.deepEqual(loaded.battle.hp, [100, 80]); assert.equal(loaded.sent, 0); assert.equal(loaded.pending_heal, true);
    // Storage rusak/palsu tidak pernah meledak maupun dipercaya mentah.
    memory.set(client.draftKey('broken'), '{invalid');
    assert.equal(client.loadBossfightDraft('broken'), null);
    memory.set(client.draftKey('wrong'), JSON.stringify({ user: 'x', attempt_id: 'other', records: [], battle: { hp: [1, 2], combo: [0, 0], correct: 0 } }));
    assert.equal(client.loadBossfightDraft('wrong'), null, 'attempt id must match the key');
    memory.set(client.draftKey('partial'), JSON.stringify({ user: 'u', attempt_id: 'partial',
      battle: { hp: [100, 140, 3], combo: [-1, 0], correct: -5 }, records: [{ junk: true }, records[0]], sent: 9 }));
    assert.equal(client.loadBossfightDraft('partial'), null, 'invalid battle/records drop the whole draft');
    // find + sweep akun.
    assert.equal(client.findBossfightDraft('user-a').attempt_id, 'attempt-a');
    assert.equal(client.findBossfightDraft('user-b'), null);
    client.saveBossfightDraft('attempt-b', { user: 'user-b', attempt_id: 'attempt-b',
      battle: { hp: [100, 100], combo: [0, 0], correct: 0, healed: [false, false] }, records, sent: 0 });
    client.clearStaleBossfightDrafts('user-a');
    assert.equal(client.loadBossfightDraft('attempt-b'), null, 'draft milik akun lain dibuang');
    assert.ok(client.loadBossfightDraft('attempt-a'), 'draft milik akun aktif dipertahankan');
    client.clearBossfightDraft('attempt-a');
    assert.equal(client.loadBossfightDraft('attempt-a'), null);
    memory.set('bossfight-review-attempt-a', '[]');
    client.clearBossfightDraft('attempt-a');
    assert.equal(memory.has('bossfight-review-attempt-a'), false, 'cache review lama ikut dibersihkan');
    // Bentuk records untuk server: payload beku, tanpa snapshot soal/kunci.
    const wire = client.bossfightServerRecords([{ ...records[0], heal: null, is_timeout: undefined, question: pgQuestion('q1') }]);
    assert.deepEqual(wire, [{ question_id: 'q1', answer_payload: { option_codes: ['B'] }, is_timeout: false, heal: false }]);
    assert.doesNotMatch(JSON.stringify(wire), /answer_keys|option_text/);
  } finally {
    if (previous) Object.defineProperty(globalThis, 'sessionStorage', previous);
    else delete globalThis.sessionStorage;
  }
});

test('hasBossfightKeys gates local mode; legacy keyless pools keep per-answer flow', () => {
  assert.equal(client.hasBossfightKeys([]), false);
  assert.equal(client.hasBossfightKeys([pgQuestion('q1')]), true);
  assert.equal(client.hasBossfightKeys([pgQuestion('q1'), { id: 'q2', type: 'PG_TUNGGAL', options: [] }]), false,
    'one keyless slot keeps the whole session legacy');
  assert.equal(client.hasBossfightKeys([{ id: 'k', type: 'PGK_KATEGORI', options: [],
    answer_keys: { categories: { 1: 'Benar' } } }]), true);
});

// ---------- Kontrak arena (statis, analog suite MapAdventure) ----------
test('arena answers locally with the frozen keys and submits once at the end', () => {
  const ui = read('src/components/student/fightboss/BossFightArena.jsx');
  const answer = ui.slice(ui.indexOf('const answer = async'), ui.indexOf('useEffect(() => {', ui.indexOf('const answer = async')));
  // Jalur lokal: verifikasi + ledger + persist tanpa satu pun request per jawaban.
  assert.match(answer, /gradeBossfightAnswer\(raw, payload\)/);
  assert.match(answer, /setLedger\(nextLedger\)/);
  assert.match(answer, /persistDraft\(session, nextLedger\)/);
  assert.doesNotMatch(answer, /await request\(\{ action: "batch"/, 'no per-answer batch request in local mode');
  assert.doesNotMatch(ui, /legacyFallback|setLegacyFallback/);
  assert.match(ui, /if \(!next\.terminal && !hasLocalKeys\(next\.questions, useLedger \|\| \[\]\)\)/);
  assert.match(ui, /migration-bossfight-local-answers\.sql/);
  // Submit akhir: batch records beku dipecah ≤100, lalu finish; replay aman,
  // dan finalize melepas lockRef/locked agar tombol "Main Lagi" (resetToReady) bisa diklik.
  assert.match(ui, /action: "batch", attempt_id: attemptId, records: records\.slice\(offset, offset \+ 100\)/);
  assert.match(ui, /action: "finish", attempt_id: attemptId, records: \[\]/);
  assert.match(ui, /clearBossfightDraft\(attemptId\)/, 'draft dibersihkan saat finish terkonfirmasi');
  const finalizeBody = ui.slice(ui.indexOf('async function finalize('), ui.indexOf('async function acceptSession('));
  assert.match(finalizeBody, /setLocked\(false\);\s*lockRef\.current = false;/);
  // Gate mode: hanya sesi berkunci yang diizinkan; tanpa fallback legacy.
  assert.match(ui, /hasLocalKeys/);
  assert.match(ui, /action: "refill"/);
  // Resume lokal: start (bukan bootstrap) memuat sesi + ledger, tanpa mengirim jawaban;
  // healRef selalu boolean (tidak pernah null saat useLedger kosong) agar RPC batch tidak gagal 22023.
  assert.match(ui, /loadBossfightDraft\(next\.attempt_id\)/);
  assert.match(ui, /reconcileLedger\(next, draft\.records\)/);
  assert.match(ui, /healRef\.current = Boolean\(useLedger && draft\.pending_heal === true && useLedger\.length === draft\.records\.length\)/);
  assert.match(ui, /const healUsed = healRef\.current === true/);
  assert.match(ui, /is_timeout: record\.is_timeout === true, heal: record\.heal === true/);
  // Timer battle tetap berjalan dan memicu jawaban timeout lokal.
  assert.match(ui, /if \(timer <= 0\) \{\s*answer\(null\);/);
  assert.match(ui, /is_timeout: choice === null/);
  // Tombol 50:50 aktif secara lokal tanpa id === "fifty" disabled guard,
  // dan hasil { eliminatedOptions, eliminatedStatements } dipetakan ke { options, statements }.
  assert.doesNotMatch(ui, /id === "fifty"|Tidak tersedia tanpa kunci jawaban/);
  assert.match(ui, /computeBossfightFiftyFifty\(raw\)/);
  assert.match(ui, /const \{ eliminatedOptions: opts = \[\], eliminatedStatements: stmts = \[\] \} = computeBossfightFiftyFifty\(raw\)/);
  assert.match(ui, /const nextEliminated = \{ options: opts, statements: stmts \}/);
  // Tidak ada request jawaban di jalur mount; mount hanya bootstrap + notifikasi draft.
  const mount = ui.slice(ui.indexOf('useEffect(() => {', ui.indexOf('const reviewFromRecord')), ui.indexOf('const used = session'));
  assert.match(mount, /clearStaleBossfightDrafts\(userIdRef\.current\)/);
  assert.match(mount, /Tekan GO untuk melanjutkan/);
  assert.doesNotMatch(mount, /action: "batch"/);
});

test('computeBossfightFiftyFifty: PG_TUNGGAL (4 & 5 opsi -> 2 salah), PGK_MA (<50% salah -> semua salah), dan PGK_KATEGORI (50% pernyataan)', () => {
  const pg4 = {
    type: 'PG_TUNGGAL',
    options: [{ option_code: 'A' }, { option_code: 'B' }, { option_code: 'C' }, { option_code: 'D' }],
    answer_keys: { options: ['B'] },
  };
  const pg4Res = client.computeBossfightFiftyFifty(pg4);
  assert.equal(pg4Res.eliminatedOptions.length, 2); // floor(4 total / 2) = 2
  assert.equal(pg4Res.eliminatedOptions.includes('B'), false);

  const pg5 = {
    type: 'PG_TUNGGAL',
    options: [{ option_code: 'A' }, { option_code: 'B' }, { option_code: 'C' }, { option_code: 'D' }, { option_code: 'E' }],
    answer_keys: { options: ['B'] },
  };
  const pg5Res = client.computeBossfightFiftyFifty(pg5);
  assert.equal(pg5Res.eliminatedOptions.length, 2); // floor(5 total / 2) = 2
  assert.equal(pg5Res.eliminatedOptions.includes('B'), false);

  const pgkMaFewWrong = {
    type: 'PGK_MA',
    options: [{ option_code: 'A' }, { option_code: 'B' }, { option_code: 'C' }, { option_code: 'D' }],
    answer_keys: { options: ['A', 'B', 'C'] }, // 1 wrong (< 50% of 4)
  };
  assert.deepEqual(client.computeBossfightFiftyFifty(pgkMaFewWrong).eliminatedOptions, ['D']);

  const pgkMaManyWrong = {
    type: 'PGK_MA',
    options: [{ option_code: 'A' }, { option_code: 'B' }, { option_code: 'C' }, { option_code: 'D' }],
    answer_keys: { options: ['A'] }, // 3 wrong (>= 50% of 4) -> max 2
  };
  const maManyRes = client.computeBossfightFiftyFifty(pgkMaManyWrong);
  assert.equal(maManyRes.eliminatedOptions.length, 2);
  assert.equal(maManyRes.eliminatedOptions.includes('A'), false);

  const kat = {
    type: 'PGK_KATEGORI',
    category_items: [
      { item_number: 1 }, { item_number: 2 }, { item_number: 3 }, { item_number: 4 },
    ],
    answer_keys: { categories: { 1: 'Benar', 2: 'Salah', 3: 'Benar', 4: 'Salah' } },
  };
  assert.deepEqual(client.computeBossfightFiftyFifty(kat), {
    eliminatedOptions: [],
    eliminatedStatements: ['1', '2'],
  });
});

// ---------- Kontrak route Next.js ----------
test('route accepts refill and rejects forged fields without touching the RPC', async () => {
  const { createBossfightHandlers } = await import('../src/lib/server/bossfight.js');
  const calls = [];
  const h = createBossfightHandlers({
    getBearerToken: () => 'token',
    getUser: async () => ({ user: { id: 'owner' }, supabase: { rpc: async (...args) => { calls.push(args); return { data: {} }; } } }),
  });
  const req = body => new Request('http://localhost/api/bossfight', { method: 'POST',
    headers: { 'content-type': 'application/json', authorization: 'token' }, body: JSON.stringify(body) });
  const uuid = '11111111-1111-1111-1111-111111111111';
  assert.equal((await h.POST(req({ action: 'refill', attempt_id: uuid }))).status, 200);
  assert.equal((await h.POST(req({ action: 'refill', attempt_id: uuid, records: [] }))).status, 400);
  assert.equal((await h.POST(req({ action: 'refill', attempt_id: 'bad' }))).status, 400);
  assert.equal(calls.length, 1);
});

// ---------- Integrasi SQL aktual (PGlite opsional, DB in-memory) ----------
const defaultPglite = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.BOSSFIGHT_PGLITE_MODULE || (existsSync(defaultPglite) ? defaultPglite : undefined);
test('BossFight local-answers migration: refill, batch finish, idempotent replay', { skip: !modulePath }, async (t) => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE TABLE private.virtualpet_sessions(attempt_id uuid PRIMARY KEY);
    CREATE TABLE public.profiles(id uuid PRIMARY KEY,education_level text,nickname text,full_name text,xp_score integer DEFAULT 0);
    CREATE TABLE public.subjects(subject_code text,name text);
    CREATE TABLE public.user_settings(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid,"group" text,name text,value text);
    CREATE TABLE public.gamification_tips(id uuid DEFAULT gen_random_uuid(),application text,message text,is_active boolean);
    CREATE TABLE public.gamification_log(id uuid DEFAULT gen_random_uuid(),user_id uuid,activity text,xp_score integer);
    CREATE TABLE public.questions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),subject_code text,education_level_id text,question_status text,question_type text);
    CREATE TABLE public.user_states(user_id uuid,"group" varchar(50) NOT NULL DEFAULT 'SYSTEM',name varchar(50) NOT NULL,value varchar(255));
    CREATE TABLE public.question_versions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),question_id uuid,version_status text,version_number integer,estimate_minutes numeric,question_text text,instruction text,stimulus_id uuid);
    CREATE TABLE public.question_stimuli(id uuid,title text,content_text text,file_url text,media_description text);
    CREATE TABLE public.question_options(question_version_id uuid,option_code text,option_text text,option_order integer,is_correct boolean);
    CREATE TABLE public.question_category_items(question_version_id uuid,item_number integer,item_text text,category_label text,correct_category text);
    CREATE TABLE public.exam_attempts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid,education_level text,grade integer,subject_name text,duration_minutes integer,total_questions integer,attempt_type varchar(10),gamification_app text,started_at timestamptz,deadline_at timestamptz,attempt_status text DEFAULT 'IN_PROGRESS',correct_answers integer,score numeric,submitted_at timestamptz);
    CREATE TABLE public.exam_attempt_questions(attempt_id uuid,question_id uuid,question_version_id uuid,question_order integer,UNIQUE(attempt_id,question_id));
    CREATE TABLE public.exam_attempt_answers(attempt_id uuid,question_id uuid,answer_payload jsonb,answered_at timestamptz,is_timeout boolean DEFAULT false,UNIQUE(attempt_id,question_id));
    CREATE FUNCTION public.submit_exercise_attempt(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.resume_student_exercise(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.save_exercise_answer(p_attempt_id uuid,p_question_id uuid,p_answer_payload jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.resume_tka_tryout(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.submit_tka_attempt(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.save_tka_answer(p_attempt_id uuid,p_question_id uuid,p_answer_payload jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    INSERT INTO profiles VALUES('11111111-1111-1111-1111-111111111111','sd','Nina','Nina',0);
    INSERT INTO subjects VALUES('mat-sd','Matematika');
    INSERT INTO questions(subject_code,education_level_id,question_status,question_type) SELECT 'mat-sd','sd','PUBLISHED','PG_TUNGGAL' FROM generate_series(1,30);
    INSERT INTO question_versions(question_id,version_status,version_number,estimate_minutes,question_text) SELECT id,'PUBLISHED',1,2,'Real text' FROM questions;
    INSERT INTO question_options SELECT id,'A','wrong',1,false FROM question_versions;
    INSERT INTO question_options SELECT id,'B','correct',2,true FROM question_versions;
  `);
  await db.exec("ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_subscribed boolean DEFAULT false; ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS tryout_counter integer DEFAULT 0; ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS gamification_counter integer DEFAULT 0;");
  const stage1 = read('docs/database/migration-stage-1.sql');
  await db.exec(stage1.slice(stage1.indexOf('CREATE OR REPLACE FUNCTION private.exam_answer_payload_is_valid'), stage1.indexOf('REVOKE ALL ON FUNCTION private.exam_answer_payload_is_valid')));
  await db.exec(read('docs/database/migration-category-answer-case-insensitive.sql'));
  await db.exec(read('docs/database/migration-create-settings-table.sql'));
  await db.exec(read('docs/database/migration-auto-calc-competency.sql'));
  await db.exec("UPDATE public.settings SET value='0'");
  await db.exec(read('docs/database/migration-gamification-common.sql'));
  await db.exec(read('docs/database/migration_generic_exam_attempt.sql'));
  await db.exec(read('docs/database/migration-bossfight.sql'));
  const local = read('docs/database/migration-bossfight-local-answers.sql');
  await db.exec(local);
  await db.exec(local); // repeatable: redeploy tidak mengubah state
  const uid = '11111111-1111-1111-1111-111111111111';
  await db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [uid]);
  const rpc = async (action, payload = {}) => (await db.query('SELECT public.bossfight($1,$2::jsonb) AS data', [action, JSON.stringify(payload)])).rows[0].data;
  const count = async table => Number((await db.query(`SELECT count(*) AS n FROM ${table}`)).rows[0].n);

  // Default dan validasi DIFFICULTY di user_settings (group=BOSSFIGHT, name=DIFFICULTY).
  const boot = await rpc('bootstrap');
  assert.equal(boot.settings.DIFFICULTY, 'MUDAH');
  await assert.rejects(rpc('settings', { settings: { DIFFICULTY: 'EXTREME' } }), /Invalid setting value/);
  await rpc('settings', { settings: { DIFFICULTY: 'SULIT' } });
  const savedDiff = (await db.query(`SELECT value FROM user_settings WHERE "group"='BOSSFIGHT' AND name='DIFFICULTY'`)).rows;
  assert.equal(savedDiff[0]?.value, 'SULIT');
  await rpc('settings', { settings: { DIFFICULTY: 'MUDAH' } });

  // Sesi berkunci penuh + proyeksi 'answered' untuk rekonsiliasi draft lokal.
  await rpc('settings', { settings: { FIGHT_MODE: 'Maksimal jumlah soal', MAX_QUESTIONS: '3' } });
  let s = await rpc('start');
  assert.equal(s.questions.length, 3);
  assert.ok(s.questions.every(q => Array.isArray(q.answer_keys.options) && q.answer_keys.options.length === 1));
  assert.deepEqual(s.answered, []);
  // Refill pada mode "Maksimal jumlah soal" = no-op (batas MAX_QUESTIONS dijaga server).
  let r = await rpc('refill', { attempt_id: s.attempt_id });
  assert.equal(r.questions.length, 3); assert.equal(r.used, 0); assert.deepEqual(r.hp, [100, 100]);
  assert.equal(r.terminal, false);

  // Submit akhir SATU batch: seluruh jawaban lokal (2 benar, 1 salah) → server menilai
  // ulang dari kunci beku; HP/kombo/reward dihitung server, bukan klien.
  const records = s.questions.map((q, index) => ({ question_id: q.id,
    answer_payload: { option_codes: [index === 2 ? 'A' : 'B'] }, is_timeout: false, heal: false }));
  const finished = await rpc('finish', { attempt_id: s.attempt_id, records });
  assert.equal(finished.used, 3); assert.equal(finished.correct, 2);
  assert.deepEqual(finished.hp, [80, 60]); // benar 20+20 ke boss (kombo<3); salah 20 self
  assert.ok(finished.result); assert.equal(finished.result.correct, 2); assert.equal(finished.result.used, 3);
  assert.equal(finished.result.victory, true); assert.equal(finished.result.xp, 1);
  assert.deepEqual(finished.answered.map(a => a.correct), [true, true, false]);
  assert.equal(await count('exam_attempt_answers'), 3);
  assert.equal(await count('gamification_log'), 1);
  // Replay finish: result beku, tanpa XP/log/baris jawaban kedua (idempoten).
  const replay = await rpc('finish', { attempt_id: s.attempt_id, records });
  assert.deepEqual(replay.result, finished.result);
  assert.equal(await count('gamification_log'), 1);
  assert.equal((await db.query('SELECT xp_score FROM profiles WHERE id=$1', [uid])).rows[0].xp_score, 1);

  // Fight to Death: refill menambah batch TANPA menyentuh records/HP, tanpa duplikasi.
  await rpc('settings', { settings: { FIGHT_MODE: 'Fight to Death', MAX_QUESTIONS: '3' } });
  s = await rpc('start');
  const firstIds = s.questions.map(q => q.id);
  r = await rpc('refill', { attempt_id: s.attempt_id });
  assert.equal(r.used, 0); assert.deepEqual(r.hp, [100, 100]); assert.equal(r.terminal, false);
  assert.ok(r.questions.length > firstIds.length);
  assert.ok(r.questions.slice(0, firstIds.length).every((q, i) => q.id === firstIds[i]), 'soal lama tidak berpindah');
  assert.equal(new Set(r.questions.map(q => q.id)).size, r.questions.length, 'refill tidak menduplikasi soal');
  // Kunci jawaban tetap milik sesi user ini saja (RLS/ownership via auth.uid()).
  await db.query("SELECT set_config('request.jwt.claim.sub','22222222-2222-2222-2222-222222222222',false)");
  await assert.rejects(db.query('SELECT public.bossfight($1,$2::jsonb)', ['batch', JSON.stringify({ action: 'batch', attempt_id: s.attempt_id, records: [] })]),
    /Session unavailable|unauthenticated|permission/);
});
