import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const sql = name => readFile(new URL(`../docs/database/${name}`, import.meta.url), 'utf8');
const specs = [['migration-start-tka-tryout.sql', 'submit_tka_attempt'], ['migration_generic_exam_attempt.sql', 'submit_exam_attempt'], ['migration-start-student-exercise.sql', 'submit_exercise_attempt'], ['migration-gamification-common.sql', 'submit_gamification_attempt']];
function body(source, name) {
  source = source.replace(/\r\n/g, '\n');
  return [...source.matchAll(new RegExp(`CREATE OR REPLACE FUNCTION public\\.${name}\\([\\s\\S]*?\\n(?:END \\$\\$;|\\$function\\$;|\\$\\$;)`, 'g'))].at(-1)[0];
}

test('additive migration mirrors canonical submit bodies exactly', async () => {
  const additive = await sql('migration-submit-attempt-counters.sql');
  for (const [file, name] of specs) assert.equal(body(additive, name), body(await sql(file), name));
  assert.doesNotMatch(additive, /(?:GRANT|REVOKE|DROP FUNCTION|RENAME)/);
  assert.doesNotMatch(body(additive, 'submit_exam_attempt'), /UPDATE public\.profiles|SET tryout_counter|SET gamification_counter/);
  for (const name of ['submit_tka_attempt', 'submit_exercise_attempt']) {
    const submit = body(additive, name);
    assert.equal((submit.match(/SET tryout_counter = COALESCE\(tryout_counter, 0\) \+ 1/g) || []).length, 1);
    assert.ok(submit.indexOf('UPDATE public.profiles') > submit.indexOf('IF NOT FOUND THEN', submit.indexOf('UPDATE public.exam_attempts')));
    assert.match(submit, /WHERE id = v_attempt\.user_id AND is_subscribed IS FALSE/);
  }
});

