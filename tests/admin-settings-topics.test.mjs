import { createPglite } from './helpers/pglite.mjs';
import { execConsolidatedSql, readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, existsSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { buildMasterPayload, sanitizeLearningMaterial, safeImageUrl, validateTopicIcon, ICON_MAX_BYTES } from "../src/lib/admin/master-fields.mjs";
import { createTopicImageUploadHandler } from "../src/lib/server/topic-image-upload.mjs";
const read = p => readFileSync(new URL(`../${p}`, import.meta.url), "utf8");

const attacks = [
  '<p>Hello</p><img src=x onerror=alert(1)>', '<svg><script>alert(1)</script></svg>',
  '<a href="javascript:alert(1)">click</a>', '<p onclick="alert(1)">bad</p>',
  '<iframe srcdoc="<script>alert(1)</script>"></iframe>', '<math><mtext><img src=x onerror=alert(1)></math>',
  '<style>body{display:none}</style><strong>safe</strong>', '<!--><img src=x onerror=alert(1)>',
];
test("sanitizer retains safe formatting, removes active content and is idempotent", () => {
  for (const attack of attacks) {
    const safe = sanitizeLearningMaterial(attack);
    assert.doesNotMatch(safe, /<(?!\/?(?:p|br|strong|b|em|i|u|ul|ol|li|h2|h3|blockquote|div|a)>)/);
    assert.doesNotMatch(safe, /onerror|onclick|javascript:|<script|<svg|<style|<iframe|<math/i);
    assert.equal(sanitizeLearningMaterial(safe), safe);
  }
  assert.equal(sanitizeLearningMaterial('<P>Hi <strong>world</strong></P>'), '<p>Hi <strong>world</strong></p>');
});
test("image signature, MIME, size and preview URL validation", () => {
  assert.equal(validateTopicIcon(Uint8Array.from([137,80,78,71,13,10,26,10]), 'image/png'), 'png');
  assert.throws(() => validateTopicIcon(new Uint8Array(ICON_MAX_BYTES + 1), 'image/png'));
  assert.throws(() => validateTopicIcon(new Uint8Array(), 'image/png'));
  assert.throws(() => validateTopicIcon(new TextEncoder().encode('<svg/>'), 'image/png'));
  assert.throws(() => validateTopicIcon(Uint8Array.from([255,216,255]), 'image/webp'));
  for (const url of ['javascript:alert(1)', 'data:image/svg+xml,x', '//evil.test/x', '/\\evil', 'https://user:pass@test/x']) assert.equal(safeImageUrl(url), '');
  assert.equal(safeImageUrl('/materi/icon.png'), '/materi/icon.png');
});
test("payload preserves strings, empty NOT NULL values, topic icon and existing boolean behavior", () => {
  const fields = [{name:'icon',emptyString:true},{name:'learning_material',emptyString:true,preserveWhitespace:true},{name:'learning_material_url',emptyString:true}];
  assert.deepEqual(buildMasterPayload(fields,{icon:'https://test/icon.png',learning_material:'<p>Hello</p>',learning_material_url:''},true), {icon:'https://test/icon.png',learning_material:'<p>Hello</p>',learning_material_url:''});
  assert.deepEqual(buildMasterPayload([{name:'value',emptyString:true,preserveWhitespace:true}],{value:' 0 '},true),{value:' 0 '});
  assert.deepEqual(buildMasterPayload([{name:'is_active',type:'boolean'},{name:'id',pkText:true}],{is_active:false,id:'x'},true),{is_active:false});
});
test("settings last in Master Data; topics extras editor-only; real toolbar and guarded upload", () => {
  const nav=read('src/components/admin/admin-sidebar.js');
  assert.ok(nav.indexOf('/admin/master/settings')>nav.indexOf('/admin/master/education-levels'));
  assert.ok(nav.indexOf('/admin/master/settings')<nav.indexOf('section: "MANAJEMEN"'));
  const page=read('src/app/admin/master/topics/page.js');
  const columns=page.slice(page.indexOf('columns={'),page.indexOf('fields={'));
  for(const name of ['icon','learning_material','learning_material_url']) { assert.doesNotMatch(columns,new RegExp(`"${name}"`)); assert.ok(page.includes(`name: "${name}"`)); }
  assert.doesNotMatch(page,/name: "syllabus"[^\n]*textarea/);
  const adapter=read('src/components/admin/master-rich-text-editor.js');
  assert.match(adapter,/import RichTextEditor from "@\/components\/rich-text-editor"/);
  assert.match(adapter,/<RichTextEditor \{\.\.\.props\}/);
  assert.match(adapter,/uploadImage=\{uploadTopicMaterialImage\}/);
  assert.match(adapter,/supabase.auth.getSession\(\)/);
  assert.doesNotMatch(adapter,/contentEditable/);
  const editor=read('src/components/rich-text-editor.js');
  assert.match(editor,/contentEditable/); assert.match(editor,/role="toolbar"/); assert.match(editor,/materialContentHtml\(value\)/); assert.match(read('src/lib/material-content.mjs'),/sanitizeLearningMaterial\(/); assert.match(editor,/clipboardData.getData\("text\/plain"\)/);
  const api=read('src/app/api/admin/topic-icon/route.js');
  assert.match(api,/export const POST = createTopicImageUploadHandler\(\{ requireSuperAdmin, directory: "topic-icons" \}\)/);
  const upload=read('src/lib/server/topic-image-upload.mjs');
  assert.ok(upload.indexOf('await requireSuperAdmin')<upload.indexOf('await readBoundedBody'));
  assert.match(upload,/validateTopicIcon/); assert.match(upload,/randomUUID\(\)/); assert.match(upload,/upsert: false/); assert.doesNotMatch(upload,/\.remove\(/);
});

test('upload handler rejects unauthenticated/forbidden before body, validates bytes and handles storage errors', async () => {
  for (const status of [401,403]) {
    const POST=createTopicImageUploadHandler({requireSuperAdmin:async()=>({allowed:false,status,message:'Denied'}),directory:'topic-icons'});
    const unreadable={get headers(){assert.fail('headers accessed before authorization');},get body(){assert.fail('body accessed before authorization');}};
    assert.equal((await POST(unreadable)).status,status);
  }
  let saved;
  const storage={upload:async(...args)=>{saved=args;return {};},getPublicUrl:path=>({data:{publicUrl:`https://storage.test/${path}`}})};
  const access={allowed:true,user:{id:'00000000-0000-0000-0000-000000000001'},supabase:{storage:{from:bucket=>{assert.equal(bucket,'avatars');return storage;}}}};
  const POST=createTopicImageUploadHandler({requireSuperAdmin:async()=>access,directory:'topic-icons'});
  const request=(body,type='image/png')=>new Request('http://local/api/admin/topic-icon',{method:'POST',headers:{'content-type':type},body});
  assert.equal((await POST(request('invalid'))).status,400);
  assert.equal((await POST(request(new Uint8Array(ICON_MAX_BYTES+1)))).status,413);
  const png=Uint8Array.from([137,80,78,71,13,10,26,10]);
  assert.equal((await POST(request(png))).status,200);
  assert.match(saved[0],/^00000000-0000-0000-0000-000000000001\/topic-icons\/[a-f0-9-]{36}\.png$/);
  assert.equal(saved[2].upsert,false);
  storage.upload=async()=>({error:{message:'private detail'}});
  const failure=await POST(request(png));assert.equal(failure.status,502);assert.doesNotMatch(await failure.text(),/private detail/);
});

let engine=process.env.ADMIN_MASTER_PGLITE_MODULE;
if(!engine) { try {engine=import.meta.resolve('@electric-sql/pglite');} catch {} }
const cached='C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
if(!engine && existsSync(cached)) engine=pathToFileURL(cached).href;
test('PGlite: actual SQL CRUD, authorization, data types, pagination, retained topic fields and DB sanitization', {skip: !engine && 'Set ADMIN_MASTER_PGLITE_MODULE to a local PGlite module'}, async t => {
  const {PGlite}=await import(engine.startsWith('file:')?engine:pathToFileURL(engine).href);
  const db=await createPglite(); t.after(()=>db.close());
  await db.exec(`CREATE ROLE anon; CREATE ROLE authenticated; CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('test.uid',true),'')::uuid $$;
    CREATE FUNCTION private.is_super_admin() RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT coalesce(current_setting('test.admin',true),'false')='true' $$;
    GRANT USAGE ON SCHEMA public,auth TO authenticated,anon;`);
  await execConsolidatedSql(db);
  await execConsolidatedSql(db);
  await execConsolidatedSql(db);
  await execConsolidatedSql(db);
  // Repeatability, no live DB and no extra app dependency.
  await execConsolidatedSql(db);
  const call=async(table,id,data)=>(await db.query('SELECT public.admin_master_save($1,$2,$3) result',[table,id,data])).rows[0].result;
  const denied=e=>e.code==='42501';
  await db.exec('SET ROLE authenticated');
  for(const q of ["SELECT admin_master_list('settings')", "SELECT admin_master_save('settings')", "SELECT admin_master_delete('settings','x')"]) await assert.rejects(db.query(q),denied);
  await db.exec("SELECT set_config('test.uid','00000000-0000-0000-0000-000000000001',false)");
  await assert.rejects(db.query("SELECT admin_master_list('settings')"),denied);
  await assert.rejects(db.query('SELECT * FROM settings'),denied);
  await db.exec("SELECT set_config('test.admin','true',false)");
  const setting={group:'SYSTEM',name:'SECRET_TEST',type:'TEXT',value:'secret',options:'',description:''};
  const row=await call('settings',null,setting);
  assert.match(row.id,/^[a-f0-9-]{36}$/); assert.equal(row.value,'secret');
  assert.equal((await call('settings',row.id,{value:''})).value,'');
  await assert.rejects(call('settings',row.id,{value:true}));
  await assert.rejects(call('settings',row.id,{id:row.id,value:'x'}));
  await assert.rejects(call('settings',row.id,{type:'BOOL',value:'true'}));
  assert.equal((await call('settings',row.id,{type:'BOOL',value:'0'})).value,'0');
  await assert.rejects(call('settings',row.id,{type:'JSON'}));
  await assert.rejects(call('settings',row.id,{name:'x'.repeat(51)}));
  await assert.rejects(call('settings',row.id,{unknown:'x'}));
  await assert.rejects(call('settings',row.id,{group:''}));
  await assert.rejects(call('settings','00000000-0000-0000-0000-000000000099',{value:'x'}));
  for(const name of ['C','A','B']) await call('settings',null,{...setting,name});
  const listed=(await db.query("SELECT admin_master_list('settings',NULL,2,1) result")).rows[0].result;
  assert.deepEqual(listed.rows.map(r=>r.name),['B','C']); assert.equal(listed.total,4);
  assert.equal((await db.query("SELECT admin_master_list('settings','SECRET',25,0) result")).rows[0].result.rows[0].id,row.id);
  await db.exec("SELECT set_config('test.admin','false',false)");
  for(const q of ["SELECT admin_master_list('settings')", "SELECT admin_master_save('settings')", "SELECT admin_master_delete('settings','x')", "SELECT get_setting('SECRET_TEST')"]) await assert.rejects(db.query(q),denied);
  for(const name of ['WA_NUMBER','TRIAL_TRYOUT_COUNTER','TRIAL_GAMIFICATION_COUNTER','AUTO_CALC_COMPETENCY']) await db.query('SELECT get_setting($1)',[name]);
  await db.exec("SELECT set_config('test.admin','true',false)");
  let topic=await call('subject_topics',null,{subject_code:'MTK-smp',theme:'Theme',topic:'Topic',syllabus:'Short',icon:'https://external.test/shared.png',learning_material:'<p>Hello</p><img src=x onerror=alert(1)>',learning_material_url:''});
  assert.equal(topic.learning_material,'<p>Hello</p>');
  topic=await call('subject_topics',topic.id,{topic:'Changed'});
  assert.equal(topic.icon,'https://external.test/shared.png'); assert.equal(topic.learning_material,'<p>Hello</p>');
  const meta=(await db.query("SELECT admin_master_list('subject_topics') result")).rows[0].result.rows[0];
  assert.equal(meta.icon,topic.icon); assert.equal(meta.learning_material,topic.learning_material); assert.equal(meta.learning_material_url,'');
  for(const attack of attacks) assert.equal((await call('subject_topics',topic.id,{learning_material:attack})).learning_material,sanitizeLearningMaterial(attack));
  await assert.rejects(call('subject_topics',topic.id,{icon:'javascript:alert(1)'}));
  await db.query("SELECT admin_master_delete('settings',$1)",[row.id]);
  assert.equal((await db.query("SELECT admin_master_list('settings','SECRET') result")).rows[0].result.total,0);
});
