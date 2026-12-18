-- Manual deployment AFTER migration-create-assignments-tryouts.sql. No live execution.
BEGIN;
CREATE SCHEMA IF NOT EXISTS private;
CREATE OR REPLACE FUNCTION private.assignment_school(p_school uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s uuid; r text;
BEGIN
 SELECT school_id, upper(account_type) INTO s,r FROM public.profiles WHERE id=auth.uid() AND account_status='active';
 IF auth.uid() IS NULL OR r IS NULL OR r NOT IN ('SCHOOL','ADMIN') THEN
  RAISE EXCEPTION 'Akses sekolah diperlukan.' USING ERRCODE='42501'; END IF;
 IF r='ADMIN' THEN s:=coalesce(p_school,s);
 ELSIF p_school IS NOT NULL AND p_school IS DISTINCT FROM s THEN
  RAISE EXCEPTION 'Sekolah tidak diizinkan.' USING ERRCODE='42501'; END IF;
 IF s IS NULL OR NOT EXISTS(SELECT 1 FROM public.schools WHERE id=s AND status='active') THEN
  RAISE EXCEPTION 'Sekolah aktif belum ditautkan.' USING ERRCODE='42501'; END IF;
 RETURN s;
END $$;
REVOKE ALL ON FUNCTION private.assignment_school(uuid) FROM PUBLIC,anon,authenticated;

CREATE INDEX IF NOT EXISTS assignments_school_list_idx ON public.assignments(school_id,created_at DESC);
ALTER TABLE public.assignments ADD CONSTRAINT assignments_positive_count CHECK(total_questions BETWEEN 1 AND 100);
ALTER TABLE public.assignment_question_config ADD CONSTRAINT assignment_config_positive CHECK(no_of_questions BETWEEN 1 AND 100);

CREATE OR REPLACE FUNCTION public.school_assignments_workspace(p_school_id uuid DEFAULT NULL,p_assignment_id uuid DEFAULT NULL,p_search text DEFAULT '',p_subject text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s uuid:=private.assignment_school(p_school_id); lvl text; a public.assignments%ROWTYPE; result jsonb;
BEGIN
 SELECT lower(t.education_level_id) INTO lvl FROM public.schools sc JOIN public.school_types t ON t.id=sc.school_type_id WHERE sc.id=s;
 IF p_assignment_id IS NOT NULL THEN
  SELECT * INTO a FROM public.assignments WHERE assignment_id=p_assignment_id AND school_id=s AND status<>'ARCHIVED';
  IF NOT FOUND THEN RAISE EXCEPTION 'Tugas tidak ditemukan.' USING ERRCODE='42501'; END IF;
 END IF;
 SELECT jsonb_build_object('school_id',s,'education_level',lvl,
 'subjects',coalesce((SELECT jsonb_agg(jsonb_build_object('code',subject_code,'name',name) ORDER BY name) FROM public.subjects WHERE lower(education_level_id)=lvl AND is_active),'[]'::jsonb),
 'topics',coalesce((SELECT jsonb_agg(jsonb_build_object('theme',theme,'topic',topic) ORDER BY theme,topic) FROM public.subject_topics WHERE subject_code=p_subject),'[]'::jsonb),
 'questions',coalesce((SELECT jsonb_agg(to_jsonb(qs)) FROM (
  SELECT q.id,q.question_code,q.theme,q.topic,v.id AS question_version_id,v.question_text FROM public.questions q
  JOIN public.question_versions v ON v.question_id=q.id AND v.is_current AND v.version_status='PUBLISHED'
  WHERE q.subject_code=p_subject AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
  AND q.grade=CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END
  AND (q.question_code ILIKE '%'||left(coalesce(p_search,''),100)||'%' OR v.question_text ILIKE '%'||left(coalesce(p_search,''),100)||'%')
  ORDER BY q.question_code LIMIT 50) qs),'[]'::jsonb),
 'assignments',coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.assignment_id) FROM (
  SELECT aa.*,aa.total_questions AS question_count,sub.name AS subject_name,
   CASE WHEN aa.status='EXPIRED' OR aa.due_at<=statement_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN 'EXPIRED'
   WHEN aa.status='ACTIVE' THEN 'ACTIVE'
   WHEN EXISTS(SELECT 1 FROM public.assignment_recipients r WHERE r.assignment_id=aa.assignment_id) THEN 'ACTIVE' ELSE 'DRAFT' END AS effective_status
  FROM public.assignments aa LEFT JOIN public.subjects sub ON sub.subject_code=aa.subject
  WHERE aa.school_id=s AND aa.status<>'ARCHIVED') x),'[]'::jsonb),
 'config',coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY theme,topic) FROM public.assignment_question_config c WHERE c.assignment_id=a.assignment_id),'[]'::jsonb),
 'selected_questions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',q.id,'question_code',q.question_code,'theme',q.theme,'topic',q.topic,'question_text',v.question_text,'question_version_id',v.id) ORDER BY q.question_code)
 FROM public.assignment_question_set x JOIN public.questions q ON q.id=x.question_id JOIN public.question_versions v ON v.id=x.question_version_id AND v.question_id=q.id WHERE x.assignment_id=a.assignment_id),'[]'::jsonb),
 'students',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p.id,'full_name',p.full_name,'nisn',p.nisn,'assigned',r.user_id IS NOT NULL,
 'progress',CASE WHEN e.attempt_status='SUBMITTED' THEN 'Sudah Dikerjakan' WHEN e.attempt_status='IN_PROGRESS' THEN 'Sedang Dikerjakan' ELSE 'Belum Dikerjakan' END) ORDER BY p.full_name,p.id)
 FROM public.profiles p LEFT JOIN public.assignment_recipients r ON r.user_id=p.id AND r.assignment_id=a.assignment_id
 LEFT JOIN public.exam_attempts e ON e.id=r.attempt_id AND e.user_id=p.id
 WHERE p.school_id=s AND upper(p.account_type)='STUDENT'),'[]'::jsonb)) INTO result;
 RETURN result;
