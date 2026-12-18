-- Standarisasi ejaan status: NEEDS_REVISION -> REVISION_NEEDED.
-- STATUS: DRAFT, belum diterapkan. Jalankan manual di Supabase SQL Editor sebagai postgres,
-- SETELAH seluruh migrasi historis (stage-5/7/8, admin-stimuli, admin-question-bank,
-- admin-bank-import) dan SEBELUM maintenance-flag-questions-few-options.sql.
--
-- Isi:
--   1) Drop dinamis CHECK constraint status lama (nama bisa bervariasi antar deployment) +
--      backfill data public.questions.question_status dan public.question_versions.version_status,
--      lalu pasang constraint kanonik dengan ejaan baru REVISION_NEEDED.
--   2) CREATE OR REPLACE empat fungsi inti aplikasi (body disalin verbatim dari draft kanonik,
--      hanya nilai string 'NEEDS_REVISION' ditukar):
--        public.admin_question_bank, public.review_question_version, private.save_v81_import_batch, public.admin_bank_import
--      Khusus public.admin_bank_import: whitelist status impor diperluas menjadi
--      DRAFT/PENDING_REVIEW/REVISION_NEEDED/APPROVED/PUBLISHED agar hasil ekspor (yang kini menulis
--      status database apa adanya) dapat diimpor kembali.
--   3) Enam fungsi A02 hanya didefinisikan ulang BILA masih ada pada deployment target
--      (guard EXISTS pada pg_proc, dicocokkan berdasarkan schema + nama fungsi):
--        private.a02_freeze, private.a02_freeze_shared, public.a02_classify, public.a02_editorial, public.a02_stimulus_review, public.a02_question_metadata
--      Pada database yang sudah menjalankan migration-drop-a02-tables.sql, relasi a02_* sudah
--      tidak ada; tanpa guard ini CREATE OR REPLACE gagal saat plpgsql mengompilasi body
--      ("relation public.a02_taxonomy_versions does not exist"). Guard juga mencegah
--      "menghidupkan kembali" fungsi yang sengaja dicabut.
--   4) SET LOCAL check_function_bodies = off: plpgsql tidak memvalidasi referensi tabel saat
--      CREATE, hanya saat fungsi dipanggil. Diperlukan karena sebagian deployment sudah
--      melepas tabel A02 sementara fungsinya (trigger/RPC) masih tersisa.
--   5) Verifikasi fail-closed: tidak ada baris dan tidak ada fungsi public/private yang masih
--      memakai 'NEEDS_REVISION'; constraint baru aktif.
--
-- Tabel audit historis (question_archive_audit.previous_status, question_workflow_audit,
-- a02_editorial_events) SENGAJA tidak ditulis ulang: nilai lama di sana adalah jejak kejadian.
-- CREATE OR REPLACE mempertahankan signature, owner, dan ACL. Aman dijalankan ulang.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL check_function_bodies = off;

-- ============================================================
-- 1. Constraint lama dilepas (ditemukan dinamis), data dibackfill, constraint baru dipasang
-- ============================================================
DO $drop$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT conrelid::regclass AS rel, conname
    FROM pg_catalog.pg_constraint
    WHERE contype = 'c'
      AND conrelid IN ('public.questions'::regclass, 'public.question_versions'::regclass)
      AND pg_get_constraintdef(oid) LIKE '%NEEDS_REVISION%'
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.rel, r.conname);
  END LOOP;
END;
$drop$;

UPDATE public.questions
  SET question_status = 'REVISION_NEEDED'
  WHERE question_status = 'NEEDS_REVISION';

UPDATE public.question_versions
  SET version_status = 'REVISION_NEEDED'
  WHERE version_status = 'NEEDS_REVISION';

ALTER TABLE public.questions DROP CONSTRAINT IF EXISTS questions_question_status_check;
ALTER TABLE public.questions ADD CONSTRAINT questions_question_status_check
  CHECK (question_status IN ('DRAFT','PENDING_REVIEW','REVISION_NEEDED','APPROVED','PUBLISHED','ARCHIVED'));

ALTER TABLE public.question_versions DROP CONSTRAINT IF EXISTS question_versions_version_status_check;
ALTER TABLE public.question_versions ADD CONSTRAINT question_versions_version_status_check
  CHECK (version_status IN ('DRAFT','PENDING_REVIEW','REVISION_NEEDED','APPROVED','PUBLISHED','SUPERSEDED'));

-- ============================================================
-- 2. Fungsi inti aplikasi (selalu didefinisikan ulang)
-- ============================================================