const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
const modulePath = process.env.SUBMIT_COUNTERS_PGLITE_MODULE || (existsSync(cached) ? cached : undefined);
test('disposable PostgreSQL: actual four submit RPCs and transactional counters', { skip: !modulePath }, async t => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated;
    CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE TABLE profiles(id uuid PRIMARY KEY, is_subscribed boolean, account_type text, tryout_counter integer, gamification_counter integer, school_id uuid);
    CREATE TABLE exam_attempts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid,attempt_type text,attempt_status text DEFAULT 'IN_PROGRESS',started_at timestamptz DEFAULT clock_timestamp(),duration_minutes integer DEFAULT 60,education_level text DEFAULT 'SD',total_questions integer DEFAULT 0,correct_answers integer,score numeric,submitted_at timestamptz);
    CREATE TABLE questions(id uuid PRIMARY KEY,question_type text,question_status text,education_level_id text,subject_code text);
    CREATE TABLE user_states(user_id uuid,"group" varchar(50) DEFAULT 'SYSTEM',name varchar(50),value varchar(255));
    CREATE TABLE question_versions(id uuid PRIMARY KEY,question_id uuid,version_status text,version_number integer);
    CREATE TABLE exam_attempt_questions(attempt_id uuid,question_id uuid,question_version_id uuid,question_order integer,UNIQUE(attempt_id,question_id));
    CREATE TABLE exam_attempt_answers(attempt_id uuid,question_id uuid,answer_payload jsonb,answered_at timestamptz,is_timeout boolean,UNIQUE(attempt_id,question_id));
    CREATE FUNCTION private.exam_answer_is_correct(uuid,text,jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
    CREATE FUNCTION private.exam_answer_payload_is_valid(uuid,text,jsonb) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
    INSERT INTO questions VALUES('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','PG_TUNGGAL','PUBLISHED','sd');
    INSERT INTO question_versions VALUES('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','PUBLISHED',1);
  `);
  await db.exec(await sql('migration-create-settings-table.sql'));
  await db.exec(await sql('migration-auto-calc-competency.sql'));
  await db.exec("UPDATE settings SET value='0'");
  // Use the LAST tryout definition, not the superseded one earlier in that file.
  const tryout = await sql('migration-start-tka-tryout.sql');
  await db.exec(body(tryout.slice(tryout.lastIndexOf('CREATE OR REPLACE FUNCTION public.submit_tka_attempt')), 'submit_tka_attempt'));
  const migration = await sql('migration-submit-attempt-counters.sql');
  await db.exec(migration);
  await db.exec(migration);
  await db.exec(`
    CREATE TABLE recalc_calls(seq serial, kind text, owner_id uuid, attempt_id uuid);
    CREATE FUNCTION public.recalc_student_competency(p_user_uid uuid,p_exam_attempt_uid uuid) RETURNS void LANGUAGE plpgsql SET search_path = public, pg_catalog AS $$
    BEGIN
      IF NOT EXISTS(SELECT 1 FROM exam_attempts WHERE id=p_exam_attempt_uid AND user_id=p_user_uid AND attempt_status='SUBMITTED') THEN RAISE EXCEPTION 'invalid student args/status'; END IF;
      INSERT INTO recalc_calls(kind,owner_id,attempt_id) VALUES('student',p_user_uid,p_exam_attempt_uid);
      IF current_setting('test.recalc_failure',true)='student' THEN RAISE EXCEPTION 'student failure'; END IF;
    END $$;
    CREATE FUNCTION public.recalc_school_competency(p_school_uid uuid,p_exam_attempt_uid uuid) RETURNS void LANGUAGE plpgsql SET search_path = public, pg_catalog AS $$
    BEGIN
      IF NOT EXISTS(SELECT 1 FROM exam_attempts a JOIN profiles p ON p.id=a.user_id WHERE a.id=p_exam_attempt_uid AND p.school_id=p_school_uid AND a.attempt_status='SUBMITTED') THEN RAISE EXCEPTION 'invalid school args/status'; END IF;
      INSERT INTO recalc_calls(kind,owner_id,attempt_id) VALUES('school',p_school_uid,p_exam_attempt_uid);
      IF current_setting('test.recalc_failure',true)='school' THEN RAISE EXCEPTION 'school failure'; END IF;
    END $$;
  `);
  for (const [rpc,type] of [['submit_tka_attempt','TRYOUT'],['submit_exercise_attempt','EXERCISE'],['submit_exercise_attempt','ASSIGNMENT'],['submit_exam_attempt','TRYOUT'],['submit_exam_attempt','EXERCISE'],['submit_exam_attempt','ASSIGNMENT'],['submit_gamification_attempt','GAMIFICATION']]) {
    for (const value of ['1','0',null,'TRUE','garbage']) {
      for (const school of [true,false]) {
        await t.test(`auto competency ${rpc}/${type} setting=${value} school=${school}`, async () => {
          await db.exec('TRUNCATE recalc_calls; DELETE FROM settings');
          if (value !== null) await db.query('INSERT INTO settings("group",name,value,type,options,description) VALUES(\'SYSTEM\',\'AUTO_CALC_COMPETENCY\',$1,\'BOOL\',\'\',\'\')',[value]);
          // An unrelated group must never enable automatic calculation.
          await db.exec("INSERT INTO settings(\"group\",name,value,type,options,description) VALUES('OTHER','AUTO_CALC_COMPETENCY','1','BOOL','','')");
          const owner = (await db.query('INSERT INTO profiles(id,is_subscribed,tryout_counter,gamification_counter,school_id) VALUES(gen_random_uuid(),false,0,0,CASE WHEN $1 THEN gen_random_uuid() ELSE NULL END) RETURNING id,school_id',[school])).rows[0];
          await db.query("SELECT set_config('request.jwt.claim.sub',$1,false)",[owner.id]);
          const attempt = (await db.query('INSERT INTO exam_attempts(user_id,attempt_type) VALUES($1,$2) RETURNING id',[owner.id,type])).rows[0].id;
          const submit = () => db.query(`SELECT public.${rpc}($1${type === 'GAMIFICATION' ? ',$2::jsonb' : ''})`, type === 'GAMIFICATION' ? [attempt,JSON.stringify([{question_id:'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',answer_payload:{},is_timeout:true}])] : [attempt]);
          const calls = async () => (await db.query('SELECT kind,owner_id,attempt_id FROM recalc_calls ORDER BY seq')).rows;
          const expected = value === '1' ? [{kind:'student',owner_id:owner.id,attempt_id:attempt},...(school ? [{kind:'school',owner_id:owner.school_id,attempt_id:attempt}] : [])] : [];
          if (value === '1') {
            for (const failure of school ? ['student','school'] : ['student']) {
              await db.query("SELECT set_config('test.recalc_failure',$1,false)",[failure]);
              await assert.rejects(submit, /failure/);
              assert.deepEqual(await calls(),[]);
              assert.equal((await db.query('SELECT attempt_status FROM exam_attempts WHERE id=$1',[attempt])).rows[0].attempt_status,'IN_PROGRESS');
              assert.deepEqual((await db.query('SELECT tryout_counter,gamification_counter FROM profiles WHERE id=$1',[owner.id])).rows[0],{tryout_counter:0,gamification_counter:0});
            }
          }
          await db.query("SELECT set_config('test.recalc_failure','',false)");
          await db.exec('BEGIN'); await submit(); assert.deepEqual(await calls(),expected); await db.exec('ROLLBACK');
          assert.deepEqual(await calls(),[]);
          await submit(); assert.deepEqual(await calls(),expected);
          await assert.rejects(submit); assert.deepEqual(await calls(),expected);
          assert.deepEqual((await db.query('SELECT tryout_counter,gamification_counter FROM profiles WHERE id=$1',[owner.id])).rows[0],{tryout_counter:type === 'GAMIFICATION' ? 0 : 1,gamification_counter:type === 'GAMIFICATION' ? 1 : 0});
        });
      }
    }
  }
  await db.exec("DELETE FROM settings; INSERT INTO settings(\"group\",name,value,type,options,description) VALUES('SYSTEM','AUTO_CALC_COMPETENCY','0','BOOL','','')");
  for (const [rpc, type] of [['submit_tka_attempt', 'TRYOUT'], ['submit_exam_attempt', 'TRYOUT'], ['submit_exercise_attempt', 'EXERCISE'], ['submit_exercise_attempt', 'ASSIGNMENT'], ['submit_exam_attempt', 'EXERCISE'], ['submit_exam_attempt', 'ASSIGNMENT'], ['submit_gamification_attempt', 'GAMIFICATION']]) {
    for (const subscribed of [false, true, null]) {
      for (const initial of [null, 4]) {
        await t.test(`${rpc}/${type} subscribed=${subscribed} counter=${initial}`, async () => {
          const owner = (await db.query('INSERT INTO profiles(id,is_subscribed,account_type,tryout_counter,gamification_counter) VALUES(gen_random_uuid(),$1,\'ADMIN\',$2,$2) RETURNING id', [subscribed, initial])).rows[0].id;
          await db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [owner]);
          const attempt = (await db.query('INSERT INTO exam_attempts(user_id,attempt_type) VALUES($1,$2) RETURNING id', [owner, type])).rows[0].id;
          const game = type === 'GAMIFICATION';
          const answers = JSON.stringify([{ question_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', answer_payload: {}, is_timeout: true }]);
          const submit = () => db.query(`SELECT public.${rpc}($1${game ? ',$2::jsonb' : ''}) AS result`, game ? [attempt, answers] : [attempt]);
          const counters = async () => (await db.query('SELECT tryout_counter,gamification_counter FROM profiles WHERE id=$1', [owner])).rows[0];
          // Failed auth/ownership must not mutate either counter or attempt.
          await db.query("SELECT set_config('request.jwt.claim.sub',gen_random_uuid()::text,false)");
          await assert.rejects(submit);
          assert.deepEqual(await counters(), { tryout_counter: initial, gamification_counter: initial });
          await db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [owner]);
          if (game) {
            await assert.rejects(db.query('SELECT public.submit_gamification_attempt($1,\'[]\'::jsonb)', [attempt]));
            assert.deepEqual(await counters(), { tryout_counter: initial, gamification_counter: initial });
          }
          // Outer transaction rollback also rolls back successful submission and debit.
          await db.exec('BEGIN');
          await submit();
          await db.exec('ROLLBACK');
          assert.deepEqual(await counters(), { tryout_counter: initial, gamification_counter: initial });
          assert.equal((await db.query('SELECT attempt_status FROM exam_attempts WHERE id=$1', [attempt])).rows[0].attempt_status, 'IN_PROGRESS');
          const result = (await submit()).rows[0].result;
          assert.equal(result.status, 'SUBMITTED');
          // Kontrak respons submit: plus subject & overall_score (user_states COMPETENCY, boleh null).
          assert.deepEqual(Object.keys(result).sort(), ['attempt_id','total_questions','correct_answers','incorrect_or_unanswered','score','status','submitted_after_deadline','subject','overall_score'].sort());
          assert.equal(result.subject, null, 'fixture soal tanpa subject_code menghasilkan subject null');
          assert.equal(result.overall_score, null);
          const expected = { tryout_counter: initial, gamification_counter: initial };
          expected[game ? 'gamification_counter' : 'tryout_counter'] = subscribed === false ? (initial ?? 0) + 1 : initial;
          assert.deepEqual(await counters(), expected);
          await assert.rejects(submit); // Preserve existing retry error contract.
          assert.deepEqual(await counters(), expected);
        });
      }
    }
  }
});