END $$;

CREATE OR REPLACE FUNCTION public.school_assignments_create(p_payload jsonb,p_school_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s uuid:=private.assignment_school(p_school_id); lvl text; g integer; aid uuid; n integer; due timestamp; typ text; sub text; item jsonb; total integer:=0; q public.questions%ROWTYPE; vid uuid;
BEGIN
 SELECT lower(t.education_level_id) INTO lvl FROM public.schools sc JOIN public.school_types t ON t.id=sc.school_type_id WHERE sc.id=s;
 g:=CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END;
 n:=(p_payload->>'question_count')::integer; due:=(p_payload->>'due_at')::timestamp; typ:=p_payload->>'type'; sub:=p_payload->>'subject';
 IF g IS NULL OR n IS NULL OR n NOT BETWEEN 1 AND 100 OR typ IS NULL OR typ NOT IN ('RANDOM','SET') OR due IS NULL OR due<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta'
 OR length(btrim(coalesce(p_payload->>'title',''))) NOT BETWEEN 3 AND 255
 OR NOT EXISTS(SELECT 1 FROM public.subjects WHERE subject_code=sub AND lower(education_level_id)=lvl AND is_active) THEN
 RAISE EXCEPTION 'Judul, mata pelajaran, jumlah atau batas waktu tidak valid.' USING ERRCODE='22023'; END IF;
 INSERT INTO public.assignments(title,education_level,subject,grade,total_questions,due_at,type,school_id,created_by)
 VALUES(btrim(p_payload->>'title'),lvl,sub,g,n,due,typ,s,auth.uid()) RETURNING assignment_id INTO aid;
 IF typ='RANDOM' THEN
  IF jsonb_typeof(p_payload->'config') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Konfigurasi wajib diisi.'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_payload->'config') LOOP
   IF NOT EXISTS(SELECT 1 FROM public.subject_topics WHERE subject_code=sub AND theme=item->>'theme' AND topic=item->>'topic') THEN RAISE EXCEPTION 'Tema/topik tidak valid.'; END IF;
   INSERT INTO public.assignment_question_config(assignment_id,theme,topic,no_of_questions) VALUES(aid,item->>'theme',item->>'topic',(item->>'no_of_questions')::integer);
   total:=total+(item->>'no_of_questions')::integer;
  END LOOP;
 ELSE
  IF jsonb_typeof(p_payload->'questions') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Pilih soal.'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_payload->'questions') LOOP
   SELECT * INTO q FROM public.questions WHERE id=(item->>'id')::uuid AND subject_code=sub AND lower(education_level_id)=lvl AND grade=g AND question_status='PUBLISHED' FOR SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Soal tidak tersedia untuk sekolah/mapel.'; END IF;
   SELECT id INTO vid FROM public.question_versions WHERE id=(item->>'question_version_id')::uuid AND question_id=q.id AND is_current AND version_status='PUBLISHED' FOR SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Versi soal berubah. Cari ulang soal.'; END IF;
   IF EXISTS(SELECT 1 FROM public.assignment_question_set WHERE assignment_id=aid AND question_id=q.id) THEN RAISE EXCEPTION 'Soal duplikat.'; END IF;
   INSERT INTO public.assignment_question_set(assignment_id,question_id,question_version_id) VALUES(aid,q.id,vid);
   total:=total+1;
  END LOOP;
 END IF;
 IF total IS NULL OR total<1 OR total>n THEN RAISE EXCEPTION 'Total detail harus 1 sampai jumlah pertanyaan tugas.'; END IF;
 RETURN aid;
END $$;

CREATE OR REPLACE FUNCTION public.school_assignments_mutate(p_assignment_id uuid,p_action text,p_user_id uuid DEFAULT NULL,p_confirm boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a public.assignments%ROWTYPE; s uuid;
BEGIN
 SELECT * INTO a FROM public.assignments WHERE assignment_id=p_assignment_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Tugas tidak ditemukan.'; END IF;
 s:=private.assignment_school(a.school_id);
 IF a.status='ARCHIVED' THEN RAISE EXCEPTION 'Arsip bersifat permanen.'; END IF;
 IF p_action='ARCHIVE' THEN
  IF p_confirm IS DISTINCT FROM true OR a.due_at>clock_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN RAISE EXCEPTION 'Hanya tugas EXPIRED dapat diarsipkan dengan konfirmasi.'; END IF;
  UPDATE public.assignments SET status='ARCHIVED',updated_by=auth.uid(),updated_at=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' WHERE assignment_id=a.assignment_id;
 ELSE
  IF a.due_at<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN RAISE EXCEPTION 'Batas waktu telah lewat.'; END IF;
  PERFORM 1 FROM public.profiles WHERE id=p_user_id AND school_id=s AND upper(account_type)='STUDENT' FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Siswa bukan anggota sekolah.' USING ERRCODE='42501'; END IF;
  -- Recheck after the student lock too: another transaction may have held it.
  IF a.due_at<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN RAISE EXCEPTION 'Batas waktu telah lewat.'; END IF;
  IF p_action='ADD' THEN
   INSERT INTO public.assignment_recipients(assignment_id,user_id) VALUES(a.assignment_id,p_user_id) ON CONFLICT(assignment_id,user_id) DO NOTHING;
  ELSIF p_action='REMOVE' THEN
   DELETE FROM public.assignment_recipients WHERE assignment_id=a.assignment_id AND user_id=p_user_id;
  ELSE RAISE EXCEPTION 'Tindakan tidak valid.'; END IF;
  UPDATE public.assignments SET status=CASE WHEN EXISTS(SELECT 1 FROM public.assignment_recipients WHERE assignment_id=a.assignment_id) THEN 'ACTIVE' ELSE 'DRAFT' END,
  updated_by=auth.uid(),updated_at=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' WHERE assignment_id=a.assignment_id;
 END IF;
END $$;
REVOKE ALL ON FUNCTION public.school_assignments_workspace(uuid,uuid,text,text),public.school_assignments_create(jsonb,uuid),public.school_assignments_mutate(uuid,text,uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.school_assignments_workspace(uuid,uuid,text,text),public.school_assignments_create(jsonb,uuid),public.school_assignments_mutate(uuid,text,uuid,boolean) TO authenticated;
CREATE OR REPLACE FUNCTION public.school_assignments_update(p_assignment_id uuid,p_payload jsonb,p_expected_updated_at timestamp,p_school_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s uuid:=private.assignment_school(p_school_id); a public.assignments%ROWTYPE; lvl text; g integer; aid uuid; n integer; due timestamp; typ text; sub text; item jsonb; total integer:=0; q public.questions%ROWTYPE; vid uuid;
BEGIN
 SELECT * INTO a FROM public.assignments WHERE assignment_id=p_assignment_id AND school_id=s FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Tugas tidak ditemukan.' USING ERRCODE='42501'; END IF;
 IF a.status IS DISTINCT FROM 'DRAFT' OR a.due_at<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta'
 OR EXISTS(SELECT 1 FROM public.assignment_recipients WHERE assignment_id=a.assignment_id) THEN
  RAISE EXCEPTION 'Hanya tugas DRAFT sebelum deadline tanpa penerima dapat diubah.' USING ERRCODE='55000'; END IF;
 IF a.updated_at IS DISTINCT FROM p_expected_updated_at THEN
  RAISE EXCEPTION 'Tugas telah berubah. Buka ulang Detail sebelum menyimpan.' USING ERRCODE='40001'; END IF;
 aid:=a.assignment_id;
 SELECT lower(t.education_level_id) INTO lvl FROM public.schools sc JOIN public.school_types t ON t.id=sc.school_type_id WHERE sc.id=s;
 g:=CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END;
 n:=(p_payload->>'question_count')::integer; due:=(p_payload->>'due_at')::timestamp; typ:=p_payload->>'type'; sub:=p_payload->>'subject';
 IF g IS NULL OR n IS NULL OR n NOT BETWEEN 1 AND 100 OR typ IS NULL OR typ NOT IN ('RANDOM','SET') OR due IS NULL OR due<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta'
 OR length(btrim(coalesce(p_payload->>'title',''))) NOT BETWEEN 3 AND 255
 OR NOT EXISTS(SELECT 1 FROM public.subjects WHERE subject_code=sub AND lower(education_level_id)=lvl AND is_active) THEN
 RAISE EXCEPTION 'Judul, mata pelajaran, jumlah atau batas waktu tidak valid.' USING ERRCODE='22023'; END IF;
 DELETE FROM public.assignment_question_set WHERE assignment_id=aid;
 DELETE FROM public.assignment_question_config WHERE assignment_id=aid;
 IF typ='RANDOM' THEN
  IF jsonb_typeof(p_payload->'config') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Konfigurasi wajib diisi.'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_payload->'config') LOOP
   IF NOT EXISTS(SELECT 1 FROM public.subject_topics WHERE subject_code=sub AND theme=item->>'theme' AND topic=item->>'topic') THEN RAISE EXCEPTION 'Tema/topik tidak valid.'; END IF;
   IF (item->>'no_of_questions')::integer IS NULL OR (item->>'no_of_questions')::integer NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Jumlah konfigurasi tidak valid.'; END IF;
   INSERT INTO public.assignment_question_config(assignment_id,theme,topic,no_of_questions) VALUES(aid,item->>'theme',item->>'topic',(item->>'no_of_questions')::integer);
   total:=total+(item->>'no_of_questions')::integer;
  END LOOP;
 ELSE
  IF jsonb_typeof(p_payload->'questions') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Pilih soal.'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_payload->'questions') LOOP
   SELECT * INTO q FROM public.questions WHERE id=(item->>'id')::uuid AND subject_code=sub AND lower(education_level_id)=lvl AND grade=g AND question_status='PUBLISHED' FOR SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Soal tidak tersedia untuk sekolah/mapel.'; END IF;
   SELECT id INTO vid FROM public.question_versions WHERE id=(item->>'question_version_id')::uuid AND question_id=q.id AND is_current AND version_status='PUBLISHED' FOR SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Versi soal berubah. Cari ulang soal.'; END IF;
   IF EXISTS(SELECT 1 FROM public.assignment_question_set WHERE assignment_id=aid AND question_id=q.id) THEN RAISE EXCEPTION 'Soal duplikat.'; END IF;
   INSERT INTO public.assignment_question_set(assignment_id,question_id,question_version_id) VALUES(aid,q.id,vid);
   total:=total+1;
  END LOOP;
 END IF;
 IF total IS NULL OR total<1 OR total>n THEN RAISE EXCEPTION 'Total detail harus 1 sampai jumlah pertanyaan tugas.'; END IF;
 -- Question locks may have waited: do not extend an already expired original draft.
 IF a.due_at<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' OR due<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN
  RAISE EXCEPTION 'Batas waktu telah lewat.'; END IF;
 UPDATE public.assignments SET title=btrim(p_payload->>'title'),education_level=lvl,grade=g,subject=sub,total_questions=n,due_at=due,type=typ,
 updated_by=auth.uid(),updated_at=greatest(clock_timestamp() AT TIME ZONE 'Asia/Jakarta',coalesce(a.updated_at,'-infinity'::timestamp)+interval '1 microsecond') WHERE assignment_id=aid;
 RETURN aid;
END $$;
REVOKE ALL ON FUNCTION public.school_assignments_update(uuid,jsonb,timestamp,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.school_assignments_update(uuid,jsonb,timestamp,uuid) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
