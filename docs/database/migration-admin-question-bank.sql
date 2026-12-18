-- Requires existing operator questions, question archive and gamification foundation migrations.
BEGIN;
SET LOCAL lock_timeout='5s';
CREATE TABLE IF NOT EXISTS public.admin_question_bank_audit (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), question_id uuid NOT NULL REFERENCES public.questions(id),
 version_id uuid NOT NULL REFERENCES public.question_versions(id), actor_id uuid NOT NULL REFERENCES auth.users(id),
 before_metadata jsonb NOT NULL, after_metadata jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
ALTER TABLE public.admin_question_bank_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.admin_question_bank_audit FROM PUBLIC,anon,authenticated;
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
  IF target IS NOT NULL AND target NOT IN('DRAFT','PENDING_REVIEW','NEEDS_REVISION','APPROVED','PUBLISHED') THEN RAISE EXCEPTION 'Status tidak valid.'; END IF;
  offst:=greatest(0,coalesce((p_payload->>'offset')::integer,0));
  WITH candidates AS MATERIALIZED (
   SELECT bank_question.id,bank_question.question_code,bank_version.id version_id
   FROM public.questions bank_question
   JOIN LATERAL(SELECT bv.id,bv.question_text,bv.stimulus_id FROM public.question_versions bv WHERE bv.question_id=bank_question.id ORDER BY bv.version_number DESC LIMIT 1) bank_version ON true
   LEFT JOIN public.question_import_batches import_batch ON bank_question.import_batch_id IS NOT NULL AND import_batch.id=bank_question.import_batch_id
   WHERE bank_question.question_status<>'ARCHIVED'
   AND (typ IS NULL OR CASE WHEN bank_question.question_type='PG_KOMPLEKS' THEN 'PGK_MA' ELSE bank_question.question_type END=typ)
   AND (target IS NULL OR bank_question.question_status=target)
   AND NOT EXISTS(SELECT 1 FROM jsonb_each_text(coalesce(p_payload->'filters','{}')) f WHERE f.key IN('education_level_id','grade','subject_code','theme','topic','difficulty') AND f.value<>'' AND CASE WHEN f.key='difficulty' THEN replace(to_jsonb(bank_question)->>f.key,'SUSAH','SULIT') ELSE to_jsonb(bank_question)->>f.key END IS DISTINCT FROM CASE WHEN f.key='difficulty' THEN replace(f.value,'SUSAH','SULIT') ELSE f.value END)
   AND (coalesce(p_payload->>'search','')='' OR strpos(lower(concat_ws(' ',bank_question.question_code,import_batch.batch_code,bank_question.subject_code,bank_question.subject_name,bank_question.theme,bank_question.topic,bank_version.question_text)),lower(p_payload->>'search'))>0
    OR EXISTS(SELECT 1 FROM public.question_stimuli qs WHERE qs.id=bank_version.stimulus_id AND strpos(lower(coalesce(qs.content_text,'')),lower(p_payload->>'search'))>0)
    OR EXISTS(SELECT 1 FROM public.question_options qo WHERE qo.question_version_id=bank_version.id AND strpos(lower(coalesce(qo.option_text,'')),lower(p_payload->>'search'))>0)
    OR EXISTS(SELECT 1 FROM public.question_category_items qci WHERE qci.question_version_id=bank_version.id AND strpos(lower(coalesce(qci.item_text,'')),lower(p_payload->>'search'))>0))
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
 IF typ IS NULL OR typ NOT IN('PG_TUNGGAL','PGK_MA','PGK_KATEGORI') OR target IS NULL OR target NOT IN('DRAFT','PENDING_REVIEW','NEEDS_REVISION','APPROVED','PUBLISHED') THEN RAISE EXCEPTION 'Jenis/status tidak valid.'; END IF;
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
 create_new_version:=(current_version_status='PUBLISHED') AND (target IN('DRAFT','PENDING_REVIEW','REVISION_NEEDED','APPROVED'));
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
  ELSIF target='NEEDS_REVISION' THEN
   PERFORM public.review_question_version(locked_question.id,saved_version_id,'REQUEST_REVISION','Memerlukan revisi melalui bank soal ADMIN.');
  ELSE
   UPDATE public.question_versions SET version_status=target WHERE id=saved_version_id;
  END IF;
 ELSE
  saved_version_id:=latest;
  IF jsonb_typeof(p->'stimulus')='object' THEN
   SELECT qv.stimulus_id INTO next_stimulus_id
   FROM public.question_versions qv
   JOIN public.question_stimuli qs ON qs.id=qv.stimulus_id
   WHERE qv.id=saved_version_id
     AND qs.title IS NOT DISTINCT FROM (p->'stimulus'->>'title')
     AND qs.content_text IS NOT DISTINCT FROM (p->'stimulus'->>'content_text');
   IF next_stimulus_id IS NULL THEN
    INSERT INTO public.question_stimuli(stimulus_code,stimulus_type,title,content_text,file_url,media_description,source_reference,usage_rights)
    VALUES('STIM-'||gen_random_uuid()::text,coalesce(nullif(p->'stimulus'->>'stimulus_type',''),'TEKS'),p->'stimulus'->>'title',p->'stimulus'->>'content_text',p->'stimulus'->>'file_url',p->'stimulus'->>'media_description',coalesce(p->'stimulus'->>'source_reference',''),coalesce(nullif(p->'stimulus'->>'usage_rights',''),'ORISINAL'))
    RETURNING id INTO next_stimulus_id;
   END IF;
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
REVOKE ALL ON FUNCTION public.admin_question_bank(text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_question_bank(text,jsonb) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
