import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

// Explicit opt-in or local cached PGlite WASM engine. Never connects to live DB.
const defaultPglite = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.VIRTUALPET_PGLITE_MODULE || process.env.BOSSFIGHT_PGLITE_MODULE || (existsSync(defaultPglite) ? defaultPglite : undefined);
test('VirtualPet PostgreSQL integration: actual migrations, RPC, grading and guards', { skip: !modulePath }, async (t) => {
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
    CREATE TABLE auth.users(id uuid PRIMARY KEY,email_confirmed_at timestamptz,deleted_at timestamptz,banned_until timestamptz);
    CREATE TABLE public.profiles(id uuid PRIMARY KEY,education_level text,nickname text,full_name text,account_type text DEFAULT 'STUDENT',account_status text DEFAULT 'active');
    CREATE TABLE public.subjects(subject_code text PRIMARY KEY,name text,education_level_id text,is_active boolean DEFAULT true);
    CREATE TABLE public.subject_topics(id uuid PRIMARY KEY);
    CREATE TABLE public.questions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),subject_code text,subject_name text,education_level_id text,question_status text,question_type text,difficulty text);
    CREATE TABLE public.user_states(user_id uuid,"group" varchar(50) NOT NULL DEFAULT 'SYSTEM',name varchar(50) NOT NULL,value varchar(255));
    CREATE TABLE public.question_versions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),question_id uuid,version_status text,version_number integer,question_text text,instruction text,stimulus_id uuid);
    CREATE TABLE public.question_stimuli(id uuid,title text,content_text text,file_url text,media_description text);
    CREATE TABLE public.question_options(question_version_id uuid,option_code text,option_text text,option_order integer,is_correct boolean);
    CREATE TABLE public.question_category_items(question_version_id uuid,item_number integer,item_text text,category_label text,correct_category text);
    CREATE TABLE public.exam_attempts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid,education_level text,grade integer,subject_name text,duration_minutes integer NOT NULL,total_questions integer,attempt_type varchar(10),started_at timestamptz,deadline_at timestamptz,attempt_status text DEFAULT 'IN_PROGRESS',correct_answers integer,score numeric,submitted_at timestamptz);
    CREATE UNIQUE INDEX uq_exam_attempts_active_user_grade_subject ON public.exam_attempts(user_id,grade,subject_name) WHERE attempt_status='IN_PROGRESS';
    CREATE TABLE public.exam_attempt_questions(attempt_id uuid,question_id uuid,question_version_id uuid,question_order integer,UNIQUE(attempt_id,question_id));
    CREATE TABLE public.exam_attempt_answers(attempt_id uuid,question_id uuid,answer_payload jsonb,answered_at timestamptz,UNIQUE(attempt_id,question_id));
    CREATE FUNCTION public.submit_exercise_attempt(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.resume_student_exercise(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.save_exercise_answer(p_attempt_id uuid,p_question_id uuid,p_answer_payload jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.resume_tka_tryout(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.submit_tka_attempt(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.save_tka_answer(p_attempt_id uuid,p_question_id uuid,p_answer_payload jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    INSERT INTO profiles(id,education_level,nickname,full_name) VALUES('${uid}','sd','Nina','Nina'),('${other}','sd','Raka','Raka');
    INSERT INTO auth.users(id,email_confirmed_at) VALUES('${uid}',now()),('${other}',now());
    INSERT INTO subjects(subject_code,name,education_level_id,is_active) VALUES
      ('mat-sd','Matematika','sd',true),
      ('fis-smp','Fisika','smp',true),
      ('old-sd','Mapel Nonaktif','sd',false);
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

  await db.exec(await sql('migration-gamification-common.sql'));
  await db.exec(await sql('migration-bossfight.sql'));
  const migration = await sql('migration-virtualpet.sql');
  await db.exec(migration);
  await db.exec(migration);
  await db.exec(await sql('migration_generic_exam_attempt.sql'));
  await db.exec(await sql('migration_generic_exam_attempt.sql'));
  const user = id => db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [id]);
  const rpc = async (action, payload = {}) => (await db.query('SELECT public.virtualpet($1,$2::jsonb) data', [action, JSON.stringify(payload)])).rows[0].data;
  const count = async table => Number((await db.query(`SELECT count(*) n FROM ${table}`)).rows[0].n);
  const rows = async statement => (await db.query(statement)).rows;
  const start = async (scenario = 'KUIZ') => (await rpc('start', { scenario })).session;
  const answers = (s, goodCount = s.total) => s.questions.map((q, i) => ({
    question_id: q.id,
    answer_payload: q.type === 'PGK_KATEGORI'
      ? { category_answers: Object.fromEntries(q.category_items.map(c => [c.item_number, i < goodCount ? ` ${q.answer_keys.category_answers[c.item_number].toUpperCase()} ` : (q.answer_keys.category_answers[c.item_number] === 'Benar' ? 'Salah' : 'Benar')])) }
      : { option_codes: i < goodCount ? [...q.answer_keys.option_codes].reverse() : ['A'] },
  }));
  const finish = (s, goodCount = s.total) => rpc('finish', { attempt_id: s.attempt_id, answers: answers(s, goodCount) });
  const bank = async (n = 15, subjectCode = 'mat-sd', subjectName = 'Matematika', level = 'sd') => {
    await db.query(`UPDATE questions SET question_status='DRAFT' WHERE subject_code=$1`, [subjectCode]);
    if (n <= 0) return;
    await db.query(`
      INSERT INTO questions(subject_code,subject_name,education_level_id,question_status,question_type,difficulty)
      SELECT $1,$2,$3,'PUBLISHED',(ARRAY['PG_TUNGGAL','PGK_MA','PGK_KATEGORI'])[1+i%3],CASE WHEN i%2=0 THEN ' Mudah ' ELSE 'Sedang' END FROM generate_series(1,$4::int) i`,
      [subjectCode, subjectName, level, n]
    );
    await db.query(`
      INSERT INTO question_versions(question_id,version_status,version_number,question_text,estimate_minutes)
      SELECT id,'PUBLISHED',1,'Frozen text',5 FROM questions WHERE question_status='PUBLISHED' AND subject_code=$1
        AND NOT EXISTS(SELECT 1 FROM question_versions v WHERE v.question_id=questions.id)`,
      [subjectCode]
    );
    await db.query(`
      INSERT INTO question_options SELECT v.id,'A','wrong',1,false FROM question_versions v JOIN questions q ON q.id=v.question_id
        WHERE q.question_status='PUBLISHED' AND q.subject_code=$1 AND q.question_type<>'PGK_KATEGORI'
        AND NOT EXISTS(SELECT 1 FROM question_options o WHERE o.question_version_id=v.id);
      `, [subjectCode]);
    await db.query(`
      INSERT INTO question_options SELECT v.id,'B','correct',2,true FROM question_versions v JOIN questions q ON q.id=v.question_id
        WHERE q.question_status='PUBLISHED' AND q.subject_code=$1 AND q.question_type<>'PGK_KATEGORI'
        AND NOT EXISTS(SELECT 1 FROM question_options o WHERE o.question_version_id=v.id AND o.option_code='B');
      `, [subjectCode]);
    await db.query(`
      INSERT INTO question_options SELECT v.id,'C','also correct',3,true FROM question_versions v JOIN questions q ON q.id=v.question_id
        WHERE q.question_status='PUBLISHED' AND q.subject_code=$1 AND q.question_type='PGK_MA'
        AND NOT EXISTS(SELECT 1 FROM question_options o WHERE o.question_version_id=v.id AND o.option_code='C');
      `, [subjectCode]);
    await db.query(`
      INSERT INTO question_category_items SELECT v.id,1,'Statement 1','Benar / Salah','Benar' FROM question_versions v JOIN questions q ON q.id=v.question_id
        WHERE q.question_status='PUBLISHED' AND q.subject_code=$1 AND q.question_type='PGK_KATEGORI'
        AND NOT EXISTS(SELECT 1 FROM question_category_items c WHERE c.question_version_id=v.id AND c.item_number=1);
      `, [subjectCode]);
    await db.query(`
      INSERT INTO question_category_items SELECT v.id,2,'Statement 2','Benar / Salah','Salah' FROM question_versions v JOIN questions q ON q.id=v.question_id
        WHERE q.question_status='PUBLISHED' AND q.subject_code=$1 AND q.question_type='PGK_KATEGORI'
        AND NOT EXISTS(SELECT 1 FROM question_category_items c WHERE c.question_version_id=v.id AND c.item_number=2);
      `, [subjectCode]);
  };
  let petId;

  await t.test('account gate, settings/tips, foundation mapping and adoption cannot reset inventory', async () => {
    await user(''); await assert.rejects(rpc('bootstrap'), /Active authenticated STUDENT/);
    await user(uid);
    for (const [column, value] of [['account_type', 'ADMIN'], ['account_status', 'inactive']]) {
      await db.query(`UPDATE profiles SET ${column}=$1 WHERE id=$2`, [value, uid]);
      await assert.rejects(rpc('bootstrap'), /Active authenticated STUDENT/);
      await db.query(`UPDATE profiles SET ${column}=$1 WHERE id=$2`, [column === 'account_type' ? 'STUDENT' : 'active', uid]);
    }
    await db.query('UPDATE auth.users SET banned_until=now()+interval \'1 day\' WHERE id=$1', [uid]);
    await assert.rejects(rpc('bootstrap'), /Active authenticated STUDENT/);
    await db.query('UPDATE auth.users SET banned_until=NULL,email_confirmed_at=NULL WHERE id=$1', [uid]);
    await assert.rejects(rpc('bootstrap'), /Active authenticated STUDENT/);
    await db.query('UPDATE auth.users SET email_confirmed_at=now() WHERE id=$1', [uid]);
    await db.exec(`INSERT INTO gamification_tips(application,message,is_active) VALUES('VIRTUALPET','Pet tip',true),('VIRTUALPET','Inactive',false),('BOSSFIGHT','Other',true)`);
    let b = await rpc('bootstrap');
    assert.equal(b.pet, null); assert.deepEqual(b.settings, { SHOW_TIPS: '1' }); assert.equal(b.tip.message, 'Pet tip');
    await rpc('bootstrap'); assert.equal(await count('user_settings'), 1);
    assert.equal((await rpc('settings', { settings: { SHOW_TIPS: '0' } })).tip, null);
    assert.equal((await rpc('bootstrap')).settings.SHOW_TIPS, '0');
    for (const settings of [{ SHOW_TIPS: true }, { SHOW_TIPS: '2' }, { SUBJECT: 'x' }]) await assert.rejects(rpc('settings', { settings }), /SHOW_TIPS/);
    await rpc('settings', { settings: { SHOW_TIPS: '1' } });
    b = await rpc('adopt', { pet_type: 'cat', pet_name: 'Milo' }); petId = b.pet.id;
    assert.equal(b.pet.pet_type, 'cat'); assert.equal(b.pet.pet_name, 'Milo'); assert.equal(b.pet.xp, 0); assert.equal(b.pet.level, 0);
    assert.deepEqual(b.inventory, { water: 0, rice: 0, apple: 0, donut: 0, cake: 0, vitamin: 0 });
    await assert.rejects(rpc('feed', { item: 'water' }), /empty/);
    await db.query('UPDATE virtual_pets SET hunger=70 WHERE id=$1', [petId]);
    b = await rpc('adopt', { pet_type: 'dog', pet_name: 'Milo2' }); assert.equal(b.pet.id, petId); assert.equal(b.pet.hunger, 70);
    await assert.rejects(rpc('start', { scenario: 'KUIZ', score: 100 }), /Unknown payload/);
  });

  await t.test('KUIZ uses SEDANG (+ MUDAH/empty fallback), PENYELAMATAN uses MUDAH, zero-question rollback, and deferred exam_attempt_questions persistence', async () => {
    await bank(0);
    const before = await count('exam_attempts');
    await assert.rejects(start('KUIZ'), /No published questions available/);
    assert.equal(await count('exam_attempts'), before); assert.equal(await count('private.virtualpet_sessions'), 0);

    // Populate SMP and inactive SD questions: must never leak into SD Matematika pool.
    await bank(10, 'fis-smp', 'Fisika', 'smp');
    await bank(10, 'old-sd', 'Mapel Nonaktif', 'sd');
    await bank(6, 'mat-sd', 'Matematika', 'sd');
    // Set 3 MUDAH, 2 SEDANG, 1 SULIT -> KUIZ ('SEDANG') must pick all 2 SEDANG first + 3 MUDAH fallback = 5 (never SULIT).
    await db.exec(`UPDATE questions SET difficulty='MUDAH' WHERE subject_code='mat-sd' AND question_status='PUBLISHED';
      UPDATE questions SET difficulty='SEDANG' WHERE id IN(SELECT id FROM questions WHERE subject_code='mat-sd' AND question_status='PUBLISHED' LIMIT 2);
      UPDATE questions SET difficulty='SULIT' WHERE id IN(SELECT id FROM questions WHERE subject_code='mat-sd' AND question_status='PUBLISHED' AND difficulty='MUDAH' LIMIT 1)`);
    const kuizPref = await start('KUIZ');
    assert.equal(kuizPref.total, 5);
    assert.equal(kuizPref.questions.filter(q => q.difficulty === 'SEDANG').length, 2);
    assert.ok(kuizPref.questions.every(q => q.difficulty !== 'SULIT'));
    await finish(kuizPref, 5);

    // Now leave only 3 non-SULIT questions -> KUIZ returns partial 3 as-is!
    await bank(5, 'mat-sd', 'Matematika', 'sd');
    await db.exec(`UPDATE questions SET difficulty='Sulit' WHERE id IN(SELECT id FROM questions WHERE subject_code='mat-sd' AND question_status='PUBLISHED' LIMIT 2)`);
    const partialSession = await start('KUIZ');
    assert.equal(partialSession.total, 3);
    assert.equal(partialSession.subject, 'Matematika');
    assert.ok(partialSession.questions.every(q => q.subject === 'Matematika' && ['MUDAH', 'SEDANG', ''].includes((q.difficulty || '').trim().toUpperCase())));

    // Before finish: exam_attempts.total_questions is 0 and exam_attempt_questions is empty!
    let partialExam = (await db.query('SELECT * FROM exam_attempts WHERE id=$1', [partialSession.attempt_id])).rows[0];
    assert.equal(partialExam.total_questions, 0);
    assert.equal(partialExam.subject_name, 'Matematika');
    assert.equal(partialExam.attempt_type, 'GAMIFICATION');
    assert.equal(partialExam.gamification_app, 'VirtualPet');
    assert.equal(Number((await db.query('SELECT count(*) n FROM exam_attempt_questions WHERE attempt_id=$1', [partialSession.attempt_id])).rows[0].n), 0);

    await finish(partialSession, 3);
    partialExam = (await db.query('SELECT * FROM exam_attempts WHERE id=$1', [partialSession.attempt_id])).rows[0];
    assert.equal(partialExam.total_questions, 3);
    assert.equal(partialExam.attempt_status, 'SUBMITTED');
    assert.equal(Number((await db.query('SELECT count(*) n FROM exam_attempt_questions WHERE attempt_id=$1', [partialSession.attempt_id])).rows[0].n), 3);
  });

  await t.test('latest published version wins; draft, malformed keys and unusable categories are excluded', async () => {
    await bank(6);
    await db.exec(`DELETE FROM question_options WHERE question_version_id IN(
      SELECT v.id FROM question_versions v JOIN questions q ON q.id=v.question_id WHERE q.subject_code='mat-sd' AND q.question_status='PUBLISHED' AND q.question_type='PGK_MA');
      UPDATE question_category_items SET correct_category='Unknown' WHERE question_version_id IN(
      SELECT v.id FROM question_versions v JOIN questions q ON q.id=v.question_id WHERE q.subject_code='mat-sd' AND q.question_status='PUBLISHED' AND q.question_type='PGK_KATEGORI')`);
    // Only the 2 PG_TUNGGAL questions remain usable out of 6.
    let s = await start('KUIZ');
    assert.equal(s.total, 2);
    await finish(s, 2);

    await bank(5);
    const id = (await db.query("SELECT id FROM questions WHERE subject_code='mat-sd' AND question_status='PUBLISHED' LIMIT 1")).rows[0].id;
    await db.query(`INSERT INTO question_versions(question_id,version_status,version_number,question_text,estimate_minutes)
      VALUES($1,'DRAFT',99,'Do not pick draft',100)`, [id]);
    s = await start('KUIZ');
    assert.equal(s.total, 5);
    assert.ok(s.questions.every(q => q.text === 'Frozen text'));
    await finish(s, 5);
  });

  await t.test('per-scenario attempt pointers on virtual_pets, room bootstrap without auto-open, random level subject and independent resume', async () => {
    await bank(8, 'mat-sd', 'Matematika', 'sd');
    await db.exec(`INSERT INTO subjects(subject_code,name,education_level_id,is_active) VALUES('ipa-sd','IPA','sd',true) ON CONFLICT DO NOTHING`);
    await bank(8, 'ipa-sd', 'IPA', 'sd');
    // Ensure both subjects have SEDANG/MUDAH so both KUIZ and HOTS have >=5 questions.
    await db.exec(`UPDATE questions SET difficulty='SEDANG' WHERE subject_code IN('mat-sd','ipa-sd') AND question_status='PUBLISHED'`);

    const firstQuiz = await rpc('start', { scenario: 'KUIZ' });
    assert.equal(firstQuiz.resumed, false);
    const s = firstQuiz.session;
    assert.equal(s.total, 5);
    assert.ok(['Matematika', 'IPA'].includes(s.subject));
    assert.ok(s.questions.every(q => q.subject === s.subject));
    assert.equal((await rpc('bootstrap')).session, null);

    let petRow = (await db.query('SELECT quiz_attempt_id,hots_attempt_id,saving_attempt_id FROM virtual_pets WHERE id=$1', [petId])).rows[0];
    assert.equal(petRow.quiz_attempt_id, s.attempt_id);

    const resumedQuiz = await rpc('start', { scenario: 'KUIZ' });
    assert.equal(resumedQuiz.resumed, true);
    assert.deepEqual(resumedQuiz.session, s);

    // Starting HOTS while KUIZ is still IN_PROGRESS creates a separate HOTS attempt without disturbing KUIZ!
    const firstHots = await rpc('start', { scenario: 'HOTS' });
    assert.equal(firstHots.resumed, false);
    assert.notEqual(firstHots.session.attempt_id, s.attempt_id);
    assert.equal(firstHots.session.scenario, 'HOTS');
    assert.equal(firstHots.session.total, 5);
    petRow = (await db.query('SELECT quiz_attempt_id,hots_attempt_id,saving_attempt_id FROM virtual_pets WHERE id=$1', [petId])).rows[0];
    assert.equal(petRow.quiz_attempt_id, s.attempt_id);
    assert.equal(petRow.hots_attempt_id, firstHots.session.attempt_id);
    assert.equal((await rpc('start', { scenario: 'HOTS' })).session.attempt_id, firstHots.session.attempt_id);
    assert.equal((await rpc('start', { scenario: 'KUIZ' })).session.attempt_id, s.attempt_id);

    await finish(firstHots.session, 0);
    const seenSubjects = new Set([s.subject, firstHots.session.subject]);
    for (let i = 0; i < 12 && seenSubjects.size < 2; i++) {
      const nextHots = (await rpc('start', { scenario: 'HOTS' })).session;
      seenSubjects.add(nextHots.subject);
      await finish(nextHots, 0);
    }
    assert.deepEqual(seenSubjects, new Set(['Matematika', 'IPA']));
    await db.exec(`UPDATE subjects SET is_active=false WHERE subject_code='ipa-sd'`);

    await user(other); await rpc('adopt', { pet_type: 'bird', pet_name: 'Other' });
    await assert.rejects(finish(s), /session unavailable/); assert.equal((await rpc('bootstrap')).session, null);
    await user(uid);
    const valid = answers(s); const bad = structuredClone(valid); bad[1] = bad[0];
    for (const type of new Set(s.questions.map(q => q.type))) {
      const position = s.questions.findIndex(q => q.type === type);
      const incomplete = structuredClone(valid);
      incomplete[position].answer_payload = type === 'PGK_KATEGORI' ? { category_answers: {} } : { option_codes: [] };
      await assert.rejects(rpc('finish', { attempt_id: s.attempt_id, answers: incomplete }), /Every question|Every category|Invalid option/);
      assert.equal((await db.query('SELECT attempt_status FROM exam_attempts WHERE id=$1', [s.attempt_id])).rows[0].attempt_status, 'IN_PROGRESS');
      assert.equal((await db.query('SELECT count(*)::int AS n FROM exam_attempt_answers WHERE attempt_id=$1', [s.attempt_id])).rows[0].n, 0);
    }
    await assert.rejects(rpc('finish', { attempt_id: s.attempt_id, answers: bad }), /Duplicate/);
    await assert.rejects(rpc('finish', { attempt_id: s.attempt_id, answers: valid.slice(1) }), /Exactly one/);
    const category = s.questions.find(q => q.type === 'PGK_KATEGORI');
    if (category) {
      const malformed = structuredClone(valid); malformed.find((a, i) => s.questions[i].type === 'PGK_KATEGORI').answer_payload = { category_answers: { 1: 'Benar' } };
      await assert.rejects(rpc('finish', { attempt_id: s.attempt_id, answers: malformed }), /Every category/);
    }
    const single = s.questions.find(q => q.type === 'PG_TUNGGAL');
    if (single) {
      const invalidOption = structuredClone(valid); invalidOption.find((a, i) => s.questions[i].type === 'PG_TUNGGAL').answer_payload = { option_codes: ['Z'] };
      await assert.rejects(rpc('finish', { attempt_id: s.attempt_id, answers: invalidOption }), /Invalid option/);
    }
    const foreign = structuredClone(valid); foreign[0].question_id = other;
    await assert.rejects(rpc('finish', { attempt_id: s.attempt_id, answers: foreign }), /frozen question pool/);

    // Current bank keys/text change after start; frozen pool remains authoritative on resume and finish.
    await db.exec("UPDATE question_options SET is_correct=NOT is_correct; UPDATE question_category_items SET correct_category='Salah'; UPDATE question_versions SET question_text='Changed'");
    assert.deepEqual((await rpc('start', { scenario: 'KUIZ' })).session, s);
    const r = await finish(s, 3); assert.equal(r.correct, 3); assert.equal(r.score, 60); assert.equal(r.passed, false);
  });

  await t.test('4/5 KUIZ passes, canonical results persist and replay never duplicates rewards', async () => {
    await db.exec('DELETE FROM gamification_log; UPDATE profiles SET xp_score=0; UPDATE virtual_pets SET xp_score=0,level=0; UPDATE virtual_pet_items SET water=0,rice=0,apple=0,donut=0,cake=0,vitamin=0;');
    await bank(5); const s = await start(); const r = await finish(s, 4);
    assert.equal(r.correct, 4); assert.equal(r.passed, true); assert.equal(r.score, 80); assert.equal(r.profile_xp, 1);
    assert.equal(r.inventory.water, 1); assert.equal(r.inventory.rice, 1); assert.equal(r.rewards.profile_xp, 1);
    assert.equal(r.pet.xp, 1); assert.equal(r.rewards.pet_xp, 1); assert.equal(r.pet.level, 0);
    assert.deepEqual(await rows('SELECT activity,xp_score FROM gamification_log'), [{ activity: 'Nina menyelesaikan quiz bersama Milo2.', xp_score: 1 }]);
    const exam = (await db.query('SELECT * FROM exam_attempts WHERE id=$1', [s.attempt_id])).rows[0];
    assert.equal(exam.attempt_type, 'GAMIFICATION'); assert.equal(exam.gamification_app, 'VirtualPet'); assert.equal(exam.subject_name, 'Matematika');
    assert.equal(exam.total_questions, 5); assert.equal(exam.attempt_status, 'SUBMITTED'); assert.equal(exam.correct_answers, 4); assert.equal(Number(exam.score), 80); assert.equal(exam.deadline_at, null);
    await db.exec(migration);
    const replay = await rpc('finish', { attempt_id: s.attempt_id });
    assert.deepEqual(replay.rewards, r.rewards); assert.deepEqual(replay.inventory, r.inventory); assert.equal(replay.profile_xp, 1); assert.equal(await count('gamification_log'), 1);
    const nextQuiz = await rpc('start', { scenario: 'KUIZ' });
    assert.equal(nextQuiz.resumed, false);
    assert.notEqual(nextQuiz.session.attempt_id, s.attempt_id);
    const petRow = (await db.query('SELECT quiz_attempt_id FROM virtual_pets WHERE id=$1', [petId])).rows[0];
    assert.equal(petRow.quiz_attempt_id, nextQuiz.session.attempt_id);
    await finish(nextQuiz.session, 0);
  });

  await t.test('HOTS prioritizes SULIT then falls back to SEDANG/empty (never MUDAH), two frozen snack draws and +5 XP', async () => {
    await bank(15);
    await db.exec(`UPDATE questions SET difficulty='MUDAH' WHERE subject_code='mat-sd' AND question_status='PUBLISHED';
      UPDATE questions SET difficulty='Sulit' WHERE id IN(SELECT id FROM questions WHERE subject_code='mat-sd' AND question_status='PUBLISHED' LIMIT 3);
      UPDATE questions SET difficulty='Sedang' WHERE id IN(SELECT id FROM questions WHERE subject_code='mat-sd' AND question_status='PUBLISHED' AND difficulty='MUDAH' LIMIT 2)`);
    const s = await start('HOTS');
    assert.equal(s.total, 5);
    assert.equal(s.questions.filter(q => q.difficulty === 'Sulit').length, 3);
    assert.equal(s.questions.filter(q => q.difficulty === 'Sedang').length, 2);
    const before = (await rpc('bootstrap')).inventory; const r = await finish(s, 4);
    assert.equal(r.passed, true); assert.equal(r.pet.xp, 6); assert.equal(r.rewards.pet_xp, 5); assert.equal(r.rewards.profile_xp, 5); assert.equal(r.snacks.length, 2);
    const snackNames = ['apple', 'donut', 'cake', 'vitamin'];
    assert.ok(r.snacks.every(x => snackNames.includes(x)));
    assert.equal(snackNames.reduce((sum, key) => sum + r.rewards[key], 0), 2);
    for (const key of snackNames) assert.equal(r.inventory[key] - before[key], r.rewards[key]);
    assert.equal((await rows('SELECT activity FROM gamification_log WHERE xp_score=5')).map(r => r.activity).join('|'), 'Nina menyelesaikan soal-soal HOTS bersama Milo2.');
    const replay = await finish(s, 0); assert.deepEqual(replay.snacks, r.snacks); assert.deepEqual(replay.inventory, r.inventory); assert.equal(replay.profile_xp, 6);
  });

  await t.test('rescue uses MUDAH (+ SEDANG/empty fallback), stores saving_attempt_id, resumes IN_PROGRESS, requires 8/10 and adds 50 capped at 100', async () => {
    await bank(15);
    await db.exec(`UPDATE questions SET difficulty='SEDANG' WHERE subject_code='mat-sd' AND question_status='PUBLISHED';
      UPDATE questions SET difficulty='MUDAH' WHERE id IN(SELECT id FROM questions WHERE subject_code='mat-sd' AND question_status='PUBLISHED' LIMIT 6);
      UPDATE questions SET difficulty='SULIT' WHERE id IN(SELECT id FROM questions WHERE subject_code='mat-sd' AND question_status='PUBLISHED' AND difficulty='SEDANG' LIMIT 3)`);
    await assert.rejects(start('PENYELAMATAN'), /Rescue requires a fainted pet/);
    await db.query("UPDATE virtual_pets SET hunger=0 WHERE id=$1", [petId]);
    const startedRescue = await rpc('start', { scenario: 'PENYELAMATAN' });
    assert.equal(startedRescue.resumed, false);
    let s = startedRescue.session;
    // All 6 MUDAH questions prioritized + 4 SEDANG fallback = 10, never SULIT!
    assert.equal(s.questions.filter(q => q.difficulty === 'MUDAH').length, 6);
    assert.ok(s.questions.every(q => q.difficulty !== 'SULIT'));
    assert.equal((await db.query('SELECT saving_attempt_id FROM virtual_pets WHERE id=$1', [petId])).rows[0].saving_attempt_id, s.attempt_id);
    const resumedRescue = await rpc('start', { scenario: 'PENYELAMATAN' });
    assert.equal(resumedRescue.resumed, true);
    assert.equal(resumedRescue.session.attempt_id, s.attempt_id);
    let r = await finish(s, 7);
    assert.equal(r.passed, false); assert.equal(r.rewards.profile_xp, 0);
    await db.query("UPDATE virtual_pets SET hunger=0,hydration=20,last_updated_at=clock_timestamp() AT TIME ZONE 'UTC' WHERE id=$1", [petId]);
    s = await start('PENYELAMATAN'); r = await finish(s, 8);
    assert.equal(r.total, 10); assert.equal(r.correct, 8); assert.equal(r.score, 80); assert.equal(r.passed, true);
    assert.equal(r.pet.hunger, 50); assert.equal(r.pet.hydration, 70); assert.equal(r.rewards.hunger, 50); assert.equal(r.rewards.hydration, 50); assert.equal(r.profile_xp, 8); assert.equal(r.pet.xp, 8); assert.equal(r.rewards.pet_xp, 2);
    assert.equal((await rows('SELECT activity FROM gamification_log WHERE xp_score=2')).map(r => r.activity).join('|'), 'Nina menyelamatkan Milo2 dari kepingsanan.');
    const replay = await finish(s); assert.equal(replay.pet.hydration, 70); assert.equal(replay.profile_xp, 8); assert.equal(await count('gamification_log'), 3);
  });

  await t.test('pet level advances every 10 XP and bootstrap reconciles existing XP', async () => {
    for (const [xp, level] of [[9, 0], [10, 1], [19, 1], [20, 2]]) {
      await db.query('UPDATE virtual_pets SET xp_score=$1 WHERE id=$2', [xp, petId]);
      assert.equal((await rpc('bootstrap')).pet.level, level);
    }
    await db.query('UPDATE virtual_pets SET xp_score=9 WHERE id=$1', [petId]);
    const session = await start('KUIZ');
    const result = await finish(session, 4);
    assert.equal(result.pet.xp, 10);
    assert.equal(result.pet.level, 1);
    assert.equal((await finish(session)).pet.xp, 10);
  });

  await t.test('decay carries fractional points/minutes, feed clamps without resetting carry', async () => {
    await db.query("UPDATE virtual_pets SET hunger=100,hydration=100,happiness=100,last_updated_at=(clock_timestamp() AT TIME ZONE 'UTC')-interval '1 minute 10 seconds' WHERE id=$1", [petId]);
    await db.query('UPDATE private.virtualpet_decay SET hunger_carry=0,hydration_carry=0 WHERE pet_id=$1', [petId]);
    let b = await rpc('bootstrap'); assert.equal(b.pet.hunger, 100); assert.equal(b.pet.hydration, 100);
    let d = (await db.query('SELECT * FROM private.virtualpet_decay WHERE pet_id=$1', [petId])).rows[0];
    assert.ok(Number(d.hunger_carry) > 0.066 && Number(d.hunger_carry) < 0.067); assert.equal(Number(d.hydration_carry), 0.1);
    const timestamp = b.pet.last_updated_at;
    await rpc('bootstrap');
    assert.deepEqual((await db.query('SELECT * FROM private.virtualpet_decay WHERE pet_id=$1', [petId])).rows[0], d);
    assert.equal((await rpc('bootstrap')).pet.last_updated_at, timestamp);
    await db.query("UPDATE virtual_pets SET last_updated_at=last_updated_at-interval '14 minutes' WHERE id=$1", [petId]);
    b = await rpc('bootstrap'); assert.equal(b.pet.hunger, 99); assert.equal(b.pet.hydration, 99);
    const waterBefore = b.inventory.water;
    b = await rpc('feed', { item: 'water' }); assert.equal(b.pet.hydration, 100); assert.equal(b.inventory.water, waterBefore - 1);
    d = (await db.query('SELECT * FROM private.virtualpet_decay WHERE pet_id=$1', [petId])).rows[0]; assert.equal(Number(d.hydration_carry), 0.5);
    await db.query("UPDATE virtual_pets SET last_updated_at=(clock_timestamp() AT TIME ZONE 'UTC')+interval '1 day' WHERE id=$1", [petId]);
    b = await rpc('bootstrap'); assert.equal(b.pet.hunger, 99);
    await db.query("UPDATE virtual_pets SET last_updated_at=(clock_timestamp() AT TIME ZONE 'UTC')-interval '100 hours' WHERE id=$1", [petId]);
    b = await rpc('bootstrap'); assert.equal(b.pet.hunger, 0); assert.equal(b.pet.hydration, 0); assert.equal(b.pet.status, 'fainted');
  });

  await t.test('generic RPC and direct exam guards protect active/finished attempts and both memberships', async () => {
    await bank(10); const s = await start(); const q = s.questions[0];
    for (const statement of ['SELECT public.submit_exam_attempt($1)', 'SELECT public.resume_exam_attempt($1)']) await assert.rejects(db.query(statement, [s.attempt_id]), /Use VirtualPet/);
    await assert.rejects(db.query('SELECT public.save_exam_answer($1,$2,$3::jsonb)', [s.attempt_id, q.id, JSON.stringify(answers(s)[0].answer_payload)]), /Use VirtualPet/);
    // Direct submit_gamification_attempt from outside public.virtualpet is also blocked by virtualpet_guard!
    await assert.rejects(db.query('SELECT public.submit_gamification_attempt($1,$2::jsonb)', [s.attempt_id, JSON.stringify(answers(s))]), /Use VirtualPet/);
    await db.query("SELECT set_config('virtualpet.writing_results','true',false)");
    for (const statement of [
      "UPDATE exam_attempts SET gamification_app=NULL WHERE id=$1",
      "DELETE FROM exam_attempts WHERE id=$1",
      "INSERT INTO exam_attempt_questions(attempt_id,question_id,question_version_id,question_order) SELECT $1,id,id,99 FROM questions LIMIT 1",
      "INSERT INTO exam_attempt_answers(attempt_id,question_id,answer_payload) SELECT $1,id,'{}'::jsonb FROM questions LIMIT 1",
    ]) await assert.rejects(db.query(statement, [s.attempt_id]), /Use VirtualPet/);
    await assert.rejects(db.exec("INSERT INTO exam_attempts(user_id,duration_minutes,attempt_type,gamification_app) VALUES('11111111-1111-1111-1111-111111111111',60,'GAMIFICATION','VirtualPet')"), /Use VirtualPet/);
    await assert.rejects(db.exec("INSERT INTO exam_attempts(user_id,duration_minutes,attempt_type,gamification_app) VALUES('11111111-1111-1111-1111-111111111111',60,'GAMIFICATION','VIRTUALPET')"), /Use VirtualPet/);
    const legacy = (await db.query("INSERT INTO exam_attempts(user_id,duration_minutes,attempt_type) VALUES($1,60,'TRYOUT') RETURNING id", [uid])).rows[0].id;
    await db.query('INSERT INTO exam_attempt_questions(attempt_id,question_id,question_version_id,question_order) VALUES($1,$2,$3,1)', [legacy, q.id, q.version]);
    await assert.rejects(db.query('UPDATE exam_attempt_questions SET attempt_id=$1 WHERE attempt_id=$2', [s.attempt_id, legacy]), /Use VirtualPet/);
    await finish(s, 0);
    await assert.rejects(db.query('DELETE FROM exam_attempt_questions WHERE attempt_id=$1', [s.attempt_id]), /Use VirtualPet/);
    await assert.rejects(db.query('UPDATE exam_attempt_questions SET attempt_id=gen_random_uuid() WHERE attempt_id=$1', [s.attempt_id]), /Use VirtualPet/);
    await assert.rejects(db.query('DELETE FROM exam_attempt_answers WHERE attempt_id=$1', [s.attempt_id]), /Use VirtualPet/);
    await db.exec('SET ROLE authenticated');
    for (const table of ['private.virtualpet_sessions', 'private.virtualpet_decay', 'public.virtual_pets', 'public.virtual_pet_items']) await assert.rejects(db.query(`SELECT * FROM ${table}`), /permission denied/);
    assert.equal((await rpc('bootstrap')).pet.id, petId);
    await db.exec('RESET ROLE');
  });

  await t.test('local-answers upgrade strips active keys, adds authoritative review, and is repeatable', async () => {
    // Jalankan migrasi SQL aktual dua kali: additive dan repeatable (CREATE OR REPLACE saja).
    const upgrade = async () => db.exec(await sql('migration-virtualpet-local-answers.sql'));
    await upgrade(); await upgrade();
    await bank(5);
    const s = await start('KUIZ');
    // Proyeksi sesi aktif: seluruh slot beku TANPA answer_keys/clue/explanation.
    assert.equal(s.questions.length, 5);
    for (const q of s.questions) { assert.equal(q.answer_keys, undefined); assert.equal(q.clue, undefined); assert.equal(q.explanation, undefined); assert.ok(Array.isArray(q.options)); }
    assert.doesNotMatch(JSON.stringify(s), /answer_keys|"clue"|explanation|is_correct/);
    // Kunci diambil dari pool privat (satu-satunya sumber kebenaran) untuk menyusun batch final.
    const parsePool = async attempt => {
      const raw = (await db.query('SELECT pool FROM private.virtualpet_sessions WHERE attempt_id=$1', [attempt])).rows[0].pool;
      return typeof raw === 'string' ? JSON.parse(raw) : raw;
    };
    const batchFor = pool => pool.map(q => ({ question_id: q.id, answer_payload: q.type === 'PGK_KATEGORI'
      ? { category_answers: Object.fromEntries(q.category_items.map(c => [c.item_number, q.answer_keys.category_answers[c.item_number]])) }
      : { option_codes: q.answer_keys.option_codes } }));
    const pool = await parsePool(s.attempt_id);
    const batch = batchFor(pool);
    // Satu RPC finish batch: dinilai otoritatif server + review beku dengan kunci terbuka.
    const r = await rpc('finish', { attempt_id: s.attempt_id, answers: batch });
    assert.equal(r.correct, 5); assert.equal(r.passed, true);
    assert.equal(r.review.length, 5);
    for (const record of r.review) {
      assert.equal(record.correct, true);
      assert.ok(record.question.answer_keys, 'kunci hanya terbuka setelah finalisasi');
      assert.equal(record.question.clue, undefined);
      assert.equal(record.is_timeout, false);
    }
    // Replay idempoten: hasil beku sama, tanpa reward/log ganda.
    const logsBefore = await count('gamification_log');
    const replay = await rpc('finish', { attempt_id: s.attempt_id, answers: batch });
    assert.deepEqual(replay.review, r.review); assert.deepEqual(replay.rewards, r.rewards);
    assert.equal(await count('gamification_log'), logsBefore);
    // Soal asing dan jawaban cacat ditolak sebelum ada penulisan; sesi tetap IN_PROGRESS.
    const second = await start('KUIZ');
    const foreign = structuredClone(batch); foreign[0].question_id = other;
    await assert.rejects(rpc('finish', { attempt_id: second.attempt_id, answers: foreign }), /frozen question pool/);
    const incomplete = structuredClone(batch);
    const categoryIndex = pool.findIndex(q => q.type === 'PGK_KATEGORI');
    if (categoryIndex >= 0) incomplete[categoryIndex].answer_payload = { category_answers: { 1: 'Benar' } };
    const singleIndex = pool.findIndex(q => q.type === 'PG_TUNGGAL');
    if (singleIndex >= 0) incomplete[singleIndex].answer_payload = { option_codes: ['Z'] };
    if (categoryIndex >= 0 || singleIndex >= 0) {
      await assert.rejects(rpc('finish', { attempt_id: second.attempt_id, answers: incomplete }), /Every category|Invalid option/);
      assert.equal((await db.query('SELECT attempt_status FROM exam_attempts WHERE id=$1', [second.attempt_id])).rows[0].attempt_status, 'IN_PROGRESS');
    }
    // Proyeksi sesi aktif sesi kedua juga bebas kunci (state lama tidak dipakai diam-diam).
    assert.doesNotMatch(JSON.stringify((await rpc('start', { scenario: 'KUIZ' })).session), /answer_keys/);
    await rpc('finish', { attempt_id: second.attempt_id, answers: batchFor(await parsePool(second.attempt_id)) });
  });
});
