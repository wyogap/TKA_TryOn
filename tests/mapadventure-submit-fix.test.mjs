import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const read = (rel) => readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');
const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.MAPADVENTURE_PGLITE_MODULE || (existsSync(cached) ? cached : undefined);

test('disposable PostgreSQL: mapadventure submit action succeeds on gatekeeper without unknown payload field error', { skip: !modulePath }, async (t) => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = new PGlite();
  t.after(() => db.close());

  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE TABLE auth.users(id uuid PRIMARY KEY, email_confirmed_at timestamptz DEFAULT now(), deleted_at timestamptz, banned_until timestamptz);
    CREATE TABLE public.profiles(id uuid PRIMARY KEY, account_type text DEFAULT 'STUDENT', account_status text DEFAULT 'active', education_level text DEFAULT 'sd', nickname text DEFAULT 'Siswa', full_name text DEFAULT 'Siswa', xp_score integer DEFAULT 0);
    CREATE TABLE public.subjects(subject_code text PRIMARY KEY, name text NOT NULL, education_level_id text, is_active boolean DEFAULT true);
    CREATE TABLE public.subject_topics(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subject_code text, theme text, topic text, learning_material text DEFAULT '', learning_material_url text DEFAULT '');
    CREATE TABLE public.map_adventure_themes(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid, education_level text, subject_code text, theme text, order_number integer, status text DEFAULT 'UNLOCKED', completed_at timestamptz);
    CREATE TABLE public.map_adventure_topics(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid, theme_id uuid, education_level text, subject_code text, subject_topic_id uuid, theme text, topic text, order_number integer, material_status text DEFAULT 'COMPLETED', practice_status text DEFAULT 'COMPLETED', sidequest_status text DEFAULT 'UNLOCKED', gatekeeper_status text DEFAULT 'UNLOCKED', mysterychest_status text DEFAULT 'LOCKED', practice_attempt_id uuid, sidequest_attempt_id uuid, gatekeeper_attempt_id uuid, practice_stars integer DEFAULT 3, sidequest_stars integer DEFAULT 0, gatekeeper_stars integer DEFAULT 0, chest_reward jsonb, mysterychest_completed_at timestamptz);
    CREATE TABLE public.map_adventure_status(user_id uuid PRIMARY KEY, points integer DEFAULT 0, stars integer DEFAULT 0);
    CREATE TABLE public.map_adventure_tools(user_id uuid PRIMARY KEY, clue integer DEFAULT 2, freezetime integer DEFAULT 2, fiftyfifty integer DEFAULT 2);
    CREATE TABLE public.user_wallet(user_id uuid PRIMARY KEY, points integer DEFAULT 0);
    CREATE TABLE public.gamification_tips(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), application text, message text, is_active boolean DEFAULT true);
    CREATE TABLE public.map_adventure_logs(id serial PRIMARY KEY, user_id uuid, topic_attempt_id uuid, node_type text, exam_attempt_id uuid, stars integer);
    CREATE TABLE public.exam_attempts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid, education_level text, grade integer, subject_name text, duration_minutes integer, total_questions integer, attempt_type text, gamification_app text, attempt_status text DEFAULT 'IN_PROGRESS', started_at timestamptz DEFAULT clock_timestamp(), deadline_at timestamptz);
    CREATE TABLE private.mapadventure_reads(node_id uuid, user_id uuid, token uuid DEFAULT gen_random_uuid(), PRIMARY KEY(node_id, user_id));
    CREATE TABLE private.mapadventure_sessions(
      attempt_id uuid PRIMARY KEY,
      user_id uuid,
      node_id uuid,
      stage text,
      pool jsonb DEFAULT '[]'::jsonb,
      records jsonb DEFAULT '[]'::jsonb,
      tools jsonb DEFAULT '[]'::jsonb,
      effects jsonb DEFAULT '{}'::jsonb,
      question_ledger jsonb DEFAULT '{}'::jsonb,
      question_index integer DEFAULT 0,
      question_deadline_at timestamptz,
      feedback jsonb,
      result jsonb,
      writing_results boolean DEFAULT false
    );
    CREATE FUNCTION private.mapadventure_timer(uuid) RETURNS void LANGUAGE sql AS $$ SELECT NULL $$;
    CREATE FUNCTION private.mapadventure_settings(jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$ SELECT '{"SUBJECT":"Matematika","SHOW_TIPS":"0"}'::jsonb $$;
    CREATE FUNCTION private.mapadventure_seed(text, text, text) RETURNS void LANGUAGE sql AS $$ SELECT NULL $$;
    CREATE FUNCTION private.mapadventure_credit(integer, integer, text) RETURNS void LANGUAGE sql AS $$ SELECT NULL $$;
    CREATE FUNCTION private.mapadventure_progress(uuid, text, integer) RETURNS void LANGUAGE sql AS $$ SELECT NULL $$;
    CREATE FUNCTION private.mapadventure_draft_valid(jsonb, jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
    CREATE FUNCTION private.mapadventure_complete(jsonb, jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
    CREATE FUNCTION private.virtualpet_grade(jsonb, jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
    CREATE FUNCTION private.mapadventure_eliminated(uuid, text) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{"eliminated":["B"],"kind":"options"}'::jsonb $$;
    CREATE FUNCTION private.mapadventure_slot_complete(jsonb, jsonb, jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
    CREATE FUNCTION private.mapadventure_slot_grade(jsonb, jsonb, jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
    CREATE FUNCTION public.get_gamification_questions(uuid, integer, text, text, text, boolean) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{"questions":[]}'::jsonb $$;
    CREATE FUNCTION public.submit_gamification_attempt(p_attempt_id uuid, p_answers jsonb) RETURNS jsonb LANGUAGE sql AS $$
      SELECT jsonb_build_object('correct_answers', jsonb_array_length(p_answers), 'total_questions', jsonb_array_length(p_answers), 'score', 100);
    $$;
  `);

  await db.exec(read('docs/database/migration-fix-mapadventure-submit.sql'));

  const uid = '11111111-1111-1111-1111-111111111111';
  const themeId = '22222222-2222-2222-2222-222222222222';
  const nodeId = '33333333-3333-3333-3333-333333333333';
  const attemptId = '44444444-4444-4444-4444-444444444444';
  const q1 = '55555555-5555-5555-5555-555555555555';

  await db.query(`INSERT INTO auth.users(id) VALUES($1)`, [uid]);
  await db.query(`INSERT INTO public.profiles(id) VALUES($1)`, [uid]);
  await db.query(`INSERT INTO public.subjects(subject_code, name, education_level_id) VALUES('matematika-sd', 'Matematika', 'sd')`);
  await db.query(`INSERT INTO public.map_adventure_themes(id, user_id, education_level, subject_code, theme, order_number) VALUES($1, $2, 'sd', 'matematika-sd', 'Tema 1', 1)`, [themeId, uid]);
  await db.query(`INSERT INTO public.map_adventure_topics(id, user_id, theme_id, education_level, subject_code, theme, topic, order_number, gatekeeper_attempt_id) VALUES($1, $2, $3, 'sd', 'matematika-sd', 'Tema 1', 'Topik 1', 1, $4)`, [nodeId, uid, themeId, attemptId]);
  await db.query(`INSERT INTO public.exam_attempts(id, user_id, education_level, grade, subject_name, duration_minutes, total_questions, attempt_type, gamification_app) VALUES($1, $2, 'SD', 6, 'Matematika', 60, 1, 'GAMIFICATION', 'MAPADVENTURE')`, [attemptId, uid]);
  await db.query(`INSERT INTO private.mapadventure_sessions(attempt_id, user_id, node_id, stage, pool) VALUES($1, $2, $3, 'gatekeeper', $4::jsonb)`, [
    attemptId,
    uid,
    nodeId,
    JSON.stringify([{ id: q1, type: 'PG_TUNGGAL', options: [{ option_code: 'A' }, { option_code: 'B' }], answer_keys: { option_codes: ['A'] }, clue: 'Cek angka' }]),
  ]);

  await db.query(`SELECT set_config('request.jwt.claim.sub', $1, false)`, [uid]);

  const res = (await db.query(
    `SELECT public.mapadventure('submit', $1::jsonb) AS res`,
    [JSON.stringify({
      attempt_id: attemptId,
      answers: [{ question_id: q1, answer_payload: { option_codes: ['A'] } }],
      tools: [{ question_id: q1, tool: 'fiftyfifty' }],
    })],
  )).rows[0].res;

  assert.equal(res.result.passed, true);
  assert.equal(res.result.correct, 1);
  assert.equal(res.result.stars, 2);
});