-- public.admin_question_bank  (sumber: docs/database/migration-admin-question-bank.sql)
CREATE OR REPLACE FUNCTION public.admin_question_bank(p_action text,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE locked_question public.questions%ROWTYPE; subject public.subjects%ROWTYPE; latest uuid; current_version_status text; next_stimulus_id uuid; create_new_version boolean; result jsonb; p jsonb; rev_payload jsonb; typ text; target text; saved_version_id uuid; rows jsonb; total bigint; offst integer;
 meta_limit integer; meta_key text; meta_rows jsonb; meta_page jsonb := '{}'::jsonb;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.profiles pr JOIN auth.users u ON u.id=pr.id WHERE pr.id=auth.uid() AND pr.account_type='ADMIN' AND pr.account_status='active' AND u.email_confirmed_at IS NOT NULL AND u.deleted_at IS NULL AND (u.banned_until IS NULL OR u.banned_until<=now()))
 OR NOT (private.has_admin_permission('bank_soal.view') OR private.has_admin_permission('bank_soal.review') OR private.has_admin_permission('bank_soal.edit')) THEN RAISE EXCEPTION 'Hanya ADMIN aktif dengan izin bank soal.' USING ERRCODE='42501'; END IF;
 IF NOT (private.has_admin_permission('bank_soal.review') OR private.has_admin_permission('bank_soal.edit')) THEN RAISE EXCEPTION 'Izin review/edit diperlukan untuk membaca kunci.' USING ERRCODE='42501'; END IF;
 IF p_action='metadata' THEN
  offst:=greatest(0,coalesce((p_payload->>'offset')::integer,0));
  meta_limit:=CASE WHEN p_payload->>'limit' IS NOT NULL THEN least(500,greatest(1,(p_payload->>'limit')::integer)) ELSE NULL END;
  WITH refs AS (
   SELECT 'education_levels' kind,e.id sort_key,to_jsonb(e) data FROM public.education_levels e
   UNION ALL SELECT 'grades',e.id,jsonb_build_object('education_level_id',e.id,'grade',e.grade) FROM public.education_levels e
   UNION ALL SELECT 'subjects',s.subject_code||s.id::text,to_jsonb(s)||jsonb_build_object('subject_name',s.name) FROM public.subjects s WHERE s.is_active
   UNION ALL SELECT 'subject_themes',t.subject||t.theme||t.topic_uid::text,to_jsonb(t)||jsonb_build_object('subject_code',t.subject) FROM public.subject_themes t WHERE EXISTS(SELECT 1 FROM public.subjects s WHERE s.subject_code=t.subject AND s.is_active)
   UNION ALL SELECT 'topics',t.subject_code||t.theme||t.topic||t.id::text,to_jsonb(t) FROM public.subject_topics t WHERE EXISTS(SELECT 1 FROM public.subjects s WHERE s.subject_code=t.subject_code AND s.is_active) AND EXISTS(SELECT 1 FROM public.subject_themes st WHERE st.subject=t.subject_code AND st.theme=t.theme)
  ), numbered AS (SELECT *,row_number() OVER(PARTITION BY kind ORDER BY sort_key) rn,count(*) OVER(PARTITION BY kind) n FROM refs)
  SELECT coalesce(jsonb_object_agg(kind,items),'{}'::jsonb),coalesce(jsonb_object_agg(kind,n),'{}'::jsonb) INTO result,meta_rows
  FROM (SELECT kind,max(n) n,coalesce(jsonb_agg(data ORDER BY rn) FILTER(WHERE meta_limit IS NULL OR (rn>offst AND rn<=offst+meta_limit)),'[]'::jsonb) items FROM numbered GROUP BY kind) grouped;
  FOREACH meta_key IN ARRAY ARRAY['education_levels','grades','subjects','subject_themes','topics'] LOOP
   result:=jsonb_set(result,ARRAY[meta_key],coalesce(result->meta_key,'[]'::jsonb));
   meta_page:=jsonb_set(meta_page,ARRAY[meta_key],jsonb_build_object('total',coalesce(meta_rows->meta_key,'0'::jsonb),'offset',CASE WHEN meta_limit IS NULL THEN 0 ELSE offst END,'limit',meta_limit));
  END LOOP;
  RETURN result||jsonb_build_object('pagination',meta_page);
 END IF;
 IF p_action='stats' THEN
  RETURN jsonb_build_object(
   'total_questions',(SELECT count(*) FROM public.questions WHERE question_status<>'ARCHIVED'),
   'pending_review',(SELECT count(*) FROM public.questions WHERE question_status='PENDING_REVIEW'),
   'approved',(SELECT count(*) FROM public.questions WHERE question_status IN('APPROVED','PUBLISHED')),
   'import_batches',(SELECT count(*) FROM public.question_import_batches)
  );
 END IF;
 IF p_action='search' THEN
  -- Validate direct RPC callers too; status is questions.question_status, not latest version_status.
  IF p_payload ? 'filters' AND jsonb_typeof(p_payload->'filters') IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Filter tidak valid.'; END IF;
  typ:=nullif(btrim(p_payload->'filters'->>'question_type'),'');
  IF typ='PG_KOMPLEKS' THEN typ:='PGK_MA'; END IF;
  target:=nullif(btrim(p_payload->'filters'->>'question_status'),'');
  IF typ IS NOT NULL AND typ NOT IN('PG_TUNGGAL','PGK_MA','PGK_KATEGORI') THEN RAISE EXCEPTION 'Jenis soal tidak valid.'; END IF;
  IF target IS NOT NULL AND target NOT IN('DRAFT','PENDING_REVIEW','REVISION_NEEDED','APPROVED','PUBLISHED') THEN RAISE EXCEPTION 'Status tidak valid.'; END IF;
  offst:=greatest(0,coalesce((p_payload->>'offset')::integer,0));
  WITH candidates AS MATERIALIZED (
   SELECT bank_question.id,bank_question.question_code,bank_version.id version_id
   FROM public.questions bank_question
   JOIN LATERAL(SELECT bv.id,bv.question_text FROM public.question_versions bv WHERE bv.question_id=bank_question.id ORDER BY bv.version_number DESC LIMIT 1) bank_version ON true
   LEFT JOIN public.question_import_batches import_batch ON bank_question.import_batch_id IS NOT NULL AND import_batch.id=bank_question.import_batch_id
   WHERE bank_question.question_status<>'ARCHIVED'
   AND (typ IS NULL OR CASE WHEN bank_question.question_type='PG_KOMPLEKS' THEN 'PGK_MA' ELSE bank_question.question_type END=typ)
   AND (target IS NULL OR bank_question.question_status=target)
   AND NOT EXISTS(SELECT 1 FROM jsonb_each_text(coalesce(p_payload->'filters','{}')) f WHERE f.key IN('education_level_id','grade','subject_code','theme','topic','difficulty') AND f.value<>'' AND CASE WHEN f.key='difficulty' THEN replace(to_jsonb(bank_question)->>f.key,'SUSAH','SULIT') ELSE to_jsonb(bank_question)->>f.key END IS DISTINCT FROM CASE WHEN f.key='difficulty' THEN replace(f.value,'SUSAH','SULIT') ELSE f.value END)
   AND (coalesce(p_payload->>'search','')='' OR strpos(lower(concat_ws(' ',bank_question.question_code,import_batch.batch_code,bank_question.subject_code,bank_question.subject_name,bank_question.theme,bank_question.topic,bank_version.question_text)),lower(p_payload->>'search'))>0)
   ORDER BY bank_question.question_code,bank_question.id LIMIT 501
  ), capped AS MATERIALIZED (SELECT * FROM candidates ORDER BY question_code,id LIMIT 500), page AS (
   SELECT * FROM capped ORDER BY question_code,id LIMIT 25 OFFSET offst
  ), hydrated AS (
   SELECT to_jsonb(bank_question)||jsonb_build_object('question_versions',jsonb_build_array(to_jsonb(bank_version)||jsonb_build_object(
    'question_stimuli',(SELECT to_jsonb(s) FROM public.question_stimuli s WHERE s.id=bank_version.stimulus_id),
    'question_options',coalesce((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.option_order) FROM public.question_options o WHERE o.question_version_id=bank_version.id),'[]'::jsonb),
    'question_category_items',coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.item_number) FROM public.question_category_items c WHERE c.question_version_id=bank_version.id),'[]'::jsonb)))) data
   FROM page hit JOIN public.questions bank_question ON bank_question.id=hit.id JOIN public.question_versions bank_version ON bank_version.id=hit.version_id
  )
  SELECT jsonb_build_object('rows',coalesce((SELECT jsonb_agg(data ORDER BY data->>'question_code',data->>'id') FROM hydrated),'[]'::jsonb),
   'total',(SELECT count(*) FROM capped),'capped',(SELECT count(*)>500 FROM candidates),'cap',500,'limit',25,'offset',offst) INTO result;
  RETURN result;
 END IF;
 SELECT * INTO locked_question FROM public.questions WHERE id=(p_payload->>'id')::uuid FOR UPDATE;
 IF NOT FOUND OR locked_question.question_status='ARCHIVED' THEN RAISE EXCEPTION 'Soal tidak tersedia.'; END IF;
 SELECT id,version_status INTO latest,current_version_status FROM public.question_versions WHERE question_id=locked_question.id ORDER BY version_number DESC LIMIT 1;
 IF latest IS DISTINCT FROM (p_payload->>'version_id')::uuid OR locked_question.question_status IS DISTINCT FROM p_payload->>'expected_status' THEN RAISE EXCEPTION 'Soal berubah. Cari ulang sebelum menyimpan.' USING ERRCODE='40001'; END IF;
 IF p_action='archive' THEN
  RETURN public.archive_question(locked_question.id,locked_question.question_status,latest,p_payload->>'reason');
 END IF;
 IF p_action<>'save' OR NOT private.has_admin_permission('bank_soal.edit') THEN RAISE EXCEPTION 'Izin edit tidak mencukupi.' USING ERRCODE='42501'; END IF;
 p:=p_payload->'payload'; typ:=p->>'question_type'; target:=p->>'question_status';
 IF typ IS NULL OR typ NOT IN('PG_TUNGGAL','PGK_MA','PGK_KATEGORI') OR target IS NULL OR target NOT IN('DRAFT','PENDING_REVIEW','REVISION_NEEDED','APPROVED','PUBLISHED') THEN RAISE EXCEPTION 'Jenis/status tidak valid.'; END IF;
 -- Lock the reference while saving; never trust the submitted display name.
 BEGIN
  SELECT s.* INTO STRICT subject FROM public.subjects s
  WHERE s.subject_code=p->>'subject_code' AND s.education_level_id=p->>'education_level_id' AND s.is_active
  FOR SHARE;
 EXCEPTION WHEN no_data_found OR too_many_rows THEN
  RAISE EXCEPTION 'Kode mapel aktif harus valid dan sesuai jenjang.' USING ERRCODE='22023';
 END;
 -- Master grade is the reference grade for this education level (not a guessed range).
 PERFORM 1 FROM public.education_levels e WHERE e.id=subject.education_level_id AND e.grade=(p->>'grade')::integer FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Kelas tidak sesuai referensi jenjang.' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM public.subject_themes st WHERE st.subject=subject.subject_code AND st.theme=p->>'theme' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Tema tidak sesuai mapel.' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM public.subject_topics st WHERE st.subject_code=subject.subject_code AND st.theme=p->>'theme' AND st.topic=p->>'topic' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Topik tidak sesuai mapel/tema.' USING ERRCODE='22023'; END IF;
 p:=p||jsonb_build_object('subject_code',subject.subject_code,'subject_name',subject.name,'education_level_id',subject.education_level_id,'difficulty',CASE WHEN p->>'difficulty'='SUSAH' THEN 'SULIT' ELSE p->>'difficulty' END);
 IF p IS NULL OR jsonb_typeof(p)<>'object' OR p->>'grade' IS NULL OR p->>'estimate_minutes' IS NULL
 OR coalesce(p->>'question_text','')='' OR (p->>'grade')::integer NOT BETWEEN 1 AND 12 OR NOT EXISTS(SELECT 1 FROM public.education_levels WHERE id=p->>'education_level_id')
 OR coalesce(p->>'difficulty','') NOT IN('MUDAH','SEDANG','SULIT','SUSAH') OR (p->>'estimate_minutes')::numeric NOT BETWEEN 0.01 AND 1440
 OR cardinality(regexp_split_to_array(btrim(coalesce(p->>'clue','')),'\s+'))>100 THEN RAISE EXCEPTION 'Metadata/clue/estimasi tidak valid.'; END IF;
 IF jsonb_typeof(p->'options') IS DISTINCT FROM 'array' OR jsonb_typeof(p->'category_items') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Daftar jawaban wajib diisi.'; END IF;
 IF typ='PGK_KATEGORI' THEN
  IF jsonb_typeof(p->'categories') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Daftar kategori wajib diisi.'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements_text(p->'categories') x WHERE btrim(x)='' OR strpos(x,'/')>0)
   OR (SELECT count(DISTINCT x) FROM jsonb_array_elements_text(p->'categories') x)<>jsonb_array_length(p->'categories')
   OR EXISTS(SELECT 1 FROM jsonb_array_elements(p->'category_items') c WHERE c->>'category_label' IS DISTINCT FROM (SELECT string_agg(x,' / ' ORDER BY ord) FROM jsonb_array_elements_text(p->'categories') WITH ORDINALITY t(x,ord)))
  THEN RAISE EXCEPTION 'Label kategori tidak valid.'; END IF;
  IF jsonb_array_length(p->'category_items') NOT BETWEEN 1 AND 4 OR jsonb_array_length(p->'categories') NOT BETWEEN 2 AND 4 OR EXISTS(
   SELECT 1 FROM jsonb_array_elements(p->'category_items') c WHERE btrim(coalesce(c->>'item_text',''))='' OR NOT (p->'categories' ? (c->>'correct_category')))
  THEN RAISE EXCEPTION 'Kategori tidak valid.'; END IF;
 ELSE
  IF jsonb_array_length(p->'options') NOT BETWEEN 2 AND 4 OR EXISTS(SELECT 1 FROM jsonb_array_elements(p->'options') o WHERE btrim(coalesce(o->>'option_text',''))='')
  OR (SELECT count(*) FROM jsonb_array_elements(p->'options') o WHERE o->>'is_correct'='true')<1
  OR (typ='PG_TUNGGAL' AND (SELECT count(*) FROM jsonb_array_elements(p->'options') o WHERE o->>'is_correct'='true')<>1) THEN RAISE EXCEPTION 'Jawaban tidak valid.'; END IF;
 END IF;
 -- Type lives on questions, not versions: never reinterpret a historical/published answer.
 IF typ IS DISTINCT FROM locked_question.question_type AND (
  EXISTS(SELECT 1 FROM public.question_versions WHERE question_id=locked_question.id AND version_status IN('PUBLISHED','SUPERSEDED'))
  OR EXISTS(SELECT 1 FROM public.exam_attempt_questions WHERE question_id=locked_question.id)
  OR EXISTS(SELECT 1 FROM public.school_assignment_questions WHERE question_id=locked_question.id)
 ) THEN RAISE EXCEPTION 'Jenis soal historis/terbit tidak dapat diganti; buat soal baru untuk jenis berbeda.'; END IF;
 -- Keep original metadata in an append-only owner-controlled audit; never rewrite old versions.
 UPDATE public.questions SET question_type=typ WHERE id=locked_question.id;
 create_new_version:=(current_version_status='PUBLISHED') OR (target IS DISTINCT FROM current_version_status);
 IF create_new_version THEN
  -- Legacy save_question_revision only accepts BENAR/SALAH for PGK_KATEGORI; pass placeholder then store validated custom categories.
  rev_payload:=CASE WHEN typ='PGK_KATEGORI' THEN jsonb_set(p,'{category_items}',coalesce((
   SELECT jsonb_agg(jsonb_build_object('item_number',ord::integer,'item_text',c->>'item_text','category_label','BENAR / SALAH','correct_category','BENAR','explanation',coalesce(c->>'explanation','')) ORDER BY ord)
   FROM jsonb_array_elements(p->'category_items') WITH ORDINALITY t(c,ord)
  ),'[]'::jsonb)) ELSE p END;
  result:=public.save_question_revision(locked_question.id,rev_payload); saved_version_id:=(result->>'version_id')::uuid;
  IF saved_version_id IS NULL THEN RAISE EXCEPTION 'RPC revisi tidak menghasilkan versi.'; END IF;
  IF typ='PGK_KATEGORI' THEN
   UPDATE public.question_category_items qci
   SET item_text=c->>'item_text',category_label=c->>'category_label',correct_category=c->>'correct_category',explanation=nullif(btrim(coalesce(c->>'explanation','')),'')
   FROM jsonb_array_elements(p->'category_items') WITH ORDINALITY t(c,ord)
   WHERE qci.question_version_id=saved_version_id AND qci.item_number=ord::integer;
  END IF;
  UPDATE public.question_versions SET clue=p->>'clue',estimate_minutes=(p->>'estimate_minutes')::numeric WHERE id=saved_version_id;
  -- Existing workflow enforces review, approval and publication instead of bypassing it.
  IF target IN('APPROVED','PUBLISHED') THEN
   PERFORM public.review_question_version(locked_question.id,saved_version_id,'REVIEW','Review inline bank soal ADMIN.');
   PERFORM public.review_question_version(locked_question.id,saved_version_id,'APPROVE','Disetujui melalui review bank soal ADMIN.');
   IF target='PUBLISHED' THEN PERFORM public.review_question_version(locked_question.id,saved_version_id,'PUBLISH','Diterbitkan melalui review bank soal ADMIN.'); END IF;
  ELSIF target='REVISION_NEEDED' THEN
   PERFORM public.review_question_version(locked_question.id,saved_version_id,'REQUEST_REVISION','Memerlukan revisi melalui bank soal ADMIN.');
  ELSE
   UPDATE public.question_versions SET version_status=target WHERE id=saved_version_id;
  END IF;
 ELSE
  saved_version_id:=latest;
  IF jsonb_typeof(p->'stimulus')='object' THEN
   INSERT INTO public.question_stimuli(stimulus_code,stimulus_type,title,content_text,file_url,media_description,source_reference,usage_rights)
   VALUES('STIM-'||gen_random_uuid()::text,coalesce(nullif(p->'stimulus'->>'stimulus_type',''),'TEKS'),p->'stimulus'->>'title',p->'stimulus'->>'content_text',p->'stimulus'->>'file_url',p->'stimulus'->>'media_description',coalesce(p->'stimulus'->>'source_reference',''),coalesce(nullif(p->'stimulus'->>'usage_rights',''),'ORISINAL'))
   RETURNING id INTO next_stimulus_id;
  ELSE
   next_stimulus_id:=NULL;
  END IF;
  UPDATE public.question_versions SET stimulus_id=next_stimulus_id,question_text=p->>'question_text',explanation=coalesce(p->>'explanation',''),clue=p->>'clue',estimate_minutes=(p->>'estimate_minutes')::numeric WHERE id=saved_version_id;
  DELETE FROM public.question_options WHERE question_version_id=saved_version_id;
  DELETE FROM public.question_category_items WHERE question_version_id=saved_version_id;
  IF typ='PGK_KATEGORI' THEN
   INSERT INTO public.question_category_items(question_version_id,item_number,item_text,category_label,correct_category,explanation)
   SELECT saved_version_id,ord::integer,c->>'item_text',c->>'category_label',c->>'correct_category',nullif(btrim(coalesce(c->>'explanation','')),'')
   FROM jsonb_array_elements(p->'category_items') WITH ORDINALITY t(c,ord);
  ELSE
   INSERT INTO public.question_options(question_version_id,option_code,option_text,option_order,is_correct,explanation)
   SELECT saved_version_id,coalesce(nullif(o->>'option_code',''),chr(64+ord::integer)),o->>'option_text',ord::integer,coalesce((o->>'is_correct')::boolean,false),nullif(btrim(coalesce(o->>'explanation','')),'')
   FROM jsonb_array_elements(p->'options') WITH ORDINALITY t(o,ord);
  END IF;
 END IF;
 UPDATE public.questions SET subject_code=subject.subject_code,subject_name=subject.name,education_level_id=p->>'education_level_id',grade=(p->>'grade')::integer,theme=p->>'theme',topic=p->>'topic',difficulty=p->>'difficulty' WHERE id=locked_question.id;
 -- Do not hide an already published current version while a replacement is pending.
 IF locked_question.question_status<>'PUBLISHED' OR target='PUBLISHED' THEN UPDATE public.questions SET question_status=target WHERE id=locked_question.id; END IF;
 INSERT INTO public.admin_question_bank_audit(question_id,version_id,actor_id,before_metadata,after_metadata) VALUES(locked_question.id,saved_version_id,auth.uid(),to_jsonb(locked_question),p- 'options'- 'category_items'- 'stimulus');
 RETURN jsonb_build_object('success',true,'version_id',saved_version_id,'new_version',create_new_version);
