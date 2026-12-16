import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const read = (rel) => readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');
const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.SEPARATE_SESSIONS_PGLITE_MODULE || (existsSync(cached) ? cached : undefined);

test('disposable PostgreSQL: sessions are isolated by attempt_type across TRYOUT, ASSESSMENT, EXERCISE, ASSIGNMENT, GAMIFICATION', { skip: !modulePath }, async (t) => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = new PGlite();
  t.after(() => db.close());

  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE FUNCTION private.school_actor() RETURNS uuid LANGUAGE sql AS $$ SELECT auth.uid() $$;
    CREATE TABLE public.profiles(id uuid PRIMARY KEY, education_level text, is_subscribed boolean DEFAULT true);
    CREATE TABLE public.subjects(subject_code text PRIMARY KEY, name text NOT NULL, education_level_id text, is_active boolean DEFAULT true);
    CREATE TABLE public.tka_configurations(id serial PRIMARY KEY, tka_code text, subject_code text, education_level text, total_questions integer, duration_minutes integer, type text, is_default integer DEFAULT 1);
    CREATE TABLE public.tka_question_config(id serial PRIMARY KEY, tka_code text, theme text, topic text, no_of_questions integer);
    CREATE TABLE public.subject_topics(id serial PRIMARY KEY, subject_code text, theme text, topic text);
    CREATE TABLE public.student_competency(user_id uuid, subject text, theme text, topic text, competency_level text);
    CREATE TABLE public.questions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subject_code text, grade integer, education_level_id text, theme text, topic text, difficulty text, question_type text DEFAULT 'PG_TUNGGAL', question_status text DEFAULT 'PUBLISHED');
    CREATE TABLE public.question_versions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), question_id uuid, version_number integer DEFAULT 1, version_status text DEFAULT 'PUBLISHED', question_text text DEFAULT 'Soal', instruction text DEFAULT '', stimulus_id uuid);
    CREATE TABLE public.question_stimuli(id uuid PRIMARY KEY, title text, content_text text, file_url text, media_description text);
    CREATE TABLE public.question_options(id serial PRIMARY KEY, question_version_id uuid, option_code text, option_text text, option_order integer);
    CREATE TABLE public.question_category_items(id serial PRIMARY KEY, question_version_id uuid, item_number integer, item_text text, category_label text);
    CREATE TABLE public.exam_attempts(
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id uuid NOT NULL,
      education_level text,
      grade integer,
      subject_name text,
      duration_minutes integer DEFAULT 60,
      total_questions integer DEFAULT 0,
      attempt_type text NOT NULL,
      attempt_status text NOT NULL DEFAULT 'IN_PROGRESS',
      tka_code text,
      gamification_app text,
      started_at timestamptz DEFAULT clock_timestamp(),
      deadline_at timestamptz
    );
    CREATE UNIQUE INDEX uq_exam_attempts_active_user_grade_subject
      ON public.exam_attempts(user_id, grade, subject_name)
      WHERE attempt_status = 'IN_PROGRESS' AND attempt_type IS DISTINCT FROM 'GAMIFICATION';
    CREATE TABLE public.exam_attempt_questions(attempt_id uuid, question_id uuid, question_version_id uuid, question_order integer, UNIQUE(attempt_id, question_id));
    CREATE TABLE public.exam_attempt_answers(attempt_id uuid, question_id uuid, answer_payload jsonb, answered_at timestamptz, UNIQUE(attempt_id, question_id));
    CREATE FUNCTION public.learning_access_context() RETURNS jsonb LANGUAGE sql AS $$ SELECT '{"unrestricted":true,"subscribed":true}'::jsonb $$;
  `);

  await db.exec(read('docs/database/migration-start-tka-tryout.sql'));
  await db.exec(read('docs/database/migration-start-student-exercise.sql'));
  await db.exec(read('docs/database/migration-student-assessment.sql'));
  await db.exec(read('docs/database/migration-separate-sessions-by-type.sql'));

  const studentId = '11111111-1111-1111-1111-111111111111';
  await db.query(`INSERT INTO public.profiles(id, education_level) VALUES($1, 'sd')`, [studentId]);
  await db.query(`INSERT INTO public.subjects(subject_code, name, education_level_id) VALUES('matematika-sd', 'Matematika', 'sd')`);
  await db.query(`INSERT INTO public.tka_configurations(tka_code, subject_code, education_level, total_questions, duration_minutes, type) VALUES('TKA-MTK-SD', 'matematika-sd', 'sd', 1, 30, 'RANDOM')`);
  await db.query(`INSERT INTO public.tka_question_config(tka_code, theme, topic, no_of_questions) VALUES('TKA-MTK-SD', 'Tema 1', 'Topik 1', 1)`);
  await db.query(`INSERT INTO public.subject_topics(subject_code, theme, topic) VALUES('matematika-sd', 'Tema 1', 'Topik 1')`);
  const { rows: qRows } = await db.query(`INSERT INTO public.questions(subject_code, grade, education_level_id, theme, topic, difficulty) VALUES('matematika-sd', 6, 'sd', 'Tema 1', 'Topik 1', 'MUDAH') RETURNING id`);
  await db.query(`INSERT INTO public.question_versions(question_id) VALUES($1)`, [qRows[0].id]);

  await db.query(`SELECT set_config('request.jwt.claim.sub', $1, false)`, [studentId]);

  // 1. Mulai EXERCISE terlebih dahulu.
  const ex = (await db.query(`SELECT public.start_student_exercise('matematika-sd', 1, NULL, NULL) AS res`)).rows[0].res;
  assert.equal(ex.attempt_type, 'EXERCISE');

  // 2. Mulai TRYOUT saat EXERCISE masih IN_PROGRESS -> harus berhasil (tidak konflik!).
  const tryout = (await db.query(`SELECT public.start_tka_tryout('TKA-MTK-SD') AS res`)).rows[0].res;
  assert.equal(tryout.attempt_type, 'TRYOUT');
  assert.notEqual(tryout.attempt_id, ex.attempt_id);

  // 3. Mulai ASSESSMENT saat EXERCISE & TRYOUT masih IN_PROGRESS -> harus berhasil!
  const assessment = (await db.query(`SELECT public.start_student_assessment('matematika-sd') AS res`)).rows[0].res;
  assert.equal(assessment.attempt_type, 'ASSESSMENT');

  // 4. ASSIGNMENT & GAMIFICATION juga bisa aktif bersamaan untuk mapel yang sama.
  await db.query(`INSERT INTO public.exam_attempts(user_id, education_level, grade, subject_name, attempt_type) VALUES($1, 'SD', 6, 'Matematika', 'ASSIGNMENT')`, [studentId]);
  await db.query(`INSERT INTO public.exam_attempts(user_id, education_level, grade, subject_name, attempt_type, gamification_app) VALUES($1, 'SD', 6, 'Matematika', 'GAMIFICATION', 'BOSSFIGHT')`, [studentId]);
  await db.query(`INSERT INTO public.exam_attempts(user_id, education_level, grade, subject_name, attempt_type, gamification_app) VALUES($1, 'SD', 6, 'Matematika', 'GAMIFICATION', 'VIRTUALPET')`, [studentId]);

  // 5. Duplikat IN_PROGRESS pada tipe non-game yang sama tetap ditolak oleh unique index.
  await assert.rejects(
    db.query(`INSERT INTO public.exam_attempts(user_id, education_level, grade, subject_name, attempt_type) VALUES($1, 'SD', 6, 'Matematika', 'TRYOUT')`, [studentId]),
    /uq_exam_attempts_active_user_grade_subject/,
  );

  // 6. Memanggil start_tka_tryout lagi me-resume sesi TRYOUT yang ada.
  const resumedTryout = (await db.query(`SELECT public.start_tka_tryout('TKA-MTK-SD') AS res`)).rows[0].res;
  assert.equal(resumedTryout.resumed, true);
  assert.equal(resumedTryout.attempt_id, tryout.attempt_id);
});
