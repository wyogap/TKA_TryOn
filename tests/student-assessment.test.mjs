import { execConsolidatedSql, readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

import { getHistoryTypeLabel } from '../src/lib/student/history.mjs';
import { getSubjectSessionConflict } from '../src/lib/student/subject-session.js';
import { isStrictMode, normalizeAttempt, rpcNames } from '../src/lib/m/cbt.mjs';
import { pickActiveAttempt } from '../src/lib/m/student-data.mjs';

const read = (rel) => readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');

const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.ASSESSMENT_PGLITE_MODULE || (existsSync(cached) ? cached : undefined);

test('helper modules support ASSESSMENT attempt type', () => {
  assert.equal(getHistoryTypeLabel({ attempt_type: 'ASSESSMENT' }), 'Penilaian Awal');
  assert.deepEqual(rpcNames('ASSESSMENT'), { save: 'save_exercise_answer', submit: 'submit_exercise_attempt' });
  assert.equal(isStrictMode('ASSESSMENT'), false);

  const normalized = normalizeAttempt({
    attempt_id: '11111111-1111-1111-1111-111111111111',
    attempt_type: 'ASSESSMENT',
    subject_name: 'Matematika',
    duration_minutes: 60,
    remaining_seconds: 123,
    questions: [{
      question_id: '22222222-2222-2222-2222-222222222222',
      question_type: 'PG_TUNGGAL',
      question_text: '1 + 1 = ?',
      question_order: 1,
      options: [{ option_code: 'A', option_text: '2' }],
    }],
    answers: {},
  });
  assert.equal(normalized.attemptType, 'ASSESSMENT');
  assert.equal(normalized.remainingSeconds, null);

  const conflict = getSubjectSessionConflict({
    status: 'SUBJECT_SESSION_ACTIVE',
    reason: 'EXISTING_SESSION',
    existing_session: {
      attempt_id: '11111111-1111-1111-1111-111111111111',
      attempt_type: 'ASSESSMENT',
      subject_name: 'Matematika',
      can_resume: true,
    },
  });
  assert.match(conflict.message, /penilaian awal/i);
  assert.equal(conflict.href, '/student/challenge?attemptId=11111111-1111-1111-1111-111111111111');

  const picked = pickActiveAttempt([{
    attempt_id: '11111111-1111-1111-1111-111111111111',
    attempt_type: 'ASSESSMENT',
    started_at: '2026-12-16T00:00:00Z',
  }]);
  assert.equal(picked?.attempt_type, 'ASSESSMENT');
});

test('UI pages and home CTAs wire Penilaian Awal routes and labels', () => {
  const desktopAssessment = read('src/app/student/assessment/page.js');
  assert.match(desktopAssessment, /get_student_assessment_subjects/);
  assert.match(desktopAssessment, /start_student_assessment/);
  assert.match(desktopAssessment, /Tidak ada batas waktu/);
  assert.match(desktopAssessment, /Mulai Penilaian/);

  const mobileAssessment = read('src/app/m/(app)/asesmen/page.js');
  assert.match(mobileAssessment, /StartSession mode="asesmen"/);

  const startSession = read('src/components/m/start-session.js');
  assert.match(startSession, /get_student_assessment_subjects/);
  assert.match(startSession, /start_student_assessment/);
  assert.match(startSession, /Mulai Penilaian/);
  assert.match(startSession, /Tidak ada batas waktu/);

  const studentHome = read('src/app/student/page.js');
  assert.match(studentHome, /get_student_assessment_subjects/);
  assert.match(studentHome, /href="\/student\/assessment"/);

  const mobileHome = read('src/app/m/(app)/beranda/page.js');
  assert.match(mobileHome, /get_student_assessment_subjects/);
  assert.match(mobileHome, /href="\/m\/asesmen"/);
});

test('disposable PostgreSQL: get_student_assessment_subjects & start_student_assessment selection rules', { skip: !modulePath }, async (t) => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = new PGlite();
  t.after(() => db.close());

  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE TABLE public.profiles(
      id uuid PRIMARY KEY,
      education_level text,
      is_subscribed boolean DEFAULT false,
      tryout_counter integer DEFAULT 0,
      school_id uuid
    );
    CREATE TABLE public.subjects(
      subject_code text PRIMARY KEY,
      name text NOT NULL,
      education_level_id text,
      is_active boolean DEFAULT true
    );
    CREATE TABLE public.tka_configurations(
      id serial PRIMARY KEY,
      tka_code text,
      subject_code text,
      education_level text,
      total_questions integer,
      duration_minutes integer,
      type text,
      is_default integer DEFAULT 1
    );
    CREATE TABLE public.questions(
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      subject_code text,
      grade integer,
      education_level_id text,
      theme text,
      topic text,
      difficulty text,
      question_type text DEFAULT 'PG_TUNGGAL',
      question_status text DEFAULT 'PUBLISHED'
    );
    CREATE TABLE public.question_versions(
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      question_id uuid REFERENCES public.questions(id),
      version_number integer DEFAULT 1,
      version_status text DEFAULT 'PUBLISHED',
      question_text text DEFAULT 'Soal',
      instruction text DEFAULT '',
      stimulus_id uuid
    );
    CREATE TABLE public.question_stimuli(
      id uuid PRIMARY KEY,
      title text,
      content_text text,
      file_url text,
      media_description text
    );
    CREATE TABLE public.question_options(
      id serial PRIMARY KEY,
      question_version_id uuid,
      option_code text,
      option_text text,
      option_order integer
    );
    CREATE TABLE public.question_category_items(
      id serial PRIMARY KEY,
      question_version_id uuid,
      item_number integer,
      item_text text,
      category_label text
    );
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
      started_at timestamptz DEFAULT clock_timestamp(),
      deadline_at timestamptz,
      correct_answers integer,
      score numeric(6,2),
      submitted_at timestamptz
    );
    CREATE TABLE public.exam_attempt_questions(
      attempt_id uuid,
      question_id uuid,
      question_version_id uuid,
      question_order integer,
      UNIQUE(attempt_id, question_id)
    );
    CREATE TABLE public.exam_attempt_answers(
      attempt_id uuid,
      question_id uuid,
      answer_payload jsonb,
      answered_at timestamptz,
      UNIQUE(attempt_id, question_id)
    );
    CREATE FUNCTION private.exam_answer_payload_is_valid(uuid, text, jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
    CREATE FUNCTION private.exam_answer_is_correct(uuid, text, jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
    CREATE FUNCTION public.get_setting(p_name text, p_group text DEFAULT 'SYSTEM') RETURNS text LANGUAGE sql AS $$ SELECT '0' $$;
    CREATE FUNCTION public.recalc_student_competency(uuid, uuid) RETURNS void LANGUAGE sql AS $$ SELECT NULL $$;
    CREATE FUNCTION public.recalc_school_competency(uuid, uuid) RETURNS void LANGUAGE sql AS $$ SELECT NULL $$;
    CREATE FUNCTION public.submit_tka_attempt(uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.save_tka_answer(uuid, uuid, jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE FUNCTION public.resume_tka_tryout(uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
  `);

  await execConsolidatedSql(db);
  await execConsolidatedSql(db);

  const studentId = '11111111-1111-1111-1111-111111111111';
  await db.query(`INSERT INTO public.profiles(id, education_level) VALUES($1, 'sd')`, [studentId]);
  await db.query(`
    INSERT INTO public.subjects(subject_code, name, education_level_id, is_active) VALUES
      ('matematika-sd', 'Matematika', 'sd', true),
      ('bahasa-indonesia-sd', 'Bahasa Indonesia', 'sd', true),
      ('ipa-smp', 'IPA', 'smp', true)
  `);

  // Matematika SD: 3 topik x (1 MUDAH + 1 SEDANG + 1 SULIT) + 30 ekstra SEDANG (harus pilih 3 MUDAH + 3 SEDANG per topik + 24 SEDANG acak = 30).
  for (let t = 1; t <= 3; t += 1) {
    for (const diff of ['MUDAH', 'SEDANG', 'SULIT']) {
      const { rows } = await db.query(
        `INSERT INTO public.questions(subject_code, grade, education_level_id, theme, topic, difficulty)
         VALUES('matematika-sd', 6, 'sd', 'Tema ' || $1, 'Topik ' || $1, $2) RETURNING id`,
        [t, diff],
      );
      await db.query(`INSERT INTO public.question_versions(question_id) VALUES($1)`, [rows[0].id]);
    }
  }
  for (let i = 1; i <= 30; i += 1) {
    const { rows } = await db.query(
      `INSERT INTO public.questions(subject_code, grade, education_level_id, theme, topic, difficulty)
       VALUES('matematika-sd', 6, 'sd', 'Tema 1', 'Topik 1', 'SEDANG') RETURNING id`,
    );
    await db.query(`INSERT INTO public.question_versions(question_id) VALUES($1)`, [rows[0].id]);
  }

  // Bahasa Indonesia SD: 20 topik x (1 MUDAH + 1 SEDANG) = 40 kandidat -> harus dipotong ke 30.
  for (let t = 1; t <= 20; t += 1) {
    for (const diff of ['MUDAH', 'SEDANG']) {
      const { rows } = await db.query(
        `INSERT INTO public.questions(subject_code, grade, education_level_id, theme, topic, difficulty)
         VALUES('bahasa-indonesia-sd', 6, 'sd', 'Tema ' || $1, 'Topik ' || $1, $2) RETURNING id`,
        [t, diff],
      );
      await db.query(`INSERT INTO public.question_versions(question_id) VALUES($1)`, [rows[0].id]);
    }
  }

  await db.query(`SELECT set_config('request.jwt.claim.sub', $1, false)`, [studentId]);

  // Kedua mapel SD muncul sebelum ada ASSESSMENT SUBMITTED.
  const initialSubjects = (await db.query(`SELECT public.get_student_assessment_subjects() AS res`)).rows[0].res;
  assert.deepEqual(initialSubjects.map((s) => s.subject_code), ['bahasa-indonesia-sd', 'matematika-sd']);

  // Mulai Matematika SD -> 30 soal, tanpa timer, ada 3 MUDAH + 27 SEDANG (0 SULIT).
  const mathStart = (await db.query(`SELECT public.start_student_assessment('matematika-sd') AS res`)).rows[0].res;
  assert.equal(mathStart.attempt_type, 'ASSESSMENT');
  assert.equal(mathStart.remaining_seconds, null);
  assert.equal(mathStart.total_questions, 30);
  assert.equal(mathStart.questions.length, 30);

  const mathDiffs = (await db.query(`
    SELECT q.difficulty, count(*)::int AS cnt
    FROM public.exam_attempt_questions aq
    JOIN public.questions q ON q.id = aq.question_id
    WHERE aq.attempt_id = $1
    GROUP BY q.difficulty
  `, [mathStart.attempt_id])).rows;
  const diffMap = Object.fromEntries(mathDiffs.map((r) => [r.difficulty, r.cnt]));
  assert.equal(diffMap.MUDAH, 3);
  assert.equal(diffMap.SEDANG, 27);
  assert.equal(diffMap.SULIT || 0, 0);

  // Save & submit lewat dispatcher generik.
  await db.query(`SELECT public.save_exam_answer($1, $2, '{"option_codes":["A"]}'::jsonb)`, [
    mathStart.attempt_id,
    mathStart.questions[0].question_id,
  ]);
  const submitted = (await db.query(`SELECT public.submit_exam_attempt($1) AS res`, [mathStart.attempt_id])).rows[0].res;
  assert.equal(submitted.status, 'SUBMITTED');

  // Setelah SUBMITTED, Matematika SD hilang dari daftar mapel Penilaian Awal.
  const afterMath = (await db.query(`SELECT public.get_student_assessment_subjects() AS res`)).rows[0].res;
  assert.deepEqual(afterMath.map((s) => s.subject_code), ['bahasa-indonesia-sd']);

  // Mulai Bahasa Indonesia SD (40 kandidat dari 20 topik) -> dipotong maksimal 30.
  const indoStart = (await db.query(`SELECT public.start_student_assessment('bahasa-indonesia-sd') AS res`)).rows[0].res;
  assert.equal(indoStart.total_questions, 30);
  assert.equal(indoStart.questions.length, 30);
});