END $$;

-- public.review_question_version  (sumber: docs/database/migration-stage-7-operator-questions.sql)
CREATE OR REPLACE FUNCTION public.review_question_version(p_question_id uuid,p_version_id uuid,p_action text,p_notes text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $f$
DECLARE u uuid; q public.questions%ROWTYPE; v public.question_versions%ROWTYPE; perm text; target text;
BEGIN
 u:=private.school_actor();
 perm:=CASE p_action WHEN 'REVIEW' THEN 'bank_soal.review'
 WHEN 'APPROVE' THEN 'bank_soal.moderate' WHEN 'REQUEST_REVISION' THEN 'bank_soal.moderate'
 WHEN 'PUBLISH' THEN 'bank_soal.publish' END;
 IF perm IS NULL OR NOT private.has_admin_permission(perm) OR NOT private.has_admin_permission('bank_soal.view') THEN
 RAISE EXCEPTION 'Izin tindakan tidak mencukupi.' USING ERRCODE='42501'; END IF;
 IF p_notes IS NULL OR length(btrim(p_notes)) NOT BETWEEN 5 AND 4000 THEN RAISE EXCEPTION 'Catatan harus berisi 5–4000 karakter.'; END IF;
 SELECT * INTO q FROM public.questions WHERE id=p_question_id FOR UPDATE;
 IF NOT FOUND OR q.question_status='ARCHIVED' THEN RAISE EXCEPTION 'Soal tidak tersedia.'; END IF;
 SELECT * INTO v FROM public.question_versions WHERE id=p_version_id AND question_id=q.id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Versi soal tidak ditemukan.'; END IF;
 IF EXISTS(SELECT 1 FROM public.question_versions WHERE question_id=q.id AND version_number>v.version_number) THEN
 RAISE EXCEPTION 'Versi telah berubah. Muat ulang dan periksa versi terbaru.'; END IF;
 IF p_action='REVIEW' AND v.version_status NOT IN ('DRAFT','PENDING_REVIEW','REVISION_NEEDED') THEN RAISE EXCEPTION 'Versi tidak sedang menunggu telaah.'; END IF;
 IF p_action IN ('APPROVE','REQUEST_REVISION') THEN
  IF v.version_status NOT IN ('DRAFT','PENDING_REVIEW') THEN RAISE EXCEPTION 'Versi tidak sedang menunggu moderasi.'; END IF;
  IF p_action='APPROVE' AND NOT EXISTS(SELECT 1 FROM public.question_workflow_audit WHERE question_version_id=v.id AND action='REVIEW') THEN
   RAISE EXCEPTION 'Versi harus ditelaah sebelum disetujui.'; END IF;
 END IF;
 IF p_action='PUBLISH' AND (v.version_status<>'APPROVED' OR NOT EXISTS(
 SELECT 1 FROM public.question_workflow_audit WHERE question_version_id=v.id AND action='APPROVE')) THEN
 RAISE EXCEPTION 'Hanya versi yang disetujui yang dapat diterbitkan.'; END IF;
 IF p_action IN ('APPROVE','PUBLISH') THEN
  IF btrim(coalesce(v.question_text,''))='' THEN RAISE EXCEPTION 'Pertanyaan belum diisi.'; END IF;
  IF q.question_type IN ('PG_TUNGGAL','PGK_MA') THEN
   IF (SELECT count(*) FROM public.question_options WHERE question_version_id=v.id)<2 OR
    EXISTS(SELECT 1 FROM public.question_options WHERE question_version_id=v.id AND btrim(coalesce(option_text,''))='') OR
    (SELECT count(*) FROM public.question_options WHERE question_version_id=v.id AND is_correct)<1 OR
    (q.question_type='PG_TUNGGAL' AND (SELECT count(*) FROM public.question_options WHERE question_version_id=v.id AND is_correct)<>1)
   THEN RAISE EXCEPTION 'Pilihan dan kunci jawaban belum valid.'; END IF;
  ELSIF q.question_type='PGK_KATEGORI' THEN
   IF NOT EXISTS(SELECT 1 FROM public.question_category_items WHERE question_version_id=v.id) OR EXISTS(
   SELECT 1 FROM public.question_category_items c WHERE c.question_version_id=v.id AND (
   btrim(coalesce(c.item_text,''))='' OR btrim(coalesce(c.correct_category,''))='' OR NOT EXISTS(
   SELECT 1 FROM unnest(regexp_split_to_array(c.category_label,'\s*/\s*')) label WHERE btrim(label)=btrim(c.correct_category))))
   THEN RAISE EXCEPTION 'Pernyataan dan kunci kategori belum valid.'; END IF;
  ELSE RAISE EXCEPTION 'Jenis soal tidak didukung.'; END IF;
 END IF;
 target:=CASE p_action WHEN 'REVIEW' THEN 'PENDING_REVIEW' WHEN 'APPROVE' THEN 'APPROVED' WHEN 'REQUEST_REVISION' THEN 'REVISION_NEEDED' WHEN 'PUBLISH' THEN 'PUBLISHED' END;
 IF p_action='PUBLISH' THEN
  UPDATE public.question_versions SET is_current=false,version_status=CASE WHEN version_status='PUBLISHED' THEN 'SUPERSEDED' ELSE version_status END WHERE question_id=q.id AND id<>v.id AND is_current;
  UPDATE public.question_versions SET version_status=target,is_current=true WHERE id=v.id;
  UPDATE public.questions SET question_status='PUBLISHED' WHERE id=q.id;
 ELSE
  UPDATE public.question_versions SET version_status=target WHERE id=v.id;
  -- Keep an existing published version available while reviewing its replacement.
  IF q.question_status<>'PUBLISHED' THEN UPDATE public.questions SET question_status=target WHERE id=q.id; END IF;
 END IF;
 INSERT INTO public.question_workflow_audit(question_id,question_version_id,actor_id,action,notes) VALUES(q.id,v.id,u,p_action,btrim(p_notes));
 INSERT INTO public.question_reviews(question_id,question_version_id,reviewer_id,review_action,review_notes)
 VALUES(q.id,v.id,u,CASE WHEN p_action IN ('REVIEW','PUBLISH') THEN 'COMMENT' ELSE p_action END,p_action||': '||btrim(p_notes));
 RETURN jsonb_build_object('success',true,'version_id',v.id,'version_status',target);
END $f$;

-- private.save_v81_import_batch  (sumber: docs/database/migration-stage-8-workbook-v81.sql)
CREATE OR REPLACE FUNCTION private.save_v81_import_batch(p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET statement_timeout='120s' AS $f$
DECLARE
 u uuid:=private.school_actor(); b uuid:=gen_random_uuid(); bc text;
 rows jsonb:=p_payload->'questions'; r jsonb; o jsonb; q public.questions%ROWTYPE;
 v uuid; s uuid; vn integer; fingerprint text; desired text; code text;
 imported integer:=0; updated integer:=0; skipped integer:=0; existing_ids jsonb;
 mode text:=p_payload->>'mode'; preview boolean:=coalesce((p_payload->>'preview')::boolean,false);
 sheet text; expected integer; actual integer; keys integer; total integer; row_label text;
BEGIN
 IF u IS NULL OR NOT private.has_admin_permission('bank_soal.import') THEN
  RAISE EXCEPTION 'Izin bank_soal.import diperlukan.' USING ERRCODE='42501';
 END IF;
 IF mode IS NULL OR mode NOT IN ('skip','upsert') OR jsonb_typeof(rows) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Payload/mode v8.1 tidak valid.'; END IF;
 IF jsonb_array_length(rows)<>474 OR octet_length(p_payload::text)>10485760 THEN RAISE EXCEPTION 'Workbook harus berisi tepat 474 soal dan payload maksimal 10 MB.'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(rows) x GROUP BY x->>'id' HAVING count(*)>1) THEN RAISE EXCEPTION 'ID duplikat dalam workbook.'; END IF;
 FOR sheet,expected IN SELECT * FROM (VALUES('SD_Bahasa_Indonesia',100),('SD_Matematika',136),('SMP_Bahasa_Indonesia',100),('SMP_Matematika',138)) x(n,c) LOOP
  SELECT count(*) INTO actual FROM jsonb_array_elements(rows) x WHERE x->>'sheet'=sheet;
  IF actual<>expected THEN RAISE EXCEPTION 'Sheet %: diharapkan %, ditemukan %.',sheet,expected,actual; END IF;
 END LOOP;
 -- Validate all rows server-side, including the preview request. Never trust client counts.
 FOR r IN SELECT value FROM jsonb_array_elements(rows) LOOP
  row_label:=format('%s baris %s [%s]',r->>'sheet',r->>'rowNumber',r->>'id');
  IF nullif(btrim(r->>'id'),'') IS NULL OR length(r->>'id')>200 OR (r->>'rowNumber')::integer<2
   OR nullif(btrim(r->>'question_text'),'') IS NULL OR nullif(btrim(r->>'material'),'') IS NULL OR nullif(btrim(r->>'sub_material'),'') IS NULL
   OR jsonb_typeof(r->'raw') IS DISTINCT FROM 'object' OR (SELECT count(*) FROM jsonb_object_keys(r->'raw'))<24
   OR (r->'raw'->>'ID Soal') IS DISTINCT FROM (r->>'id')
   OR (r->'raw'->>'Pertanyaan') IS DISTINCT FROM (r->>'question_text')
   OR (r->'raw'->>'Tema / Cakupan') IS DISTINCT FROM (r->>'material')
   OR (r->'raw'->>'Topik / Submateri') IS DISTINCT FROM (r->>'sub_material')
   OR (r->>'level') IS DISTINCT FROM (CASE WHEN r->>'sheet' LIKE 'SD_%' THEN 'sd' ELSE 'smp' END)
   OR (r->>'grade')::integer IS DISTINCT FROM (CASE WHEN r->>'level'='sd' THEN 6 ELSE 9 END)
   OR (r->>'subject') IS DISTINCT FROM (CASE WHEN r->>'sheet' LIKE '%Bahasa_Indonesia' THEN 'Bahasa Indonesia' ELSE 'Matematika' END)
   OR (r->>'difficulty') IS NULL OR r->>'difficulty' NOT IN ('MUDAH','SEDANG','SULIT')
   OR (r->>'type') IS NULL OR r->>'type' NOT IN ('PG_TUNGGAL','PGK_MA','PGK_KATEGORI')
   OR (r->>'source_status') IS NULL OR r->>'source_status' NOT IN ('KANDIDAT INTERNAL — REVIEW GURU WAJIB','REKONSTRUKSI WAJIB — BELUM SIAP DIGUNAKAN')
   OR (r->'raw'->>'Status') IS DISTINCT FROM (r->>'source_status')
   OR jsonb_typeof(r->'options') IS DISTINCT FROM 'array' OR jsonb_typeof(r->'category_items') IS DISTINCT FROM 'array'
  THEN RAISE EXCEPTION '%: identitas, metadata, status atau struktur tidak valid.',row_label; END IF;
  IF r->>'type' IN ('PG_TUNGGAL','PGK_MA') THEN
   SELECT count(*), count(*) FILTER(WHERE (x->>'is_correct')::boolean) INTO total,keys FROM jsonb_array_elements(r->'options') x;
   IF total<2 OR keys<1 OR (r->>'type'='PG_TUNGGAL' AND keys<>1) OR jsonb_array_length(r->'category_items')<>0
    OR EXISTS(SELECT 1 FROM jsonb_array_elements(r->'options') x WHERE coalesce(x->>'option_code','')!~'^[A-Z]$' OR nullif(btrim(x->>'option_text'),'') IS NULL OR jsonb_typeof(x->'is_correct') IS DISTINCT FROM 'boolean')
    OR EXISTS(SELECT 1 FROM jsonb_array_elements(r->'options') x GROUP BY x->>'option_code' HAVING count(*)>1)
   THEN RAISE EXCEPTION '%: opsi/kunci PG tidak valid.',row_label; END IF;
  ELSE
   IF jsonb_array_length(r->'category_items')<2 OR jsonb_array_length(r->'options')<>0
    OR EXISTS(SELECT 1 FROM jsonb_array_elements(r->'category_items') x WHERE nullif(btrim(x->>'item_text'),'') IS NULL OR x->>'category_label' IS DISTINCT FROM 'Benar/Salah' OR coalesce(x->>'correct_category','') NOT IN ('Benar','Salah') OR (x->>'item_number')::integer<1 OR x->>'item_number' IS NULL)
    OR EXISTS(SELECT 1 FROM jsonb_array_elements(r->'category_items') x GROUP BY x->>'item_number' HAVING count(*)>1)
   THEN RAISE EXCEPTION '%: pernyataan/kategori tidak valid.',row_label; END IF;
  END IF;
 END LOOP;
 SELECT coalesce(jsonb_agg(existing.question_code ORDER BY existing.question_code),'[]'::jsonb) INTO existing_ids
 FROM public.questions existing JOIN jsonb_array_elements(rows) x ON existing.question_code=x->>'id';
 IF preview THEN RETURN jsonb_build_object('success',true,'preview',true,'existing_ids',existing_ids,'existing_count',jsonb_array_length(existing_ids),'new_count',474-jsonb_array_length(existing_ids)); END IF;
 -- Same locks/order for all v8.1 batches, including IDs not yet present.
 FOR code IN SELECT x->>'id' FROM jsonb_array_elements(rows) x ORDER BY x->>'id' LOOP
  PERFORM pg_advisory_xact_lock(hashtextextended('v81:'||code,0));
 END LOOP;
 bc:='IMP-V81-'||replace(b::text,'-','');
 INSERT INTO public.question_import_batches(id,batch_code,file_name,source_type,total_rows,valid_rows,error_rows,imported_rows,batch_status,notes,created_by,template_version,started_at)
 VALUES(b,bc,coalesce(nullif(p_payload->>'fileName',''),'workbook-v8.1.xlsx'),'IMPORT',474,474,0,0,'PROCESSING','v8.1; mode='||mode||'; hak penggunaan belum diverifikasi; versi impor nonaktif.',u,'TRYOUT_V8_1',now());
 FOR r IN SELECT value FROM jsonb_array_elements(rows) ORDER BY value->>'id' LOOP
  SELECT * INTO q FROM public.questions WHERE question_code=r->>'id' FOR UPDATE;
  fingerprint:=md5(r::text);
  IF q.id IS NOT NULL AND (mode='skip' OR EXISTS(SELECT 1 FROM public.question_versions WHERE question_id=q.id AND scoring_rule->>'v81_fingerprint'=fingerprint ORDER BY version_number DESC LIMIT 1)) THEN
   skipped:=skipped+1;
   INSERT INTO public.question_import_rows(batch_id,sheet_name,source_row_number,source_key,raw_data,normalized_data,validation_status,imported_record_id)
   VALUES(b,'SOAL',skipped+imported+updated,r->>'id',r->'raw',r,'SKIPPED',q.id);
   CONTINUE;
  END IF;
  IF q.id IS NOT NULL AND (q.question_type IS DISTINCT FROM r->>'type' OR q.education_level_id IS DISTINCT FROM r->>'level' OR q.subject_name IS DISTINCT FROM r->>'subject' OR q.question_status='ARCHIVED') THEN
   RAISE EXCEPTION '% baris % [%]: ID sudah ada dengan tipe/jenjang/mapel berbeda atau diarsipkan; gunakan mode lewati.',r->>'sheet',r->>'rowNumber',r->>'id';
  END IF;
  desired:=CASE WHEN r->>'source_status'='REKONSTRUKSI WAJIB — BELUM SIAP DIGUNAKAN' THEN 'REVISION_NEEDED' ELSE 'PENDING_REVIEW' END;
  IF q.id IS NULL THEN
   INSERT INTO public.questions(question_code,education_level_id,grade,school_type,subject_name,subject_category,material,sub_material,competency,indicator,element,difficulty,question_structure,question_type,question_status,import_batch_id,source_type,source_reference,usage_rights,created_by)
   VALUES(r->>'id',r->>'level',(r->>'grade')::smallint,CASE WHEN r->>'level'='sd' THEN 'SD/MI' ELSE 'SMP/MTs' END,r->>'subject','WAJIB',r->>'material',r->>'sub_material',r->>'competency',r->>'indicator',r->>'element',r->>'difficulty',CASE WHEN nullif(r->>'stimulus','') IS NULL THEN 'SOAL_TUNGGAL' ELSE 'SOAL_GRUP' END,r->>'type',desired,b,'IMPORT',r->'raw'->>'Sumber Bank',NULL,u) RETURNING * INTO q;
   imported:=imported+1;
  ELSE
   updated:=updated+1;
   -- Parent metadata of a published question belongs to the active version until publication.
   IF q.question_status<>'PUBLISHED' THEN
    UPDATE public.questions SET material=r->>'material',sub_material=r->>'sub_material',competency=r->>'competency',indicator=r->>'indicator',element=r->>'element',difficulty=r->>'difficulty',question_status=desired WHERE id=q.id;
   END IF;
  END IF;
  SELECT coalesce(max(version_number),0)+1 INTO vn FROM public.question_versions WHERE question_id=q.id;
  s:=NULL;
  IF nullif(r->>'stimulus','') IS NOT NULL THEN
   -- Immutable stimulus per content and source ID; do not mutate stimuli used by old snapshots.
   code:='V81-'||md5(coalesce(r->'raw'->>'ID Stimulus','')||'|'||(r->>'stimulus'));
   INSERT INTO public.question_stimuli(stimulus_code,stimulus_type,title,content_text,source_reference,usage_rights,stimulus_status,created_by)
   VALUES(code,CASE WHEN r->'raw'->>'Jenis Stimulus'='Tabel' THEN 'TABEL' ELSE 'TEKS' END,nullif(r->'raw'->>'ID Stimulus',''),r->>'stimulus',r->'raw'->>'Sumber Bank',NULL,'DRAFT',u)
   ON CONFLICT(stimulus_code) DO NOTHING;
   SELECT id INTO s FROM public.question_stimuli WHERE stimulus_code=code;
  END IF;
  INSERT INTO public.question_versions(question_id,version_number,stimulus_id,question_text,explanation,scoring_rule,content_hash,version_status,is_current,created_by)
  VALUES(q.id,vn,s,r->>'question_text',r->>'explanation',jsonb_build_object('type',r->>'type','v81_fingerprint',fingerprint,'v81_import_version',vn,'source_metadata',r-'options'-'category_items','needs_reconstruction',desired='REVISION_NEEDED'),fingerprint,desired,false,u) RETURNING id INTO v;
  FOR o IN SELECT value FROM jsonb_array_elements(r->'options') LOOP
   INSERT INTO public.question_options(question_version_id,option_code,option_text,option_order,is_correct)
   VALUES(v,o->>'option_code',o->>'option_text',(o->>'option_order')::integer,(o->>'is_correct')::boolean);
  END LOOP;
  FOR o IN SELECT value FROM jsonb_array_elements(r->'category_items') LOOP
   INSERT INTO public.question_category_items(question_version_id,item_number,item_text,category_label,correct_category)
   VALUES(v,(o->>'item_number')::integer,o->>'item_text',o->>'category_label',o->>'correct_category');
  END LOOP;
  INSERT INTO public.question_import_rows(batch_id,sheet_name,source_row_number,source_key,raw_data,normalized_data,validation_status,imported_record_id)
  VALUES(b,'SOAL',skipped+imported+updated,r->>'id',r->'raw',r,'IMPORTED',q.id);
 END LOOP;
 UPDATE public.question_import_batches SET batch_status='COMPLETED',imported_rows=imported+updated,completed_at=now(),notes=notes||format(' baru=%s revisi=%s lewati=%s gagal=0',imported,updated,skipped) WHERE id=b;
 RETURN jsonb_build_object('success',true,'batch_id',b,'batch_code',bc,'questions_imported',imported,'questions_updated',updated,'questions_skipped',skipped,'questions_failed',0,'publication_status','NONACTIVE');
END $f$;

-- public.admin_bank_import  (sumber: docs/database/migration-admin-bank-import.sql)
CREATE OR REPLACE FUNCTION public.admin_bank_import(
  p_action text,
  p_payload jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
SET lock_timeout = '5s'
SET statement_timeout = '120s'
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_batch_id uuid;
  v_batch_code text;
  v_file_name text;
  v_rows jsonb;
  v_row jsonb;
  v_opt jsonb;
  v_cat jsonb;
  v_total integer := 0;
  v_valid integer := 0;
  v_errors integer := 0;
  v_imported integer := 0;
  v_row_num integer := 0;
  v_subject public.subjects%ROWTYPE;
  v_stimulus_id uuid;
  v_stimulus_code text;
  v_stimulus_type text;
  v_question_id uuid;
  v_version_id uuid;
  v_status text;
  v_type text;
  v_difficulty text;
  v_level text;
  v_grade smallint;
  v_school_type text;
  v_estimate numeric;
  v_fingerprint text;
  v_available boolean;
  v_subjects jsonb;
  v_batches jsonb;
  v_batch_rows jsonb;
  v_deleted_questions integer := 0;
  v_update_existing boolean := false;
  v_existing_question public.questions%ROWTYPE;
  v_prev_stimulus_id uuid;
  v_next_version integer := 1;
BEGIN
  IF v_user IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.profiles pr
    JOIN auth.users u ON u.id = pr.id
    WHERE pr.id = v_user
      AND pr.account_type = 'ADMIN'
      AND pr.account_status = 'active'
      AND u.email_confirmed_at IS NOT NULL
      AND u.deleted_at IS NULL
      AND (u.banned_until IS NULL OR u.banned_until <= now())
  ) THEN
    RAISE EXCEPTION 'Hanya akun ADMIN aktif yang dapat mengakses import bank soal.' USING ERRCODE = '42501';
  END IF;

  IF NOT (
    coalesce(private.is_super_admin(), false)
    OR coalesce(private.has_admin_permission('bank_soal.import'), false)
    OR coalesce(private.has_admin_permission('bank_soal.edit'), false)
  ) THEN
    RAISE EXCEPTION 'Izin bank_soal.import diperlukan.' USING ERRCODE = '42501';
  END IF;

  IF p_action = 'metadata' THEN
    SELECT coalesce(jsonb_agg(
      jsonb_build_object(
        'id', s.id,
        'subject_code', s.subject_code,
        'name', s.name,
        'education_level_id', s.education_level_id,
        'grade', e.grade
      ) ORDER BY s.education_level_id, s.name
    ), '[]'::jsonb)
    INTO v_subjects
    FROM public.subjects s
    LEFT JOIN public.education_levels e ON lower(e.id) = lower(s.education_level_id)
    WHERE s.is_active = true;

    SELECT coalesce(jsonb_agg(
      jsonb_build_object(
        'id', b.id,
        'batch_code', b.batch_code,
        'file_name', b.file_name,
        'source_type', b.source_type,
        'total_rows', b.total_rows,
        'valid_rows', b.valid_rows,
        'error_rows', b.error_rows,
        'imported_rows', b.imported_rows,
        'batch_status', b.batch_status,
        'update_existing', b.update_existing,
        'notes', b.notes,
        'template_version', b.template_version,
        'started_at', b.started_at,
        'completed_at', b.completed_at,
        'created_at', b.created_at
      ) ORDER BY b.created_at DESC
    ), '[]'::jsonb)
    INTO v_batches
    FROM (
      SELECT *
      FROM public.question_import_batches
      ORDER BY created_at DESC
      LIMIT 30
    ) b;

    RETURN jsonb_build_object(
      'subjects', v_subjects,
      'batches', v_batches
    );
  END IF;

  IF p_action = 'check_batch' THEN
    v_batch_code := nullif(btrim(coalesce(p_payload->>'batch_code', '')), '');
    IF v_batch_code IS NULL THEN
      RETURN jsonb_build_object('batch_code', '', 'available', false, 'message', 'batch_code wajib diisi.');
    END IF;

    v_available := NOT EXISTS (
      SELECT 1 FROM public.question_import_batches WHERE lower(batch_code) = lower(v_batch_code)
    ) AND NOT EXISTS (
      SELECT 1 FROM public.questions WHERE lower(batch_code) = lower(v_batch_code)
    );

    RETURN jsonb_build_object(
      'batch_code', v_batch_code,
      'available', v_available,
      'message', CASE WHEN v_available THEN 'batch_code tersedia.' ELSE 'batch_code sudah digunakan.' END
    );
  END IF;

  IF p_action = 'batch_rows' THEN
    v_batch_id := (p_payload->>'batch_id')::uuid;
    SELECT coalesce(jsonb_agg(
      jsonb_build_object(
        'id', r.id,
        'source_row_number', r.source_row_number,
        'source_key', r.source_key,
        'validation_status', r.validation_status,
        'error_message', coalesce(
          to_jsonb(r)->>'error_message',
          to_jsonb(r)->>'validation_errors',
          r.normalized_data->>'_error'
        ),
        'imported_record_id', r.imported_record_id,
        'sheet', r.raw_data->>'_sheet',
        'question_code', coalesce(r.normalized_data->>'question_code', r.source_key),
        'subject_code', r.normalized_data->>'subject_code'
      ) ORDER BY r.source_row_number
    ), '[]'::jsonb)
    INTO v_batch_rows
    FROM (
      SELECT *
      FROM public.question_import_rows
      WHERE batch_id = v_batch_id
      ORDER BY source_row_number
      LIMIT 500
    ) r;

    RETURN jsonb_build_object('rows', v_batch_rows);
  END IF;

  IF p_action = 'import' THEN
    v_batch_code := nullif(btrim(coalesce(p_payload->>'batch_code', '')), '');
    IF v_batch_code IS NULL OR length(v_batch_code) < 2 OR length(v_batch_code) > 80 THEN
      RAISE EXCEPTION 'batch_code wajib diisi (2–80 karakter).' USING ERRCODE = '22023';
    END IF;

    IF EXISTS (SELECT 1 FROM public.question_import_batches WHERE lower(batch_code) = lower(v_batch_code))
       OR EXISTS (SELECT 1 FROM public.questions WHERE lower(batch_code) = lower(v_batch_code)) THEN
      RAISE EXCEPTION 'batch_code "%" sudah digunakan. Gunakan batch_code lain yang unik.', v_batch_code USING ERRCODE = '23505';
    END IF;

    v_rows := p_payload->'rows';
    IF jsonb_typeof(v_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(v_rows) = 0 THEN
      RAISE EXCEPTION 'Tidak ada baris soal untuk diimport.' USING ERRCODE = '22023';
    END IF;

    v_total := jsonb_array_length(v_rows);
    v_file_name := coalesce(nullif(btrim(p_payload->>'file_name'), ''), 'import-bank-soal.xlsx');
    v_update_existing := coalesce((p_payload->>'update_existing')::boolean, false);
    v_batch_id := gen_random_uuid();

    INSERT INTO public.question_import_batches (
      id, batch_code, file_name, source_type,
      total_rows, valid_rows, error_rows, imported_rows,
      batch_status, update_existing, notes, created_by, template_version, started_at
    )
    VALUES (
      v_batch_id, v_batch_code, v_file_name, 'IMPORT',
      v_total, 0, 0, 0,
      'PROCESSING', v_update_existing, coalesce(nullif(btrim(p_payload->>'notes'), ''), 'Import Bank Soal XLSX'),
      v_user, 'BANK_SOAL_V2', now()
    );

    FOR v_row IN SELECT value FROM jsonb_array_elements(v_rows) LOOP
      v_row_num := v_row_num + 1;
      BEGIN
        v_level := lower(btrim(coalesce(v_row->>'education_level_id', '')));
        v_type := upper(btrim(coalesce(v_row->>'question_type', '')));
        v_difficulty := upper(btrim(coalesce(v_row->>'difficulty', '')));
        v_status := upper(btrim(coalesce(v_row->>'question_status', 'DRAFT')));

        IF nullif(btrim(coalesce(v_row->>'question_code', '')), '') IS NULL THEN
          RAISE EXCEPTION 'ID Soal wajib diisi.';
        END IF;
        IF nullif(btrim(coalesce(v_row->>'question_text', '')), '') IS NULL THEN
          RAISE EXCEPTION 'Pertanyaan wajib diisi.';
        END IF;
        IF v_type NOT IN ('PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI') THEN
          RAISE EXCEPTION 'Bentuk soal "%" tidak valid.', v_type;
        END IF;
        IF v_difficulty NOT IN ('MUDAH', 'SEDANG', 'SULIT') THEN
          RAISE EXCEPTION 'Tingkat kesulitan "%" tidak valid.', v_difficulty;
        END IF;
        IF v_status NOT IN ('DRAFT', 'PENDING_REVIEW', 'REVISION_NEEDED', 'APPROVED', 'PUBLISHED') THEN
          RAISE EXCEPTION 'Status "%" tidak valid.', v_status;
        END IF;

        SELECT s.*
        INTO v_subject
        FROM public.subjects s
        WHERE s.is_active = true
          AND lower(s.education_level_id) = v_level
          AND lower(btrim(s.name)) = lower(btrim(coalesce(v_row->>'subject_name', '')))
        LIMIT 1;

        IF NOT FOUND THEN
          RAISE EXCEPTION 'Mata pelajaran aktif tidak ditemukan untuk jenjang "%" dan mapel "%".',
            coalesce(v_row->>'education_level_id', ''), coalesce(v_row->>'subject_name', '');
        END IF;

        SELECT e.grade INTO v_grade
        FROM public.education_levels e
        WHERE lower(e.id) = lower(v_subject.education_level_id)
        LIMIT 1;

        v_grade := coalesce(
          nullif((v_row->>'grade')::smallint, 0),
          v_grade,
          CASE WHEN v_level = 'sd' THEN 6 WHEN v_level = 'smp' THEN 9 ELSE 12 END
        );
        v_school_type := coalesce(
          nullif(btrim(v_row->>'school_type'), ''),
          CASE WHEN v_level = 'sd' THEN 'SD/MI' WHEN v_level = 'smp' THEN 'SMP/MTs' ELSE 'SMA/MA' END
        );
        v_estimate := coalesce(nullif((v_row->>'estimate_minutes')::numeric, 0), 2);

        SELECT * INTO v_existing_question
        FROM public.questions
        WHERE question_code = btrim(v_row->>'question_code')
        FOR UPDATE;

        IF FOUND AND NOT v_update_existing THEN
          RAISE EXCEPTION 'ID Soal "%" sudah ada di database.', btrim(v_row->>'question_code');
        END IF;

        v_stimulus_id := NULL;
        IF nullif(btrim(coalesce(v_row->>'stimulus_text', '')), '') IS NOT NULL THEN
          v_stimulus_type := CASE
            WHEN upper(coalesce(v_row->>'stimulus_type', '')) LIKE '%TABEL%' THEN 'TABEL'
            WHEN upper(coalesce(v_row->>'stimulus_type', '')) LIKE '%GAMBAR%' THEN 'GAMBAR'
            WHEN upper(coalesce(v_row->>'stimulus_type', '')) LIKE '%CAMPURAN%' THEN 'CAMPURAN'
            ELSE 'TEKS'
          END;

          v_prev_stimulus_id := NULL;
          IF v_existing_question.id IS NOT NULL AND v_update_existing THEN
            PERFORM set_config('app.allow_stimulus_edit', '1', true);
            PERFORM set_config('app.allow_import_update', '1', true);
            SELECT qv.stimulus_id INTO v_prev_stimulus_id
            FROM public.question_versions qv
            WHERE qv.question_id = v_existing_question.id
              AND qv.stimulus_id IS NOT NULL
            ORDER BY qv.version_number DESC
            LIMIT 1;
          END IF;

          IF v_prev_stimulus_id IS NOT NULL AND v_update_existing THEN
            UPDATE public.question_stimuli
            SET stimulus_type = v_stimulus_type,
                title = coalesce(nullif(btrim(coalesce(v_row->>'stimulus_code', '')), ''), title),
                content_text = v_row->>'stimulus_text',
                source_reference = v_batch_code
            WHERE id = v_prev_stimulus_id;
            v_stimulus_id := v_prev_stimulus_id;
          ELSIF nullif(btrim(coalesce(v_row->>'stimulus_code', '')), '') IS NOT NULL THEN
            v_stimulus_code := 'IMP-' || md5(btrim(v_row->>'stimulus_code'));
            INSERT INTO public.question_stimuli (
              stimulus_code, stimulus_type, title, content_text,
              source_reference, usage_rights, stimulus_status, created_by
            )
            VALUES (
              v_stimulus_code, v_stimulus_type,
              btrim(v_row->>'stimulus_code'),
              v_row->>'stimulus_text',
              v_batch_code,
              'ORISINAL',
              'DRAFT',
              v_user
            )
            ON CONFLICT (stimulus_code) DO UPDATE
            SET stimulus_type = CASE WHEN v_update_existing THEN EXCLUDED.stimulus_type ELSE public.question_stimuli.stimulus_type END,
                title = CASE WHEN v_update_existing THEN EXCLUDED.title ELSE public.question_stimuli.title END,
                content_text = CASE WHEN v_update_existing THEN EXCLUDED.content_text ELSE public.question_stimuli.content_text END,
                source_reference = CASE WHEN v_update_existing THEN EXCLUDED.source_reference ELSE public.question_stimuli.source_reference END;

            SELECT id INTO v_stimulus_id
            FROM public.question_stimuli
            WHERE stimulus_code = v_stimulus_code;
          ELSE
            v_stimulus_code := 'IMP-' || md5('|' || (v_row->>'stimulus_text'));
            INSERT INTO public.question_stimuli (
              stimulus_code, stimulus_type, title, content_text,
              source_reference, usage_rights, stimulus_status, created_by
            )
            VALUES (
              v_stimulus_code, v_stimulus_type,
              null,
              v_row->>'stimulus_text',
              v_batch_code,
              'ORISINAL',
              'DRAFT',
              v_user
            )
            ON CONFLICT (stimulus_code) DO UPDATE
            SET content_text = CASE WHEN v_update_existing THEN EXCLUDED.content_text ELSE public.question_stimuli.content_text END;

            SELECT id INTO v_stimulus_id
            FROM public.question_stimuli
            WHERE stimulus_code = v_stimulus_code;
          END IF;
        END IF;

        IF v_existing_question.id IS NOT NULL THEN
          PERFORM set_config('app.allow_import_update', '1', true);

          UPDATE public.questions
          SET education_level_id = v_subject.education_level_id,
              grade = v_grade,
              school_type = v_school_type,
              subject_code = v_subject.subject_code,
              subject_name = v_subject.name,
              subject_category = 'WAJIB',
              theme = nullif(btrim(coalesce(v_row->>'theme', '')), ''),
              topic = nullif(btrim(coalesce(v_row->>'topic', '')), ''),
              material = nullif(btrim(coalesce(v_row->>'material', '')), ''),
              sub_material = nullif(btrim(coalesce(v_row->>'sub_material', '')), ''),
              competency = nullif(btrim(coalesce(v_row->>'competency', '')), ''),
              indicator = nullif(btrim(coalesce(v_row->>'indicator', '')), ''),
              element = nullif(btrim(coalesce(v_row->>'element', '')), ''),
              difficulty = v_difficulty,
              question_structure = CASE WHEN v_stimulus_id IS NULL THEN 'SOAL_TUNGGAL' ELSE 'SOAL_GRUP' END,
              question_type = v_type,
              question_status = v_status,
              import_batch_id = v_batch_id,
              batch_code = v_batch_code,
              source_type = 'IMPORT',
              source_reference = v_batch_code
          WHERE id = v_existing_question.id;

          v_question_id := v_existing_question.id;

          SELECT coalesce(max(version_number), 0) + 1
          INTO v_next_version
          FROM public.question_versions
          WHERE question_id = v_question_id;

          IF v_status = 'PUBLISHED' THEN
            UPDATE public.question_versions
            SET is_current = false
            WHERE question_id = v_question_id AND is_current = true;
          END IF;
        ELSE
          v_next_version := 1;
          INSERT INTO public.questions (
            question_code, education_level_id, grade, school_type,
            subject_code, subject_name, subject_category,
            theme, topic, material, sub_material,
            competency, indicator, element,
            difficulty, question_structure, question_type, question_status,
            import_batch_id, batch_code, source_type, source_reference, created_by
          )
          VALUES (
            btrim(v_row->>'question_code'),
            v_subject.education_level_id,
            v_grade,
            v_school_type,
            v_subject.subject_code,
            v_subject.name,
            'WAJIB',
            nullif(btrim(coalesce(v_row->>'theme', '')), ''),
            nullif(btrim(coalesce(v_row->>'topic', '')), ''),
            nullif(btrim(coalesce(v_row->>'material', '')), ''),
            nullif(btrim(coalesce(v_row->>'sub_material', '')), ''),
            nullif(btrim(coalesce(v_row->>'competency', '')), ''),
            nullif(btrim(coalesce(v_row->>'indicator', '')), ''),
            nullif(btrim(coalesce(v_row->>'element', '')), ''),
            v_difficulty,
            CASE WHEN v_stimulus_id IS NULL THEN 'SOAL_TUNGGAL' ELSE 'SOAL_GRUP' END,
            v_type,
            v_status,
            v_batch_id,
            v_batch_code,
            'IMPORT',
            v_batch_code,
            v_user
          )
          RETURNING id INTO v_question_id;
        END IF;

        v_fingerprint := md5(v_row::text);

        INSERT INTO public.question_versions (
          question_id, version_number, stimulus_id,
          question_text, explanation, clue, estimate_minutes,
          scoring_rule, content_hash, version_status, is_current, created_by
        )
        VALUES (
          v_question_id,
          v_next_version,
          v_stimulus_id,
          v_row->>'question_text',
          coalesce(v_row->>'explanation', ''),
          nullif(btrim(coalesce(v_row->>'clue', '')), ''),
          v_estimate,
          jsonb_build_object(
            'type', v_type,
            'batch_code', v_batch_code,
            'import_fingerprint', v_fingerprint
          ),
          v_fingerprint,
          v_status,
          (v_status = 'PUBLISHED'),
          v_user
        )
        RETURNING id INTO v_version_id;

        IF v_type IN ('PG_TUNGGAL', 'PGK_MA') THEN
          FOR v_opt IN SELECT value FROM jsonb_array_elements(coalesce(v_row->'options', '[]'::jsonb)) LOOP
            INSERT INTO public.question_options (
              question_version_id, option_code, option_text, option_order, is_correct
            )
            VALUES (
              v_version_id,
              v_opt->>'option_code',
              v_opt->>'option_text',
              (v_opt->>'option_order')::integer,
              coalesce((v_opt->>'is_correct')::boolean, false)
            );
          END LOOP;
        ELSE
          FOR v_cat IN SELECT value FROM jsonb_array_elements(coalesce(v_row->'category_items', '[]'::jsonb)) LOOP
            INSERT INTO public.question_category_items (
              question_version_id, item_number, item_text, category_label, correct_category
            )
            VALUES (
              v_version_id,
              (v_cat->>'item_number')::integer,
              v_cat->>'item_text',
              v_cat->>'category_label',
              v_cat->>'correct_category'
            );
          END LOOP;
        END IF;

        INSERT INTO public.question_import_rows (
          batch_id, sheet_name, source_row_number, source_key,
          raw_data, normalized_data, validation_status, imported_record_id
        )
        VALUES (
          v_batch_id,
          'SOAL',
          v_row_num,
          btrim(v_row->>'question_code'),
          coalesce(v_row->'raw', '{}'::jsonb),
          v_row - 'raw',
          'IMPORTED',
          v_question_id
        );

        v_valid := v_valid + 1;
        v_imported := v_imported + 1;
      EXCEPTION WHEN OTHERS THEN
        v_errors := v_errors + 1;
        INSERT INTO public.question_import_rows (
          batch_id, sheet_name, source_row_number, source_key,
          raw_data, normalized_data, validation_status
        )
        VALUES (
          v_batch_id,
          'SOAL',
          v_row_num,
          nullif(btrim(coalesce(v_row->>'question_code', '')), ''),
          coalesce(v_row->'raw', '{}'::jsonb),
          jsonb_set(coalesce(v_row - 'raw', '{}'::jsonb), '{_error}', to_jsonb(SQLERRM)),
          'ERROR'
        );
      END;
    END LOOP;

    UPDATE public.question_import_batches
    SET valid_rows = v_valid,
        error_rows = v_errors,
        imported_rows = v_imported,
        batch_status = CASE WHEN v_imported > 0 THEN 'COMPLETED' ELSE 'FAILED' END,
        completed_at = now(),
        notes = CASE
          WHEN nullif(btrim(coalesce(p_payload->>'notes', '')), '') IS NOT NULL
            THEN btrim(p_payload->>'notes') || format(' (%s berhasil, %s gagal dari %s baris)', v_imported, v_errors, v_total)
          ELSE format('Batch %s: %s berhasil, %s gagal dari %s baris.', v_batch_code, v_imported, v_errors, v_total)
        END
    WHERE id = v_batch_id;

    RETURN jsonb_build_object(
      'success', v_imported > 0,
      'batch_id', v_batch_id,
      'batch_code', v_batch_code,
      'total_rows', v_total,
      'valid_rows', v_valid,
      'error_rows', v_errors,
      'imported_rows', v_imported,
      'batch_status', CASE WHEN v_imported > 0 THEN 'COMPLETED' ELSE 'FAILED' END
    );
  END IF;

  IF p_action = 'delete_batch' THEN
    v_batch_id := (p_payload->>'batch_id')::uuid;
    IF v_batch_id IS NULL THEN
      RAISE EXCEPTION 'batch_id wajib diisi.' USING ERRCODE = '22023';
    END IF;

    SELECT batch_code INTO v_batch_code
    FROM public.question_import_batches
    WHERE id = v_batch_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Batch import tidak ditemukan.' USING ERRCODE = 'P0002';
    END IF;

    DELETE FROM public.question_options
    WHERE question_version_id IN (
      SELECT qv.id
      FROM public.question_versions qv
      JOIN public.questions q ON q.id = qv.question_id
      WHERE q.import_batch_id = v_batch_id
    );

    DELETE FROM public.question_category_items
    WHERE question_version_id IN (
      SELECT qv.id
      FROM public.question_versions qv
      JOIN public.questions q ON q.id = qv.question_id
      WHERE q.import_batch_id = v_batch_id
    );

    IF to_regclass('public.question_reviews') IS NOT NULL THEN
      DELETE FROM public.question_reviews
      WHERE question_id IN (SELECT id FROM public.questions WHERE import_batch_id = v_batch_id)
         OR question_version_id IN (
           SELECT qv.id FROM public.question_versions qv JOIN public.questions q ON q.id = qv.question_id WHERE q.import_batch_id = v_batch_id
         );
    END IF;

    IF to_regclass('public.question_workflow_audit') IS NOT NULL THEN
      DELETE FROM public.question_workflow_audit
      WHERE question_id IN (SELECT id FROM public.questions WHERE import_batch_id = v_batch_id)
         OR question_version_id IN (
           SELECT qv.id FROM public.question_versions qv JOIN public.questions q ON q.id = qv.question_id WHERE q.import_batch_id = v_batch_id
         );
    END IF;

    IF to_regclass('public.admin_question_bank_audit') IS NOT NULL THEN
      DELETE FROM public.admin_question_bank_audit
      WHERE question_id IN (SELECT id FROM public.questions WHERE import_batch_id = v_batch_id)
         OR version_id IN (
           SELECT qv.id FROM public.question_versions qv JOIN public.questions q ON q.id = qv.question_id WHERE q.import_batch_id = v_batch_id
         );
    END IF;

    DELETE FROM public.question_versions
    WHERE question_id IN (
      SELECT id FROM public.questions WHERE import_batch_id = v_batch_id
    );

    DELETE FROM public.questions
    WHERE import_batch_id = v_batch_id;
    GET DIAGNOSTICS v_deleted_questions = ROW_COUNT;

    DELETE FROM public.question_import_rows
    WHERE batch_id = v_batch_id;

    UPDATE public.question_import_batches
    SET imported_rows = 0,
        notes = coalesce(notes, '') || format(' [Data dihapus: %s soal]', v_deleted_questions)
    WHERE id = v_batch_id;

    RETURN jsonb_build_object(
      'success', true,
      'batch_id', v_batch_id,
      'batch_code', v_batch_code,
      'deleted_questions', v_deleted_questions
    );
  END IF;

  RAISE EXCEPTION 'Tindakan "%" tidak dikenali.', p_action USING ERRCODE = '22023';
END;
$$;

-- ============================================================
-- 3. Fungsi A02 (hanya bila masih ada pada deployment target)
-- ============================================================

-- private.a02_freeze  (sumber: docs/database/migration-stage-5-addendum-foundation.sql)
DO $guard$
BEGIN
  -- Guard berbasis NAMA (bukan signature persis): fungsi yatim dengan signature lama ikut
  -- diperbarui; bila fungsi memang sudah di-drop, tidak dihidupkan kembali.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
             JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'private' AND p.proname = 'a02_freeze') THEN
    EXECUTE $fn$
CREATE OR REPLACE FUNCTION private.a02_freeze() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE vid uuid; frozen boolean;
BEGIN
 IF TG_TABLE_NAME IN('a02_attempt_context','a02_attempt_metadata','a02_editorial_events','a02_subscription_audit') THEN RAISE EXCEPTION 'A02_AUDIT_IMMUTABLE'; END IF;
 IF TG_TABLE_NAME='question_versions' THEN
 vid:=OLD.id;
 frozen:=OLD.version_status NOT IN('DRAFT','REVISION_NEEDED') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions WHERE question_version_id=vid) OR EXISTS(SELECT 1 FROM public.school_assignment_questions WHERE question_version_id=vid);
 IF TG_OP='DELETE' AND frozen THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 IF TG_OP='UPDATE' AND frozen AND (to_jsonb(NEW)-ARRAY['version_status','is_current']) IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['version_status','is_current']) THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 IF TG_OP='UPDATE' AND OLD.version_status IN('PUBLISHED','SUPERSEDED') AND NEW.version_status NOT IN('PUBLISHED','SUPERSEDED') THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 ELSE
 IF TG_TABLE_NAME='a02_classifications' THEN
 IF TG_OP='INSERT' THEN vid:=NEW.version_id; ELSE vid:=OLD.version_id; END IF;
 ELSIF TG_OP='INSERT' THEN vid:=NEW.question_version_id; ELSE vid:=OLD.question_version_id; END IF;
 -- Legacy import/revision writes options after creating PENDING_REVIEW versions.
 -- Preserve those APIs, but never allow additions to approved/published/used payloads.
 SELECT CASE WHEN TG_OP='INSERT' AND TG_TABLE_NAME<>'a02_classifications' THEN version_status IN('APPROVED','PUBLISHED','SUPERSEDED') ELSE version_status NOT IN('DRAFT','REVISION_NEEDED') END
 INTO frozen FROM public.question_versions WHERE id=vid;
 IF frozen OR EXISTS(SELECT 1 FROM public.exam_attempt_questions WHERE question_version_id=vid) OR EXISTS(SELECT 1 FROM public.school_assignment_questions WHERE question_version_id=vid) THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;
    $fn$;
  END IF;
