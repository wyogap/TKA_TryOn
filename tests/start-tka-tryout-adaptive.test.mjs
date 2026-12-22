import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const read = (rel) => readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');
const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.TRYOUT_PGLITE_MODULE || (existsSync(cached) ? cached : undefined);

test('disposable PostgreSQL: start_tka_tryout selects difficulty by user_states COMPETENCY score', { skip: !modulePath }, async (t) => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = new PGlite();
  t.after(() => db.close());

  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE FUNCTION private.school_actor() RETURNS uuid LANGUAGE sql AS $$ SELECT auth.uid() $$;
    CREATE TABLE public.profiles(id uuid PRIMARY KEY, education_level text);
    CREATE TABLE public.subjects(subject_code text PRIMARY KEY, name text NOT NULL, education_level_id text, is_active boolean DEFAULT true);
    CREATE TABLE public.tka_configurations(tka_code text PRIMARY KEY, subject_code text, education_level text, total_questions integer, duration_minutes integer, type text);
    CREATE TABLE public.tka_question_config(id serial PRIMARY KEY, tka_code text, theme text, topic text, no_of_questions integer);
    CREATE TABLE public.tka_question_set(tka_code text, question_code text);
    CREATE TABLE public.user_states(user_id uuid, "group" text, name text, value text);
    CREATE TABLE public.questions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subject_code text, grade integer, education_level_id text, theme text, topic text, difficulty text, question_code text, question_type text DEFAULT 'PG_TUNGGAL', question_status text DEFAULT 'PUBLISHED');
    CREATE TABLE public.question_versions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), question_id uuid, version_number integer DEFAULT 1, version_status text DEFAULT 'PUBLISHED', question_text text DEFAULT 'Soal', instruction text DEFAULT '', stimulus_id uuid);
    CREATE TABLE public.exam_attempts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, education_level text, grade integer, subject_name text, duration_minutes integer DEFAULT 60, total_questions integer DEFAULT 0, attempt_type text NOT NULL, attempt_status text NOT NULL DEFAULT 'IN_PROGRESS', tka_code text, started_at timestamptz DEFAULT clock_timestamp(), deadline_at timestamptz);
    CREATE TABLE public.exam_attempt_questions(attempt_id uuid, question_id uuid, question_version_id uuid, question_order integer, UNIQUE(attempt_id, question_id));
    CREATE FUNCTION private.subject_session_conflict(uuid, integer, text) RETURNS jsonb LANGUAGE sql AS $$ SELECT NULL::jsonb $$;
    CREATE FUNCTION public.learning_access_context() RETURNS jsonb LANGUAGE sql AS $$ SELECT '{"unrestricted":true}'::jsonb $$;
    CREATE FUNCTION public.resume_tka_tryout(p_attempt_id uuid) RETURNS jsonb LANGUAGE sql AS $$
      SELECT jsonb_build_object('attempt_id', p_attempt_id, 'attempt_type', 'TRYOUT');
    $$;
  `);

  await db.exec(read('docs/database/migration-start-tka-tryout-adaptive.sql'));

  const uid = '11111111-1111-1111-1111-111111111111';
  await db.query(`INSERT INTO public.profiles(id, education_level) VALUES($1, 'sd')`, [uid]);
  await db.query(`INSERT INTO public.subjects(subject_code, name, education_level_id) VALUES('mtk-sd', 'Matematika', 'sd')`);
  await db.query(`INSERT INTO public.tka_configurations VALUES('TKA-MTK-SD', 'mtk-sd', 'sd', 4, 30, 'RANDOM')`);
  await db.query(`INSERT INTO public.tka_question_config(tka_code, theme, topic, no_of_questions) VALUES('TKA-MTK-SD', 'T1', 'Top1', 2)`);

  for (const diff of ['MUDAH', 'SEDANG', 'SULIT']) {
    for (let i = 0; i < 4; i += 1) {
      const theme = i < 2 ? 'T1' : 'T2';
      const topic = i < 2 ? 'Top1' : 'Top2';
      const { rows } = await db.query(
        `INSERT INTO public.questions(subject_code, grade, education_level_id, theme, topic, difficulty)
         VALUES('mtk-sd', 6, 'sd', $1, $2, $3) RETURNING id`,
        [theme, topic, diff],
      );
      await db.query(`INSERT INTO public.question_versions(question_id) VALUES($1)`, [rows[0].id]);
    }
  }

  await db.query(`SELECT set_config('request.jwt.claim.sub', $1, false)`, [uid]);

  // 1. Belum ada user_states -> <= 60 -> hanya MUDAH/SEDANG
  const low = (await db.query(`SELECT public.start_tka_tryout('TKA-MTK-SD') AS res`)).rows[0].res;
  const lowDiffs = (await db.query(`SELECT DISTINCT q.difficulty FROM public.exam_attempt_questions aq JOIN public.questions q ON q.id=aq.question_id WHERE aq.attempt_id=$1`, [low.attempt_id])).rows.map((r) => r.difficulty);
  assert.ok(lowDiffs.every((d) => d === 'MUDAH' || d === 'SEDANG'));
  await db.query(`UPDATE public.exam_attempts SET attempt_status='SUBMITTED' WHERE id=$1`, [low.attempt_id]);

  // 2. user_states COMPETENCY > 60 -> hanya SEDANG/SULIT
  await db.query(`INSERT INTO public.user_states(user_id, "group", name, value) VALUES($1, 'COMPETENCY', 'mtk-sd', '80')`, [uid]);
  const high = (await db.query(`SELECT public.start_tka_tryout('TKA-MTK-SD') AS res`)).rows[0].res;
  const highDiffs = (await db.query(`SELECT DISTINCT q.difficulty FROM public.exam_attempt_questions aq JOIN public.questions q ON q.id=aq.question_id WHERE aq.attempt_id=$1`, [high.attempt_id])).rows.map((r) => r.difficulty);
  assert.ok(highDiffs.every((d) => d === 'SEDANG' || d === 'SULIT'));
});
