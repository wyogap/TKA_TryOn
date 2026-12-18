import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import { BANK_PAGE_SIZE, normalizeBankPayload, wordCount, latestVersion } from '../src/lib/admin/question-bank.mjs';
const base=()=>({education_level_id:'sd',grade:6,subject_code:'MTK-sd',subject_name:'Matematika',question_text:'<p>Hitung 1+1</p>',explanation:'',question_type:'PG_TUNGGAL',question_status:'DRAFT',difficulty:'MUDAH',estimate_minutes:2,options:[{option_text:'2',is_correct:true},{option_text:'3',is_correct:false}]});
test('tunggal, kompleks dan batas empat jawaban',()=>{
 assert.equal(normalizeBankPayload(base()).options[0].option_code,'A');
 assert.throws(()=>normalizeBankPayload({...base(),options:[{option_text:'1'},{option_text:'2'}]}),/kunci/);
 assert.throws(()=>normalizeBankPayload({...base(),options:[{option_text:'1',is_correct:true},{option_text:'2',is_correct:true}]}),/tepat satu/);
 assert.throws(()=>normalizeBankPayload({...base(),options:Array(5).fill({option_text:'x',is_correct:true})}),/2–4/);
 assert.equal(normalizeBankPayload({...base(),question_type:'PG_KOMPLEKS'}).question_type,'PGK_MA');
});
test('clue, estimasi, sanitasi dan versi terbaru',()=>{
 assert.equal(wordCount(' satu  dua\n tiga '),3);
 assert.throws(()=>normalizeBankPayload({...base(),clue:Array(101).fill('kata').join(' ')}),/100/);
 assert.throws(()=>normalizeBankPayload({...base(),estimate_minutes:0}),/Estimasi/);
 assert.doesNotMatch(normalizeBankPayload({...base(),question_text:'<p onclick="alert(1)">Soal</p><script>alert(1)</script>'}).question_text,/onclick|<script/);
 assert.equal(latestVersion({question_versions:[{version_number:1},{version_number:3}]}).version_number,3);
});
test('kategori unik, maksimal empat dan kunci harus anggota kategori',()=>{
 const p={...base(),question_type:'PGK_KATEGORI',categories:['Sesuai','Tidak Sesuai'],category_items:[{item_text:'Pernyataan',correct_category:' sesuai '}]};
 const normalized=normalizeBankPayload(p);
 assert.equal(normalized.category_items[0].category_label,'Sesuai / Tidak Sesuai');
 assert.equal(normalized.category_items[0].correct_category,'Sesuai');
 assert.equal(normalized.category_items[0].item_number,1);
 assert.throws(()=>normalizeBankPayload({...p,categories:['Benar','Benar']}),/unik/);
 assert.throws(()=>normalizeBankPayload({...p,category_items:[{item_text:'x',correct_category:'Lain'}]}),/kunci/);
});
test('backend menerapkan ADMIN, concurrency, workflow dan soft archive',()=>{
 const sql=readFileSync(new URL('../docs/database/migration-admin-question-bank.sql',import.meta.url),'utf8');
 for(const marker of ["pr.account_type='ADMIN'","bank_question.question_status<>'ARCHIVED'",'FOR UPDATE',"ERRCODE='40001'",'public.save_question_revision','public.archive_question','public.review_question_version','REVOKE ALL ON FUNCTION','before_metadata','public.question_import_batches','import_batch.batch_code']) assert.ok(sql.includes(marker),marker);
 // SQL aliases must not shadow the PL/pgSQL q row or v UUID variables.
 assert.doesNotMatch(sql,/FROM public\.questions q\b|\) v ON true/);
 assert.match(sql,/question_id=bank_question\.id/);
 assert.doesNotMatch(sql,/DELETE FROM\s+public\.(?:questions|question_versions|question_stimuli|admin_question_bank_audit)|TRUNCATE TABLE|DROP TABLE/i);
 const page=readFileSync(new URL('../src/app/admin/bank/questions/page.js',import.meta.url),'utf8');
 assert.match(page,/loadBankMetadata/);
 assert.match(page,/MasterRichTextEditor/);
 assert.match(page,/LearningMaterial value=/);
});
test('mapel referensial: nama input dibuang, RPC lookup aktif sesuai jenjang',()=>{
 assert.equal(normalizeBankPayload({...base(),subject_name:'Nama palsu'}).subject_name,undefined);
 assert.throws(()=>normalizeBankPayload({...base(),subject_code:' '}),/kode mapel/);
 const sql=readFileSync(new URL('../docs/database/migration-admin-question-bank.sql',import.meta.url),'utf8');
 assert.match(sql,/SELECT s\.\* INTO STRICT subject FROM public\.subjects s/);
 assert.match(sql,/s\.education_level_id=p->>'education_level_id' AND s\.is_active/);
 assert.match(sql,/FOR SHARE/);
 assert.ok(sql.includes("'subject_name',subject.name"));
 assert.match(sql,/SET subject_code=subject\.subject_code,subject_name=subject\.name/);
 const metadata=sql.split("IF p_action='metadata' THEN")[1].split('END IF;')[0];
 assert.doesNotMatch(metadata,/public\.questions|question_versions/);
 const route=readFileSync(new URL('../src/app/api/admin/bank/questions/route.js',import.meta.url),'utf8');
 assert.match(route,/\['metadata','search','save','archive'\]/);
});
test('navigasi boundary/pagination: satu konfirmasi, batal dan kegagalan mempertahankan form',async()=>{
 const page=readFileSync(new URL('../src/app/admin/bank/questions/page.js',import.meta.url),'utf8');
 const functions=page.slice(page.indexOf('  function confirmLeave()'),page.indexOf('  function open(q,'));
 for (const direction of [-1,1]) {
  for (const accept of [false,true]) {
   const events=[];
   const context={BANK_PAGE_SIZE,form:{id:'edited'},index:direction<0?0:24,rows:Array.from({length:25},()=>({})),total:150,offset:25,active:{search:'aktif'},window:{confirm:()=>{events.push('confirm');return accept;}},api:async()=>{events.push('api');return {rows:Array.from({length:25},(_,i)=>({id:i===24?'last':'first'})),total:150};},open:q=>events.push(q.id),setRows:()=>{},setTotal:()=>{},setOffset:()=>{},setCapped:()=>{},setSubjects:()=>{},setForm:()=>events.push('clear'),load:async()=>events.push('load')};
   Object.assign(context,{bankFormSnapshot:()=> 'changed',canonicalHtml:value=>value,baseline:{current:'pristine'}});
   const callApi=context.api;
   context.api=payload=>{assert.equal(payload.offset,direction<0?0:50);return callApi(payload);};
   const actions=runInNewContext(`${functions}; ({navigate,paginate})`,context);
   await actions.navigate(direction);
   assert.deepEqual(events,accept?['confirm','api',direction<0?'last':'first']:['confirm']);
   events.length=0;
   await actions.paginate(100);
   assert.deepEqual(events,accept?['confirm','load','clear']:['confirm']);
   if (accept) {
    events.length=0; context.load=async()=>{throw new Error('offline');};
    await assert.rejects(actions.paginate(100),/offline/);
    assert.deepEqual(events,['confirm']);
   }
  }
 }
 assert.match(page,/offset\/BANK_PAGE_SIZE\+1/);
 assert.match(page,/offset\+BANK_PAGE_SIZE>=total/);
 assert.match(page,/type="checkbox" name="correct_answer"/);
 assert.match(page,/Pilihan Ganda Tunggal/);
 assert.match(page,/text-xs text-slate-500/);
});
test('arsip batal tidak memanggil API; alasan valid dan warna sama dengan Hapus master',async()=>{
 const page=readFileSync(new URL('../src/app/admin/bank/questions/page.js',import.meta.url),'utf8');
 const master=readFileSync(new URL('../src/components/admin/master-data-workspace.js',import.meta.url),'utf8');
 const colors='border-rose-300 bg-white';
 assert.ok(master.includes(colors)); assert.ok(page.includes(colors));
 assert.doesNotMatch(page,/secondaryButtonClass\} text-rose/);
 const source=page.slice(page.indexOf('  async function archive(q)'),page.indexOf('  return <AdminWorkspace'));
 for(const [confirm,reason,expected] of [[false,'valid reason',[]],[true,null,['prompt']],[true,'bad',['prompt']],[true,'  valid reason  ',['prompt','api','load','message']]]) {
  const events=[];
  const archive=runInNewContext(`${source}; archive`,{window:{confirm:()=>confirm,prompt:()=>{events.push('prompt');return reason;}},latestVersion:()=>({id:'v'}),form:null,active:{},offset:0,api:async p=>{assert.equal(p.reason,'valid reason');events.push('api');},load:async()=>events.push('load'),setMessage:()=>events.push('message')});
  if(reason==='bad' && confirm) await assert.rejects(archive({id:'q'}),/Alasan/); else await archive({id:'q'});
  assert.deepEqual(events,expected);
 }
});
