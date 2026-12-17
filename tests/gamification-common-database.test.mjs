import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

const defaultPglite = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.VIRTUALPET_PGLITE_MODULE || process.env.MAPADVENTURE_PGLITE_MODULE || process.env.BOSSFIGHT_PGLITE_MODULE || (existsSync(defaultPglite) ? defaultPglite : undefined);

test('Common gamification RPCs: get_gamification_questions and submit_gamification_attempt', { skip: !modulePath }, async (t) => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = new PGlite();
  t.after(() => db.close());
  const sql = async name => readFile(new URL(`../docs/database/${name}`, import.meta.url), 'utf8');
  const uid = '11111111-1111-1111-1111-111111111111';
  const other = '22222222-2222-2222-2222-222222222222';

  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE TABLE public.profiles(id uuid PRIMARY KEY,education_level text,nickname text,full_name text);
    CREATE TABLE public.subjects(subject_code text PRIMARY KEY,name text,education_level_id text,is_active boolean DEFAULT true);
    CREATE TABLE public.subject_topics(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),subject_code text,theme text,topic text);
    CREATE TABLE public.questions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),subject_code text,subject_name text,education_level_id text,grade integer,theme text,topic text,question_status text,question_type text,difficulty text);
    CREATE TABLE public.user_states(user_id uuid,"group" varchar(50) NOT NULL DEFAULT 'SYSTEM',name varchar(50) NOT NULL,value varchar(255));
    CREATE TABLE public.question_versions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),question_id uuid,version_status text,version_number integer,question_text text,instruction text,explanation text,stimulus_id uuid);
    CREATE TABLE public.question_stimuli(id uuid,title text,content_text text,file_url text,media_description text);
    CREATE TABLE public.question_options(question_version_id uuid,option_code text,option_text text,option_order integer,is_correct boolean);
    CREATE TABLE public.question_category_items(question_version_id uuid,item_number integer,item_text text,category_label text,correct_category text);
    CREATE TABLE public.exam_attempts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid,education_level text,grade integer,subject_name text,duration_minutes integer DEFAULT 60,total_questions integer DEFAULT 0,attempt_type varchar(10),gamification_app text,started_at timestamptz DEFAULT clock_timestamp(),deadline_at timestamptz,attempt_status text DEFAULT 'IN_PROGRESS',correct_answers integer,score numeric,submitted_at timestamptz);
    CREATE TABLE public.exam_attempt_questions(attempt_id uuid,question_id uuid,question_version_id uuid,question_order integer,UNIQUE(attempt_id,question_id));
    CREATE TABLE public.exam_attempt_answers(attempt_id uuid,question_id uuid,answer_payload jsonb,answered_at timestamptz,UNIQUE(attempt_id,question_id));
    INSERT INTO profiles VALUES('${uid}','sd','Nina','Nina'),('${other}','smp','Raka','Raka');
    INSERT INTO subjects VALUES('mat-sd','Matematika','sd',true),('mat-smp','Matematika','smp',true);
  `);

  // Account fields required by shared submit counter contract.
  await db.exec("ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_subscribed boolean DEFAULT false; ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS tryout_counter integer DEFAULT 0; ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS gamification_counter integer DEFAULT 0;");
  await db.exec(await sql('migration-gamification-foundation.sql'));
  const stage1 = await sql('migration-stage-1.sql');
  await db.exec(stage1.slice(stage1.indexOf('CREATE OR REPLACE FUNCTION private.exam_answer_payload_is_valid'), stage1.indexOf('REVOKE ALL ON FUNCTION private.exam_answer_payload_is_valid')));
  await db.exec(await sql('migration-category-answer-case-insensitive.sql'));
  // Real settings reader; disable auto recalc in game-only fixtures.
  await db.exec(await readFile(new URL('../docs/database/migration-create-settings-table.sql', import.meta.url), 'utf8'));
  await db.exec(await readFile(new URL('../docs/database/migration-auto-calc-competency.sql', import.meta.url), 'utf8'));
  await db.exec("UPDATE public.settings SET value='0'");

  const common = await sql('migration-gamification-common.sql');
  await db.exec(common);
  await db.exec(common); // Idempotent redeploy

  const setUser = id => db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [id]);
  const newAttempt = async (overrides = {}) => {
    const row = {
      user_id: uid,
      education_level: 'SD',
      grade: 6,
      subject_name: 'Matematika',
      total_questions: 0,
      attempt_type: 'GAMIFICATION',
      gamification_app: 'CustomGame',
      attempt_status: 'IN_PROGRESS',
      ...overrides,
    };
    return (await db.query(
      `INSERT INTO public.exam_attempts(user_id,education_level,grade,subject_name,total_questions,attempt_type,gamification_app,attempt_status)
       VALUES($1,$2,$3,$4,$5,$6,$7,$8) RETURNING id`,
      [row.user_id, row.education_level, row.grade, row.subject_name, row.total_questions, row.attempt_type, row.gamification_app, row.attempt_status]
    )).rows[0].id;
  };

  const addQuestion = async ({ subject = 'Matematika', code = 'mat-sd', level = 'sd', grade = 6, theme = 'Geometri', topic = 'Segitiga', type = 'PG_TUNGGAL', difficulty = null, status = 'PUBLISHED', clue = 'Petunjuk soal', explanation = 'Pembahasan soal', estimateMinutes = 3 } = {}) => {
    const qid = (await db.query(
      `INSERT INTO public.questions(subject_code,subject_name,education_level_id,grade,theme,topic,question_status,question_type,difficulty)
       VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9) RETURNING id`,
      [code, subject, level, grade, theme, topic, status, type, difficulty]
    )).rows[0].id;
    const vid = (await db.query(
      `INSERT INTO public.question_versions(question_id,version_status,version_number,question_text,instruction,clue,explanation,estimate_minutes)
       VALUES($1,'PUBLISHED',1,'Soal v1','Instruksi',$2,$3,$4) RETURNING id`,
      [qid, clue, explanation, estimateMinutes]
    )).rows[0].id;
    if (type === 'PGK_KATEGORI') {
      await db.query(`INSERT INTO public.question_category_items VALUES($1,1,'Pernyataan 1','Benar / Salah','Benar'),($1,2,'Pernyataan 2','Benar / Salah','Salah')`, [vid]);
    } else {
      await db.query(`INSERT INTO public.question_options VALUES($1,'A','Salah',1,false),($1,'B','Benar',2,true)`, [vid]);
      if (type === 'PGK_MA') await db.query(`INSERT INTO public.question_options VALUES($1,'C','Juga benar',3,true)`, [vid]);
    }
    return qid;
  };

  await t.test('ACL, auth 42501, bounds 22023, topic-without-theme and education_level mismatch', async () => {
    const acl = (await db.query(`
      SELECT has_function_privilege('anon', 'public.get_gamification_questions(uuid,integer,text,text,text,boolean)', 'EXECUTE') anon_get,
             has_function_privilege('authenticated', 'public.get_gamification_questions(uuid,integer,text,text,text,boolean)', 'EXECUTE') auth_get,
             has_function_privilege('anon', 'public.submit_gamification_attempt(uuid,jsonb)', 'EXECUTE') anon_sub,
             has_function_privilege('authenticated', 'public.submit_gamification_attempt(uuid,jsonb)', 'EXECUTE') auth_sub
    `)).rows[0];
    assert.deepEqual(acl, { anon_get: false, auth_get: true, anon_sub: false, auth_sub: true });

    const aid = await newAttempt();
    await setUser('');
    await assert.rejects(db.query('SELECT public.get_gamification_questions($1)', [aid]), { code: '42501' });
    await assert.rejects(db.query("SELECT public.submit_gamification_attempt($1,'[]'::jsonb)", [aid]), { code: '42501' });

    await setUser(uid);
    for (const badCount of [0, -1, 101]) {
      await assert.rejects(db.query('SELECT public.get_gamification_questions($1,$2)', [aid, badCount]), { code: '22023' });
    }
    await assert.rejects(db.query('SELECT public.get_gamification_questions(NULL,5)'), { code: '22023' });
    await assert.rejects(db.query('SELECT public.get_gamification_questions($1,5)', ['99999999-9999-9999-9999-999999999999']), { code: '22023' });
    await assert.rejects(db.query("SELECT public.get_gamification_questions($1,5,NULL,'Segitiga')", [aid]), { code: '22023' });
    await assert.rejects(db.query("SELECT public.get_gamification_questions($1,5,'Geometri','Segitiga','EXTREME')", [aid]), { code: '22023' });

    // Foreign user attempt -> 42501
    await setUser(other);
    await assert.rejects(db.query('SELECT public.get_gamification_questions($1,5)', [aid]), { code: '42501' });
    await setUser(uid);

    // Education level mismatch -> Education level mismatch
    const mismatchId = await newAttempt({ education_level: 'SMP', grade: 9 });
    await assert.rejects(db.query('SELECT public.get_gamification_questions($1,5)', [mismatchId]), /Education level mismatch/);

    // Zero published questions -> No published questions available
    await assert.rejects(db.query('SELECT public.get_gamification_questions($1,5)', [aid]), /No published questions available/);
  });

  await t.test('two modes (random & theme/topic), four difficulty modes with fallbacks, no persistence before submit, and full response contract', async () => {
    await setUser(uid);
    const qMudah = await addQuestion({ theme: 'Geometri', topic: 'Segitiga', difficulty: 'MUDAH', type: 'PG_TUNGGAL' });
    const qSedang = await addQuestion({ theme: 'Geometri', topic: 'Segitiga', difficulty: 'SEDANG', type: 'PGK_MA' });
    const qEmpty = await addQuestion({ theme: 'Geometri', topic: 'Lingkaran', difficulty: '', type: 'PGK_KATEGORI' });
    const qNull = await addQuestion({ theme: 'Aljabar', topic: 'Persamaan', difficulty: null, type: 'PG_TUNGGAL' });
    const qSulit = await addQuestion({ theme: 'Geometri', topic: 'Segitiga', difficulty: 'SULIT', type: 'PG_TUNGGAL' });
    await addQuestion({ subject: 'Matematika', code: 'mat-smp', level: 'smp', grade: 9, difficulty: 'MUDAH' });
    await addQuestion({ theme: 'Geometri', topic: 'Segitiga', difficulty: 'MUDAH', status: 'DRAFT' });

    const aid = await newAttempt({ total_questions: 5 });
    // Theme + Topic filter
    const byTopic = (await db.query("SELECT public.get_gamification_questions($1,10,'Geometri','Segitiga',NULL,false) d", [aid])).rows[0].d;
    assert.equal(byTopic.attempt_id, aid);
    assert.equal(byTopic.remaining_seconds, null);
    assert.equal(byTopic.total_questions, 0);
    assert.deepEqual(new Set(byTopic.questions.map(q => q.id)), new Set([qMudah, qSedang, qSulit]));
    assert.ok(byTopic.questions.every(q => q.clue === 'Petunjuk soal' && q.explanation === 'Pembahasan soal' && Number(q.estimate_minutes) === 3));
    assert.ok(byTopic.questions.every(q => q.answer_keys && (q.answer_keys.option_codes.length > 0 || Object.keys(q.answer_keys.category_answers).length > 0)));

    // Persistence contract: exam_attempt_questions still 0 rows, exam_attempts.total_questions stays 0!
    assert.equal(Number((await db.query('SELECT count(*) n FROM exam_attempt_questions WHERE attempt_id=$1', [aid])).rows[0].n), 0);
    assert.equal((await db.query('SELECT total_questions FROM exam_attempts WHERE id=$1', [aid])).rows[0].total_questions, 0);

    // Difficulty MUDAH: picks MUDAH (1) then falls back to SEDANG/NULL/EMPTY (3), never SULIT!
    const mudahRes = (await db.query("SELECT public.get_gamification_questions($1,4,NULL,NULL,'MUDAH',false) d", [aid])).rows[0].d;
    assert.deepEqual(new Set(mudahRes.questions.map(q => q.id)), new Set([qMudah, qSedang, qEmpty, qNull]));

    // Difficulty SEDANG: picks SEDANG (1) then falls back to MUDAH/NULL/EMPTY (3), never SULIT!
    const sedangRes = (await db.query("SELECT public.get_gamification_questions($1,4,NULL,NULL,'SEDANG',false) d", [aid])).rows[0].d;
    assert.deepEqual(new Set(sedangRes.questions.map(q => q.id)), new Set([qSedang, qMudah, qEmpty, qNull]));

    // Difficulty SULIT / HOTS: picks SULIT (1) then falls back to SEDANG/NULL/EMPTY (3), never MUDAH!
    for (const label of ['SULIT', 'HOTS']) {
      const hotsRes = (await db.query('SELECT public.get_gamification_questions($1,4,NULL,NULL,$2,false) d', [aid, label])).rows[0].d;
      assert.deepEqual(new Set(hotsRes.questions.map(q => q.id)), new Set([qSulit, qSedang, qEmpty, qNull]));
    }
  });

  await t.test('submit_gamification_attempt: validation, timeout handling, atomic insert/upsert, scoring and double-submit guard', async () => {
    await setUser(uid);
    const aid = await newAttempt();
    const fetched = (await db.query('SELECT public.get_gamification_questions($1,3,NULL,NULL,NULL,false) d', [aid])).rows[0].d;
    assert.equal(fetched.questions.length, 3);

    // Payload shape validation (22023)
    for (const bad of [[], 'not-array', [{ question_id: 'not-uuid', answer_payload: {} }], [{ question_id: uid, answer_payload: [] }]]) {
      await assert.rejects(db.query('SELECT public.submit_gamification_attempt($1,$2::jsonb)', [aid, JSON.stringify(bad)]), { code: '22023' });
    }
    const dup = [
      { question_id: fetched.questions[0].id, answer_payload: { option_codes: ['B'] } },
      { question_id: fetched.questions[0].id, answer_payload: { option_codes: ['B'] } },
    ];
    await assert.rejects(db.query('SELECT public.submit_gamification_attempt($1,$2::jsonb)', [aid, JSON.stringify(dup)]), { code: '22023' });

    // Invalid option code on non-timeout item aborts the whole batch!
    const invalidStructure = fetched.questions.map((q, idx) => ({
      question_id: q.id,
      answer_payload: idx === 0 ? { option_codes: ['INVALID_CODE'] } : { option_codes: ['B'] },
    }));
    await assert.rejects(db.query('SELECT public.submit_gamification_attempt($1,$2::jsonb)', [aid, JSON.stringify(invalidStructure)]), { code: '22023' });
    assert.equal(Number((await db.query('SELECT count(*) n FROM exam_attempt_questions WHERE attempt_id=$1', [aid])).rows[0].n), 0);

    // Valid batch: 2 correct + 1 timeout (empty payload allowed when is_timeout=true, scored wrong => 66.67)
    const batch = fetched.questions.map((q, idx) => {
      if (idx === 2) return { question_id: q.id, answer_payload: {}, is_timeout: true };
      if (q.type === 'PGK_KATEGORI') return { question_id: q.id, answer_payload: { category_answers: { 1: 'benar', 2: 'SALAH' } } };
      return { question_id: q.id, answer_payload: { option_codes: q.answer_keys.option_codes } };
    });
    const res = (await db.query('SELECT public.submit_gamification_attempt($1,$2::jsonb) d', [aid, JSON.stringify(batch)])).rows[0].d;
    assert.deepEqual(res, {
      attempt_id: aid,
      total_questions: 3,
      correct_answers: 2,
      incorrect_or_unanswered: 1,
      score: 66.67,
      status: 'SUBMITTED',
      submitted_after_deadline: false,
      // Field kompetensi baru: subject dari questions.subject_code, overall_score dari
      // user_states COMPETENCY (NULL selama barisnya belum ada).
      subject: 'mat-sd',
      overall_score: null,
    });

    // Verify persisted rows and single answered_at timestamp
    assert.equal(Number((await db.query('SELECT count(*) n FROM exam_attempt_questions WHERE attempt_id=$1', [aid])).rows[0].n), 3);
    const ansRows = (await db.query('SELECT answered_at,is_timeout FROM exam_attempt_answers WHERE attempt_id=$1', [aid])).rows;
    assert.equal(ansRows.length, 3);
    assert.equal(new Set(ansRows.map(r => String(r.answered_at))).size, 1);
    assert.equal(ansRows.filter(r => r.is_timeout).length, 1);

    const attemptRow = (await db.query('SELECT total_questions,correct_answers,score,attempt_status FROM exam_attempts WHERE id=$1', [aid])).rows[0];
    assert.equal(attemptRow.total_questions, 3);
    assert.equal(attemptRow.correct_answers, 2);
    assert.equal(Number(attemptRow.score), 66.67);
    assert.equal(attemptRow.attempt_status, 'SUBMITTED');

    // Double submit rejected because status is no longer IN_PROGRESS
    await assert.rejects(db.query('SELECT public.submit_gamification_attempt($1,$2::jsonb)', [aid, JSON.stringify(batch)]), { code: '22023' });
  });
});