END;
$guard$;

-- private.a02_freeze_shared  (sumber: docs/database/migration-admin-stimuli.sql)
DO $guard$
BEGIN
  -- Guard berbasis NAMA (bukan signature persis): fungsi yatim dengan signature lama ikut
  -- diperbarui; bila fungsi memang sudah di-drop, tidak dihidupkan kembali.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
             JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'private' AND p.proname = 'a02_freeze_shared') THEN
    EXECUTE $fn$
CREATE OR REPLACE FUNCTION private.a02_freeze_shared() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE frozen boolean;
BEGIN
 IF TG_TABLE_NAME='questions' THEN
  IF current_setting('app.allow_import_update', true)='1' AND TG_OP='UPDATE' THEN
   RETURN NEW;
  END IF;
  SELECT EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=OLD.id AND
  (v.version_status NOT IN('DRAFT','REVISION_NEEDED') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions aq WHERE aq.question_version_id=v.id) OR EXISTS(SELECT 1 FROM public.school_assignment_questions sq WHERE sq.question_version_id=v.id))) INTO frozen;
  IF frozen AND (TG_OP='DELETE' OR (to_jsonb(NEW)-ARRAY['question_status','updated_at']) IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['question_status','updated_at'])) THEN RAISE EXCEPTION 'A02_SHARED_METADATA_FROZEN'; END IF;
 ELSE
  IF current_setting('app.allow_stimulus_edit', true)='1' AND TG_OP='UPDATE' THEN
   RETURN NEW;
  END IF;
  SELECT EXISTS(SELECT 1 FROM public.question_versions v WHERE v.stimulus_id=OLD.id AND
  (v.version_status NOT IN('DRAFT','REVISION_NEEDED') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions aq WHERE aq.question_version_id=v.id) OR EXISTS(SELECT 1 FROM public.school_assignment_questions sq WHERE sq.question_version_id=v.id))) INTO frozen;
  IF frozen THEN RAISE EXCEPTION 'A02_STIMULUS_FROZEN'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;
    $fn$;
  END IF;
