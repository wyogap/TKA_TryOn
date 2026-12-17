import { execConsolidatedSql, readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
const read = p => readFileSync(new URL(p, import.meta.url), 'utf8');
const migration = readConsolidatedSql();
let engine = process.env.ASSIGNMENTS_PGLITE_MODULE;
if (!engine) { try { engine = import.meta.resolve('@electric-sql/pglite'); } catch {} }
const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
if (!engine && existsSync(cached)) engine = cached;
const id = '00000000-0000-0000-0000-000000000001';
const student = '00000000-0000-0000-0000-000000000002';
const other = '00000000-0000-0000-0000-000000000003';
const bootstrap = `CREATE ROLE anon; CREATE ROLE authenticated; CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT nullif(current_setting('test.uid',true),'')::uuid $$;
CREATE TABLE schools(id uuid PRIMARY KEY,status text,school_type_id uuid);
CREATE TABLE school_types(id uuid PRIMARY KEY,education_level_id text);
CREATE TABLE profiles(id uuid PRIMARY KEY,school_id uuid,account_type text,account_status text,full_name text,nisn text);
CREATE TABLE subjects(subject_code text,name text,education_level_id text,is_active boolean);
CREATE TABLE subject_topics(subject_code text,theme text,topic text);
CREATE TABLE questions(id uuid PRIMARY KEY,subject_code text,education_level_id text,grade int,question_status text,question_code text,theme text,topic text);
CREATE TABLE question_versions(id uuid PRIMARY KEY,question_id uuid,is_current boolean,version_status text,question_text text);
CREATE TABLE exam_attempts(id uuid PRIMARY KEY,user_id uuid,attempt_status text);
INSERT INTO schools VALUES('${id}','active','${id}'),('${other}','active','${id}');
INSERT INTO school_types VALUES('${id}','sd');
INSERT INTO profiles VALUES('${id}','${id}','SCHOOL','active','School',NULL),('${student}','${id}','STUDENT','active','Student','123');
INSERT INTO subjects VALUES('M','Math','sd',true);
INSERT INTO subject_topics VALUES('M','Tema','Topik');
INSERT INTO questions VALUES('${id}','M','sd',6,'PUBLISHED','Q1','Tema','Topik');
INSERT INTO question_versions VALUES('${id}','${id}',true,'PUBLISHED','Soal');
CREATE TABLE tka_configurations(tka_code varchar(50) UNIQUE); SELECT set_config('test.uid','${id}',false);`;
const payload = { title: 'Tryout sekolah', subject: 'M', question_count: 2, start_at: '2099-01-01T09:00', deadline_at: '2099-01-02T09:00', type: 'SET', questions: [{ id, question_version_id: id, set_code: 'A' }, { id, question_version_id: id, set_code: 'B' }] };
const baseMigration = readConsolidatedSql();
async function database(t) {
 const { PGlite } = await import(engine.startsWith('file:') ? engine : pathToFileURL(engine).href);
 const db = new PGlite(); t.after(() => db.close()); return db;
}
test('in-memory RPC lifecycle, validation, scope, token and archive', { skip: !engine && 'PGlite unavailable' }, async t => {
 const db = await database(t); await db.exec(bootstrap); await db.exec(baseMigration); await db.exec(migration);
 const create = p => db.query('SELECT school_tryouts_create($1::jsonb) id',[JSON.stringify(p)]);
 const aid = (await create(payload)).rows[0].id;
 const workspace = async () => (await db.query('SELECT school_tryouts_workspace(NULL,$1,NULL,$2) w',[aid,'M'])).rows[0].w;
 const token = async () => (await db.query('SELECT updated_at::text token FROM tryouts WHERE tryout_id=$1',[aid])).rows[0].token;
 const update = (p, tok) => db.query('SELECT school_tryouts_update($1,$2::jsonb,$3::timestamp)',[aid,JSON.stringify(p),tok]);
 const mutate = (action, uid = student, confirm = false) => db.query('SELECT school_tryouts_mutate($1,$2,$3,$4)',[aid,action,uid,confirm]);
 let w = await workspace(); assert.equal(w.tryouts[0].effective_status,'DRAFT'); assert.equal(w.tryouts[0].question_count,2);
 assert.deepEqual(w.selected_questions.map(q => q.set_code),['A','B']); assert.equal(w.questions.length,1); assert.equal(w.topics.length,1);
 for (const p of [{...payload,question_count:1},{...payload,question_count:101},{...payload,start_at:payload.deadline_at},{...payload,subject:'X'},{...payload,questions:[{id,question_version_id:id}]},{...payload,questions:[payload.questions[0],payload.questions[0]]},{...payload,type:'RANDOM',config:[{theme:'Invented',topic:'Topik',no_of_questions:1}]}]) await assert.rejects(create(p));
 await db.exec("UPDATE question_versions SET is_current=false"); await assert.rejects(create(payload));
 assert.equal((await workspace()).selected_questions.length,2);
 await db.exec("UPDATE question_versions SET is_current=true; UPDATE questions SET question_status='DRAFT'"); await assert.rejects(create(payload));
 await db.exec("UPDATE questions SET question_status='PUBLISHED'");
 const old = await token();
 await assert.rejects(update({...payload,question_count:1},old)); assert.equal((await workspace()).selected_questions.length,2);
 await update({...payload,title:'Judul baru'},old); await assert.rejects(update(payload,old),e => e.code==='40001');
 await db.exec("UPDATE tryouts SET status='ACTIVE'");
 assert.equal((await workspace()).tryouts[0].effective_status,'DRAFT');
 await update(payload,await token());
 await mutate('ADD'); await mutate('ADD'); assert.equal((await workspace()).tryouts[0].effective_status,'ACTIVE');
 await assert.rejects(update(payload,await token()),e=>e.code==='55000');
 // Actual attempt status vocabulary: COMPLETED is not a submitted exam.
 await db.exec(`INSERT INTO exam_attempts VALUES('${other}','${student}','IN_PROGRESS'); UPDATE tryout_participants SET attempt_id='${other}'`);
 for (const [status,progress] of [['IN_PROGRESS','Sedang Dikerjakan'],['SUBMITTED','Sudah Dikerjakan'],['COMPLETED','Belum Dikerjakan'],['NOT_STARTED','Belum Dikerjakan'],['EXPIRED','Belum Dikerjakan']]) {
  await db.query('UPDATE exam_attempts SET attempt_status=$1',[status]);
  assert.equal((await workspace()).students[0].progress,progress);
 }
 await db.exec(`UPDATE exam_attempts SET user_id='${id}',attempt_status='SUBMITTED'`);
 assert.equal((await workspace()).students[0].progress,'Belum Dikerjakan');
 await db.exec(`UPDATE profiles SET account_status='inactive' WHERE id='${student}'`);
 assert.equal((await workspace()).students[0].assigned,true);
 await assert.rejects(mutate('ADD'),e=>e.code==='42501');
 await mutate('REMOVE'); assert.equal((await workspace()).tryouts[0].effective_status,'DRAFT');
 assert.equal((await workspace()).students.length,0);
 await db.exec(`UPDATE profiles SET account_status='active' WHERE id='${student}'`);
 await assert.rejects(mutate('ARCHIVE',null,true)); await assert.rejects(mutate('INVALID'));
 await db.exec(`SELECT set_config('test.uid','${student}',false)`); await assert.rejects(workspace(),e=>e.code==='42501');
 await db.exec(`SELECT set_config('test.uid','${id}',false); UPDATE profiles SET account_status='inactive' WHERE id='${id}'`); await assert.rejects(workspace(),e=>e.code==='42501');
 await db.exec(`UPDATE profiles SET account_status='active' WHERE id='${id}'`);
 await assert.rejects(db.query('SELECT school_tryouts_workspace($1)',[other]),e=>e.code==='42501');
 await db.exec(`UPDATE profiles SET account_type='ADMIN' WHERE id='${id}'`);
 assert.equal((await db.query('SELECT school_tryouts_workspace($1) w',[other])).rows[0].w.school_id,other);
 await db.exec(`UPDATE profiles SET account_type=' school ' WHERE id='${id}'`);
 assert.equal((await workspace()).school_id,id);
 await db.exec(`UPDATE profiles SET account_type='SCHOOL' WHERE id='${id}'`);
 await update({...payload,type:'RANDOM',config:[{theme:'Tema',topic:'Topik',no_of_questions:2}]},await token());
 w=await workspace(); assert.equal(w.selected_questions.length,0); assert.equal(w.config[0].no_of_questions,2);
 await db.exec("UPDATE tryouts SET start_at='2000-01-01',deadline_at='2000-01-02'");
 assert.equal((await workspace()).tryouts[0].effective_status,'EXPIRED'); await assert.rejects(mutate('ADD')); await assert.rejects(mutate('REMOVE')); await assert.rejects(mutate('ARCHIVE',null,false));
 await mutate('ARCHIVE',null,true); assert.equal((await workspace()).tryouts[0].effective_status,'ARCHIVED');
 await assert.rejects(mutate('REMOVE')); await assert.rejects(update(payload,await token()));
 const acl=(await db.query("SELECT has_function_privilege('anon','public.school_tryouts_create(jsonb,uuid)','EXECUTE') anon,has_function_privilege('authenticated','private.tryout_write(uuid,jsonb,timestamp,uuid)','EXECUTE') helper,has_table_privilege('authenticated','public.tryouts','INSERT') direct")).rows[0];
 assert.deepEqual(acl,{anon:false,helper:false,direct:false});
});

test('fresh migration retains scoped locks, deadline rechecks and no alternate bootstrap', () => {
 assert.doesNotMatch(migration, /CREATE TABLE|school_tryouts\.source|preflight|reconcil|DROP TABLE/);
 assert.match(migration, /WHERE tryout_id=p_id AND school_id=s FOR UPDATE/);
 assert.match(migration, /WHERE tryout_id=p_tryout_id AND school_id=s FOR UPDATE/);
 assert.ok(migration.indexOf('s:=private.tryout_school(s);') < migration.indexOf('WHERE tryout_id=p_tryout_id AND school_id=s FOR UPDATE'));
 assert.match(migration, /Deadline lewat selama lock/);
 assert.match(migration, /a\.deadline_at<=clock_timestamp\(\).*Deadline lewat selama validasi/s);
});
test('school enhancement requires base bootstrap and rolls back on missing tables', {skip: !engine}, async t => {
 const db=await database(t); await db.exec(bootstrap);
 await assert.rejects(db.exec(migration), e=>e.code==='42P01'); await db.exec('ROLLBACK');
 assert.equal((await db.query("SELECT to_regnamespace('private') p")).rows[0].p,null);
 await db.exec(baseMigration); await db.exec(migration);
 const acl=(await db.query("SELECT relrowsecurity rls,has_table_privilege('authenticated','public.tryouts','INSERT') direct FROM pg_class WHERE oid='public.tryouts'::regclass")).rows[0];
 assert.deepEqual(acl,{rls:true,direct:false});
});

test('school enhancement can run twice without replacing constraints', {skip: !engine}, async t => {
 const db=await database(t); await db.exec(bootstrap); await db.exec(baseMigration); await db.exec(migration);
 const constraints=async()=> (await db.query("SELECT oid,conname,pg_get_constraintdef(oid) definition FROM pg_constraint WHERE conname LIKE 'school_tryouts_%' ORDER BY conname")).rows;
 const before=await constraints(); assert.equal(before.length,5);
 await db.exec(migration); assert.deepEqual(await constraints(),before);
});
