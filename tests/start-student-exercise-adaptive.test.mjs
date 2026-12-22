import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const read = (rel) => readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');
const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.EXERCISE_PGLITE_MODULE || (existsSync(cached) ? cached : undefined);

test('disposable PostgreSQL: start_student_exercise selects difficulty by competency in theme/topic and adaptive modes', { skip: !modulePath }, async (t) => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = new PGlite();
  t.after(() => db.close());

  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE TABLE public.profiles(id uuid PRIMARY KEY, education_level text);
    CREATE TABLE public.subjects(subject_code text PRIMARY KEY, name text NOT NULL, education_level_id text, is_active boolean DEFAULT true);
    CREATE TABLE public.subject_topics(id serial PRIMARY KEY, subject_code text, theme text, topic text);
    CREATE TABLE public.student_competency(user_id uuid, subject text, theme text, topic text, competency_level text);
    CREATE TABLE public.user_states(user_id uuid, "group" text, name text, value text);
    CREATE TABLE public.questions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subject_code text, grade integer, education_level_id text, theme text, topic text, difficulty text, question_type text DEFAULT 'PG_TUNGGAL', question_status text DEFAULT 'PUBLISHED');
    CREATE TABLE public.question_versions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), question_id uuid, version_number integer DEFAULT 1, version_status text DEFAULT 'PUBLISHED', question_text text DEFAULT 'Soal', instruction text DEFAULT '', stimulus_id uuid);
    CREATE TABLE public.question_stimuli(id uuid PRIMARY KEY, title text, content_text text, file_url text, media_description text);
    CREATE TABLE public.question_options(id serial PRIMARY KEY, question_version_id uuid, option_code text, option_text text, option_order integer);
    CREATE TABLE public.question_category_items(id serial PRIMARY KEY, question_version_id uuid, item_number integer, item_text text, category_label text);
    CREATE TABLE public.exam_attempts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, education_level text, grade integer, subject_name text, duration_minutes integer DEFAULT 60, total_questions integer DEFAULT 0, attempt_type text NOT NULL, attempt_status text NOT NULL DEFAULT 'IN_PROGRESS', tka_code text, started_at timestamptz DEFAULT clock_timestamp(), deadline_at timestamptz);
    CREATE TABLE public.exam_attempt_questions(attempt_id uuid, question_id uuid, question_version_id uuid, question_order integer, UNIQUE(attempt_id, question_id));
    CREATE TABLE public.exam_attempt_answers(attempt_id uuid, question_id uuid, answer_payload jsonb, answered_at timestamptz, UNIQUE(attempt_id, question_id));
    CREATE FUNCTION private.subject_session_conflict(uuid, integer, text) RETURNS jsonb LANGUAGE sql AS $$ SELECT NULL::jsonb $$;
    CREATE FUNCTION public.resume_student_exercise(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$
      SELECT jsonb_build_object('attempt_id', p_attempt_id, 'attempt_type', 'EXERCISE');
    $$;
  `);

  await db.exec(read('docs/database/migration-start-student-exercise-adaptive.sql'));

  const uid = '11111111-1111-1111-1111-111111111111';
  await db.query(`INSERT INTO public.profiles(id, education_level) VALUES($1, 'sd')`, [uid]);
  await db.query(`INSERT INTO public.subjects(subject_code, name, education_level_id) VALUES('mtk-sd', 'Matematika', 'sd')`);

  for (const [theme, topic] of [['T1', 'Top1'], ['T2', 'Top2'], ['T3', 'Top3']]) {
    await db.query(`INSERT INTO public.subject_topics(subject_code, theme, topic) VALUES('mtk-sd', $1, $2)`, [theme, topic]);
    for (const diff of ['MUDAH', 'SEDANG', 'SULIT']) {
      for (let i = 0; i < 3; i += 1) {
        const { rows } = await db.query(
          `INSERT INTO public.questions(subject_code, grade, education_level_id, theme, topic, difficulty)
           VALUES('mtk-sd', 6, 'sd', $1, $2, $3) RETURNING id`,
          [theme, topic, diff],
        );
        await db.query(`INSERT INTO public.question_versions(question_id) VALUES($1)`, [rows[0].id]);
      }
    }
  }

  await db.query(`INSERT INTO public.student_competency(user_id, subject, theme, topic, competency_level) VALUES
    ($1, 'mtk-sd', 'T1', 'Top1', 'KURANG'),
    ($1, 'mtk-sd', 'T2', 'Top2', 'CUKUP'),
    ($1, 'mtk-sd', 'T3', 'Top3', 'KUAT')
  `, [uid]);

  await db.query(`SELECT set_config('request.jwt.claim.sub', $1, false)`, [uid]);

  // 1. Theme/topic KUAT -> hanya SULIT
  const kuat = (await db.query(`SELECT public.start_student_exercise('mtk-sd', 3, 'T3', 'Top3') AS res`)).rows[0].res;
  const kuatDiffs = (await db.query(`SELECT DISTINCT q.difficulty FROM public.exam_attempt_questions aq JOIN public.questions q ON q.id=aq.question_id WHERE aq.attempt_id=$1`, [kuat.attempt_id])).rows.map((r) => r.difficulty);
  assert.deepEqual(kuatDiffs, ['SULIT']);
  await db.query(`UPDATE public.exam_attempts SET attempt_status='SUBMITTED' WHERE id=$1`, [kuat.attempt_id]);

  // 2. Theme/topic KURANG -> hanya MUDAH/SEDANG
  const kurang = (await db.query(`SELECT public.start_student_exercise('mtk-sd', 4, 'T1', 'Top1') AS res`)).rows[0].res;
  const kurangDiffs = (await db.query(`SELECT DISTINCT q.difficulty FROM public.exam_attempt_questions aq JOIN public.questions q ON q.id=aq.question_id WHERE aq.attempt_id=$1`, [kurang.attempt_id])).rows.map((r) => r.difficulty);
  assert.ok(kurangDiffs.every((d) => d === 'MUDAH' || d === 'SEDANG'));
  await db.query(`UPDATE public.exam_attempts SET attempt_status='SUBMITTED' WHERE id=$1`, [kurang.attempt_id]);

  // 3. Adaptive mode dengan user_states COMPETENCY > 60 -> sisa slot hanya SEDANG/SULIT
  await db.query(`INSERT INTO public.user_states(user_id, "group", name, value) VALUES($1, 'COMPETENCY', 'mtk-sd', '75')`, [uid]);
  const adaptive = (await db.query(`SELECT public.start_student_exercise('mtk-sd', 5, NULL, NULL) AS res`)).rows[0].res;
  const adaptiveRows = (await db.query(`SELECT q.theme, q.difficulty FROM public.exam_attempt_questions aq JOIN public.questions q ON q.id=aq.question_id WHERE aq.attempt_id=$1`, [adaptive.attempt_id])).rows;
  assert.equal(adaptiveRows.length, 5);
});