END;
$guard$;

-- public.a02_classify  (sumber: docs/database/migration-stage-5-addendum-foundation.sql)
DO $guard$
BEGIN
  -- Guard berbasis NAMA (bukan signature persis): fungsi yatim dengan signature lama ikut
  -- diperbarui; bila fungsi memang sudah di-drop, tidak dihidupkan kembali.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
             JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'a02_classify') THEN
    EXECUTE $fn$
CREATE OR REPLACE FUNCTION public.a02_classify(p_version_id uuid,p_expected_revision integer,p_taxonomy_id uuid,p_topic_id uuid,p_node_ids uuid[]) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor('bank_soal.edit'); v public.question_versions%ROWTYPE; q public.questions%ROWTYPE; t public.a02_taxonomy_versions%ROWTYPE; snap jsonb; rev integer;
BEGIN
 SELECT q0.* INTO q FROM public.questions q0 JOIN public.question_versions v0 ON v0.question_id=q0.id WHERE v0.id=p_version_id FOR UPDATE OF q0;
 SELECT * INTO v FROM public.question_versions WHERE id=p_version_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'A02_VERSION_NOT_FOUND'; END IF;
 IF v.version_status NOT IN('DRAFT','REVISION_NEEDED') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions WHERE question_version_id=v.id) OR EXISTS(SELECT 1 FROM public.school_assignment_questions WHERE question_version_id=v.id) THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 SELECT revision INTO rev FROM public.a02_classifications WHERE version_id=v.id;
 IF coalesce(rev,0) IS DISTINCT FROM p_expected_revision THEN RAISE EXCEPTION 'A02_STALE_REVISION' USING ERRCODE='40001'; END IF;
 SELECT * INTO t FROM public.a02_taxonomy_versions WHERE id=p_taxonomy_id AND status='active' FOR SHARE;
 IF NOT FOUND OR t.grade<>q.grade OR t.subject_name<>q.subject_name THEN RAISE EXCEPTION 'A02_TAXONOMY_MISMATCH'; END IF;
 IF p_node_ids IS NULL OR cardinality(p_node_ids)=0 OR cardinality(p_node_ids)<>(SELECT count(DISTINCT x) FROM unnest(p_node_ids) x) OR
 EXISTS(SELECT 1 FROM unnest(p_node_ids) x WHERE NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes n WHERE n.id=x AND n.taxonomy_id=t.id AND n.active)) OR
 NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=p_topic_id AND taxonomy_id=t.id AND active AND dimension='topic') THEN RAISE EXCEPTION 'A02_INVALID_NODES'; END IF;
 IF EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids||ARRAY[p_topic_id]) AND parent_id IS NOT NULL AND NOT(parent_id=ANY(p_node_ids||ARRAY[p_topic_id]))) THEN RAISE EXCEPTION 'A02_INCOMPLETE_HIERARCHY'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids) AND dimension='indicator') OR
 NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids) AND dimension='cognitive_level') OR
 (t.subject_name='Matematika' AND (NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids) AND dimension='math_domain') OR NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids) AND dimension='math_subdomain') OR NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids) AND dimension='competency'))) OR
 (t.subject_name='Bahasa Indonesia' AND (NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids) AND dimension='reading_competency') OR NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids) AND dimension='reading_subcompetency') OR NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=ANY(p_node_ids) AND dimension='text_type'))) THEN RAISE EXCEPTION 'A02_REQUIRED_DIMENSIONS'; END IF;
 SELECT jsonb_build_object('provenance','version_snapshot','taxonomy',to_jsonb(t),'source',to_jsonb(s),'topic',to_jsonb(topic),'nodes',(SELECT jsonb_agg(to_jsonb(n) ORDER BY n.dimension,n.code) FROM public.a02_taxonomy_nodes n WHERE n.id=ANY(p_node_ids)),
 'question_type',q.question_type,'difficulty',q.difficulty,'source_reference',q.source_reference,'usage_rights',q.usage_rights)
 INTO snap FROM public.a02_sources s CROSS JOIN public.a02_taxonomy_nodes topic WHERE s.code=t.source_code AND topic.id=p_topic_id;
 INSERT INTO public.a02_classifications(version_id,taxonomy_id,topic_id,node_ids,snapshot,updated_by)
 VALUES(v.id,t.id,p_topic_id,p_node_ids,snap,uid) ON CONFLICT(version_id) DO UPDATE SET taxonomy_id=excluded.taxonomy_id,topic_id=excluded.topic_id,node_ids=excluded.node_ids,snapshot=excluded.snapshot,revision=a02_classifications.revision+1,updated_by=uid,updated_at=clock_timestamp();
 RETURN jsonb_build_object('version_id',v.id,'revision',coalesce(rev,0)+1,'classification',snap);
