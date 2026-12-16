"use client";

import { useEffect, useRef, useState } from 'react';
import AdminWorkspace, { AdminTableCard, inputClass, labelClass, secondaryButtonClass, primaryButtonClass, tableClass, tableHeadClass } from '@/components/admin/admin-workspace';
import QuestionBankModal from '@/components/admin/question-bank-modal';
import { EMPTY_METADATA, cascadeOptions, changeCascade, loadBankMetadata, cascadeHint, bankFormSnapshot } from '@/lib/admin/question-bank-ui.mjs';
import { sanitizeLearningMaterial } from '@/lib/admin/learning-material.mjs';
import { hydrateMaterialMath, hydrateLegacyMath, serializeMaterialEditor } from '@/lib/admin/material-math.mjs';

function canonicalHtml(value) {
  const node = document.createElement('div');
  node.innerHTML = sanitizeLearningMaterial(value);
  hydrateMaterialMath(node, true); hydrateLegacyMath(node, true);
  return serializeMaterialEditor(node).trim();
}
import * as XLSX from 'xlsx';
import { supabase } from '@/lib/supabase';
import { useAdminToast } from '@/components/admin/admin-toast';
import MasterRichTextEditor from '@/components/admin/master-rich-text-editor';
import LearningMaterial from '@/components/learning-material';
import { BANK_PAGE_SIZE, BANK_STATUSES, BANK_STATUS_LABELS, BANK_TYPES, FILTER_FIELDS, latestVersion, normalizeBankPayload, wordCount } from '@/lib/admin/question-bank.mjs';
import { buildBankExportWorkbook } from '@/lib/admin/question-import.mjs';

