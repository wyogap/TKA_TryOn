import { createPglite } from './helpers/pglite.mjs';
import { execConsolidatedSql, readConsolidatedSql, splitStatements } from './helpers/consolidated-sql.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

// Local disposable PostgreSQL WASM only. Never consumes application DB credentials.
const modulePath = process.env.MAPADVENTURE_PGLITE_MODULE || 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
test('MapAdventure actual PostgreSQL migrations and transactional RPC contract', async t => {
  const { PGlite } = await import(pathToFileURL(modulePath).href);
  const db = await createPglite(); t.after(() => db.close());
  const sql = name => readFile(new URL(`../docs/database/${name}`, import.meta.url), 'utf8');
  const uid = '11111111-1111-1111-1111-111111111111';
  const other = '22222222-2222-2222-2222-222222222222';
  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated; CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    CREATE TABLE auth.users(id uuid PRIMARY KEY,email_confirmed_at timestamptz,deleted_at timestamptz,banned_until timestamptz);
    CREATE TABLE profiles(id uuid PRIMARY KEY,education_level text,nickname text DEFAULT 'Nina',full_name text DEFAULT 'Nina Lengkap',account_type text DEFAULT 'STUDENT',account_status text DEFAULT 'active');
    CREATE TABLE subjects(subject_code text PRIMARY KEY,name text,education_level_id text,is_active boolean DEFAULT true);
    CREATE TABLE questions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),subject_code text,subject_name text,education_level_id text,theme varchar(255),topic varchar(255),material text,sub_material text,question_status text,question_type text,difficulty text);
    CREATE TABLE public.user_states(user_id uuid,"group" varchar(50) NOT NULL DEFAULT 'SYSTEM',name varchar(50) NOT NULL,value varchar(255));
    CREATE TABLE question_versions(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),question_id uuid,version_status text,version_number integer,question_text text,instruction text,stimulus_id uuid);
    CREATE TABLE question_stimuli(id uuid,title text,content_text text,file_url text,media_description text);
    CREATE TABLE question_options(question_version_id uuid,option_code text,option_text text,option_order integer,is_correct boolean);
    CREATE TABLE question_category_items(question_version_id uuid,item_number integer,item_text text,category_label text,correct_category text);
    CREATE TABLE exam_attempts(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid,education_level text,grade integer,subject_name text,duration_minutes integer NOT NULL,total_questions integer,attempt_type varchar(20),started_at timestamptz,deadline_at timestamptz,attempt_status text DEFAULT 'IN_PROGRESS',correct_answers integer,score numeric,submitted_at timestamptz);
    CREATE TABLE exam_attempt_questions(attempt_id uuid,question_id uuid,question_version_id uuid,question_order integer,UNIQUE(attempt_id,question_id));
    CREATE TABLE exam_attempt_answers(attempt_id uuid,question_id uuid,answer_payload jsonb,answered_at timestamptz,UNIQUE(attempt_id,question_id));
    CREATE TABLE private.bossfight_sessions(attempt_id uuid);
    INSERT INTO auth.users VALUES('${uid}',now(),NULL,NULL),('${other}',now(),NULL,NULL);
    INSERT INTO profiles(id,education_level) VALUES('${uid}','sd'),('${other}','sd');
    INSERT INTO subjects(subject_code,name,education_level_id) VALUES('mat-sd','Matematika','sd'),('mat-smp','Matematika','smp'),('ipa-sd','IPA','sd');
  `);
  await execConsolidatedSql(db);
  // Account fields required by shared submit counter contract.
  await db.exec("ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_subscribed boolean DEFAULT false; ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS tryout_counter integer DEFAULT 0; ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS gamification_counter integer DEFAULT 0;");
  await execConsolidatedSql(db);
  const stage1 = await sql('02-functions.sql');
  await db.exec(stage1.slice(stage1.indexOf('CREATE OR REPLACE FUNCTION private.exam_answer_payload_is_valid'), stage1.indexOf('REVOKE ALL ON FUNCTION private.exam_answer_payload_is_valid')));
  await execConsolidatedSql(db);
  // Real settings reader; disable auto recalc in game-only fixtures.
  await execConsolidatedSql(db);
  await execConsolidatedSql(db);
  await db.exec("UPDATE public.settings SET value='0'");

  await execConsolidatedSql(db);
  await execConsolidatedSql(db);
  await execConsolidatedSql(db);
  await execConsolidatedSql(db);
  // Reproduce the deployed subject-wide active index absent from the old fixture.
  await db.exec(`DROP INDEX IF EXISTS public.uq_exam_attempts_active_user_grade_subject;
    CREATE UNIQUE INDEX uq_exam_attempts_active_user_grade_subject
    ON public.exam_attempts(user_id,grade,subject_name)
    WHERE attempt_status='IN_PROGRESS'`);
  const migration = await sql('02-functions.sql');
  const timingMigration = await sql('02-functions.sql');
  await db.exec(migration); await db.exec(migration);
  await db.exec(timingMigration); await db.exec(timingMigration);
  await execConsolidatedSql(db);
  await t.test('legacy subject uniqueness converges to the canonical GAMIFICATION-excluded index on rerun', async () => {
    const index = (await db.query(`SELECT pg_get_indexdef('public.uq_exam_attempts_active_user_grade_subject'::regclass) ddl`)).rows[0].ddl;
    assert.match(index, /GAMIFICATION/);
    assert.doesNotMatch(index, /MAPADVENTURE/);
    await db.exec('BEGIN');
    try {
      await db.exec(`INSERT INTO exam_attempts(user_id,grade,subject_name,duration_minutes)
        VALUES('${uid}',6,'Index regression',60)`);
      await assert.rejects(db.exec(`INSERT INTO exam_attempts(user_id,grade,subject_name,duration_minutes)
        VALUES('${uid}',6,'Index regression',60)`), /uq_exam_attempts_active_user_grade_subject/);
    } finally { await db.exec('ROLLBACK'); }
  });
  // Fixture boleh mengubah metadata soal beku; guard a02 di-bypass via flag sesi ini.
  await db.exec("SET app.allow_import_update='1'");
  const user = id => db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [id]);
  let isolated = false;
  t.afterEach(async () => { if(isolated) { await db.exec('ROLLBACK'); isolated=false; } });
  const rpc = async (a, p = {}) => {
    if (isolated) await db.exec('SAVEPOINT rpc_test');
    try {
      const data=(await db.query('SELECT public.mapadventure($1,$2::jsonb) data', [a, JSON.stringify(p)])).rows[0].data;
      if (p.attempt_id && data.session) assert.equal(data.session.attempt_id,p.attempt_id, 'explicit operation must return the selected attempt, never another unfinished session');
      if (isolated) await db.exec('RELEASE SAVEPOINT rpc_test');
      return data;
    } catch(error) {
      if (isolated) await db.exec('ROLLBACK TO SAVEPOINT rpc_test; RELEASE SAVEPOINT rpc_test');
      throw error;
    }
  };
  const rows = async (q, p = []) => (await db.query(q, p)).rows;
  const count = async table => Number((await rows(`SELECT count(*) n FROM ${table}`))[0].n);
  const open = async nodeId => (await rpc('material', { nodeId })).material;
  const read = async nodeId => rpc('read_complete', { nodeId, readToken: (await open(nodeId)).readToken });
  const start = async (nodeId, stage) => (await rpc('start', { nodeId, stage })).session;
  const resume = async s => (await rpc('bootstrap', { attempt_id: s.attempt_id })).session;
  const navigate = async (s, direction) => (await rpc(direction, { attempt_id: s.attempt_id, question_id: s.question.id })).session;
  // Update the authoritative slot ledger, not just the compatibility current-clock column.
  const expire = s => db.query(`UPDATE private.mapadventure_sessions SET
    question_ledger=jsonb_set(question_ledger,ARRAY[question_index::text,'deadline_at'],to_jsonb(clock_timestamp()-interval '1 hour')),
    question_deadline_at=clock_timestamp()-interval '1 hour' WHERE attempt_id=$1`, [s.attempt_id]);
  const good = q => q.type === 'PGK_KATEGORI' ? { category_answers: { 1: ' benar ', 2: 'SALAH' } } : { option_codes: q.type === 'PGK_MA' ? ['C', 'B'] : ['B'] };
  const wrong = q => q.type === 'PGK_KATEGORI' ? { category_answers: { 1: 'Salah', 2: 'Benar' } } : { option_codes: ['A'] };
  const acknowledge = async r => r.session && r.session.index < r.session.total - 1 ? { ...await rpc('next', { attempt_id: r.session.attempt_id, question_id: r.session.question.id }), answer: r.answer } : r;
  const answer = async (s, payload = good(s.question)) => acknowledge(await rpc('answer', { attempt_id: s.attempt_id, question_id: s.question.id, answer_payload: payload }));
  const complete = s => rpc('complete_node', { attempt_id: s.attempt_id });
  const finish = async (s, goodCount = s.total) => {
    // The cursor remains on a real question during feedback and after the last answer.
    // Walk bounded slots, including unanswered slots skipped earlier, without rewriting records.
    for (let visits = 0; s.answered < s.total; visits++) {
      assert.ok(visits < s.total * 3, 'finish must make progress through unanswered slots');
      if (!s.feedback) {
        const atLast = s.index === s.total - 1;
        s = (await answer(s, s.index < goodCount ? good(s.question) : wrong(s.question))).session;
        if (atLast && s.answered < s.total) while (s.index > 0) s = await navigate(s, 'previous');
      }
      else if (s.index === s.total - 1) {
        while (s.index > 0) s = await navigate(s, 'previous');
      } else s = await navigate(s, 'next');
    }
    return complete(s);
  };
  const use = (s, tool) => rpc('use_tool', { attempt_id: s.attempt_id, question_id: s.question.id, tool });
  const seedBank = async () => db.exec(`
    -- Legacy labels deliberately disagree: only current theme/topic may select a pool.
    INSERT INTO questions(subject_code,subject_name,education_level_id,theme,topic,material,sub_material,question_status,question_type,difficulty)
    SELECT c.subject_code,'Matematika',CASE WHEN c.subject_code='mat-smp' THEN 'smp' ELSE 'sd' END,c.theme,c.topic,'Legacy material','Legacy sub material','PUBLISHED',
      (ARRAY['PG_TUNGGAL','PGK_MA','PGK_KATEGORI'])[1+(i%3)],CASE WHEN i<=2 THEN 'MUDAH' WHEN i<=6 THEN 'SEDANG' WHEN i<=8 THEN 'SUSAH' ELSE 'SULIT' END
    FROM subject_topics c CROSS JOIN generate_series(1,12) i;
    INSERT INTO question_versions(question_id,version_status,version_number,question_text,clue,is_current)
    SELECT id,'PUBLISHED',1,'Frozen question','Frozen clue',true FROM questions;
    INSERT INTO question_options SELECT v.id,x.code,x.code,x.ord,x.code IN('B','C') AND (q.question_type='PGK_MA' OR x.code='B')
      FROM question_versions v JOIN questions q ON q.id=v.question_id CROSS JOIN (VALUES('A',1),('B',2),('C',3),('D',4)) x(code,ord) WHERE q.question_type<>'PGK_KATEGORI';
    INSERT INTO question_category_items SELECT v.id,x.i,'Statement','Benar / Salah',x.answer FROM question_versions v JOIN questions q ON q.id=v.question_id
      CROSS JOIN (VALUES(1,'Benar'),(2,'Salah')) x(i,answer) WHERE q.question_type='PGK_KATEGORI';
  `);
  let nodeId;
  await t.test('active STUDENT gate, persistent settings/tip, authoritative subject/level, seed idempotency', async () => {
    await user(''); await assert.rejects(rpc('bootstrap'), /Active authenticated STUDENT/); await user(uid);
    for (const [col, bad, reset] of [['account_type','ADMIN','STUDENT'],['account_status','inactive','active']]) {
      await db.query(`UPDATE profiles SET ${col}=$1 WHERE id=$2`, [bad, uid]); await assert.rejects(rpc('bootstrap'), /Active authenticated STUDENT/);
      await db.query(`UPDATE profiles SET ${col}=$1 WHERE id=$2`, [reset, uid]);
    }
    for (const change of ['email_confirmed_at=NULL',"banned_until=now()+interval '1 day'",'deleted_at=now()']) {
      await db.exec(`UPDATE auth.users SET ${change} WHERE id='${uid}'`); await assert.rejects(rpc('bootstrap'), /Active authenticated STUDENT/);
      await db.exec(`UPDATE auth.users SET email_confirmed_at=now(),banned_until=NULL,deleted_at=NULL WHERE id='${uid}'`);
    }
    await db.exec(`INSERT INTO subject_themes(subject,theme) VALUES('mat-sd','A');
      INSERT INTO subject_topics(subject_code,theme,topic,learning_material,learning_material_url)
      SELECT s,t,p,'Real material','https://example.org/material.pdf' FROM (VALUES('mat-sd','A','A1'),('mat-sd','A','A2'),('mat-sd','B','B1'),('mat-sd','C','C1'),('mat-smp','Other level','Other'),('ipa-sd','IPA','IPA1')) x(s,t,p);
      UPDATE subject_topics SET learning_material='Real material',learning_material_url='https://example.org/material.pdf';
      INSERT INTO gamification_tips(application,message) VALUES('MAPADVENTURE','Real tip'),('VIRTUALPET','Wrong tip');`);
    let b = await rpc('bootstrap'); nodeId = b.nodes[0].id;
    assert.deepEqual(b.settings, { SHOW_TIPS: '1', SUBJECT: 'Matematika' }); assert.equal(b.tip.message, 'Real tip');
    assert.equal(b.subject_code, 'mat-sd'); assert.equal(b.islands.length, 3); assert.equal(b.nodes.length, 4);
    assert.equal(b.nodes.filter(n => n.material_status === 'UNLOCKED').length, 1);
    assert.equal(b.islands[0].status, 'UNLOCKED'); assert.equal(b.islands[1].status, 'LOCKED');
    await rpc('bootstrap'); assert.equal(await count('map_adventure_topics'), 4); assert.equal(await count('user_settings'), 2);
    b = await rpc('settings', { settings: { SHOW_TIPS: '0' } }); assert.equal(b.tip, null);
    assert.equal((await rpc('bootstrap')).settings.SHOW_TIPS, '0');
    for (const settings of [{SHOW_TIPS:true},{SHOW_TIPS:'2'},{SHOW_TIPS1:'0'},{SUBJECT:'Nope'},{OTHER:'x'}]) await assert.rejects(rpc('settings', {settings}));
    assert.equal(b.tip1, undefined);
    await rpc('settings', { settings: { SUBJECT: 'IPA' } }); assert.equal((await rpc('bootstrap')).subject_code, 'ipa-sd');
    await rpc('settings', { settings: { SUBJECT: 'Matematika', SHOW_TIPS: '1' } });
    for (const extra of [{score:100},{userId:other},{usedTools:false}]) await assert.rejects(rpc('bootstrap', extra), /Unknown payload/);
  });
  await t.test('material requires open token, locked nodes cannot be claimed, fixed rewards exactly once', async () => {
    const b = await rpc('bootstrap'); const locked = b.nodes[1].id;
    await assert.rejects(open(locked), /locked/);
    await assert.rejects(rpc('read_complete', {nodeId,readToken:uid}), /Open material/);
    await assert.rejects(start(nodeId,'practice'), /locked/);
    const m = await open(nodeId); assert.equal(m.text,'Real material'); assert.match(m.url,/\.pdf$/);
    let r = await rpc('read_complete', {nodeId,readToken:m.readToken});
    assert.deepEqual(r.wallet,{points:25}); assert.equal(r.status.stars,3); assert.equal(r.profile_xp,1);
    r = await read(nodeId); assert.equal(r.wallet.points,25); assert.equal(r.profile_xp,1);
    assert.equal(r.nodes[0].practice_status,'UNLOCKED');
  });
  await t.test('zero-question atomic rollback, exact theme/topic filters/latest published, 3 types and fallback without duplicates via get_gamification_questions', async () => {
    const before = await count('exam_attempts'); await assert.rejects(start(nodeId,'practice'), /No published questions available/); assert.equal(await count('exam_attempts'),before);
    await seedBank();
    const probeId = (await rows(`INSERT INTO exam_attempts(user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,gamification_app) VALUES($1,'SD',6,'Matematika',60,0,'GAMIFICATION','Probe') RETURNING id`, [uid]))[0].id;
    const commonPool = async (stage, limit) => (await rows('SELECT public.get_gamification_questions($1,$2,$3,$4,$5,false) d', [probeId, limit, 'A', 'A1', stage === 'practice' ? 'MUDAH' : stage === 'sidequest' ? 'SULIT' : 'SEDANG']))[0].d.questions;
    let pool = await commonPool('practice', 3);
    assert.equal(pool.filter(q=>q.difficulty==='MUDAH').length,2); assert.equal(pool.length,3); assert.equal(new Set(pool.map(q=>q.id)).size,3);
    assert.ok(pool.every(q=>q.subject_code==='mat-sd' && q.theme==='A' && q.topic==='A1' && q.education_level==='sd'));
    // Even matching legacy labels must not admit a different current theme/topic.
    await db.exec('BEGIN');
    const decoys=await rows("SELECT id FROM questions WHERE subject_code='mat-sd' AND theme='A' AND topic='A1' AND difficulty='MUDAH' ORDER BY id");
    await db.exec("UPDATE questions SET material='A',sub_material='A1'");
    await db.query("UPDATE questions SET theme='Wrong theme' WHERE id=$1",[decoys[0].id]);
    await db.query("UPDATE questions SET topic='Wrong topic' WHERE id=$1",[decoys[1].id]);
    pool=await commonPool('practice', 3);
    assert.ok(pool.every(q=>q.subject_code==='mat-sd' && q.theme==='A' && q.topic==='A1' && q.education_level==='sd'));
    assert.ok(pool.every(q=>!decoys.some(d=>d.id===q.id))); assert.ok(pool.every(q=>q.difficulty==='SEDANG'));
    await db.exec('ROLLBACK');
    pool = await commonPool('sidequest', 5); assert.ok(pool.every(q=>['SUSAH','SULIT'].includes(q.difficulty)));
    await db.exec("UPDATE questions SET difficulty='SEDANG' WHERE difficulty IN('SUSAH','SULIT')");
    pool = await commonPool('gatekeeper', 5); assert.ok(pool.every(q=>q.difficulty==='SEDANG'));
    const q = pool[0]; await db.query("INSERT INTO question_versions(question_id,version_status,version_number,question_text,is_current) VALUES($1,'PUBLISHED',2,'Malformed latest',false),($1,'DRAFT',3,'Draft',false)",[q.id]);
    pool = await commonPool('sidequest', 5); assert.ok(pool.every(x=>x.id!==q.id));
    await db.query('DELETE FROM question_versions WHERE question_id=$1 AND version_number>1',[q.id]);
    for (const type of ['PG_TUNGGAL','PGK_MA','PGK_KATEGORI']) assert.ok((await commonPool('sidequest', 10)).some(q=>q.type===type));
    await db.query('DELETE FROM exam_attempts WHERE id=$1', [probeId]);
  });
  await t.test('editable drafts, persistent deadlines, incomplete finish redirect and terminal empty expiry', async () => {
    await db.exec('BEGIN');
    try {
      await db.query("UPDATE map_adventure_topics SET sidequest_status='UNLOCKED' WHERE id=$1",[nodeId]);
      let s=await start(nodeId,'sidequest');
      const deadline=s.deadline_at;
      assert.ok(deadline); assert.ok(s.remaining_seconds>0);
      const payload={attempt_id:s.attempt_id,question_id:s.question.id};
      let r=await rpc('answer',{...payload,answer_payload:wrong(s.question)});
      assert.equal(r.session.feedback,null); assert.equal(r.answer.correct,undefined);
      r=await rpc('answer',{...payload,answer_payload:good(s.question)});
      assert.deepEqual(r.session.answer_payload,good(s.question));
      assert.equal((await resume(s)).deadline_at,deadline);
      const next=await navigate(s,'next');
      s=await navigate(next,'previous'); assert.equal(s.deadline_at,deadline);
      r=await complete(s); assert.equal(r.session.index,1); assert.match(r.notice,/Lengkapi/);
      s=r.session;
      const empty=s.question.type==='PGK_KATEGORI'?{category_answers:{}}:{option_codes:[]};
      await rpc('answer',{attempt_id:s.attempt_id,question_id:s.question.id,answer_payload:empty});
      r=await complete(s); assert.equal(r.session.index,1);
      await expire(s); s=await resume(s); assert.ok(s.feedback); assert.equal(s.remaining_seconds,0);
      r=await rpc('answer',{attempt_id:s.attempt_id,question_id:s.question.id,answer_payload:good(s.question)});
      assert.deepEqual(r.session.answer_payload,empty);
      while(s.index<s.total-1) { s=await navigate(s,'next'); await expire(s); s=await resume(s); }
      r=await complete(s); assert.equal(r.result.total,5); assert.equal(r.result.correct,1);
      assert.equal(r.result.review.filter(x=>x.is_timeout).length,4);
      assert.deepEqual((await complete(s)).result,r.result);
    } finally { await db.exec('ROLLBACK'); }
  });
  await t.test('all question types validate partial drafts without grading and preserve complete answers at expiry', async () => {
    await db.exec('BEGIN');
    try {
      for (const type of ['PG_TUNGGAL','PGK_MA','PGK_KATEGORI']) {
        const q=(await rows("SELECT pool FROM private.mapadventure_sessions LIMIT 1"))[0]?.pool?.find(q=>q.type===type);
        // Validate every type directly against the same frozen pool shape used by RPC.
        const sample=q || {type,options:[{option_code:'A'},{option_code:'B'},{option_code:'C'}],category_items:[{item_number:1,category_label:'Benar / Salah'},{item_number:2,category_label:'Benar / Salah'}]};
        const empty=type==='PGK_KATEGORI'?{category_answers:{}}:{option_codes:[]};
        const partial=type==='PGK_KATEGORI'?{category_answers:{1:'Benar'}}:empty;
        const checks=await rows('SELECT private.mapadventure_draft_valid($1,$2) valid, private.mapadventure_complete($1,$2) complete',[sample,partial]);
        assert.equal(checks[0].valid,true); assert.equal(checks[0].complete,false);
        assert.equal((await rows('SELECT private.mapadventure_draft_valid($1,$2) valid',[sample,{correct:true}]))[0].valid,false);
      }
      await db.query("UPDATE map_adventure_topics SET sidequest_status='UNLOCKED' WHERE id=$1",[nodeId]);
      let s=await start(nodeId,'sidequest');
      await rpc('answer',{attempt_id:s.attempt_id,question_id:s.question.id,answer_payload:good(s.question)});
      await expire(s); s=await resume(s);
      const record=(await rows('SELECT records FROM private.mapadventure_sessions WHERE attempt_id=$1',[s.attempt_id]))[0].records[0];
      assert.equal(record.locked,true); assert.equal(record.is_timeout,false); assert.equal(record.correct,undefined);
      assert.equal(s.feedback.correct,undefined);
      const done=await finish(s); assert.equal(done.result.correct,5);
    } finally { await db.exec('ROLLBACK'); }
  });
  await t.test('safe resume/ownership, answer validation, failed stored attempts and retry', async () => {
    let s = await start(nodeId,'practice'); assert.equal(s.total,3); assert.equal(s.deadline_at,null);
    assert.equal(s.question.answer_keys,undefined); assert.equal(s.question.clue,undefined);
    const resumed=await start(nodeId,'practice'); assert.deepEqual({...resumed,server_now:null,remaining_seconds:null},{...s,server_now:null,remaining_seconds:null});
    await user(other); await rpc('bootstrap'); await assert.rejects(complete(s),/Session unavailable/); await user(uid);
    await rpc('settings',{settings:{SUBJECT:'IPA'}});
    await assert.rejects(rpc('bootstrap',{attempt_id:s.attempt_id}),/Session unavailable/);
    await rpc('settings',{settings:{SUBJECT:'Matematika'}});
    assert.equal((await resume(s)).attempt_id,s.attempt_id);
    assert.match((await complete(s)).notice,/Lengkapi/);
    await assert.rejects(answer(s,{option_codes:['Z']}));
    await assert.rejects(rpc('answer',{attempt_id:s.attempt_id,question_id:uid,answer_payload:good(s.question)}),/current frozen/);
    const aid=s.attempt_id; const r=await finish(s,2); assert.equal(r.result.correct,2); assert.equal(r.result.total,3); assert.equal(r.result.passed,false); assert.equal(r.result.stars,0); assert.equal(r.profile_xp,1); assert.equal(r.wallet.points,25);
    assert.equal(r.nodes[0].practice_status,'UNLOCKED'); assert.equal(r.nodes[0].sidequest_status,'LOCKED');
    assert.equal((await rows('SELECT practice_attempt_id FROM map_adventure_topics WHERE id=$1',[nodeId]))[0].practice_attempt_id,aid);
    assert.equal((await rows('SELECT attempt_status FROM exam_attempts WHERE id=$1',[aid]))[0].attempt_status,'SUBMITTED');
    assert.equal((await complete({attempt_id:aid})).wallet.points,25);
  });
  await t.test('private frozen grading, success replay, rewards, and one tool cannot be hidden', async () => {
    let s=await start(nodeId,'practice');
    await db.exec("UPDATE question_options SET is_correct=NOT is_correct; UPDATE question_category_items SET correct_category=CASE WHEN correct_category='Benar' THEN 'Salah' ELSE 'Benar' END");
    let r=await finish(s); assert.equal(r.result.passed,true); assert.equal(r.result.stars,3); assert.equal(r.wallet.points,50); assert.equal(r.profile_xp,2);
    await db.exec("UPDATE question_options SET is_correct=NOT is_correct; UPDATE question_category_items SET correct_category=CASE WHEN correct_category='Benar' THEN 'Salah' ELSE 'Benar' END");
    assert.equal((await complete(s)).profile_xp,2);
    assert.equal((await rows('SELECT practice_attempt_id FROM map_adventure_topics WHERE id=$1',[nodeId]))[0].practice_attempt_id,s.attempt_id);
    s=await start(nodeId,'sidequest');
    const failedId=s.attempt_id;
    const before={wallet:r.wallet,status:r.status,xp:r.profile_xp};
    r=await finish(s,4);
    assert.equal(r.result.correct,4); assert.equal(r.result.total,5); assert.equal(r.result.score,80); assert.equal(r.result.passed,false);
    assert.deepEqual([r.result.points,r.result.xp,r.result.stars],[0,0,0]);
    assert.deepEqual({wallet:r.wallet,status:r.status,xp:r.profile_xp},before);
    assert.equal(r.nodes[0].sidequest_status,'UNLOCKED'); assert.equal(r.nodes[0].mysterychest_status,'LOCKED');
    assert.deepEqual((await rows('SELECT attempt_status,correct_answers,score FROM exam_attempts WHERE id=$1',[failedId]))[0],{attempt_status:'SUBMITTED',correct_answers:4,score:'80.00'});
    assert.equal((await rows('SELECT sidequest_attempt_id FROM map_adventure_topics WHERE id=$1',[nodeId]))[0].sidequest_attempt_id,failedId);
    const failedReplay=await complete(s); assert.deepEqual(failedReplay.result,r.result); assert.deepEqual(failedReplay.wallet,before.wallet); assert.equal(failedReplay.profile_xp,before.xp);
    s=await start(nodeId,'sidequest'); assert.notEqual(s.attempt_id,failedId);
    await assert.rejects(use(s,'clue'),/inventory empty/);
    r=await rpc('buy',{tool:'clue'}); assert.equal(r.wallet.points,20); assert.equal(r.status.points,20);
    r=await use(s,'clue'); assert.equal(r.session.effects.clue,'Frozen clue'); assert.equal(r.inventory.clue,0); assert.equal(r.session.tools.length,1);
    await assert.rejects(use(s,'clue'),/already used/);
    await assert.rejects(use(s,'freezetime'),/inventory empty/);
    r=await finish(r.session,5); assert.equal(r.result.correct,5); assert.equal(r.result.total,5); assert.equal(r.result.passed,true); assert.equal(r.result.stars,2); assert.equal(r.wallet.points,70); assert.equal(r.profile_xp,7); assert.equal(r.result.xp,5);
    assert.equal(r.nodes[0].mysterychest_status,'UNLOCKED');
    assert.equal((await rows('SELECT sidequest_attempt_id FROM map_adventure_topics WHERE id=$1',[nodeId]))[0].sidequest_attempt_id,s.attempt_id);
    const replay=await complete(s); assert.deepEqual(replay.result,r.result); assert.deepEqual(replay.wallet,r.wallet); assert.deepEqual(replay.status,r.status); assert.equal(replay.profile_xp,r.profile_xp);
    assert.equal(Number((await rows("SELECT count(*) n FROM gamification_log WHERE user_id=$1 AND activity='Nina melewati Misi Sampingan di pulau A' AND xp_score=5",[uid]))[0].n),1);
    const oldReplay=await complete({attempt_id:failedId}); assert.equal(oldReplay.result.passed,false); assert.deepEqual(oldReplay.wallet,r.wallet); assert.deepEqual(oldReplay.status,r.status); assert.equal(oldReplay.profile_xp,r.profile_xp);
  });
  await t.test('node-scoped gacha exactly once, server tier, wallet sync, gate and theme graph', async () => {
    await assert.rejects(rpc('gacha',{chestTier:'golden'}),/Node unavailable/);
    const b=await rpc('bootstrap'); await assert.rejects(rpc('gacha',{nodeId:b.nodes[1].id}),/Chest locked/);
    let r=await rpc('gacha',{nodeId,chestTier:'golden'}); assert.equal(r.reward.tier,'wooden'); assert.equal(r.wallet.points,r.status.points);
    const reward=r.reward; const points=r.wallet.points; const inv=r.inventory;
    r=await rpc('gacha',{nodeId,chestTier:'silver'}); assert.deepEqual(r.reward,reward); assert.equal(r.wallet.points,points); assert.deepEqual(r.inventory,inv);
    r=await finish(await start(nodeId,'gatekeeper'),3); assert.equal(r.result.passed,false); assert.equal(r.nodes[1].material_status,'LOCKED');
    const gate=await start(nodeId,'gatekeeper');
    r=await finish(gate,4); assert.equal(r.result.correct,4); assert.equal(r.result.total,5); assert.equal(r.result.stars,3); assert.equal(r.result.passed,true);
    assert.equal((await rows('SELECT gatekeeper_attempt_id FROM map_adventure_topics WHERE id=$1',[nodeId]))[0].gatekeeper_attempt_id,gate.attempt_id);
    const replay=await complete(gate); assert.deepEqual(replay.wallet,r.wallet); assert.deepEqual(replay.status,r.status); assert.equal(replay.profile_xp,r.profile_xp);
    assert.equal(r.islands[0].status,'UNLOCKED'); assert.equal(r.islands[0].stars,3); assert.equal(r.nodes[1].material_status,'UNLOCKED');
    await assert.rejects(rpc('complete_island',{islandId:r.islands[0].id}),/not complete/);
    // A completed stage is replayable; finalizing its old attempt remains immutable.
    assert.equal(r.nodes[0].gatekeeper_status,'COMPLETED');
  });
  await t.test('retired secondchance/skipreplace storage is dropped and their requests fail closed', async () => {
    let b=await rpc('bootstrap'); const id=b.nodes[1].id; await read(id);
    // Fresh-install contract: the retired columns no longer exist in schema or RPC inventory.
    for (const column of ['skipreplace','secondchance']) assert.equal(
      (await rows("SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='map_adventure_tools' AND column_name=$1",[column])).length,0,column);
    assert.equal((await rows("SELECT 1 FROM information_schema.columns WHERE table_schema='private' AND table_name='mapadventure_sessions' AND column_name='seen_ids'")).length,0);
    assert.deepEqual(Object.keys((await rpc('bootstrap')).inventory).sort(),['clue','fiftyfifty','freezetime']);
    let s=await start(id,'practice');
    await db.query('UPDATE map_adventure_tools SET fiftyfifty=greatest(fiftyfifty,1) WHERE user_id=$1',[uid]);
    // SecondChance/Ganti soal are retired: usage fails before any debit or slot mutation.
    await assert.rejects(use(s,'secondchance'),/Invalid tool/);
    await assert.rejects(use(s,'skipreplace'),/Invalid tool/);
    await assert.rejects(rpc('buy',{tool:'secondchance'}),/not for sale/);
    await assert.rejects(rpc('buy',{tool:'skipreplace'}),/not for sale/);
    let r=await answer(s,good(s.question)); assert.equal(r.answer.accepted,true); assert.equal(r.session.answered,1);
    s=r.session;
    if(s.question.type==='PG_TUNGGAL') { r=await use(s,'fiftyfifty'); assert.ok(r.session.effects.eliminated.length>0); assert.ok(!r.session.effects.eliminated.includes('B')); s=r.session; }
    else await assert.rejects(use(s,'fiftyfifty'),/only supports/);
    r=await finish(s);
    r=await finish(await start(id,'sidequest')); await rpc('gacha',{nodeId:id}); r=await finish(await start(id,'gatekeeper'));
    assert.equal(r.islands[0].status,'COMPLETED'); assert.equal(r.islands[0].stars,6); assert.equal(r.islands[1].status,'UNLOCKED');
    const xp=r.profile_xp; r=await rpc('complete_island',{islandId:r.islands[0].id}); assert.equal(r.profile_xp,xp);
    await db.exec(migration); assert.equal((await rpc('bootstrap')).profile_xp,xp);
  });
  await t.test('locked wrong answers stay final and cannot be reopened after SecondChance removal', async () => {
    await db.exec('BEGIN'); isolated = true;
    let b = await rpc('bootstrap'); const id = b.nodes[1].id; await read(id);
    await db.exec(`UPDATE map_adventure_tools SET clue=2 WHERE user_id='${uid}'`);
    await finish(await start(id,'practice'));
    let s = await start(id, 'sidequest'); const first = s.question.id;
    let r = await rpc('answer', { attempt_id: s.attempt_id, question_id: first, answer_payload: wrong(s.question) });
    assert.equal(r.answer.accepted, true); assert.equal(r.answer.correct, undefined);
    assert.equal(r.session.feedback, null); assert.equal(r.session.answered, 1);
    await expire(r.session);
    r = { ...r, session: await resume(r.session) };
    // Retired tools fail closed; the locked record and cursor stay untouched.
    await assert.rejects(use(r.session, 'secondchance'), /Invalid tool/);
    await assert.rejects(use(r.session, 'skipreplace'), /Invalid tool/);
    const replay = await rpc('answer', { attempt_id: r.session.attempt_id, question_id: first, answer_payload: good(r.session.question) });
    assert.deepEqual(replay.answer, r.session.feedback);
    assert.deepEqual(replay.session.answer_payload, wrong(s.question));
    assert.equal(replay.session.answered, 1);
    assert.equal(replay.session.question.id, first);
    // Ordinary tools replay without debit on an answered slot.
    const clueReplay = await use(r.session, 'clue');
    assert.deepEqual(clueReplay.answer, r.session.feedback);
    assert.equal(clueReplay.inventory.clue, 2);
    const saved = await rows('SELECT records FROM private.mapadventure_sessions WHERE attempt_id=$1', [s.attempt_id]);
    assert.equal(saved[0].records.length, 1);
    await db.exec('ROLLBACK'); isolated = false;
  });
  await t.test('exam generic/direct guards, old/new membership, private role revokes and advisory lock held', async () => {
    let b=await rpc('bootstrap'); const id=b.nodes.find(n=>n.theme==='B').id; await read(id); const s=await start(id,'practice');
    for(const stmt of ['SELECT submit_exam_attempt($1)','SELECT resume_exam_attempt($1)']) await assert.rejects(db.query(stmt,[s.attempt_id]),/Use MapAdventure/);
    await assert.rejects(db.query('SELECT save_exam_answer($1,$2,$3::jsonb)',[s.attempt_id,s.question.id,JSON.stringify(good(s.question))]),/Use MapAdventure/);
    await db.query("SELECT set_config('mapadventure.writing_results','true',false)");
    for(const stmt of ["UPDATE exam_attempts SET gamification_app=NULL WHERE id=$1",'DELETE FROM exam_attempts WHERE id=$1',
      "INSERT INTO exam_attempt_questions(attempt_id,question_id,question_version_id,question_order) SELECT $1,id,id,99 FROM questions LIMIT 1",
      "INSERT INTO exam_attempt_answers(attempt_id,question_id,answer_payload) VALUES($1,gen_random_uuid(),'{}')"])
      await assert.rejects(db.query(stmt,[s.attempt_id]),/Use MapAdventure/);
    await db.exec('BEGIN'); await rpc('bootstrap'); assert.ok((await rows("SELECT * FROM pg_locks WHERE locktype='advisory' AND granted")).length>0); await db.exec('ROLLBACK');
    await db.exec('SET ROLE authenticated');
    for(const table of ['private.mapadventure_sessions','private.mapadventure_reads','public.user_wallet','public.map_adventure_topics','public.map_adventure_themes','public.map_adventure_tools','public.map_adventure_status']) {
      await assert.rejects(db.query(`SELECT * FROM ${table}`),/permission denied/); await assert.rejects(db.query(`DELETE FROM ${table}`),/permission denied/);
    }
    assert.equal((await rpc('bootstrap')).session,null);
    assert.equal((await resume(s)).attempt_id,s.attempt_id);
    await db.exec('RESET ROLE');
    const legacy=(await rows("INSERT INTO exam_attempts(user_id,duration_minutes,attempt_type) VALUES($1,60,'TRYOUT') RETURNING id",[uid]))[0].id;
    await db.query('INSERT INTO exam_attempt_questions(attempt_id,question_id,question_version_id,question_order) VALUES($1,$2,$3,1)',[legacy,s.question.id,s.question.version]);
    await assert.rejects(db.query('UPDATE exam_attempt_questions SET attempt_id=$1 WHERE attempt_id=$2',[s.attempt_id,legacy]),/Use MapAdventure/);
    await assert.rejects(db.exec(`INSERT INTO exam_attempts(user_id,duration_minutes,attempt_type,gamification_app) VALUES('${uid}',60,'GAMIFICATION','MAPADVENTURE')`),/Use MapAdventure/);
    await finish(s);
    await assert.rejects(db.query('DELETE FROM exam_attempt_questions WHERE attempt_id=$1',[s.attempt_id]),/Use MapAdventure/);
    await assert.rejects(db.query('UPDATE exam_attempt_questions SET attempt_id=gen_random_uuid() WHERE attempt_id=$1',[s.attempt_id]),/Use MapAdventure/);
    await assert.rejects(db.query('DELETE FROM exam_attempt_answers WHERE attempt_id=$1',[s.attempt_id]),/Use MapAdventure/);
  });
  await t.test('fiftyfifty effects enforced, retired replacement fails closed, silver/golden tiers and island completion',async()=>{
    let b=await rpc('bootstrap'); const id=b.nodes.find(n=>n.theme==='B').id;
    await db.exec(`UPDATE map_adventure_tools SET fiftyfifty=5 WHERE user_id='${uid}'`);
    // Select a single supported type deterministically for this tools test.
    await db.exec("UPDATE questions SET question_status='DRAFT' WHERE theme='B'");
    let s=await start(id,'sidequest').catch(()=>null);
    // Zero published questions are rejected cleanly before creating a session.
    assert.equal(s,null);
    await db.exec("UPDATE questions SET question_status='PUBLISHED',difficulty=CASE WHEN question_type='PG_TUNGGAL' THEN 'SULIT' ELSE 'SEDANG' END WHERE theme='B'");
    s=await start(id,'sidequest');
    while(s.index < s.total - 1 && s.question.type!=='PG_TUNGGAL') s=await navigate(s,'next');
    assert.ok(s.question);
    let r=await use(s,'fiftyfifty');
    await assert.rejects(answer(r.session,{option_codes:[r.session.effects.eliminated[0]]}),/Eliminated/);
    s=r.session;
    await db.exec("UPDATE questions SET question_status='DRAFT' WHERE theme='B'");
    // Ganti soal is retired: rejected before any pool lookup even with an empty bank.
    await assert.rejects(use(s,'skipreplace'),/Invalid tool/);
    await db.exec("UPDATE questions SET question_status='PUBLISHED' WHERE theme='B'");
    r=await finish(s); assert.equal(r.result.stars,2);
    r=await rpc('gacha',{nodeId:id,chestTier:'golden'}); assert.equal(r.reward.tier,'silver');
    r=await finish(await start(id,'gatekeeper')); assert.equal(r.islands[1].status,'COMPLETED');
    const last=r.nodes.find(n=>n.theme==='C').id; await read(last);
    await finish(await start(last,'practice')); await finish(await start(last,'sidequest'));
    r=await rpc('gacha',{nodeId:last,chestTier:'wooden'}); assert.equal(r.reward.tier,'golden');
    r=await finish(await start(last,'gatekeeper')); assert.equal(r.islands[2].status,'COMPLETED');
    assert.equal(r.status.points,r.wallet.points);
    const summed=r.nodes.reduce((v,n)=>v+n.material_stars+n.practice_stars+n.sidequest_stars+n.gatekeeper_stars,0);
    assert.equal(r.status.stars,summed);
  });
  await t.test('redeploy repairs only MapAdventure typo, preserves canonical precedence and other feature settings',async()=>{
    await db.exec(`DELETE FROM user_settings WHERE user_id='${other}' AND "group"='MAPADVENTURE' AND name='SHOW_TIPS';
      INSERT INTO user_settings(user_id,"group",name,value) VALUES
      ('${other}','MAPADVENTURE','SHOW_TIPS1','0'),('${uid}','MAPADVENTURE','SHOW_TIPS1','0'),('${other}','VIRTUALPET','SHOW_TIPS1','1');`);
    await db.exec(migration); await db.exec(migration);
    await db.exec(timingMigration); await db.exec(timingMigration);
    assert.equal((await rows(`SELECT value FROM user_settings WHERE user_id=$1 AND "group"='MAPADVENTURE' AND name='SHOW_TIPS'`,[other]))[0].value,'0');
    assert.equal((await rpc('bootstrap')).settings.SHOW_TIPS,'1');
    assert.equal(Number((await rows(`SELECT count(*) n FROM user_settings WHERE "group"='MAPADVENTURE' AND name='SHOW_TIPS1'`))[0].n),0);
    assert.equal((await rows(`SELECT value FROM user_settings WHERE user_id=$1 AND "group"='VIRTUALPET' AND name='SHOW_TIPS1'`,[other]))[0].value,'1');
  });
  await t.test('sidequest prioritizes SULIT/SUSAH then SEDANG/empty (never MUDAH); gatekeeper prioritizes SEDANG then MUDAH/empty (never SULIT)',async()=>{
    await db.exec('BEGIN'); isolated=true;
    const probeId=(await rows(`INSERT INTO exam_attempts(user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,gamification_app) VALUES($1,'SD',6,'Matematika',60,0,'GAMIFICATION','Probe') RETURNING id`,[uid]))[0].id;
    const commonPool=async(stage,limit)=>(await rows('SELECT public.get_gamification_questions($1,$2,$3,$4,$5,false) d',[probeId,limit,'A','A1',stage==='sidequest'?'SULIT':'SEDANG']))[0].d.questions;
    await db.exec("UPDATE questions SET difficulty='SEDANG'; UPDATE question_versions SET estimate_minutes=2");
    const ids=await rows("SELECT id FROM questions WHERE subject_code='mat-sd' AND theme='A' AND topic='A1' ORDER BY id LIMIT 5");
    await db.query("UPDATE questions SET difficulty='SUSAH' WHERE id=$1",[ids[0].id]);
    await db.query("UPDATE questions SET difficulty='MUDAH' WHERE id=$1",[ids[1].id]);
    await db.query("UPDATE questions SET difficulty='SULIT' WHERE id=$1",[ids[2].id]);
    const pool=await commonPool('sidequest',5);
    assert.equal(pool.length,5); assert.equal(new Set(pool.map(q=>q.id)).size,5);
    assert.ok(pool.some(q=>q.id===ids[0].id)); assert.ok(pool.some(q=>q.id===ids[2].id));
    assert.ok(pool.every(q=>q.difficulty!=='MUDAH'));
    const all=await commonPool('sidequest',12);
    assert.ok(all.every(q=>q.id!==ids[1].id));
    const gate=await commonPool('gatekeeper',12);
    assert.ok(gate.every(q=>!['SUSAH','SULIT'].includes(q.difficulty)));
    assert.ok(gate.some(q=>q.id===ids[1].id));
    for(const selected of [pool,all,gate]) assert.ok(selected.every(q=>q.subject_code==='mat-sd' && q.education_level==='sd' && q.theme==='A' && q.topic==='A1'));
    await db.exec('ROLLBACK'); isolated=false;
  });
  for(const stage of ['sidequest','gatekeeper']) await t.test(`${stage} zero-question shortage is atomic, partial pools work, and retired replacement fails closed`,async()=>{
    await db.exec('BEGIN'); isolated=true;
    await db.query(`UPDATE map_adventure_topics SET ${stage}_status='UNLOCKED',${stage}_attempt_id=NULL WHERE id=$1`,[nodeId]);
    const ids=(await rows("SELECT id FROM questions WHERE subject_code='mat-sd' AND theme='A' AND topic='A1' ORDER BY id")).map(q=>q.id);
    // Exclude all A/A1 questions for the chosen stage (MUDAH excluded from sidequest; SULIT excluded from gatekeeper).
    await db.query(`UPDATE questions SET difficulty=$1 WHERE id=ANY($2::uuid[])`,[stage==='sidequest'?'MUDAH':'SULIT',ids]);
    const snapshot=async()=>({
      attempts:await rows('SELECT * FROM exam_attempts ORDER BY id'),
      membership:await rows('SELECT * FROM exam_attempt_questions ORDER BY attempt_id,question_order'),
      sessions:await rows('SELECT * FROM private.mapadventure_sessions ORDER BY attempt_id'),
      tools:await rows('SELECT * FROM map_adventure_tools ORDER BY user_id'),
      nodes:await rows('SELECT * FROM map_adventure_topics ORDER BY id'),
      wallet:await rows('SELECT * FROM user_wallet ORDER BY user_id'),
      logs:await count('gamification_log'),
    });
    const before=await snapshot();
    await assert.rejects(start(nodeId,stage),/No published questions available/);
    assert.deepEqual(await snapshot(),before);
    await db.query("UPDATE questions SET difficulty='SEDANG' WHERE id=ANY($1::uuid[])",[ids.slice(0,4)]);
    const s=await start(nodeId,stage); assert.equal(s.total,4);
    const started=await snapshot();
    assert.equal(started.membership.filter(m=>m.attempt_id===s.attempt_id).length,0);
    await assert.rejects(use(s,'skipreplace'),/Invalid tool/);
    assert.deepEqual(await snapshot(),started);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('all stages (practice, sidequest, gatekeeper) are untimed; timeout and freezetime are rejected without debit while inventory stays preserved',async()=>{
    await db.exec('BEGIN'); isolated=true;
    await db.query("UPDATE map_adventure_topics SET practice_status='UNLOCKED',sidequest_status='UNLOCKED',gatekeeper_status='UNLOCKED',practice_attempt_id=NULL,sidequest_attempt_id=NULL,gatekeeper_attempt_id=NULL WHERE id=$1",[nodeId]);
    await db.exec(`UPDATE map_adventure_tools SET freezetime=4 WHERE user_id='${uid}'`);
    assert.deepEqual(Object.keys((await rpc('bootstrap')).inventory).sort(),['clue','fiftyfifty','freezetime']);
    for (const stage of ['practice','sidequest','gatekeeper']) {
      let s=await start(nodeId,stage);
      assert.equal(!!s.deadline_at,stage==='sidequest');
      assert.equal(s.remaining_seconds > 0,stage==='sidequest');
      assert.equal((await rows('SELECT deadline_at FROM exam_attempts WHERE id=$1',[s.attempt_id]))[0].deadline_at,null);
      await assert.rejects(rpc('timeout',{attempt_id:s.attempt_id,question_id:s.question.id}),/not expired/);
      await assert.rejects(rpc('timeout',{attempt_id:s.attempt_id}),/Missing session/);
      await assert.rejects(rpc('timeout',{attempt_id:s.attempt_id,question_id:s.question.id,timestamp:0}),/Unknown payload/);
      await assert.rejects(answer(s,{is_timeout:true}),/Invalid draft/);
      if(stage==='sidequest') {
        const frozen = await use(s,'freezetime');
        assert.equal(Date.parse(frozen.session.deadline_at)-Date.parse(s.deadline_at),30000);
        await assert.rejects(use(frozen.session,'freezetime'),/already used/);
        s = frozen.session;
      } else {
        await assert.rejects(use(s,'freezetime'),/Only sidequest/);
        await expire(s); s=await resume(s);
        assert.equal(s.feedback,null); assert.equal(s.deadline_at,null);
      }
      await assert.rejects(use(s,'secondchance'),/Invalid tool/);
      await assert.rejects(use(s,'skipreplace'),/Invalid tool/);
      const r=await finish(s);
      assert.equal(r.result.passed,true);
    }
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('manual timing upgrade preserves completed history and other games; resumed practice/guardian adopt untimed with audit evidence',async()=>{
    await db.exec('BEGIN'); isolated=true;
    const history=await rows('SELECT * FROM private.mapadventure_sessions WHERE result IS NOT NULL ORDER BY attempt_id');
    const otherGames=await rows("SELECT * FROM exam_attempts WHERE gamification_app IS DISTINCT FROM 'MAPADVENTURE' ORDER BY id");
    for(const stage of ['practice','gatekeeper']) {
      let s=await start(nodeId,stage);
      const partial=s.question.type==='PGK_KATEGORI'?{category_answers:{1:'Benar'}}:{option_codes:[]};
      const records=[{question_id:s.question.id,answer_payload:partial,locked:true,is_timeout:true}];
      await db.query("UPDATE private.mapadventure_sessions SET records=$2,question_ledger=jsonb_build_object('0',jsonb_build_object('deadline_at',clock_timestamp()-interval '1 hour')),question_deadline_at=clock_timestamp()-interval '1 hour',feedback=jsonb_build_object('is_timeout',true),timing_before_untimed=NULL WHERE attempt_id=$1",[s.attempt_id,JSON.stringify(records)]);
      const before=(await rows('SELECT * FROM private.mapadventure_sessions WHERE attempt_id=$1',[s.attempt_id]))[0];
      // Flush this test transaction's deferred FK events before deployment DDL.
      await db.exec('SET CONSTRAINTS ALL IMMEDIATE');
      // Upgrade performs no data rewrite; adoption is explicit on resume.
      await db.exec(timingMigration.replace(/^BEGIN;$/m,'').replace(/^COMMIT;$/m,''));
      await db.exec('SET CONSTRAINTS ALL DEFERRED');
      assert.deepEqual((await rows('SELECT * FROM private.mapadventure_sessions WHERE attempt_id=$1',[s.attempt_id]))[0],before);
      s=await resume(s); assert.equal(s.deadline_at,null); assert.equal(s.remaining_seconds,null); assert.equal(s.feedback,null);
      const audit=(await rows('SELECT timing_before_untimed FROM private.mapadventure_sessions WHERE attempt_id=$1',[s.attempt_id]))[0].timing_before_untimed;
      assert.deepEqual(audit.records,records); assert.deepEqual(s.answer_payload,partial);
      await assert.rejects(rpc('timeout',{attempt_id:s.attempt_id,question_id:s.question.id}),/not expired/);
      const r=await rpc('answer',{attempt_id:s.attempt_id,question_id:s.question.id,answer_payload:good(s.question)});
      assert.deepEqual(r.session.answer_payload,good(s.question)); assert.equal(r.answer.correct,undefined);
      await resume(s); assert.deepEqual((await rows('SELECT timing_before_untimed FROM private.mapadventure_sessions WHERE attempt_id=$1',[s.attempt_id]))[0].timing_before_untimed,audit);
    }
    assert.deepEqual(await rows('SELECT * FROM private.mapadventure_sessions WHERE result IS NOT NULL ORDER BY attempt_id'),history);
    assert.deepEqual(await rows("SELECT * FROM exam_attempts WHERE gamification_app IS DISTINCT FROM 'MAPADVENTURE' ORDER BY id"),otherGames);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('legacy sidequest retains stale original deadlines and snapshots estimate_minutes across bank edits',async()=>{
    await db.exec('BEGIN'); isolated=true;
    await db.query("UPDATE map_adventure_topics SET sidequest_status='UNLOCKED',gatekeeper_status='UNLOCKED',sidequest_attempt_id=NULL,gatekeeper_attempt_id=NULL WHERE id=$1",[nodeId]);
    await db.exec('UPDATE question_versions SET estimate_minutes=6');
    let s=await start(nodeId,'sidequest'); const aid=s.attempt_id;
    assert.ok(s.deadline_at); assert.ok(s.remaining_seconds>0); assert.equal(s.question.estimate_minutes,6);
    await db.exec('UPDATE question_versions SET estimate_minutes=1');
    // Simulate a legacy row that still carried an expired question_deadline_at/ledger deadline before upgrade.
    await expire(s);
    await db.query("UPDATE private.mapadventure_sessions SET pool=(SELECT jsonb_agg(x-'estimate_minutes') FROM jsonb_array_elements(pool) x) WHERE attempt_id=$1",[aid]);
    s=await resume({attempt_id:aid});
    assert.equal(s.answered,1);
    assert.equal(s.feedback.is_timeout,true);
    assert.ok(s.deadline_at);
    assert.equal(s.remaining_seconds,0);
    const r=await finish(s); assert.equal(r.result.correct,s.total-1);
    await db.exec('UPDATE question_versions SET estimate_minutes=2');
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('Indonesian logs exact once for successful nodes/chests/islands, explicit island ack no duplicates and nickname fallbacks',async()=>{
    const logs=await rows('SELECT activity,xp_score FROM gamification_log WHERE user_id=$1',[uid]);
    for(const [label,xp] of [['Kemah Ilmu',1],['Latihan',1],['Misi Sampingan',5],['Pos Penjaga',1]]) {
      assert.equal(logs.filter(l=>l.activity.includes(`melewati ${label} di pulau `)).length,4);
      assert.ok(logs.filter(l=>l.activity.includes(`melewati ${label} di pulau `)).every(l=>l.xp_score===xp));
    }
    assert.equal(logs.filter(l=>l.activity.includes('menemukan kotak misteri')).length,4);
    assert.equal(logs.filter(l=>l.activity.includes('selesai menjelajahi')).length,3);
    assert.ok(logs.filter(l=>/menemukan|menjelajahi/.test(l.activity)).every(l=>l.xp_score===0));
    const b=await rpc('bootstrap'); for(const i of b.islands) { await rpc('complete_island',{islandId:i.id}); await rpc('complete_island',{islandId:i.id}); }
    assert.equal(await count('gamification_log'),logs.length);
    await db.exec('BEGIN');
    await db.query("UPDATE profiles SET nickname='  ',full_name='Nama Lengkap' WHERE id=$1",[uid]);
    await db.query("UPDATE map_adventure_topics SET material_status='UNLOCKED' WHERE id=$1",[nodeId]); await read(nodeId);
    assert.equal((await rows("SELECT count(*) n FROM gamification_log WHERE activity='Nama Lengkap melewati Kemah Ilmu di pulau A'"))[0].n,1);
    await db.query("UPDATE profiles SET full_name=' ' WHERE id=$1",[uid]);
    await db.query("UPDATE map_adventure_topics SET material_status='UNLOCKED' WHERE id=$1",[nodeId]); await read(nodeId);
    assert.equal((await rows("SELECT count(*) n FROM gamification_log WHERE activity='Siswa melewati Kemah Ilmu di pulau A'"))[0].n,1);
    await db.exec('ROLLBACK');
  });
  await t.test('branch unlock, gatekeeper bypasses chest, late sidequest/chest never downgrade completed gate',async()=>{
    await db.exec('BEGIN'); isolated=true;
    await db.query("UPDATE map_adventure_topics SET practice_status='UNLOCKED',sidequest_status='LOCKED',mysterychest_status='LOCKED',gatekeeper_status='LOCKED',chest_reward=NULL,practice_attempt_id=NULL,sidequest_attempt_id=NULL,gatekeeper_attempt_id=NULL WHERE id=$1",[nodeId]);
    let r=await finish(await start(nodeId,'practice'));
    assert.equal(r.nodes[0].sidequest_status,'UNLOCKED'); assert.equal(r.nodes[0].gatekeeper_status,'UNLOCKED'); assert.equal(r.nodes[0].mysterychest_status,'LOCKED');
    await assert.rejects(rpc('gacha',{nodeId}),/Chest locked/);
    r=await finish(await start(nodeId,'gatekeeper'));
    assert.equal(r.nodes[0].gatekeeper_status,'COMPLETED'); assert.equal(r.nodes[0].mysterychest_status,'LOCKED');
    r=await finish(await start(nodeId,'sidequest')); assert.equal(r.nodes[0].mysterychest_status,'UNLOCKED');
    r=await rpc('gacha',{nodeId}); assert.equal(r.nodes[0].gatekeeper_status,'COMPLETED');
    const before={wallet:r.wallet,status:r.status,xp:r.profile_xp,logs:await count('gamification_log')};
    r=await rpc('gacha',{nodeId}); assert.deepEqual({wallet:r.wallet,status:r.status,xp:r.profile_xp,logs:await count('gamification_log')},before);
    await db.query("UPDATE map_adventure_topics SET gatekeeper_status='LOCKED' WHERE id=$1",[nodeId]);
    await db.exec('SET CONSTRAINTS ALL IMMEDIATE'); await db.exec(migration.replace(/^BEGIN;$/m,'').replace(/^COMMIT;$/m,''));
    assert.equal((await rpc('bootstrap')).nodes[0].gatekeeper_status,'UNLOCKED');
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('completed stages replay with highest stars, delta-only global/island totals and zero duplicate rewards/logs',async()=>{
    await db.exec('BEGIN'); isolated=true;
    for(const stage of ['practice','sidequest','gatekeeper']) {
      let before=await rpc('bootstrap'); const old=before.nodes[0][`${stage}_stars`];
      await db.query(`UPDATE map_adventure_topics SET ${stage}_stars=2 WHERE id=$1`,[nodeId]);
      await db.query('UPDATE map_adventure_status SET stars=stars+$1 WHERE user_id=$2',[2-old,uid]);
      if(stage==='gatekeeper') await db.exec('UPDATE map_adventure_themes h SET stars=(SELECT sum(gatekeeper_stars) FROM map_adventure_topics WHERE theme_id=h.id)');
      before=await rpc('bootstrap'); const logs=await count('gamification_log');
      const s=await start(nodeId,stage); let r=await finish(s);
      assert.equal(r.result.stars,3); assert.equal(r.result.best_stars,3); assert.deepEqual([r.result.points,r.result.xp],[0,0]);
      assert.equal(r.status.stars,before.status.stars+1); assert.equal(r.nodes[0][`${stage}_stars`],3);
      assert.deepEqual(r.wallet,before.wallet); assert.equal(r.profile_xp,before.profile_xp); assert.equal(await count('gamification_log'),logs);
      if(stage==='gatekeeper') assert.equal(r.islands[0].stars,before.islands[0].stars+1);
      const replay=await complete(s); assert.deepEqual(replay.result,r.result); assert.deepEqual(replay.status,r.status);
      await db.exec(`UPDATE map_adventure_tools SET clue=10 WHERE user_id='${uid}'`);
      const toolSession=(await use(await start(nodeId,stage),'clue')).session;
      assert.equal((await rows(`SELECT ${stage}_attempt_id pointer FROM map_adventure_topics WHERE id=$1`,[nodeId]))[0].pointer,toolSession.attempt_id);
      r=await finish(toolSession); assert.equal(r.result.stars,2); assert.equal(r.result.best_stars,3); assert.deepEqual(r.status,replay.status);
      const failed=await start(nodeId,stage);
      r=await finish(failed,0); assert.equal(r.result.stars,0); assert.equal(r.result.best_stars,3); assert.equal(r.nodes[0][`${stage}_status`],'COMPLETED'); assert.deepEqual(r.status,replay.status);
      assert.equal(r.nodes[0][`${stage}_attempt_id`],failed.attempt_id);
      assert.equal(r.nodes[0].mysterychest_status,before.nodes[0].mysterychest_status); assert.deepEqual(r.nodes[0].chest_reward,before.nodes[0].chest_reward);
      assert.deepEqual(r.wallet,before.wallet); assert.equal(r.profile_xp,before.profile_xp);
      for (const [attempt,stars] of [[s,3],[toolSession,2],[failed,0]]) {
        assert.deepEqual((await rows('SELECT stars FROM map_adventure_logs WHERE exam_attempt_id=$1',[attempt.attempt_id])).map(l=>l.stars),[stars]);
        await complete(attempt);
      }
      assert.equal(await count('gamification_log'),logs);
    }
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('persisted current-question feedback leaves unseen clock stopped, navigation is bound, review uses frozen keys and records',async()=>{
    await db.exec('BEGIN'); isolated=true;
    const s=await start(nodeId,'sidequest');
    const raw=await rpc('answer',{attempt_id:s.attempt_id,question_id:s.question.id,answer_payload:good(s.question)});
    assert.equal(raw.answer.correct,undefined); assert.equal(raw.session.feedback,null); assert.equal(raw.session.question.id,s.question.id); assert.equal(raw.session.deadline_at,s.deadline_at);
    const resumed=await resume(s); assert.equal(resumed.feedback,null); assert.equal(resumed.deadline_at,s.deadline_at);
    const hidden=(await rows('SELECT pool FROM private.mapadventure_sessions WHERE attempt_id=$1',[s.attempt_id]))[0].pool[1];
    const ledger=(await rows('SELECT question_ledger FROM private.mapadventure_sessions WHERE attempt_id=$1',[s.attempt_id]))[0].question_ledger;
    assert.equal(ledger['1'],undefined, 'feedback/reload must not start the unseen slot clock');
    await assert.rejects(rpc('answer',{attempt_id:s.attempt_id,question_id:hidden.id,answer_payload:good(hidden)}),/current frozen/);
    await assert.rejects(rpc('next',{attempt_id:s.attempt_id,question_id:hidden.id}),/current frozen/);
    await user(other); await assert.rejects(rpc('next',{attempt_id:s.attempt_id,question_id:s.question.id}),/Session unavailable/); await user(uid);
    let r=await rpc('next',{attempt_id:s.attempt_id,question_id:s.question.id}); assert.ok(r.session.remaining_seconds>0); assert.ok(r.session.deadline_at);
    await assert.rejects(rpc('next',{attempt_id:s.attempt_id,question_id:s.question.id}),/current frozen/);
    assert.equal((await resume(r.session)).deadline_at,r.session.deadline_at);
    const revisited=await navigate(r.session,'previous'); assert.equal(revisited.feedback,null);
    assert.equal(revisited.deadline_at,s.deadline_at);
    const replay=await rpc('answer',{attempt_id:s.attempt_id,question_id:s.question.id,answer_payload:wrong(s.question)});
    assert.deepEqual(replay.answer,raw.answer); assert.deepEqual(replay.session.answer_payload,wrong(s.question));
    await rpc('answer',{attempt_id:s.attempt_id,question_id:s.question.id,answer_payload:good(s.question)});
    r={session:await navigate(revisited,'next')};
    // Bank edits cannot alter the final frozen review.
    await db.exec("UPDATE question_options SET is_correct=false; UPDATE question_category_items SET correct_category='Wrong'");
    r=await finish(r.session); assert.equal(r.result.review.length,5); assert.equal(r.result.correct,5);
    for(const record of r.result.review) { assert.equal(record.correct,true); assert.ok(record.question.answer_keys); assert.equal(record.question.clue,undefined); assert.ok(record.answer_payload); }
    assert.deepEqual((await complete(s)).result.review,r.result.review);
    await db.exec('ROLLBACK'); isolated=false;
  });
  for (const stage of ['practice','sidequest','gatekeeper']) await t.test(`${stage}: all status/pointer transitions, fail logs, stale recovery and rejected foreign pointers`,async()=>{
    await db.exec('BEGIN'); isolated=true;
    const pointer = `${stage}_attempt_id`, status = `${stage}_status`;
    const node = async () => (await rows('SELECT * FROM map_adventure_topics WHERE id=$1',[nodeId]))[0];
    const audit = async aid => rows('SELECT user_id,topic_attempt_id,node_type,exam_attempt_id,stars FROM map_adventure_logs WHERE exam_attempt_id=$1',[aid]);
    const snapshot = async () => ({ attempts:await count('exam_attempts'), logs:await count('map_adventure_logs'), node:await node(), state:await rpc('bootstrap') });
    // Both unlocked/completed empty pointers create and persist a new attempt immediately.
    for (const initial of ['UNLOCKED','COMPLETED']) {
      await db.query(`UPDATE map_adventure_topics SET ${status}=$1,${pointer}=NULL WHERE id=$2`,[initial,nodeId]);
      const before=await count('exam_attempts');
      let s=await start(nodeId,stage);
      assert.equal(await count('exam_attempts'),before+1); assert.equal((await node())[pointer],s.attempt_id);
      // Both statuses with unfinished pointer must resume the exact frozen session.
      const resumed=await rpc('start',{nodeId,stage});
      assert.equal(resumed.resumed,true); assert.equal(resumed.session.attempt_id,s.attempt_id);
      assert.equal(resumed.session.question.id,s.question.id); assert.equal(resumed.session.deadline_at,s.deadline_at);
      const r=await finish(s,0);
      assert.equal((await node())[status],initial); assert.equal((await node())[pointer],s.attempt_id);
      assert.deepEqual(await audit(s.attempt_id),[{user_id:uid,topic_attempt_id:nodeId,node_type:stage.toUpperCase(),exam_attempt_id:s.attempt_id,stars:0}]);
      await complete(s); await complete(s); assert.equal((await audit(s.attempt_id)).length,1);
      // Failed UNLOCKED must not fabricate completion; COMPLETED+finished also retries.
      const retried=await start(nodeId,stage); assert.notEqual(retried.attempt_id,s.attempt_id);
      assert.equal((await node())[pointer],retried.attempt_id);
      await finish(retried);
      // A stale finish cannot replace the pointer to a newer active retry.
      const newer=await start(nodeId,stage); await complete(s);
      assert.equal((await node())[pointer],newer.attempt_id); assert.equal((await resume(newer)).attempt_id,newer.attempt_id);
      await finish(newer);
    }
    // Recover stale UNLOCKED + successful finished pointer; no new exam/rewards/log.
    const successful=(await node())[pointer];
    await db.query(`UPDATE map_adventure_topics SET ${status}='UNLOCKED' WHERE id=$1`,[nodeId]);
    const before=await snapshot(); const r=await rpc('start',{nodeId,stage});
    assert.equal(r.session,null); assert.equal((await node())[status],'COMPLETED'); assert.equal((await node())[pointer],successful);
    assert.equal(await count('exam_attempts'),before.attempts); assert.equal(await count('map_adventure_logs'),before.logs);
    assert.deepEqual(r.wallet,before.state.wallet); assert.equal(r.profile_xp,before.state.profile_xp);
    // LOCKED never resumes/creates, whether pointer is empty or finished/unfinished.
    for (const value of [null,successful]) {
      await db.query(`UPDATE map_adventure_topics SET ${status}='LOCKED',${pointer}=$1 WHERE id=$2`,[value,nodeId]);
      if(stage==='gatekeeper') await db.query("UPDATE map_adventure_topics SET practice_status='UNLOCKED' WHERE id=$1",[nodeId]);
      await assert.rejects(start(nodeId,stage),/Node locked/);
    }
    await db.query(`UPDATE map_adventure_topics SET ${status}='COMPLETED',${pointer}=NULL WHERE id=$1`,[nodeId]);
    let s=await start(nodeId,stage);
    await db.query(`UPDATE map_adventure_topics SET ${status}='LOCKED' WHERE id=$1`,[nodeId]);
    await assert.rejects(start(nodeId,stage),/Node locked/);
    await db.query(`UPDATE map_adventure_topics SET ${status}='COMPLETED' WHERE id=$1`,[nodeId]);
    // A missing legacy pointer adopts its owned active session; no pool reroll.
    await db.query(`UPDATE map_adventure_topics SET ${pointer}=NULL WHERE id=$1`,[nodeId]);
    assert.equal((await start(nodeId,stage)).attempt_id,s.attempt_id); assert.equal((await node())[pointer],s.attempt_id);
    await finish(s);
    const finishedPointer=s.attempt_id;
    s=await start(nodeId,stage);
    await db.query(`UPDATE map_adventure_topics SET ${pointer}=$1 WHERE id=$2`,[finishedPointer,nodeId]);
    await assert.rejects(start(nodeId,stage),/Attempt pointer conflicts with active session/);
    await db.query(`UPDATE map_adventure_topics SET ${pointer}=$1 WHERE id=$2`,[s.attempt_id,nodeId]);
    await finish(s);
    // Reject missing, other-node, other-stage, and foreign-owner pointers, even with an owned active session.
    const otherNode=(await rpc('bootstrap')).nodes[1].id;
    const anotherStage=stage==='practice'?'sidequest':'practice';
    const wrongStage=(await rows('SELECT attempt_id FROM private.mapadventure_sessions WHERE user_id=$1 AND node_id=$2 AND stage=$3 LIMIT 1',[uid,nodeId,anotherStage]))[0].attempt_id;
    const wrongNode=(await rows('SELECT attempt_id FROM private.mapadventure_sessions WHERE user_id=$1 AND node_id=$2 LIMIT 1',[uid,otherNode]))[0].attempt_id;
    await user(other); let foreignState=await rpc('bootstrap'); const foreignNode=foreignState.nodes[0].id;
    await db.query(`UPDATE map_adventure_topics SET ${status}='COMPLETED' WHERE id=$1`,[foreignNode]);
    const foreign=await start(foreignNode,stage); await user(uid);
    s=await start(nodeId,stage);
    for (const bad of [uid,wrongStage,wrongNode,foreign.attempt_id]) {
      await db.query(`UPDATE map_adventure_topics SET ${pointer}=$1 WHERE id=$2`,[bad,nodeId]);
      const attempts=await count('exam_attempts'); await assert.rejects(start(nodeId,stage),/Attempt pointer unavailable/);
      assert.equal(await count('exam_attempts'),attempts);
    }
    await db.query(`UPDATE map_adventure_topics SET ${pointer}=$1 WHERE id=$2`,[s.attempt_id,nodeId]);
    await finish(s);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('UNLOCKED recovery/retry retains existing higher stars even when new passing score is lower',async()=>{
    await db.exec('BEGIN'); isolated=true;
    await db.query("UPDATE map_adventure_topics SET practice_status='UNLOCKED',practice_attempt_id=NULL WHERE id=$1",[nodeId]);
    await db.query('UPDATE map_adventure_tools SET clue=1 WHERE user_id=$1',[uid]);
    const before=await rpc('bootstrap');
    const s=(await use(await start(nodeId,'practice'),'clue')).session;
    const r=await finish(s); assert.equal(r.result.stars,2); assert.equal(r.nodes[0].practice_stars,3); assert.equal(r.result.best_stars,3);
    assert.equal(r.status.stars,before.status.stars);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('finish/log failure rolls back submission, rewards, progress and allows one retry',async()=>{
    await db.exec('BEGIN'); isolated=true;
    await db.query("UPDATE map_adventure_topics SET gatekeeper_status='UNLOCKED',gatekeeper_attempt_id=NULL WHERE id=$1",[nodeId]);
    let s=await start(nodeId,'gatekeeper');
    while(s.answered < s.total) s=(await answer(s)).session;
    const before=await rpc('bootstrap');
    await db.exec("CREATE FUNCTION private.reject_map_log() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'test log failure'; END $$; CREATE TRIGGER reject_map_log BEFORE INSERT ON map_adventure_logs FOR EACH ROW EXECUTE FUNCTION private.reject_map_log()");
    await assert.rejects(complete(s),/test log failure/);
    assert.equal((await rows('SELECT attempt_status FROM exam_attempts WHERE id=$1',[s.attempt_id]))[0].attempt_status,'IN_PROGRESS');
    assert.equal((await rows('SELECT result FROM private.mapadventure_sessions WHERE attempt_id=$1',[s.attempt_id]))[0].result,null);
    let state=await rpc('bootstrap'); assert.deepEqual(state.wallet,before.wallet); assert.deepEqual(state.status,before.status); assert.equal(state.profile_xp,before.profile_xp);
    await db.exec('DROP TRIGGER reject_map_log ON map_adventure_logs');
    const finished=await complete(s); await complete(s);
    assert.equal(finished.wallet.points,before.wallet.points+50); assert.equal(finished.profile_xp,before.profile_xp+1);
    assert.equal(Number((await rows('SELECT count(*) n FROM map_adventure_logs WHERE exam_attempt_id=$1',[s.attempt_id]))[0].n),1);
    await assert.rejects(db.query('INSERT INTO map_adventure_logs(user_id,topic_attempt_id,node_type,exam_attempt_id) VALUES($1,$2,$3,$4)',[uid,nodeId,'GATEKEEPER',s.attempt_id]),/unique constraint/);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('historical stored timeout records stay final; retired secondchance cannot reopen them',async()=>{
    await db.exec('BEGIN'); isolated=true;
    let s=await start(nodeId,'sidequest');
    await db.query(`UPDATE private.mapadventure_sessions SET records=records||jsonb_build_array(jsonb_build_object('question_id',$2::text,'answer_payload','{}'::jsonb,'correct',false,'is_timeout',true)) WHERE attempt_id=$1`,[s.attempt_id,s.question.id]);
    s=await resume(s);
    assert.equal(s.feedback.is_timeout,true);
    const before=s.answered;
    await assert.rejects(use(s,'secondchance'),/Invalid tool/);
    assert.equal((await resume(s)).feedback.is_timeout,true);
    assert.equal((await resume(s)).answered,before);
    // The retired column is gone from the fresh-install schema entirely.
    assert.equal((await rows("SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='map_adventure_tools' AND column_name='secondchance'")).length,0);
    const replay=await rpc('answer',{attempt_id:s.attempt_id,question_id:s.question.id,answer_payload:good(s.question)});
    assert.deepEqual(replay.answer,s.feedback);
    assert.equal(replay.session.feedback.is_timeout,true);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('independent unfinished node/stage sessions, subject switching, descriptors and explicit ownership',async()=>{
    await db.exec('BEGIN'); isolated=true;
    const otherNode=(await rpc('bootstrap')).nodes[1].id;
    const a=await start(nodeId,'sidequest');
    const b=await start(nodeId,'gatekeeper');
    const c=await start(otherNode,'practice');
    assert.equal(new Set([a.attempt_id,b.attempt_id,c.attempt_id]).size,3);
    const stored=async()=>rows('SELECT * FROM private.mapadventure_sessions WHERE attempt_id=ANY($1::uuid[]) ORDER BY attempt_id',[[a.attempt_id,b.attempt_id,c.attempt_id]]);
    const original=await stored();
    let state=await rpc('bootstrap'); assert.equal(state.session,null);
    assert.deepEqual(new Set(state.sessions.map(s=>s.attempt_id)),new Set([a.attempt_id,b.attempt_id,c.attempt_id]));
    for(const s of [a,b,c]) {
      const descriptor=state.sessions.find(d=>d.attempt_id===s.attempt_id);
      assert.deepEqual(descriptor,{attempt_id:s.attempt_id,nodeId:s.nodeId,stage:s.stage,subject_code:'mat-sd',theme_id:state.nodes.find(n=>n.id===s.nodeId).theme_id,index:0,total:s.total,answered:0});
      assert.equal((await start(s.nodeId,s.stage)).attempt_id,s.attempt_id);
      assert.equal((await resume(s)).question.id,s.question.id);
    }
    assert.deepEqual(await stored(),original, 'selection/start resume must not reroll or reset existing clocks');
    state=await rpc('settings',{settings:{SUBJECT:'IPA'}}); assert.equal(state.session,null);
    const ipa=state.nodes[0].id; await read(ipa); const d=await start(ipa,'practice');
    assert.equal((await rpc('bootstrap')).sessions.length,4);
    for(const s of [a,b,c]) await assert.rejects(rpc('bootstrap',{attempt_id:s.attempt_id}),/Session unavailable/);
    await assert.rejects(rpc('answer',{attempt_id:a.attempt_id,question_id:a.question.id,answer_payload:good(a.question)}),/profile\/subject changed/);
    await rpc('settings',{settings:{SUBJECT:'Matematika'}});
    for(const s of [a,b,c]) assert.equal((await resume(s)).deadline_at,s.deadline_at);
    await assert.rejects(rpc('bootstrap',{attempt_id:d.attempt_id}),/Session unavailable/);
    await assert.rejects(rpc('bootstrap',{attempt_id:uid}),/Session unavailable/);
    await user(other); state=await rpc('bootstrap'); assert.equal(state.sessions.length,0);
    for(const s of [a,b,c,d]) {
      await assert.rejects(rpc('bootstrap',{attempt_id:s.attempt_id}),/Session unavailable/);
      for(const action of ['next','previous','answer','timeout','use_tool']) {
        const payload={attempt_id:s.attempt_id,question_id:s.question.id};
        if(action==='answer') payload.answer_payload=good(s.question);
        if(action==='use_tool') payload.tool='clue';
        await assert.rejects(rpc(action,payload),/Session unavailable/);
      }
    }
    await user(uid); assert.deepEqual(await stored(),original);
    const result=await finish(a); assert.equal(result.result.attempt_id,a.attempt_id);
    state=await rpc('bootstrap'); assert.equal(state.session,null);
    assert.deepEqual(new Set(state.sessions.map(s=>s.attempt_id)),new Set([b.attempt_id,c.attempt_id,d.attempt_id]));
    assert.equal((await resume(b)).deadline_at,b.deadline_at); assert.equal((await resume(c)).answered,0);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('bounded previous/next include unanswered slots; cursor is independent of record count and finish stays explicit',async()=>{
    await db.exec('BEGIN'); isolated=true;
    const initial=await rpc('bootstrap'); let s=await start(nodeId,'practice'); const aid=s.attempt_id;
    assert.equal((await navigate(s,'previous')).index,0);
    for(const action of ['next','previous']) {
      await assert.rejects(rpc(action,{attempt_id:aid}),/Missing session/);
      await assert.rejects(rpc(action,{attempt_id:aid,question_id:uid}),/current frozen/);
      await assert.rejects(rpc(action,{attempt_id:aid,question_id:s.question.id,index:2}),/Unknown payload/);
    }
    s=await navigate(s,'next'); assert.equal(s.index,1); assert.equal(s.answered,0); assert.equal(s.feedback,null);
    const second=s.question;
    s=await navigate(s,'next'); assert.equal(s.index,2); assert.equal(s.answered,0);
    assert.equal((await navigate(s,'next')).index,2);
    let r=await rpc('answer',{attempt_id:aid,question_id:s.question.id,answer_payload:good(s.question)});
    assert.equal(r.session.index,2); assert.equal(r.session.answered,1); assert.equal(r.session.question.id,s.question.id);
    assert.equal((await navigate(r.session,'next')).index,2);
    s=await navigate(r.session,'previous'); assert.equal(s.question.id,second.id); assert.equal(s.feedback,null);
    assert.match((await complete(s)).notice,/Lengkapi/);
    s=await navigate(await resume(s),'next');
    r=await rpc('answer',{attempt_id:aid,question_id:s.question.id,answer_payload:good(s.question)});
    s=await navigate(r.session,'previous'); assert.equal(s.index,0); assert.equal(s.answered,2);
    r=await rpc('answer',{attempt_id:aid,question_id:s.question.id,answer_payload:good(s.question)});
    assert.equal(r.session.answered,3); assert.equal(r.session.index,0); assert.ok(r.session.question);
    assert.equal((await rows('SELECT attempt_status FROM exam_attempts WHERE id=$1',[aid]))[0].attempt_status,'IN_PROGRESS');
    assert.equal((await rows('SELECT result FROM private.mapadventure_sessions WHERE attempt_id=$1',[aid]))[0].result,null);
    assert.equal((await rows('SELECT count(*) n FROM map_adventure_logs WHERE exam_attempt_id=$1',[aid]))[0].n,0);
    await db.query("UPDATE private.mapadventure_sessions SET question_ledger=(SELECT jsonb_object_agg(key,value||jsonb_build_object('deadline_at',clock_timestamp()-interval '1 hour')) FROM jsonb_each(question_ledger)) WHERE attempt_id=$1",[aid]);
    await resume(r.session);
    for(let i=0;i<3;i++) {
      const before=await resume(r.session);
      assert.equal(before.feedback,null); assert.equal(before.deadline_at,null);
      await assert.rejects(rpc('timeout',{attempt_id:aid,question_id:before.question.id}),/not expired/);
      const edited=await rpc('answer',{attempt_id:aid,question_id:before.question.id,answer_payload:good(before.question)});
      assert.deepEqual(edited.session.answer_payload,good(before.question));
      r={session:await navigate(before,'next')};
    }
    assert.equal(Number((await rows('SELECT count(*) n FROM exam_attempt_answers WHERE attempt_id=$1',[aid]))[0].n),0);
    const final=await complete(r.session); assert.equal(final.result.correct,3); assert.equal(final.result.review.length,3);
    assert.equal(Number((await rows('SELECT count(*) n FROM exam_attempt_answers WHERE attempt_id=$1',[aid]))[0].n),3);
    assert.deepEqual(final.wallet,initial.wallet); assert.equal(final.profile_xp,initial.profile_xp);
    assert.deepEqual((await complete({attempt_id:aid})).result,final.result);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('visited slot effects persist across back/forward/reload; all slots remain untimed and other sessions stay untouched',async()=>{
    await db.exec('BEGIN'); isolated=true;
    await db.query('UPDATE map_adventure_tools SET clue=5,freezetime=5 WHERE user_id=$1',[uid]);
    let s=await start(nodeId,'sidequest'); const aid=s.attempt_id; const first=s.question.id;
    const unrelated=await start(nodeId,'gatekeeper');
    const otherBefore=(await rows('SELECT * FROM private.mapadventure_sessions WHERE attempt_id=$1',[unrelated.attempt_id]))[0];
    s=(await use(s,'clue')).session;
    const locked=await rpc('answer',{attempt_id:aid,question_id:s.question.id,answer_payload:wrong(s.question)});
    assert.equal(locked.answer.correct,undefined); s=locked.session;
    await expire(s); s=await resume(s);
    const firstEffects=s.effects; assert.equal(firstEffects.first_answer,undefined);
    const firstDeadline=s.deadline_at; assert.ok(firstDeadline);
    s=await navigate(s,'next'); assert.ok(s.deadline_at); assert.equal(s.index,1); assert.equal(s.answered,1);
    assert.deepEqual(s.effects,{});
    s=await navigate(s,'previous'); assert.equal(s.question.id,first); assert.equal(s.deadline_at,firstDeadline); assert.deepEqual(s.effects,firstEffects);
    s=await resume(s); assert.equal(s.deadline_at,firstDeadline); assert.deepEqual(s.effects,firstEffects);
    // Retired tools fail closed even on the answered slot; allowed tools replay the locked feedback without debit.
    await assert.rejects(use(s,'secondchance'),/Invalid tool/);
    await assert.rejects(use(s,'skipreplace'),/Invalid tool/);
    const clueReplay=await use(s,'clue'); assert.deepEqual(clueReplay.answer,s.feedback);
    assert.equal(clueReplay.inventory.clue,4);
    const freezeReplay=await use(s,'freezetime'); assert.deepEqual(freezeReplay.answer,s.feedback);
    assert.equal(freezeReplay.inventory.freezetime,5);
    assert.equal((await resume(s)).deadline_at,firstDeadline);
    s=await navigate(s,'next'); assert.ok(s.deadline_at);
    const frozen=await use(s,'freezetime');
    assert.equal(Date.parse(frozen.session.deadline_at)-Date.parse(s.deadline_at),30000);
    s=frozen.session;
    assert.equal((await rpc('bootstrap')).inventory.freezetime,4);
    const ledger=async()=>(await rows('SELECT question_ledger FROM private.mapadventure_sessions WHERE attempt_id=$1',[aid]))[0].question_ledger;
    assert.equal((await ledger())['1'].deadline_at,s.deadline_at);
    await assert.rejects(use(s,'secondchance'),/Invalid tool/);
    await assert.rejects(use(s,'skipreplace'),/Invalid tool/);
    assert.equal((await ledger())['2'],undefined);
    s=await navigate(s,'next');
    assert.equal(s.answered,1); assert.equal(s.index,2);
    const saved=(await rows('SELECT records FROM private.mapadventure_sessions WHERE attempt_id=$1',[aid]))[0].records;
    for(let i=0;i<3;i++) await resume(s);
    assert.deepEqual((await rows('SELECT records FROM private.mapadventure_sessions WHERE attempt_id=$1',[aid]))[0].records,saved);
    assert.deepEqual((await rows('SELECT * FROM private.mapadventure_sessions WHERE attempt_id=$1',[unrelated.attempt_id]))[0],otherBefore);
    assert.equal((await ledger())['3'],undefined);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('bootstrap without attempt_id leaves sessions untouched, never expires/submits attempts, and gatekeeper re-attempt updates stars without chest',async()=>{
    await db.exec('BEGIN'); isolated=true;
    let a=await start(nodeId,'sidequest'); const b=await start(nodeId,'gatekeeper');
    a=await navigate(a,'next');
    const before=await rows('SELECT attempt_id,records,question_ledger FROM private.mapadventure_sessions WHERE attempt_id=ANY($1::uuid[]) ORDER BY attempt_id',[[a.attempt_id,b.attempt_id]]);
    assert.equal((await rpc('bootstrap')).session,null);
    assert.deepEqual(await rows('SELECT attempt_id,records,question_ledger FROM private.mapadventure_sessions WHERE attempt_id=ANY($1::uuid[]) ORDER BY attempt_id',[[a.attempt_id,b.attempt_id]]),before);
    a=await resume(a); assert.equal(a.index,1); assert.equal(a.answered,0); assert.equal(a.feedback,null);
    assert.equal((await rows('SELECT records FROM private.mapadventure_sessions WHERE attempt_id=$1',[b.attempt_id]))[0].records.length,0);
    await assert.rejects(rpc('timeout',{attempt_id:a.attempt_id,question_id:a.question.id}),/not expired/);
    const ledger=(await rows('SELECT question_ledger FROM private.mapadventure_sessions WHERE attempt_id=$1',[a.attempt_id]))[0].question_ledger;
    assert.equal(ledger['2'],undefined); assert.equal(ledger['3'],undefined); assert.equal(ledger['4'],undefined);
    assert.match((await complete(a)).notice,/Lengkapi/);
    const exams=await rows('SELECT attempt_status,deadline_at,submitted_at FROM exam_attempts WHERE id=ANY($1::uuid[])',[[a.attempt_id,b.attempt_id]]);
    assert.ok(exams.every(e=>e.attempt_status==='IN_PROGRESS' && e.deadline_at===null && e.submitted_at===null));
    // Verify GateKeeper re-attempt updates stars only and never unlocks/resets chest or awards points/XP.
    await db.query('UPDATE map_adventure_tools SET clue=2 WHERE user_id=$1',[uid]);
    await db.query("UPDATE map_adventure_topics SET gatekeeper_status='COMPLETED',gatekeeper_stars=2,mysterychest_status='LOCKED',chest_reward=NULL WHERE id=$1",[nodeId]);
    const statusBefore=(await rpc('bootstrap')).status.stars;
    await db.query('UPDATE map_adventure_status SET stars=$1 WHERE user_id=$2',[statusBefore-1,uid]);
    await db.exec('UPDATE map_adventure_themes h SET stars=(SELECT sum(gatekeeper_stars) FROM map_adventure_topics WHERE theme_id=h.id)');
    const snapBefore=await rpc('bootstrap');
    const gateDone=await finish(b);
    assert.equal(gateDone.result.stars,3);
    assert.equal(gateDone.nodes[0].gatekeeper_stars,3);
    assert.equal(gateDone.status.stars,snapBefore.status.stars+1);
    assert.equal(gateDone.islands[0].stars,snapBefore.islands[0].stars+1);
    assert.equal(gateDone.nodes[0].mysterychest_status,'LOCKED','re-attempting gatekeeper must never unlock a chest');
    assert.equal(gateDone.nodes[0].chest_reward,null);
    assert.deepEqual(gateDone.wallet,snapBefore.wallet);
    assert.equal(gateDone.profile_xp,snapBefore.profile_xp);
    const gateLog=(await rows('SELECT node_type,stars FROM map_adventure_logs WHERE exam_attempt_id=$1',[b.attempt_id]))[0];
    assert.deepEqual(gateLog,{node_type:'GATEKEEPER',stars:3});
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('canonical redeploy replaces only known global index and preserves unfinished attempts/slot ledgers',async()=>{
    await db.exec('BEGIN'); isolated=true;
    let s=await start(nodeId,'gatekeeper'); s=await navigate(s,'next');
    const snapshot=async()=>({
      sessions:await rows('SELECT * FROM private.mapadventure_sessions ORDER BY attempt_id'),
      exams:await rows('SELECT * FROM exam_attempts ORDER BY id'),
      answers:await rows('SELECT * FROM exam_attempt_answers ORDER BY attempt_id,question_id'),
      nodes:await rows('SELECT * FROM map_adventure_topics ORDER BY id'),
    });
    const before=await snapshot();
    await db.exec('SET CONSTRAINTS ALL IMMEDIATE; DROP INDEX private.mapadventure_active_node_stage; CREATE UNIQUE INDEX mapadventure_active_session ON private.mapadventure_sessions(user_id) WHERE result IS NULL');
    const redeploy=migration.replace(/^BEGIN;$/m,'').replace(/^COMMIT;$/m,'');
    await db.exec(redeploy); await db.exec(redeploy);
    assert.deepEqual(await snapshot(),before);
    assert.equal((await rows("SELECT to_regclass('private.mapadventure_active_session') id"))[0].id,null);
    const index=(await rows("SELECT indexdef FROM pg_indexes WHERE schemaname='private' AND indexname='mapadventure_active_node_stage'"))[0].indexdef;
    assert.match(index,/UNIQUE.*\(user_id, node_id, stage\).*result IS NULL/);
    assert.equal((await resume(s)).deadline_at,s.deadline_at);
    await db.exec('SET CONSTRAINTS ALL DEFERRED');
    const otherSession=await start(nodeId,'sidequest'); assert.notEqual(otherSession.attempt_id,s.attempt_id);
    await db.exec('SET CONSTRAINTS ALL IMMEDIATE');
    const finished=(await rows('SELECT attempt_id FROM private.mapadventure_sessions WHERE user_id=$1 AND node_id=$2 AND stage=$3 AND result IS NOT NULL LIMIT 1',[uid,nodeId,'gatekeeper']))[0];
    await db.exec('SAVEPOINT duplicate_slot');
    await assert.rejects(db.query('UPDATE private.mapadventure_sessions SET result=NULL WHERE attempt_id=$1',[finished.attempt_id]),/mapadventure_active_node_stage/);
    await db.exec('ROLLBACK TO SAVEPOINT duplicate_slot; RELEASE SAVEPOINT duplicate_slot');
    // An unexpected historical name is not permission to drop an arbitrary index.
    await db.exec('CREATE INDEX mapadventure_active_session ON private.mapadventure_sessions(node_id); SAVEPOINT unsafe_index');
    await assert.rejects(db.exec(redeploy),/Unexpected mapadventure_active_session definition/);
    await db.exec('ROLLBACK TO SAVEPOINT unsafe_index; RELEASE SAVEPOINT unsafe_index');
    assert.ok((await rows("SELECT to_regclass('private.mapadventure_active_session') id"))[0].id);
    assert.equal((await resume(s)).deadline_at,s.deadline_at);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('completed stages offer immutable submitted results or one new resumable replay',async()=>{
    await user(uid);
    await db.exec('BEGIN'); isolated=true;
    for (const stage of ['practice','sidequest','gatekeeper']) {
      const finished=await finish(await start(nodeId,stage));
      const before=await count('exam_attempts');
      const saved=await rpc('start',{nodeId,stage,replay:false});
      assert.deepEqual(saved.result,finished.result);
      assert.equal(saved.session,null);
      assert.equal(await count('exam_attempts'),before);
      await assert.rejects(rpc('start',{nodeId,stage,replay:'false'}),/Invalid replay choice/);
      const replay=await rpc('start',{nodeId,stage,replay:true});
      assert.notEqual(replay.session.attempt_id,finished.result.attempt_id);
      assert.equal(await count('exam_attempts'),before+1);
      assert.equal((await rpc('start',{nodeId,stage})).session.attempt_id,replay.session.attempt_id);
      await assert.rejects(rpc('start',{nodeId,stage,replay:false}),/Submitted result unavailable/);
      assert.equal(await count('exam_attempts'),before+1);
      await finish(replay.session);
      await db.query(`UPDATE map_adventure_topics SET ${stage}_attempt_id=NULL WHERE id=$1`,[nodeId]);
      await assert.rejects(rpc('start',{nodeId,stage,replay:false}),/Submitted result unavailable/);
      assert.equal(await count('exam_attempts'),before+1);
    }
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('managed submit reproduces school ACL failure and repairs only own submitted aggregate',async()=>{
    await db.exec('BEGIN'); isolated=true;
    const install = async name => { for(const st of splitStatements((await sql(name)).replace(/^BEGIN;$/m,'').replace(/^COMMIT;$/m,''))) { await db.exec('SAVEPOINT s_inst'); try { await db.exec(st); await db.exec('RELEASE SAVEPOINT s_inst'); } catch(e) { await db.exec('ROLLBACK TO SAVEPOINT s_inst'); if(!/already exists/i.test(e.message)) throw e; } } };
    await db.exec(`DO $sr$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF; END $sr$;
      ALTER TABLE profiles ADD COLUMN IF NOT EXISTS school_id uuid, ADD COLUMN IF NOT EXISTS is_managed boolean DEFAULT false;
      CREATE TABLE IF NOT EXISTS schools(id uuid PRIMARY KEY,status text);
      CREATE TABLE IF NOT EXISTS school_memberships(school_id uuid,user_id uuid,status text,role text);
      CREATE OR REPLACE FUNCTION private.is_super_admin() RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
      INSERT INTO schools(id,name,status,created_by) VALUES('${other}','SMA Uji','active','${uid}');
      UPDATE profiles SET school_id='${other}',is_managed=true WHERE id='${uid}';`);
    const onboarding=await sql('02-functions.sql');
    for(const name of ['school_actor','school_require']) {
      const begin=onboarding.indexOf(`CREATE OR REPLACE FUNCTION private.${name}(`);
      await db.exec(onboarding.slice(begin,onboarding.indexOf('END $$;',begin)+7));
    }
    // Rantai draft historis: versi intermediate recalc menolak managed user tanpa
    // membership; upgrade managed-submit (dipasang setelahnya) baru memperbaiki agregat.
    await install('migration-create-competency-tables.sql');
    await install('migration-initialize-student-competency.sql');
    await install('migration-recalc-competency.sql');
    await install('migration-mapadventure-local-answers.sql');
    // Seed row settings AUTO_CALC_COMPETENCY (dulu dipasang migration-auto-calc-competency.sql).
    await db.exec(`INSERT INTO settings("group",name,value,type,options,description)
      SELECT 'SYSTEM','AUTO_CALC_COMPETENCY','1','BOOL','','Hitung ulang otomatis kompetensi setelah submit.'
      WHERE NOT EXISTS(SELECT 1 FROM settings WHERE "group"='SYSTEM' AND name='AUTO_CALC_COMPETENCY')`);
    await db.exec("UPDATE settings SET value='1' WHERE name='AUTO_CALC_COMPETENCY'");
    const s=await start(nodeId,'practice');
    const payload={attempt_id:s.attempt_id,answers:s.questions.map(q=>({question_id:q.id,answer_payload:good(q)}))};
    await db.exec('SET ROLE authenticated');
    await assert.rejects(rpc('submit',payload),e=>e.code==='42501' && /School access denied/.test(e.message));
    await db.exec('RESET ROLE');
    assert.equal((await rows('SELECT attempt_status FROM exam_attempts WHERE id=$1',[s.attempt_id]))[0].attempt_status,'IN_PROGRESS');
    await install('migration-managed-submit-competency.sql'); await install('migration-managed-submit-competency.sql');
    await db.exec('SET ROLE authenticated');
    await db.exec('SAVEPOINT acl');
    await assert.rejects(db.query('SELECT private.generate_school_competency($1,$2)',[other,'mat-sd']),/permission denied/);
    await db.exec('ROLLBACK TO SAVEPOINT acl');
    await assert.rejects(db.query('SELECT public.generate_school_competency($1,$2)',[other,'mat-sd']),/School access denied/);
    await db.exec('ROLLBACK TO SAVEPOINT acl');
    await db.exec('RESET ROLE');
    for (const change of ["UPDATE schools SET status='inactive'", "UPDATE profiles SET account_status='inactive' WHERE is_managed", "UPDATE profiles SET is_managed=false WHERE is_managed"]) {
      await db.exec('SAVEPOINT denied'); await db.exec(change); await db.exec('SET ROLE authenticated');
      await assert.rejects(rpc('submit',payload),e=>e.code==='42501');
      await db.exec('ROLLBACK TO SAVEPOINT denied');
    }
    await db.exec('SET ROLE authenticated');
    const result=await rpc('submit',payload);
    assert.equal(result.result.passed,true);
    assert.deepEqual((await rpc('submit',payload)).result,result.result);
    await db.exec('RESET ROLE');
    assert.ok(await count('school_competency')>0);
    const replay=await start(nodeId,'practice');
    await db.exec('SET ROLE authenticated');
    await rpc('submit',{attempt_id:replay.attempt_id,answers:replay.questions.map(q=>({question_id:q.id,answer_payload:good(q)}))});
    await db.exec('RESET ROLE');
    assert.equal((await rows('SELECT gamification_counter FROM profiles WHERE id=$1',[uid]))[0].gamification_counter>0,true);
    await user(other); await db.exec('SET ROLE authenticated');
    await db.exec('SAVEPOINT acl');
    await assert.rejects(db.query('SELECT public.recalc_school_competency($1,$2)',[other,s.attempt_id]),/School access denied/);
    await db.exec('ROLLBACK TO SAVEPOINT acl');
    await db.exec('RESET ROLE'); await user(uid);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('local-answers upgrade projects frozen questions, merges batch submit with server authority, and is repeatable',async()=>{
    await db.exec('BEGIN'); isolated=true;
    const upgrade=async()=>{
      const local=await sql('migration-mapadventure-local-answers.sql');
      await db.exec(local.replace(/^BEGIN;$/m,'').replace(/^COMMIT;$/m,''));
    };
    await upgrade(); await upgrade();
    await db.query('UPDATE map_adventure_tools SET clue=5 WHERE user_id=$1',[uid]);
    let s=await start(nodeId,'practice'); const aid=s.attempt_id;
    // Proyeksi questions: seluruh slot beku menyertakan answer_keys, clue, dan explanation.
    assert.equal(s.questions.length,3);
    assert.deepEqual(s.questions.map(q=>q.id),JSON.parse(JSON.stringify((await rows('SELECT pool FROM private.mapadventure_sessions WHERE attempt_id=$1',[aid]))[0].pool)).map(q=>q.id));
    for(const q of s.questions) { assert.ok(q.answer_keys && typeof q.answer_keys==='object'); assert.notEqual(q.explanation,undefined); assert.equal(q.locked,false); assert.equal(typeof q.has_clue,'boolean'); }
    assert.equal((await rows('SELECT count(*) n FROM exam_attempt_answers WHERE attempt_id=$1',[aid]))[0].n,0,'tanpa jawaban tidak ada baris exam');
    // Submit batch sekali: seluruh jawaban dinilai server, result final dan idempoten.
    let r=await rpc('submit',{attempt_id:aid,answers:s.questions.map(q=>({question_id:q.id,answer_payload:good(q)}))});
    assert.equal(r.result.correct,3); assert.equal(r.result.passed,true); assert.equal(r.result.attempt_id,aid);
    assert.equal(Number((await rows('SELECT count(*) n FROM exam_attempt_answers WHERE attempt_id=$1',[aid]))[0].n),3);
    assert.deepEqual((await rpc('submit',{attempt_id:aid})).result,r.result);
    // Draft untuk soal di luar pool ditolak; submit pada sesi selesai mengembalikan hasil beku.
    const second=await start(nodeId,'gatekeeper');
    await assert.rejects(rpc('submit',{attempt_id:second.attempt_id,answers:[{question_id:uid,answer_payload:{option_codes:['A']}}]}),/Unknown question in payload/);
    await assert.rejects(rpc('submit',{attempt_id:second.attempt_id,answers:[{question_id:second.questions[0].id,answer_payload:{option_codes:['Z']}}]}),/Invalid draft/);
    await rpc('submit',{attempt_id:second.attempt_id,answers:second.questions.map(q=>({question_id:q.id,answer_payload:good(q)}))});
    // Node TANPA timer tidak pernah timeout/lock: timeouts ditolak pada practice/gatekeeper,
    // dan kondisi records palsu dari state lama dibersihkan saat bootstrap/resume.
    const untimed=await start(nodeId,'practice');
    await assert.rejects(rpc('submit',{attempt_id:untimed.attempt_id,timeouts:[untimed.questions[0].id]}),/Only sidequest questions can time out/);
    await db.query("UPDATE private.mapadventure_sessions SET records=jsonb_build_array(jsonb_build_object('question_id',$1::text,'answer_payload','{}'::jsonb,'locked',true,'is_timeout',true)),question_ledger=jsonb_build_object('0',jsonb_build_object('deadline_at',clock_timestamp()-interval '1 hour','total_seconds',1)),question_deadline_at=clock_timestamp()-interval '1 hour',feedback=jsonb_build_object('question_id',$1::text,'accepted',true,'is_timeout',true) WHERE attempt_id=$2::uuid",[untimed.questions[0].id,untimed.attempt_id]);
    const healed=await resume(untimed);
    assert.equal(healed.feedback,null); assert.equal(healed.deadline_at,null);
    assert.equal(healed.questions[0].locked,false); assert.equal(healed.questions[0].is_timeout,false);
    assert.equal((await rows('SELECT question_ledger FROM private.mapadventure_sessions WHERE attempt_id=$1',[untimed.attempt_id]))[0].question_ledger['0'].deadline_at,undefined);
    r=await rpc('submit',{attempt_id:untimed.attempt_id,answers:untimed.questions.map(q=>({question_id:q.id,answer_payload:good(q)}))});
    assert.equal(r.result.passed,true); assert.ok(r.result.review.every(x=>!x.is_timeout),'slot latihan tidak pernah dinilai timeout');
    // Tool lokal: use_tool read-only (stok tidak berkurang, efek tidak dipersist),
    // submit memuat pemakaian dan server baru mengurangi stok SEKALI (idempoten).
    s=await start(nodeId,'sidequest'); const sid=s.attempt_id;
    await db.query('UPDATE map_adventure_tools SET freezetime=5 WHERE user_id=$1',[uid]);
    const snapshot=async()=> (await rows('SELECT to_jsonb(ms) data FROM private.mapadventure_sessions ms WHERE attempt_id=$1',[sid]))[0].data;
    const beforeRuntime=await snapshot();
    await resume(s);
    const freeze=await rpc('use_tool',{attempt_id:sid,question_id:s.questions[0].id,tool:'freezetime'});
    assert.equal(freeze.tool_effect.frozen,true);
    assert.deepEqual(await snapshot(),beforeRuntime,'resume/freezetime must not persist runtime state');
    const incomplete=await rpc('submit',{attempt_id:sid,timeouts:[s.questions[0].id],
      answers:[{question_id:s.questions[1].id,answer_payload:good(s.questions[1])}],
      tools:[{question_id:s.questions[0].id,tool:'freezetime'}]});
    assert.match(incomplete.notice,/Lengkapi/);
    assert.deepEqual(await snapshot(),beforeRuntime,'incomplete submission must not persist drafts, timeout, timers or tools');
    const clue=await rpc('use_tool',{attempt_id:sid,question_id:s.questions[1].id,tool:'clue'});
    assert.equal(clue.tool_effect.clue,'Frozen clue','efek clue diproyeksikan ke klien');
    assert.equal(clue.inventory.clue,5,'stok tidak dikurangi saat pemakaian');
    assert.equal(clue.session.questions[1].effects.clue,undefined,'efek clue tidak dipersist ke ledger sesi');
    assert.equal(clue.session.tools.length,0,'ledger tools sesi tetap kosong selama sesi');
    await assert.rejects(rpc('use_tool',{attempt_id:sid,question_id:uid,tool:'clue'}),/current frozen/);
    assert.equal(s.deadline_at,null);
    assert.ok(s.questions.every(q => !q.deadline_at));
    const timed=await resume(s);
    assert.equal(timed.feedback,null); assert.equal(timed.questions[0].locked,false);
    r=await rpc('submit',{attempt_id:sid,
      answers:[{question_id:s.questions[0].id,answer_payload:good(s.questions[0])}]
        .concat(s.questions.slice(1,3).map(q=>({question_id:q.id,answer_payload:good(q)})))
        .concat([{question_id:s.questions[4].id,answer_payload:good(s.questions[4])}]),
      timeouts:[s.questions[0].id,s.questions[3].id],
      tools:[{question_id:s.questions[1].id,tool:'clue'}]});
    assert.equal(r.result.total,5); assert.equal(r.result.correct,3); assert.equal(r.result.passed,false);
    assert.equal(r.result.review[0].is_timeout,true,'draft klien tidak boleh membatalkan timeout server');
    assert.equal(r.result.review[3].is_timeout,true);
    assert.equal(r.inventory.clue,4,'stok clue berkurang tepat sekali saat finalisasi submit');
    assert.deepEqual(r.result.tools,[{tool:'clue',question_id:s.questions[1].id,question_index:1}]);
    assert.deepEqual((await rpc('submit',{attempt_id:sid})).result,r.result);
    assert.equal((await rpc('bootstrap')).inventory.clue,4,'replay submit tidak mengurangi stok dua kali');
    // Deklarasi tool ilegal ditolak sebelum finalisasi: soal asing, freezetime di stage untimed,
    // duplikat tool per soal, tipe tool asing.
    const forged=await start(nodeId,'sidequest');
    await assert.rejects(rpc('submit',{attempt_id:forged.attempt_id,tools:[{question_id:uid,tool:'clue'}]}),/Unknown question in payload/);
    const untimedTool=await start(nodeId,'practice');
    await assert.rejects(rpc('submit',{attempt_id:untimedTool.attempt_id,tools:[{question_id:untimedTool.questions[0].id,tool:'freezetime'}]}),/Invalid tool usage/);
    await assert.rejects(rpc('submit',{attempt_id:forged.attempt_id,tools:[{question_id:forged.questions[0].id,tool:'clue'},{question_id:forged.questions[0].id,tool:'clue'}]}),/Tool already used/);
    await assert.rejects(rpc('submit',{attempt_id:forged.attempt_id,tools:[{question_id:forged.questions[0].id,tool:'secondchance'}]}),/Invalid tool usage/);
    await assert.rejects(rpc('submit',{attempt_id:forged.attempt_id,tools:'clue'}),/Invalid tool usage/);
    // Seluruh timed node aktual: sidequest. Timeout semua slot adalah final lengkap,
    // tetapi salah; resume/proyeksi tidak memulai deadline atau menulis draft runtime.
    for (const stage of ['sidequest']) {
      const allTimeout = await start(nodeId,stage);
      const id = allTimeout.attempt_id;
      const snapshotTimed = async () => (await rows('SELECT records,tools,question_ledger,question_deadline_at FROM private.mapadventure_sessions WHERE attempt_id=$1',[id]))[0];
      const before = await snapshotTimed();
      for (let visit=0;visit<2;visit++) {
        const projection = await resume(allTimeout);
        assert.ok(projection.questions.every(q=>!q.deadline_at && !q.locked && !q.is_timeout));
        assert.equal(projection.deadline_at,null);
      }
      assert.deepEqual(await snapshotTimed(),before,'closed/reopened local projection never checkpoints a timer');
      assert.equal(Number((await rows('SELECT count(*) n FROM exam_attempt_answers WHERE attempt_id=$1',[id]))[0].n),0);
      const done = await rpc('submit',{attempt_id:id,timeouts:allTimeout.questions.map(q=>q.id)});
      assert.equal(done.result.total,allTimeout.questions.length);
      assert.equal(done.result.correct,0);
      assert.equal(done.result.passed,false);
      assert.ok(done.result.review.every(q=>q.is_timeout && !q.correct));
      assert.equal(Number((await rows('SELECT count(*) n FROM exam_attempt_answers WHERE attempt_id=$1',[id]))[0].n),allTimeout.questions.length);
      assert.deepEqual((await rpc('submit',{attempt_id:id})).result,done.result);
    }
    // Aksi legacy tetap dilayani pada sesi baru.
    const legacy=await start(nodeId,'practice');
    await rpc('answer',{attempt_id:legacy.attempt_id,question_id:legacy.questions[0].id,answer_payload:good(legacy.questions[0])});
    await rpc('next',{attempt_id:legacy.attempt_id,question_id:legacy.questions[0].id});
    assert.match((await rpc('complete_node',{attempt_id:legacy.attempt_id})).notice,/Lengkapi/);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('50:50 is server-authoritative, deterministic per type, and consumed only at submit',async()=>{
    await db.exec('BEGIN'); isolated=true;
    const upgrade=await sql('migration-mapadventure-local-answers.sql');
    await db.exec(upgrade.replace(/^BEGIN;$/m,'').replace(/^COMMIT;$/m,''));
    await db.query('UPDATE map_adventure_tools SET fiftyfifty=5,clue=5,freezetime=5 WHERE user_id=$1',[uid]);
    // PG_TUNGGAL dengan 4 opsi dan kunci B: 50% dari total 4 opsi = 2 pilihan salah tereliminasi.
    await db.exec("UPDATE questions SET question_type='PG_TUNGGAL' WHERE theme='A' AND topic='A1';");
    await db.exec("DELETE FROM question_options WHERE question_version_id IN (SELECT v.id FROM question_versions v JOIN questions q ON q.id=v.question_id WHERE q.theme='A' AND q.topic='A1');");
    await db.exec("INSERT INTO question_options SELECT v.id,x.code,x.code,x.ord,x.code='B' FROM question_versions v JOIN questions q ON q.id=v.question_id CROSS JOIN (VALUES('A',1),('B',2),('C',3),('D',4)) x(code,ord) WHERE q.theme='A' AND q.topic='A1';");
    const singleSess=await start(nodeId,'practice');
    const singleFifty=await rpc('use_tool',{attempt_id:singleSess.attempt_id,question_id:singleSess.questions[0].id,tool:'fiftyfifty'});
    assert.deepEqual(singleFifty.tool_effect.eliminated,['A','C'],'PG_TUNGGAL 4 opsi mengeliminasi 2 pilihan salah sesuai urutan pool');
    await rpc('submit',{attempt_id:singleSess.attempt_id,
      answers:singleSess.questions.map(q=>({question_id:q.id,answer_payload:{option_codes:['B']}})),
      tools:[{question_id:singleSess.questions[0].id,tool:'fiftyfifty'}]});
    await db.query('UPDATE map_adventure_tools SET fiftyfifty=5 WHERE user_id=$1',[uid]);
    // PGK_MA seragam dengan 4 opsi dan kunci tunggal B (dibekukan saat start).
    await db.exec("UPDATE questions SET question_type='PGK_MA' WHERE theme='A' AND topic='A1';");
    await db.exec("DELETE FROM question_options WHERE question_version_id IN (SELECT v.id FROM question_versions v JOIN questions q ON q.id=v.question_id WHERE q.theme='A' AND q.topic='A1');");
    await db.exec("INSERT INTO question_options SELECT v.id,x.code,x.code,x.ord,x.code='B' FROM question_versions v JOIN questions q ON q.id=v.question_id CROSS JOIN (VALUES('A',1),('B',2),('C',3),('D',4)) x(code,ord) WHERE q.theme='A' AND q.topic='A1';");
    const s=await start(nodeId,'practice'); const aid=s.attempt_id;
    const pgkma=s.questions[0]; assert.equal(pgkma.type,'PGK_MA');
    const first=await rpc('use_tool',{attempt_id:aid,question_id:pgkma.id,tool:'fiftyfifty'});
    const second=await rpc('use_tool',{attempt_id:aid,question_id:pgkma.id,tool:'fiftyfifty'});
    assert.deepEqual(first.tool_effect.eliminated,second.tool_effect.eliminated,'eliminasi deterministik antar panggilan');
    // Cap PGK_MA = floor(4/2)=2 dari total opsi: maksimal 50% TOTAL, kunci tidak pernah hilang.
    assert.equal(first.tool_effect.eliminated.length,2,'maksimal 50% total opsi tereliminasi');
    assert.ok(!first.tool_effect.eliminated.includes('B'),'pilihan benar tidak pernah tereliminasi');
    assert.ok(first.tool_effect.eliminated.every(code=>['A','C','D'].includes(code)));
    assert.equal(first.inventory.fiftyfifty,5,'stok fiftyfifty utuh selama sesi');
    assert.equal(first.session.tools.length,0,'pemakaian belum tercatat di server');
    // Kasus pilihan salah < 50% total (keys A,B,C => salah hanya D): SEMUA salah tereliminasi.
    await db.query("UPDATE private.mapadventure_sessions SET pool=(SELECT jsonb_agg(jsonb_set(x,'{answer_keys,option_codes}','[\"A\",\"B\",\"C\"]') ORDER BY ord) FROM jsonb_array_elements(pool) WITH ORDINALITY e(x,ord)) WHERE attempt_id=$1",[aid]);
    const almost=await rpc('use_tool',{attempt_id:aid,question_id:pgkma.id,tool:'fiftyfifty'});
    assert.deepEqual(almost.tool_effect.eliminated,['D'],'satu-satunya pilihan salah (<50% total) ikut tereliminasi semua');
    await db.query("UPDATE private.mapadventure_sessions SET pool=(SELECT jsonb_agg(jsonb_set(x,'{answer_keys,option_codes}','[\"B\"]') ORDER BY ord) FROM jsonb_array_elements(pool) WITH ORDINALITY e(x,ord)) WHERE attempt_id=$1",[aid]);
    // Jawaban opsi tereliminasi ditolak server saat submit; jawaban valid + deklarasi tool lulus.
    await assert.rejects(rpc('submit',{attempt_id:aid,
      answers:s.questions.map(q=>({question_id:q.id,answer_payload:{option_codes:[first.tool_effect.eliminated[0]]}})),
      tools:[{question_id:pgkma.id,tool:'fiftyfifty'}]}),/Eliminated option cannot be selected/);
    const r=await rpc('submit',{attempt_id:aid,
      answers:s.questions.map(q=>({question_id:q.id,answer_payload:{option_codes:['B']}})),
      tools:[{question_id:pgkma.id,tool:'fiftyfifty'}]});
    assert.equal(r.result.correct,3); assert.equal(r.result.passed,true);
    assert.equal(r.inventory.fiftyfifty,4,'stok berkurang tepat sekali saat finalisasi');
    assert.equal(r.result.stars,2,'pemakaian tool menurunkan bintang ke 2');
    assert.deepEqual((await rpc('bootstrap')).inventory.fiftyfifty,4,'replay/read-only tidak mengurangi ulang');
    // PGK_KATEGORI: pernyataan tereliminasi dihitung BENAR tanpa input siswa.
    await db.exec("UPDATE questions SET question_type='PGK_KATEGORI' WHERE theme='A' AND topic='A1';");
    await db.exec("DELETE FROM question_options WHERE question_version_id IN (SELECT v.id FROM question_versions v JOIN questions q ON q.id=v.question_id WHERE q.theme='A' AND q.topic='A1');");
    await db.exec("DELETE FROM question_category_items WHERE question_version_id IN (SELECT v.id FROM question_versions v JOIN questions q ON q.id=v.question_id WHERE q.theme='A' AND q.topic='A1');");
    await db.exec("INSERT INTO question_category_items SELECT v.id,x.i,'Statement','Benar / Salah',x.answer FROM question_versions v JOIN questions q ON q.id=v.question_id CROSS JOIN (VALUES(1,'Benar'),(2,'Salah')) x(i,answer) WHERE q.theme='A' AND q.topic='A1';");
    const kategori=await start(nodeId,'gatekeeper'); const kid=kategori.attempt_id;
    assert.equal(kategori.questions.length,5);
    const statements=await rpc('use_tool',{attempt_id:kid,question_id:kategori.questions[0].id,tool:'fiftyfifty'});
    assert.equal(statements.tool_effect.kind,'statements');
    assert.equal(statements.tool_effect.eliminated.length,1,'floor(2/2)=1 pernyataan dari 2 tereliminasi');
    const kept=String(kategori.questions[0].category_items.find(c=>!statements.tool_effect.eliminated.includes(String(c.item_number))).item_number);
    // Hanya pernyataan tersisa dijawab pada slot ber-tool (dengan nilai kunci); slot lain penuh.
    const full={category_answers:{1:'Benar',2:'Salah'}};
    const done=await rpc('submit',{attempt_id:kid,answers:kategori.questions.map(q=>({question_id:q.id,
      answer_payload:q.id===kategori.questions[0].id?{category_answers:{[kept]:kept==='1'?'Benar':'Salah'}}:full})),
      tools:[{question_id:kategori.questions[0].id,tool:'fiftyfifty'}]});
    assert.equal(done.inventory.fiftyfifty,3,'stok fiftyfifty berkurang sekali lagi (5→4 submit PGK_MA, 4→3 submit kategori)');
    assert.equal(done.result.total,5); assert.equal(done.result.correct,5,'pernyataan tereliminasi otomatis benar');
    assert.equal(done.result.passed,true);
    // Baris exam tetap lengkap (server mengisi kunci pernyataan tereliminasi, tanpa bocor ke result).
    const examRow=(await rows('SELECT answer_payload FROM exam_attempt_answers WHERE attempt_id=$1 AND question_id=$2',[kid,kategori.questions[0].id]))[0].answer_payload;
    assert.equal(Object.keys(examRow.category_answers).length,2);
    await db.exec('ROLLBACK'); isolated=false;
  });
  await t.test('balance conflict, incompatible wallet redeploy and insufficient purchase fail closed',async()=>{
    await db.exec('BEGIN');
    await db.exec(`UPDATE user_wallet SET points=0 WHERE user_id='${uid}'; UPDATE map_adventure_status SET points=0 WHERE user_id='${uid}'`);
    await assert.rejects(rpc('buy',{tool:'fiftyfifty'}),/Insufficient points/);
    await db.exec('ROLLBACK');
    await db.exec(`UPDATE user_wallet SET points=points+1 WHERE user_id='${uid}'`);
    await assert.rejects(rpc('buy',{tool:'clue'}),/balance conflict/);
    await assert.rejects(db.exec(migration),/balance conflict/); await db.exec('ROLLBACK');
    await db.exec(`UPDATE user_wallet SET points=points-1 WHERE user_id='${uid}'; ALTER TABLE user_wallet ADD COLUMN coins integer`);
    await assert.rejects(db.exec(migration),/Incompatible user_wallet/); await db.exec('ROLLBACK');
    await db.exec('ALTER TABLE user_wallet DROP COLUMN coins'); await db.exec(migration);
  });
  await t.test('reset migration wipes only MapAdventure state and yields a working fresh install',async()=>{
    // Foreign game evidence must survive: a BossFight attempt with frozen membership and answer,
    // a VirtualPet pet/inventory row, and activity/settings rows of the other applications.
    const q=(await rows("SELECT q.id question_id,v.id version_id FROM questions q JOIN question_versions v ON v.question_id=q.id LIMIT 1"))[0];
    const bid=(await rows("INSERT INTO exam_attempts(user_id,duration_minutes,grade,subject_name,attempt_type,gamification_app,attempt_status) VALUES($1,60,6,'Boss','GAMIFICATION','BOSSFIGHT','IN_PROGRESS') RETURNING id",[uid]))[0].id;
    await db.query('INSERT INTO private.bossfight_sessions(attempt_id,writing_results) VALUES($1,true)',[bid]);
    await db.query('INSERT INTO exam_attempt_questions(attempt_id,question_id,question_version_id,question_order) VALUES($1,$2,$3,1)',[bid,q.question_id,q.version_id]);
    await db.query("INSERT INTO exam_attempt_answers(attempt_id,question_id,answer_payload) VALUES($1,$2,'{}')",[bid,q.question_id]);
    await db.query("INSERT INTO gamification_log(user_id,activity,xp_score) VALUES($1,'Nina bertarung melawan Boss Matematika dan menang',1)",[uid]);
    const pet=(await rows("INSERT INTO virtual_pets(user_id,type,name,is_active) VALUES($1,'cat','Milo',false) RETURNING id",[uid]))[0].id;
    await db.query('INSERT INTO virtual_pet_items(virtual_pet_id,rice) VALUES($1,4)',[pet]);
    await db.query(`INSERT INTO user_settings(user_id,"group",name,value) VALUES($1,'VIRTUALPET','SHOW_TIPS','1')`,[uid]);
    const mapAttempts=Number((await rows("SELECT count(*) n FROM exam_attempts WHERE gamification_app='MAPADVENTURE'"))[0].n);
    assert.ok(mapAttempts>0,'earlier tests must have produced MapAdventure attempts');
    assert.ok(Number((await rows("SELECT count(*) n FROM gamification_log WHERE activity LIKE '%di pulau %'"))[0].n)>0);
    const xpBefore=(await rows('SELECT xp_score FROM profiles WHERE id=$1',[uid]))[0].xp_score;

    await db.exec(await sql('migration-mapadventure-reset.sql'));

    for(const table of ['private.mapadventure_sessions','private.mapadventure_reads','public.map_adventure_topics','public.map_adventure_themes','public.map_adventure_tools','public.map_adventure_status','public.map_adventure_logs'])
      assert.equal(await count(table),0,table);
    assert.equal(Number((await rows("SELECT count(*) n FROM exam_attempts WHERE gamification_app='MAPADVENTURE'"))[0].n),0);
    assert.equal(Number((await rows("SELECT count(*) n FROM exam_attempts WHERE attempt_type='GAMIFICATION' AND gamification_app='BOSSFIGHT'"))[0].n),1);
    assert.equal(Number((await rows('SELECT count(*) n FROM exam_attempt_questions WHERE attempt_id=$1',[bid]))[0].n),1);
    assert.equal(Number((await rows('SELECT count(*) n FROM exam_attempt_answers WHERE attempt_id=$1',[bid]))[0].n),1);
    assert.equal(Number((await rows("SELECT count(*) n FROM gamification_log WHERE activity LIKE '%di pulau %' OR activity LIKE '%kotak misteri%' OR activity LIKE '%menjelajahi%'"))[0].n),0);
    assert.equal(Number((await rows("SELECT count(*) n FROM gamification_log WHERE activity LIKE '%bertarung%'"))[0].n),1);
    assert.equal(Number((await rows('SELECT count(*) n FROM virtual_pet_items WHERE virtual_pet_id=$1',[pet]))[0].n),1);
    assert.equal(Number((await rows(`SELECT count(*) n FROM user_settings WHERE user_id=$1 AND "group"='MAPADVENTURE'`,[uid]))[0].n),0);
    assert.equal(Number((await rows(`SELECT count(*) n FROM user_settings WHERE user_id=$1 AND "group"='VIRTUALPET'`,[uid]))[0].n),1);
    assert.equal(Number((await rows('SELECT count(*) n FROM user_wallet WHERE user_id=$1',[uid]))[0].n),0);
    // Shared profile XP is deliberately untouched by the feature reset.
    assert.equal((await rows('SELECT xp_score FROM profiles WHERE id=$1',[uid]))[0].xp_score,xpBefore);
    // The reset is repeatable: it drops the guard first, so a second run must not fail on missing triggers.
    await db.exec(await sql('migration-mapadventure-reset.sql'));
    assert.equal(Number((await rows(`SELECT count(*) n FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace s ON s.oid=c.relnamespace WHERE t.tgname='mapadventure_guard' AND s.nspname='public'`))[0].n),0);

    // Fresh install: canonical consolidated scripts recreate catalog progress, zero balances and reinstall the guards.
    await execConsolidatedSql(db);
    const guard = await rows(`SELECT c.relname n,t.tgenabled FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace s ON s.oid=c.relnamespace WHERE t.tgname='mapadventure_guard' AND s.nspname='public' ORDER BY c.relname`);
    assert.deepEqual(guard.map(g=>g.n),['exam_attempt_answers','exam_attempt_questions','exam_attempts']);
    assert.ok(guard.every(g=>g.tgenabled==='O'),'mapadventure_guard must be re-enabled by the canonical migration');
    const b=await rpc('bootstrap');
    assert.deepEqual(b.inventory,{clue:0,freezetime:0,fiftyfifty:0});
    for(const column of ['skipreplace','secondchance']) assert.equal(
      (await rows("SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='map_adventure_tools' AND column_name=$1",[column])).length,0,column);
    assert.equal((await rows("SELECT 1 FROM information_schema.columns WHERE table_schema='private' AND table_name='mapadventure_sessions' AND column_name='seen_ids'")).length,0);
    assert.deepEqual(b.wallet,{points:0}); assert.deepEqual(b.status,{points:0,stars:0});
    assert.equal(b.nodes.length,4); assert.equal(b.nodes.filter(n=>n.material_status==='UNLOCKED').length,1);
    assert.equal(b.nodes.every(n=>n.practice_status==='LOCKED'&&n.gatekeeper_status==='LOCKED'),true);
    assert.equal(b.tip.message,'Real tip');
    await read(b.nodes[0].id); const s=await start(b.nodes[0].id,'practice'); assert.equal(s.total,3);
    assert.equal((await finish(s)).result.passed,true);
  });
});