END $$;
    $fn$;
  END IF;
END;
$guard$;

-- public.a02_editorial  (sumber: docs/database/migration-stage-5-addendum-foundation.sql)
DO $guard$
BEGIN
  -- Guard berbasis NAMA (bukan signature persis): fungsi yatim dengan signature lama ikut
  -- diperbarui; bila fungsi memang sudah di-drop, tidak dihidupkan kembali.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
             JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'a02_editorial') THEN
    EXECUTE $fn$
CREATE OR REPLACE FUNCTION public.a02_editorial(p_version_id uuid,p_expected_status text,p_expected_classification_revision integer,p_action text,p_note text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid; v public.question_versions%ROWTYPE; q public.questions%ROWTYPE; ns text;
BEGIN
 IF p_action IS NULL OR p_action NOT IN('submit','approve','request_revision','publish','archive') OR p_note IS NULL OR length(btrim(p_note)) NOT BETWEEN 3 AND 4000 THEN RAISE EXCEPTION 'A02_INVALID_EDITORIAL_INPUT' USING ERRCODE='22023'; END IF;
 uid:=private.a02_actor(CASE p_action WHEN 'submit' THEN 'bank_soal.edit' WHEN 'approve' THEN 'bank_soal.review' WHEN 'request_revision' THEN 'bank_soal.review' WHEN 'publish' THEN 'bank_soal.publish' ELSE 'bank_soal.moderate' END);
 -- Same question lock order for all editorial operations.
 SELECT q0.* INTO q FROM public.questions q0 JOIN public.question_versions v0 ON v0.question_id=q0.id WHERE v0.id=p_version_id FOR UPDATE OF q0;
 SELECT * INTO v FROM public.question_versions WHERE id=p_version_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'A02_VERSION_NOT_FOUND'; END IF;
 IF v.version_status IS DISTINCT FROM p_expected_status OR p_expected_classification_revision IS DISTINCT FROM (SELECT revision FROM public.a02_classifications WHERE version_id=v.id) THEN RAISE EXCEPTION 'A02_STALE_REVISION' USING ERRCODE='40001'; END IF;
 IF p_action<>'archive' AND EXISTS(SELECT 1 FROM public.question_versions WHERE question_id=q.id AND version_number>v.version_number) THEN RAISE EXCEPTION 'A02_STALE_VERSION' USING ERRCODE='40001'; END IF;
 IF p_action='submit' THEN
 IF v.version_status NOT IN('DRAFT','REVISION_NEEDED') OR NOT private.a02_metadata_valid(v.id) THEN RAISE EXCEPTION 'A02_NOT_SUBMITTABLE'; END IF; ns:='PENDING_REVIEW';
 ELSIF p_action IN('approve','request_revision') THEN
 IF v.version_status<>'PENDING_REVIEW' OR NOT EXISTS(SELECT 1 FROM public.a02_editorial_events WHERE version_id=v.id AND action='submit') THEN RAISE EXCEPTION 'A02_NOT_REVIEWABLE'; END IF;
 IF v.created_by IS NULL OR v.created_by=uid OR EXISTS(SELECT 1 FROM public.a02_editorial_events WHERE version_id=v.id AND action='submit' AND actor_id=uid) THEN RAISE EXCEPTION 'A02_SELF_REVIEW_FORBIDDEN' USING ERRCODE='42501'; END IF;
 IF p_action='approve' AND NOT private.a02_metadata_valid(v.id) THEN RAISE EXCEPTION 'A02_METADATA_INVALID'; END IF;
 ns:=CASE p_action WHEN 'approve' THEN 'APPROVED' ELSE 'REVISION_NEEDED' END;
 ELSIF p_action='publish' THEN
 IF v.version_status<>'APPROVED' OR NOT private.a02_metadata_valid(v.id) OR NOT EXISTS(SELECT 1 FROM public.question_reviews WHERE question_version_id=v.id AND review_action='APPROVE' AND reviewer_id<>v.created_by AND reviewed_at>=(SELECT max(created_at) FROM public.a02_editorial_events WHERE version_id=v.id AND action='submit')) THEN RAISE EXCEPTION 'A02_NOT_PUBLISHABLE'; END IF;
 UPDATE public.question_versions SET is_current=false,version_status=CASE WHEN version_status='PUBLISHED' THEN 'SUPERSEDED' ELSE version_status END WHERE question_id=q.id AND is_current AND id<>v.id;
 UPDATE public.question_versions SET is_current=true WHERE id=v.id; ns:='PUBLISHED';
 ELSE
 UPDATE public.questions SET question_status='ARCHIVED' WHERE id=q.id;
 INSERT INTO public.a02_editorial_events(question_id,version_id,action,actor_id,note) VALUES(q.id,v.id,p_action,uid,p_note);
 RETURN jsonb_build_object('version_id',v.id,'status','ARCHIVED');
 END IF;
 UPDATE public.question_versions SET version_status=ns WHERE id=v.id;
 -- A pending revision must not take a currently published question out of service.
 IF p_action='publish' OR q.question_status<>'PUBLISHED' THEN UPDATE public.questions SET question_status=ns WHERE id=q.id; END IF;
 INSERT INTO public.a02_editorial_events(question_id,version_id,action,actor_id,note) VALUES(q.id,v.id,p_action,uid,p_note);
 IF p_action IN('submit','approve','request_revision') THEN
 INSERT INTO public.question_reviews(question_id,question_version_id,reviewer_id,review_action,review_notes,reviewed_at) VALUES(q.id,v.id,uid,CASE p_action WHEN 'submit' THEN 'SUBMIT' WHEN 'approve' THEN 'APPROVE' ELSE 'REQUEST_REVISION' END,p_note,clock_timestamp()); END IF;
 RETURN jsonb_build_object('version_id',v.id,'status',ns,'classification_revision',p_expected_classification_revision);
END $$;
    $fn$;
  END IF;
END;
$guard$;

-- public.a02_stimulus_review  (sumber: docs/database/migration-stage-5-addendum-foundation.sql)
DO $guard$
BEGIN
  -- Guard berbasis NAMA (bukan signature persis): fungsi yatim dengan signature lama ikut
  -- diperbarui; bila fungsi memang sudah di-drop, tidak dihidupkan kembali.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
             JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'a02_stimulus_review') THEN
    EXECUTE $fn$