const labels = {education_level_id:'Jenjang',grade:'Kelas',subject_code:'Mata pelajaran',theme:'Tema',topic:'Topik',difficulty:'Kesulitan'};
const typeLabels = {PG_TUNGGAL:'Pilihan Ganda Tunggal',PGK_MA:'Pilihan Ganda Kompleks',PGK_KATEGORI:'Pilihan Ganda Kategori'};
export default function QuestionBankPage() {
  const toast = useAdminToast();
  const setMessage = (msg) => { if (msg) toast.success(msg); };
  const [filters,setFilters] = useState({});
  const [search,setSearch] = useState('');
  const [active,setActive] = useState(null);
  const [rows,setRows] = useState([]);
  const [total,setTotal] = useState(0);
  const [offset,setOffset] = useState(0);
  const [form,setForm] = useState(null);
  const [metadata,setMetadata] = useState(EMPTY_METADATA);
  const subjects = metadata.subjects;
  const [metadataReady,setMetadataReady] = useState(false);
  const uploadLock = useRef({});
  const baseline = useRef('');
  useEffect(() => {
    let live = true;
    loadBankMetadata(api).then(data => { if(live) { setMetadata(data); setMetadataReady(true); } }).catch(error => { if(live) toast.error(error.message); });
    return () => { live = false; };
  }, [toast]);
  const [busy,setBusy] = useState(false);
  const [uploads,setUploads] = useState({});
  const [saveToast,setSaveToast] = useState(null);
  const lock = useRef(false);
  const panel = useRef(null);
  const uploading = Object.values(uploads).some(Boolean);
  useEffect(() => {
    if (!saveToast) return undefined;
    const timer = window.setTimeout(() => setSaveToast(null), saveToast.type === 'error' ? 7000 : 5000);
    return () => window.clearTimeout(timer);
  }, [saveToast]);
  async function api(body) {
    const {data,error} = await supabase.auth.getSession();
    if (error || !data.session) throw new Error('Silakan masuk kembali.');
    const response = await fetch('/api/admin/bank/questions',{method:'POST',headers:{'Content-Type':'application/json',Authorization:`Bearer ${data.session.access_token}`},body:JSON.stringify(body),cache:'no-store'});
    const result = await response.json();
    if (!response.ok) throw new Error(result.message || 'Permintaan gagal.');
    return result;
  }
  async function load(criteria,start=0) {
    const result = await api({action:'search',...criteria,offset:start});
    setRows(result.rows); setTotal(result.total); setOffset(start); setActive(criteria);
    if (result.capped) toast.warning('Hasil dibatasi 500 soal. Persempit filter untuk menemukan soal lainnya.');
    return result;
  }
  async function run(action) {
    if (lock.current || Object.values(uploadLock.current).some(Boolean)) return;
    lock.current=true; setBusy(true);
    try { await action(); } catch(error) { toast.error(error.message); }
    finally { lock.current=false; setBusy(false); }
  }
  function confirmLeave() {
    return !form || bankFormSnapshot(form,canonicalHtml) === baseline.current || window.confirm('Buang perubahan formulir yang belum disimpan?');
  }
  async function review(q) {
    if (!confirmLeave()) return;
    const metadata=await loadBankMetadata(api);
    setMetadata(metadata); setMetadataReady(true);
    const subject=metadata.subjects.find(s=>s.subject_code===q.subject_code && s.education_level_id===q.education_level_id);
    open({...q,subject_name:subject?.name || ''},metadata.subjects);
  }
  async function paginate(start) {
    if (!confirmLeave()) return;
    await load(active,start);
    setForm(null);
  }
  async function navigate(direction) {
    const count=Math.min(total,500);
    const current=index<0?-1:offset+index;
    const target=direction==='first'?0:direction==='last'?count-1:current+direction;
    if (!active || current<0 || target<0 || target>=count || target===current) return;
    if (!confirmLeave()) return;
    const start=Math.floor(target/BANK_PAGE_SIZE)*BANK_PAGE_SIZE;
    if (start===offset) { open(rows[target-start]); return; }
    const result=await api({action:'search',...active,offset:start});
    const question=result.rows[target-start];
    if (!question || target>=Math.min(result.total,500)) throw new Error('Hasil berubah. Jalankan Cari ulang.');
    // Prepare the form before committing the new result page.
    open(question);
    setRows(result.rows); setTotal(result.total); setCapped(result.capped); setOffset(start);
  }
  function open(q,catalog=subjects,scroll=true) {
    const v=latestVersion(q), s=v.question_stimuli;
    const categories = (v.question_category_items?.[0]?.category_label || 'BENAR / SALAH').split(/\s*\/\s*/).map(item=>item.trim()).filter(Boolean);
    const category_items = (v.question_category_items || []).map(item=>{const raw=String(item.correct_category || '').trim(); const matched=categories.find(c=>c.toUpperCase()===raw.toUpperCase()); return {...item,correct_category:matched ?? raw};});
    const nextForm = {...q,...v,id:q.id,version_id:v.id,expected_status:q.question_status,question_status:v.version_status==='SUPERSEDED'?q.question_status:v.version_status,
      stimulus:s?{...s,enabled:true}:{enabled:false,stimulus_type:'TEKS',title:'',content_text:'',file_url:'',media_description:'',source_reference:'',usage_rights:'ORISINAL'},
      difficulty:q.difficulty==='SUSAH'?'SULIT':q.difficulty,
      subject_name:catalog.find(subject=>subject.subject_code===q.subject_code && subject.education_level_id===q.education_level_id)?.subject_name || '',
      options:v.question_options || [],category_items,categories,clue:v.clue || '',estimate_minutes:v.estimate_minutes ?? 2};
    baseline.current = bankFormSnapshot(nextForm,canonicalHtml);
    setForm(nextForm);
    if (scroll) setTimeout(()=>panel.current?.scrollIntoView({behavior:'smooth',block:'start'}),0);
  }
  const change=(key,value)=>setForm(prev=>({...prev,[key]:value}));
  const index=form?rows.findIndex(q=>q.id===form.id):-1;
  const disabled=busy || uploading;
  function field(key,label,props={}) { return <label className="block">{label}<input className={inputClass} value={form[key] ?? ''} onChange={e=>change(key,e.target.value)} {...props}/></label>; }
  function closeReview() {
    if (lock.current || Object.values(uploadLock.current).some(Boolean)) return;
    if (confirmLeave()) setForm(null);
  }
  function select(key,values,setValues,review=false) {
    const options=cascadeOptions(metadata,values,key);
    const current=String(values[key] ?? '');
    return <label key={key} className={labelClass}>{labels[key]}<select className={inputClass} value={current} disabled={!metadataReady || disabled || !options.length} onChange={e=>setValues(prev=>changeCascade(prev,key,e.target.value,metadata))}>
      <option value="">{review?'Pilih':'Semua'} {labels[key]}</option>
      {current && !options.some(o=>String(o.value)===current) && <option value={current} disabled>{current} (pilih ulang)</option>}
      {options.map(o=><option key={o.value} value={o.value}>{o.label}</option>)}
    </select><small className="block text-amber-800">{!metadataReady ? 'Metadata belum tersedia. Periksa pesan kesalahan atau muat ulang halaman.' : cascadeHint(metadata,values,key)}</small></label>;
  }
  function editor(key,label,value,onChange,compact=false) { return <div className="min-w-0 w-full"><p className="font-semibold mb-1">{label}</p><MasterRichTextEditor key={`${form.id}-${key}`} label={label} value={value || ''} onChange={onChange} compact={compact} disabled={busy} onBusy={value=>{uploadLock.current={...uploadLock.current,[key]:value};setUploads(prev=>({...prev,[key]:value}));}}/></div>; }
  function reviewNav(ariaLabel='Navigasi review soal') {
    return (
      <nav aria-label={ariaLabel} className="flex flex-wrap items-center gap-2 sm:gap-3">
        <span aria-live="polite" className="text-sm font-semibold text-slate-600"># {index<0?0:offset+index+1} / {Math.min(total,500)}</span>
        <button aria-label="Pertama" className={secondaryButtonClass} disabled={disabled || index<0 || offset+index<=0} onClick={()=>run(()=>navigate('first'))}><span className="sm:hidden" aria-hidden="true">&lt;&lt;</span><span className="hidden sm:inline">Pertama</span></button>
        <button aria-label="Sebelum" className={secondaryButtonClass} disabled={disabled || index<0 || offset+index<=0} onClick={()=>run(()=>navigate(-1))}><span className="sm:hidden" aria-hidden="true">&lt;</span><span className="hidden sm:inline">Sebelum</span></button>
        <button aria-label="Setelah" className={secondaryButtonClass} disabled={disabled || index<0 || offset+index>=Math.min(total,500)-1} onClick={()=>run(()=>navigate(1))}><span className="sm:hidden" aria-hidden="true">&gt;</span><span className="hidden sm:inline">Setelah</span></button>
        <button aria-label="Terakhir" className={secondaryButtonClass} disabled={disabled || index<0 || offset+index>=Math.min(total,500)-1} onClick={()=>run(()=>navigate('last'))}><span className="sm:hidden" aria-hidden="true">&gt;&gt;</span><span className="hidden sm:inline">Terakhir</span></button>
      </nav>
    );
  }
  async function save() {
    setSaveToast(null);
    const createsNewVersion = form.version_status === 'PUBLISHED' && ['DRAFT', 'PENDING_REVIEW', 'REVISION_NEEDED', 'APPROVED'].includes(form.question_status);
    if (!createsNewVersion) {
      const confirmed = window.confirm('Perubahan akan disimpan menimpa data lama. Lanjut?');
      if (!confirmed) return;
    }
    try {
      const payload=normalizeBankPayload(form);
      const saved=await api({action:'save',id:form.id,version_id:form.version_id,expected_status:form.expected_status,payload});
      const refreshed=await load(active,offset);
      const updatedRow=(refreshed?.rows || []).find(row=>row.id===form.id);
      if (updatedRow) {
        open(updatedRow,subjects,false);
      } else {
        const nextForm={...form,version_id:saved?.version_id || form.version_id,expected_status:payload.question_status,question_status:payload.question_status};
        baseline.current=bankFormSnapshot(nextForm,canonicalHtml);
        setForm(nextForm);
      }
      setSaveToast({type:'success',text:saved?.new_version===false?'Perubahan berhasil disimpan pada versi saat ini.':'Revisi baru berhasil disimpan; histori tetap tersedia.'});
    } catch (error) {
      setSaveToast({type:'error',text:error.message || 'Gagal menyimpan perubahan.'});
    }
  }
  async function exportXlsx() {
    const criteria = active || { search, filters };
    const allRows = [];
    let currentOffset = 0;
    let isCapped = false;
    while (true) {
      const result = await api({ action: 'search', ...criteria, offset: currentOffset });
      const batch = result.rows || [];
      allRows.push(...batch);
      isCapped = Boolean(result.capped);
      currentOffset += batch.length;
      if (batch.length === 0 || currentOffset >= (result.total || 0)) break;
    }
    if (!allRows.length) {
      toast.warning('Tidak ada soal yang cocok untuk diexport.');
      return;
    }
    let templateBuffer = null;
    try {
      const resp = await fetch('/templates/template-exim-bank-soal.xlsx', { cache: 'no-store' });
      if (resp.ok) templateBuffer = await resp.arrayBuffer();
    } catch {
      templateBuffer = null;
    }
    const wb = buildBankExportWorkbook(allRows, templateBuffer);
    const stamp = new Date().toISOString().slice(0, 16).replace(/[-:T]/g, '');
    const fileName = `export-bank-soal-${stamp}.xlsx`;
    XLSX.writeFile(wb, fileName);
    toast.success(`Berhasil mengexport ${allRows.length} soal ke ${fileName}.${isCapped ? ' (Dibatasi maksimal 500 soal; persempit filter jika perlu.)' : ''}`);
  }
  async function archive(q) {
    if (!window.confirm(`Arsipkan soal ${q.question_code}? Konten dan histori tidak dihapus.`)) return;
    const reason=window.prompt('Alasan pengarsipan (5–2000 karakter):');
    if (reason===null) return;
    if (reason.trim().length<5 || reason.trim().length>2000) throw new Error('Alasan harus 5–2000 karakter.');
    await api({action:'archive',id:q.id,version_id:latestVersion(q).id,expected_status:q.question_status,reason:reason.trim()});
    if (form?.id===q.id) setForm(null);
    await load(active,offset); setMessage('Soal berhasil diarsipkan.');
  }
  return <AdminWorkspace active="Bank Soal" title="Bank Soal" breadcrumb="DASHBOARD / KONTEN AKADEMIK / BANK SOAL" contentClassName="!mx-0 !max-w-none">
    <p className="text-sm text-slate-600">Kelola dan review bank soal. Data ditampilkan setelah pencarian.</p>
    <form className="rounded-2xl border border-slate-200 bg-white p-5 shadow-sm grid sm:grid-cols-2 xl:grid-cols-4 gap-4 items-start" onSubmit={e=>{e.preventDefault(); if(disabled || !confirmLeave()) return; run(async()=>{await load({search,filters});setForm(null);});}}>
      <label className={`${labelClass} col-span-full`}>Pencarian Bebas<input type="search" className={inputClass} value={search} onChange={e=>setSearch(e.target.value)} placeholder="Kode soal, kode batch, pertanyaan, mapel, tema, topik"/></label>
      {FILTER_FIELDS.map(key=>select(key,filters,setFilters))}
      <label className={labelClass}>Jenis Soal<select className={inputClass} value={filters.question_type || ''} disabled={disabled} onChange={e=>setFilters(prev=>({...prev,question_type:e.target.value}))}><option value="">Semua Jenis Soal</option>{BANK_TYPES.map(value=><option key={value} value={value}>{typeLabels[value]}</option>)}</select></label>
      <label className={labelClass}>Status<select className={inputClass} value={filters.question_status || ''} disabled={disabled} onChange={e=>setFilters(prev=>({...prev,question_status:e.target.value}))}><option value="">Semua Status</option>{BANK_STATUSES.map(value=><option key={value} value={value}>{BANK_STATUS_LABELS[value]}</option>)}</select></label>
      <div className="flex flex-wrap gap-2 self-end">
        <button type="submit" className={primaryButtonClass} disabled={disabled}>Cari</button>
        <button type="button" className={secondaryButtonClass} disabled={disabled} onClick={()=>run(exportXlsx)}>Export XLSX</button>
      </div>
    </form>
    <AdminTableCard><table className={tableClass}><thead className={tableHeadClass}><tr>{['#','Kode soal','Jenjang / kelas','Mapel','Tema / topik','Pertanyaan','Jenis soal','Kesulitan','Status','Aksi'].map(v=><th scope="col" className="px-4 py-3" key={v}>{v}</th>)}</tr></thead><tbody className="divide-y divide-slate-100">
      {rows.map((q,i)=><tr key={q.id} className="align-top text-slate-700 hover:bg-slate-50 [&>td]:px-4 [&>td]:py-3"><td>{offset+i+1}</td><td className="font-semibold whitespace-nowrap">{q.question_code}</td><td>{q.education_level_id}<br/><span className="text-xs text-slate-500">Kelas {q.grade}</span></td><td>{q.subject_name}</td><td>{q.theme || '-'}<br/><span className="text-xs text-slate-500">{q.topic || '-'}</span></td><td className="min-w-64 max-w-lg break-words"><LearningMaterial value={latestVersion(q)?.question_text || ''}/></td><td>{typeLabels[q.question_type] || q.question_type}</td><td>{q.difficulty}</td><td><span className="inline-flex rounded-lg border border-slate-200 bg-slate-50 px-2 py-1 text-xs font-semibold">{q.question_status}</span></td><td><div className="flex flex-wrap justify-end gap-2"><button disabled={disabled} className={`rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-xs font-bold text-slate-700 hover:bg-slate-50 disabled:opacity-60`} onClick={()=>run(()=>review(q))}>Review</button><button disabled={disabled} className={`rounded-lg border border-rose-300 bg-white px-3 py-1.5 text-xs font-bold text-rose-700 hover:bg-rose-50 disabled:opacity-60`} onClick={()=>run(()=>archive(q))}>Arsipkan</button></div></td></tr>)}
      {!rows.length && <tr><td colSpan={10} className="p-8 text-center">{busy?'Memuat…':active?'Tidak ada soal yang cocok.':'Belum ada pencarian. Isi filter lalu klik Cari.'}</td></tr>}
    </tbody></table></AdminTableCard>
    {active && <nav aria-label="Paging Bank Soal" className="flex flex-wrap justify-between gap-3 items-center text-sm"><button className={secondaryButtonClass} disabled={disabled || offset===0} onClick={()=>run(()=>paginate(Math.max(0,offset-BANK_PAGE_SIZE)))}>Halaman sebelumnya</button><span className="text-slate-600">{total} hasil · halaman {offset/BANK_PAGE_SIZE+1}</span><button className={secondaryButtonClass} disabled={disabled || offset+BANK_PAGE_SIZE>=total} onClick={()=>run(()=>paginate(offset+BANK_PAGE_SIZE))}>Halaman berikutnya</button></nav>}
    {form && <QuestionBankModal onClose={closeReview}><div className="flex justify-between gap-4"><h2 id="bank-review-title" className="font-bold text-xl">Review {form.question_code}</h2><button aria-label="Tutup review" disabled={disabled} onClick={closeReview}>Tutup</button></div>
      {reviewNav('Navigasi review soal')}
      <fieldset disabled={disabled} className="grid md:grid-cols-3 gap-3">{FILTER_FIELDS.map(key=>select(key,form,setForm,true))}</fieldset>
      <label className="block"><input type="checkbox" checked={form.stimulus.enabled} disabled={disabled} onChange={e=>change('stimulus',{...form.stimulus,enabled:e.target.checked})}/> Gunakan stimulus</label>
      {form.stimulus.enabled && editor('stimulus','Stimulus',form.stimulus.content_text,value=>change('stimulus',{...form.stimulus,content_text:value}))}
      {editor('question_text','Text Pertanyaan',form.question_text,value=>change('question_text',value))}
      <fieldset disabled={disabled} className="flex gap-4 flex-wrap"><legend>Jenis soal</legend>{['PG_TUNGGAL','PGK_MA','PGK_KATEGORI'].map(v=><label key={v}><input type="radio" name="question_type" checked={form.question_type===v} onChange={()=>change('question_type',v)}/> {typeLabels[v]}</label>)}</fieldset>
      <fieldset disabled={disabled} className="space-y-3"><legend className="font-semibold">Jawaban (maksimal 4)</legend>
      {form.question_type==='PGK_KATEGORI'?<>
        <div className="min-w-0">
          <p id="bank-category-choices" className={labelClass}>Pilihan Kategori</p>
          <div role="group" aria-labelledby="bank-category-choices" className="flex flex-nowrap items-end gap-2 overflow-x-auto pb-2">
            {form.categories.map((v,i)=><div className="flex shrink-0 items-end gap-2" key={i}><label className={`${labelClass} w-36`}><span className="sr-only">Kategori {i+1}</span><input className={inputClass} value={v} onChange={e=>change('categories',form.categories.map((x,j)=>i===j?e.target.value:x))}/></label><button type="button" disabled={disabled} className="shrink-0 rounded-lg border border-rose-300 bg-white px-3 py-2 text-sm font-bold text-rose-700 hover:bg-rose-50 disabled:opacity-60" aria-label={`Hapus kategori ${i+1}`} onClick={()=>{if(window.confirm(`Hapus kategori ${i+1}?`)) change('categories',form.categories.filter((_,j)=>j!==i));}}>Hapus</button></div>)}
            <button type="button" className={`${secondaryButtonClass} shrink-0 whitespace-nowrap`} disabled={disabled || form.categories.length>=4} onClick={()=>change('categories',[...form.categories,''])}>+ Kategori</button>
          </div>
        </div>
        {form.category_items.map((item,i)=><div key={i} className="border border-slate-300 rounded-lg p-3 space-y-3">
          {editor(`item-${i}`,`Pernyataan ${i+1}`,item.item_text,value=>change('category_items',form.category_items.map((x,j)=>j===i?{...x,item_text:value}:x)),true)}
          <div className="flex flex-nowrap items-center justify-between gap-3">
            <label className={`${labelClass} flex min-w-0 items-center gap-2`}><span className="shrink-0">Kunci kategori: </span><select className={`${inputClass} !mt-0 min-w-0 !w-auto flex-1`} value={item.correct_category} onChange={e=>change('category_items',form.category_items.map((x,j)=>j===i?{...x,correct_category:e.target.value}:x))}><option value="">Pilih</option>{form.categories.map((v,j)=><option key={j} value={v}>{v}</option>)}</select></label>
            <button type="button" disabled={disabled} className="ml-auto shrink-0 rounded-lg border border-rose-300 bg-white px-3 py-2 text-sm font-bold text-rose-700 hover:bg-rose-50 disabled:opacity-60" aria-label={`Hapus pernyataan ${i+1}`} onClick={()=>{if(window.confirm(`Hapus pernyataan ${i+1}?`)) change('category_items',form.category_items.filter((_,j)=>j!==i));}}>Hapus</button>
          </div>
        </div>)}
        <button type="button" className={secondaryButtonClass} disabled={disabled || form.category_items.length>=4} onClick={()=>change('category_items',[...form.category_items,{item_text:'',correct_category:'',explanation:''}])}>+ Pernyataan</button>
      </>:<>{form.options.map((option,i)=><div key={i} className="border border-slate-300 rounded-lg p-3 space-y-3"><p className="font-semibold">Jawaban {String.fromCharCode(65+i)}</p>{editor(`option-${i}`,'Text Jawaban',option.option_text,value=>change('options',form.options.map((x,j)=>j===i?{...x,option_text:value}:x)),true)}<div className="flex items-center justify-between gap-3"><label><input type="checkbox" name="correct_answer" checked={option.is_correct} onChange={e=>change('options',form.options.map((x,j)=>({...x,is_correct:form.question_type==='PG_TUNGGAL'?(j===i?e.target.checked:false):j===i?e.target.checked:x.is_correct})))}/> Kunci Jawaban</label><button type="button" onClick={()=>change('options',form.options.filter((_,j)=>j!==i))}>Hapus</button></div></div>)}<button type="button" disabled={form.options.length>=4} onClick={()=>change('options',[...form.options,{option_text:'',is_correct:false,explanation:''}])}>+ Jawaban</button></>}
      </fieldset>
      {editor('explanation','Pembahasan',form.explanation,value=>change('explanation',value))}
      <fieldset disabled={disabled} className="grid md:grid-cols-3 gap-3"><label className="md:col-span-3">Petunjuk ({wordCount(form.clue)}/100 kata)<textarea className={inputClass} value={form.clue} onChange={e=>change('clue',e.target.value)}/></label>{field('estimate_minutes','Estimasi pengerjaan (menit)',{type:'number',min:0.01,max:1440,step:0.01})}<label>Status revisi<select className={inputClass} value={form.question_status} onChange={e=>change('question_status',e.target.value)}>{BANK_STATUSES.map(v=><option key={v}>{v}</option>)}</select></label></fieldset>
      <p className="text-sm">Revisi baru mempertahankan histori. Status APPROVED/PUBLISHED tetap memerlukan izin review, moderasi, dan publikasi. Versi terbit lama tetap aktif selama penggantinya belum diterbitkan.</p>
      <div className="flex flex-wrap items-center justify-between gap-3 border-t border-slate-200 pt-5">
        {reviewNav('Navigasi review soal bawah')}
        <div className="ml-auto flex flex-wrap justify-end gap-3">
          <button disabled={disabled} className={primaryButtonClass} onClick={()=>run(save)}>Simpan</button>
          <button className={secondaryButtonClass} disabled={disabled} onClick={closeReview}>Batal</button>
        </div>
      </div>
    </QuestionBankModal>}
    {saveToast && (
      <div
        role={saveToast.type==='error'?'alert':'status'}
        aria-live={saveToast.type==='error'?'assertive':'polite'}
        className={`fixed bottom-4 left-1/2 z-[110] flex w-[calc(100%-2rem)] max-w-md -translate-x-1/2 items-start justify-between gap-3 rounded-xl border px-4 py-3 text-sm shadow-lg ${
          saveToast.type==='error'
            ? 'border-red-300 bg-red-50 text-red-800'
            : 'border-emerald-300 bg-emerald-50 text-emerald-800'
        }`}
      >
        <p className="min-w-0 flex-1 font-medium">{saveToast.text}</p>
        <button
          type="button"
          aria-label="Tutup notifikasi"
          onClick={()=>setSaveToast(null)}
          className="shrink-0 rounded-md px-1.5 py-0.5 text-base font-bold leading-none opacity-70 hover:opacity-100"
        >
          ×
        </button>
      </div>
    )}
  </AdminWorkspace>;
}