CREATE OR REPLACE FUNCTION public.a02_stimulus_review(p_version_id uuid,p_expected_status text,p_note text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor('bank_soal.review'); st public.question_stimuli%ROWTYPE; v public.question_versions%ROWTYPE;
BEGIN
 PERFORM 1 FROM public.questions q JOIN public.question_versions qv ON qv.question_id=q.id WHERE qv.id=p_version_id FOR UPDATE OF q;
 SELECT * INTO v FROM public.question_versions WHERE id=p_version_id FOR UPDATE;
 IF NOT FOUND OR v.version_status NOT IN('DRAFT','REVISION_NEEDED') THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 SELECT * INTO st FROM public.question_stimuli WHERE id=v.stimulus_id FOR UPDATE;
 IF NOT FOUND OR st.stimulus_status IS DISTINCT FROM p_expected_status THEN RAISE EXCEPTION 'A02_STALE_STIMULUS' USING ERRCODE='40001'; END IF;
 IF st.created_by IS NULL OR st.created_by=uid OR p_note IS NULL OR length(btrim(p_note)) NOT BETWEEN 3 AND 4000 OR length(btrim(st.source_reference))=0 OR st.usage_rights NOT IN('ORISINAL','BERLISENSI','IZIN_TERTULIS','DOMAIN_PUBLIK') THEN RAISE EXCEPTION 'A02_INVALID_STIMULUS_REVIEW' USING ERRCODE='42501'; END IF;
 UPDATE public.question_stimuli SET stimulus_status='APPROVED' WHERE id=st.id;
 INSERT INTO public.question_reviews(question_id,question_version_id,reviewer_id,review_action,review_notes) VALUES(v.question_id,v.id,uid,'COMMENT','Stimulus approved: '||p_note);
 RETURN jsonb_build_object('stimulus_id',st.id,'status','APPROVED');
END $$;
    $fn$;
  END IF;
END;
$guard$;

-- public.a02_question_metadata  (sumber: docs/database/migration-stage-5-addendum-foundation.sql)
DO $guard$
BEGIN
  -- Guard berbasis NAMA (bukan signature persis): fungsi yatim dengan signature lama ikut
  -- diperbarui; bila fungsi memang sudah di-drop, tidak dihidupkan kembali.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
             JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'a02_question_metadata') THEN
    EXECUTE $fn$
CREATE OR REPLACE FUNCTION public.a02_question_metadata(p_version_id uuid,p_expected_revision integer,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v public.question_versions%ROWTYPE; rev integer; result jsonb;
BEGIN
 PERFORM private.a02_actor('bank_soal.edit');
 PERFORM 1 FROM public.questions q JOIN public.question_versions qv ON qv.question_id=q.id WHERE qv.id=p_version_id FOR UPDATE OF q;
 SELECT * INTO v FROM public.question_versions WHERE id=p_version_id FOR UPDATE;
 IF NOT FOUND OR v.version_status NOT IN('DRAFT','REVISION_NEEDED') THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 SELECT revision INTO rev FROM public.a02_classifications WHERE version_id=v.id;
 IF coalesce(rev,0) IS DISTINCT FROM p_expected_revision THEN RAISE EXCEPTION 'A02_STALE_REVISION' USING ERRCODE='40001'; END IF;
 IF p_data IS NULL OR jsonb_typeof(p_data)<>'object' OR EXISTS(SELECT 1 FROM jsonb_object_keys(p_data) k WHERE k NOT IN('source_reference','usage_rights','difficulty')) OR EXISTS(SELECT 1 FROM jsonb_each(p_data) e WHERE jsonb_typeof(e.value)<>'string' OR length(btrim(e.value#>>'{}'))=0) THEN RAISE EXCEPTION 'A02_INVALID_METADATA' USING ERRCODE='22023'; END IF;
 UPDATE public.questions SET source_reference=coalesce(p_data->>'source_reference',source_reference),usage_rights=coalesce(p_data->>'usage_rights',usage_rights),difficulty=coalesce(p_data->>'difficulty',difficulty) WHERE id=v.question_id RETURNING to_jsonb(questions.*) INTO result;
 -- Never reset a revision token (ABA). Require classification before metadata editing,
 -- retain its provenance, and invalidate it until explicit reclassification.
 IF rev IS NULL THEN RAISE EXCEPTION 'A02_CLASSIFICATION_REQUIRED'; END IF;
 UPDATE public.a02_classifications SET snapshot=snapshot||'{"invalidated":true}'::jsonb,
 revision=revision+1,updated_by=auth.uid(),updated_at=clock_timestamp() WHERE version_id=v.id;
 RETURN jsonb_build_object('version_id',v.id,'classification_revision',rev+1,'question',result);
END $$;
    $fn$;
  END IF;
END;
$guard$;

-- ============================================================
-- 4. Verifikasi fail-closed (berhenti sebelum COMMIT bila state tidak benar)
-- ============================================================
DO $verify$
DECLARE v_bad text;
BEGIN
  IF EXISTS (SELECT 1 FROM public.questions WHERE question_status = 'NEEDS_REVISION')
     OR EXISTS (SELECT 1 FROM public.question_versions WHERE version_status = 'NEEDS_REVISION') THEN
    RAISE EXCEPTION 'Backfill gagal: masih ada baris berstatus NEEDS_REVISION.' USING ERRCODE = 'P0001';
  END IF;
  SELECT string_agg(n.nspname || '.' || p.proname, ', ' ORDER BY n.nspname, p.proname)
    INTO v_bad
  FROM pg_catalog.pg_proc p
  JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname IN ('public', 'private')
    AND p.prosrc LIKE '%NEEDS_REVISION%';
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 'Fungsi masih merujuk NEEDS_REVISION: %', v_bad USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'questions_question_status_check'
      AND conrelid = 'public.questions'::regclass
      AND pg_get_constraintdef(oid) LIKE '%REVISION_NEEDED%'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'question_versions_version_status_check'
      AND conrelid = 'public.question_versions'::regclass
      AND pg_get_constraintdef(oid) LIKE '%REVISION_NEEDED%'
  ) THEN
    RAISE EXCEPTION 'Constraint status baru dengan REVISION_NEEDED tidak terpasang.' USING ERRCODE = 'P0001';
  END IF;
END;
$verify$;

NOTIFY pgrst, 'reload schema';

COMMIT;

-- ============================================================
-- Verifikasi setelah commit (opsional):
--   SELECT conname, pg_get_constraintdef(oid) FROM pg_constraint
--   WHERE conname IN ('questions_question_status_check','question_versions_version_status_check');
--   SELECT p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--   WHERE n.nspname IN ('public','private') AND p.prosrc LIKE '%NEEDS_REVISION%';  -- kosong
-- ============================================================
