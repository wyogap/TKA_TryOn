-- Fresh deployment: run migration-create-assignments-tryouts.sql first.
-- Manual whole-transaction deployment only.
BEGIN;
CREATE SCHEMA IF NOT EXISTS private;
-- Allow rerunning this enhancement without replacing constraints or data.
DO $constraints$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.tryouts'::regclass AND conname='school_tryouts_count') THEN
  ALTER TABLE public.tryouts ADD CONSTRAINT school_tryouts_count CHECK(total_questions BETWEEN 1 AND 100);
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.tryouts'::regclass AND conname='school_tryouts_window') THEN
  ALTER TABLE public.tryouts ADD CONSTRAINT school_tryouts_window CHECK(isfinite(start_at) AND isfinite(deadline_at) AND start_at<deadline_at);
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.tryout_question_set'::regclass AND conname='school_tryouts_set_code') THEN
  ALTER TABLE public.tryout_question_set ADD CONSTRAINT school_tryouts_set_code CHECK(length(btrim(set_code)) BETWEEN 1 AND 50);
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.tryout_question_set'::regclass AND conname='school_tryouts_set_question') THEN
  ALTER TABLE public.tryout_question_set ADD CONSTRAINT school_tryouts_set_question UNIQUE(tryout_id,set_code,question_id);
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conrelid='public.tryout_question_config'::regclass AND conname='school_tryouts_config_count') THEN
  ALTER TABLE public.tryout_question_config ADD CONSTRAINT school_tryouts_config_count CHECK(no_of_questions BETWEEN 1 AND 100);
 END IF;
END $constraints$;
-- Defaults for school RPC writes.
ALTER TABLE public.tryouts ALTER COLUMN tryout_id SET DEFAULT gen_random_uuid(), ALTER COLUMN status SET DEFAULT 'DRAFT', ALTER COLUMN created_at SET DEFAULT (clock_timestamp() AT TIME ZONE 'Asia/Jakarta');
ALTER TABLE public.tryout_question_set ALTER COLUMN tryout_set_id SET DEFAULT gen_random_uuid();
ALTER TABLE public.tryout_question_config ALTER COLUMN tryout_config_id SET DEFAULT gen_random_uuid();
ALTER TABLE public.tryout_participants ALTER COLUMN tryout_participant_id SET DEFAULT gen_random_uuid();
CREATE INDEX IF NOT EXISTS school_tryouts_list_idx ON public.tryouts(school_id,created_at DESC);
CREATE OR REPLACE FUNCTION private.tryout_school(p_school uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s uuid; r text;
BEGIN
 SELECT school_id,upper(btrim(account_type)) INTO s,r FROM public.profiles WHERE id=auth.uid() AND account_status='active';
 IF auth.uid() IS NULL OR r IS NULL OR r NOT IN ('SCHOOL','ADMIN') THEN RAISE EXCEPTION 'Akses sekolah diperlukan.' USING ERRCODE='42501'; END IF;
 IF r='ADMIN' THEN s:=coalesce(p_school,s);
 ELSIF p_school IS NOT NULL AND p_school IS DISTINCT FROM s THEN RAISE EXCEPTION 'Sekolah tidak diizinkan.' USING ERRCODE='42501'; END IF;
 IF s IS NULL OR NOT EXISTS(SELECT 1 FROM public.schools WHERE id=s AND status='active') THEN RAISE EXCEPTION 'Sekolah aktif diperlukan.' USING ERRCODE='42501'; END IF;
 RETURN s;
END $$;
-- Shared writer is private; replacement is transactional, including failed validation.
CREATE OR REPLACE FUNCTION private.tryout_write(p_id uuid,p_payload jsonb,p_token timestamp,p_school uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s uuid:=private.tryout_school(p_school); a public.tryouts%ROWTYPE;
 aid uuid:=p_id; lvl text; g integer; n integer; starts timestamp; due timestamp; typ text; sub text;
 item jsonb; total integer:=0; qid uuid; vid uuid; cnt integer;
BEGIN
 IF p_id IS NOT NULL THEN
  SELECT * INTO a FROM public.tryouts WHERE tryout_id=p_id AND school_id=s FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Tryout tidak ditemukan.' USING ERRCODE='42501'; END IF;
  IF a.status='ARCHIVED' OR a.deadline_at<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' OR EXISTS(SELECT 1 FROM public.tryout_participants WHERE tryout_id=p_id) THEN
   RAISE EXCEPTION 'Hanya DRAFT sebelum deadline tanpa penerima dapat diubah.' USING ERRCODE='55000'; END IF;
  IF p_token IS NULL OR coalesce(a.updated_at,a.created_at) IS DISTINCT FROM p_token THEN RAISE EXCEPTION 'Tryout berubah. Buka ulang Detail.' USING ERRCODE='40001'; END IF;
 END IF;
 SELECT lower(t.education_level_id) INTO lvl FROM public.schools sc JOIN public.school_types t ON t.id=sc.school_type_id WHERE sc.id=s;
 g:=CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END;
 n:=(p_payload->>'question_count')::integer; starts:=(p_payload->>'start_at')::timestamp; due:=(p_payload->>'deadline_at')::timestamp;
 typ:=p_payload->>'type'; sub:=p_payload->>'subject';
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR g IS NULL OR n IS NULL OR n NOT BETWEEN 1 AND 100
 OR starts IS NULL OR due IS NULL OR NOT isfinite(starts) OR NOT isfinite(due) OR starts>=due OR due<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta'
 OR typ IS NULL OR typ NOT IN ('RANDOM','SET') OR length(btrim(coalesce(p_payload->>'title',''))) NOT BETWEEN 3 AND 255
 OR NOT EXISTS(SELECT 1 FROM public.subjects WHERE subject_code=sub AND lower(education_level_id)=lvl AND is_active) THEN
  RAISE EXCEPTION 'Judul, mapel, jumlah atau jadwal tidak valid.' USING ERRCODE='22023'; END IF;
 IF aid IS NULL THEN
  INSERT INTO public.tryouts(tryout_code,title,education_level,subject,grade,total_questions,start_at,deadline_at,type,school_id,created_by)
  VALUES(left(replace(gen_random_uuid()::text,'-',''),20),btrim(p_payload->>'title'),lvl,sub,g,n,starts,due,typ,s,auth.uid()) RETURNING tryout_id INTO aid;
 ELSE
  DELETE FROM public.tryout_question_set WHERE tryout_id=aid;
  DELETE FROM public.tryout_question_config WHERE tryout_id=aid;
 END IF;
 IF typ='RANDOM' THEN
  IF jsonb_typeof(p_payload->'config') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'config harus array.' USING ERRCODE='22023'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_payload->'config') LOOP
   cnt:=(item->>'no_of_questions')::integer;
   IF cnt IS NULL OR cnt NOT BETWEEN 1 AND 100 OR NOT EXISTS(SELECT 1 FROM public.subject_topics WHERE subject_code=sub AND theme=item->>'theme' AND topic=item->>'topic') THEN
    RAISE EXCEPTION 'Tema/topik atau jumlah konfigurasi tidak valid.' USING ERRCODE='22023'; END IF;
   INSERT INTO public.tryout_question_config(tryout_id,theme,topic,no_of_questions) VALUES(aid,item->>'theme',item->>'topic',cnt);
   total:=total+cnt;
  END LOOP;
 ELSE
  IF jsonb_typeof(p_payload->'questions') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'questions harus array.' USING ERRCODE='22023'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_payload->'questions') LOOP
   IF length(btrim(coalesce(item->>'set_code',''))) NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'set_code wajib 1..50 karakter.' USING ERRCODE='22023'; END IF;
   SELECT id INTO qid FROM public.questions WHERE id=(item->>'id')::uuid AND subject_code=sub AND lower(education_level_id)=lvl AND grade=g AND question_status='PUBLISHED' FOR SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Soal tidak tersedia untuk sekolah/mapel.' USING ERRCODE='22023'; END IF;
   SELECT id INTO vid FROM public.question_versions WHERE id=(item->>'question_version_id')::uuid AND question_id=qid AND is_current AND version_status='PUBLISHED' FOR SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Versi soal berubah. Cari ulang soal.' USING ERRCODE='22023'; END IF;
   INSERT INTO public.tryout_question_set(tryout_id,set_code,question_id,question_version_id) VALUES(aid,btrim(item->>'set_code'),qid,vid);
   total:=total+1;
  END LOOP;
 END IF;
 IF total<1 OR total>n THEN RAISE EXCEPTION 'Total detail seluruh set harus 1 sampai question_count.' USING ERRCODE='22023'; END IF;
 IF due<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' OR (p_id IS NOT NULL AND a.deadline_at<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta') THEN RAISE EXCEPTION 'Deadline lewat selama validasi.' USING ERRCODE='55000'; END IF;
 UPDATE public.tryouts SET title=btrim(p_payload->>'title'),education_level=lvl,subject=sub,grade=g,total_questions=n,start_at=starts,deadline_at=due,type=typ,status='DRAFT',
 updated_by=auth.uid(),updated_at=greatest(clock_timestamp() AT TIME ZONE 'Asia/Jakarta',coalesce(a.updated_at,a.created_at,'-infinity'::timestamp)+interval '1 microsecond') WHERE tryout_id=aid;
 RETURN aid;
END $$;
CREATE OR REPLACE FUNCTION public.school_tryouts_create(p_payload jsonb,p_school_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$ SELECT private.tryout_write(NULL,p_payload,NULL,p_school_id) $$;
CREATE OR REPLACE FUNCTION public.school_tryouts_update(p_tryout_id uuid,p_payload jsonb,p_expected_updated_at timestamp,p_school_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF p_tryout_id IS NULL THEN RAISE EXCEPTION 'tryout_id wajib.' USING ERRCODE='22023'; END IF;
 RETURN private.tryout_write(p_tryout_id,p_payload,p_expected_updated_at,p_school_id);
END $$;
CREATE OR REPLACE FUNCTION public.school_tryouts_mutate(p_tryout_id uuid,p_action text,p_user_id uuid DEFAULT NULL,p_confirm boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a public.tryouts%ROWTYPE; s uuid;
BEGIN
 -- Authorize before taking a writer lock on another school's event.
 SELECT school_id INTO s FROM public.tryouts WHERE tryout_id=p_tryout_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Tryout tidak ditemukan.' USING ERRCODE='42501'; END IF;
 s:=private.tryout_school(s);
 SELECT * INTO a FROM public.tryouts WHERE tryout_id=p_tryout_id AND school_id=s FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Tryout tidak ditemukan.' USING ERRCODE='42501'; END IF;
 IF a.status='ARCHIVED' THEN RAISE EXCEPTION 'Arsip permanen.' USING ERRCODE='55000'; END IF;
 IF p_action='ARCHIVE' THEN
  IF p_confirm IS DISTINCT FROM true OR a.deadline_at>clock_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN RAISE EXCEPTION 'Hanya EXPIRED dengan konfirmasi dapat diarsipkan.' USING ERRCODE='55000'; END IF;
  UPDATE public.tryouts SET status='ARCHIVED' WHERE tryout_id=p_tryout_id;
 ELSE
  IF p_action IS NULL OR p_action NOT IN ('ADD','REMOVE') THEN RAISE EXCEPTION 'Tindakan tidak valid.' USING ERRCODE='22023'; END IF;
  IF a.deadline_at<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN RAISE EXCEPTION 'Deadline lewat.' USING ERRCODE='55000'; END IF;
  IF p_action='ADD' THEN
   PERFORM 1 FROM public.profiles WHERE id=p_user_id AND school_id=s AND upper(btrim(account_type))='STUDENT' AND account_status='active' FOR SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Siswa aktif bukan anggota sekolah.' USING ERRCODE='42501'; END IF;
  END IF;
  IF a.deadline_at<=clock_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN RAISE EXCEPTION 'Deadline lewat selama lock.' USING ERRCODE='55000'; END IF;
  IF p_action='ADD' THEN
   INSERT INTO public.tryout_participants(tryout_id,user_id) VALUES(p_tryout_id,p_user_id) ON CONFLICT(tryout_id,user_id) DO NOTHING;
  ELSE DELETE FROM public.tryout_participants WHERE tryout_id=p_tryout_id AND user_id=p_user_id; END IF;
 END IF;
 UPDATE public.tryouts SET updated_by=auth.uid(),updated_at=greatest(clock_timestamp() AT TIME ZONE 'Asia/Jakarta',coalesce(a.updated_at,a.created_at)+interval '1 microsecond') WHERE tryout_id=p_tryout_id;
END $$;
CREATE OR REPLACE FUNCTION public.school_tryouts_workspace(p_school_id uuid DEFAULT NULL,p_tryout_id uuid DEFAULT NULL,p_search text DEFAULT '',p_subject text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s uuid:=private.tryout_school(p_school_id); lvl text;
BEGIN
 SELECT lower(t.education_level_id) INTO lvl FROM public.schools sc JOIN public.school_types t ON t.id=sc.school_type_id WHERE sc.id=s;
 IF p_tryout_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.tryouts WHERE tryout_id=p_tryout_id AND school_id=s) THEN RAISE EXCEPTION 'Tryout tidak ditemukan.' USING ERRCODE='42501'; END IF;
 RETURN jsonb_build_object('school_id',s,'education_level',lvl,
 'subjects',coalesce((SELECT jsonb_agg(jsonb_build_object('code',subject_code,'name',name) ORDER BY name) FROM public.subjects WHERE lower(education_level_id)=lvl AND is_active),'[]'::jsonb),
 'topics',coalesce((SELECT jsonb_agg(jsonb_build_object('theme',theme,'topic',topic) ORDER BY theme,topic) FROM public.subject_topics WHERE subject_code=p_subject),'[]'::jsonb),
 'questions',coalesce((SELECT jsonb_agg(to_jsonb(x)) FROM (
  SELECT q.id,q.question_code,q.theme,q.topic,v.id AS question_version_id,v.question_text FROM public.questions q JOIN public.question_versions v ON v.question_id=q.id AND v.is_current AND v.version_status='PUBLISHED'
  WHERE q.subject_code=p_subject AND lower(q.education_level_id)=lvl AND q.grade=CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END AND q.question_status='PUBLISHED'
  AND (q.question_code ILIKE '%'||left(coalesce(p_search,''),100)||'%' OR v.question_text ILIKE '%'||left(coalesce(p_search,''),100)||'%') ORDER BY q.question_code LIMIT 50) x),'[]'::jsonb),
 'tryouts',coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC,x.tryout_id) FROM (
  SELECT a.tryout_id,a.tryout_code,a.title,a.education_level,a.subject,a.grade,a.total_questions,a.start_at,a.deadline_at,a.type,a.status,a.school_id,a.created_by,a.created_at,a.updated_by,coalesce(a.updated_at,a.created_at) AS updated_at,a.total_questions AS question_count,sub.name AS subject_name,
  CASE WHEN a.status='ARCHIVED' THEN 'ARCHIVED' WHEN a.deadline_at<=statement_timestamp() AT TIME ZONE 'Asia/Jakarta' THEN 'EXPIRED'
  WHEN EXISTS(SELECT 1 FROM public.tryout_participants r WHERE r.tryout_id=a.tryout_id) THEN 'ACTIVE' ELSE 'DRAFT' END AS effective_status
  FROM public.tryouts a LEFT JOIN public.subjects sub ON sub.subject_code=a.subject WHERE a.school_id=s) x),'[]'::jsonb),
 'config',coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY theme,topic) FROM public.tryout_question_config c WHERE c.tryout_id=p_tryout_id),'[]'::jsonb),
 'selected_questions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',q.id,'question_code',q.question_code,'theme',q.theme,'topic',q.topic,'question_text',v.question_text,'question_version_id',v.id,'set_code',x.set_code) ORDER BY x.set_code,q.question_code)
 FROM public.tryout_question_set x JOIN public.questions q ON q.id=x.question_id JOIN public.question_versions v ON v.id=x.question_version_id AND v.question_id=q.id WHERE x.tryout_id=p_tryout_id),'[]'::jsonb),
 'students',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p.id,'full_name',p.full_name,'nisn',p.nisn,'assigned',r.user_id IS NOT NULL,
 'progress',CASE WHEN e.attempt_status='SUBMITTED' THEN 'Sudah Dikerjakan' WHEN e.attempt_status='IN_PROGRESS' THEN 'Sedang Dikerjakan' ELSE 'Belum Dikerjakan' END) ORDER BY p.full_name,p.id)
 FROM public.profiles p LEFT JOIN public.tryout_participants r ON r.user_id=p.id AND r.tryout_id=p_tryout_id LEFT JOIN public.exam_attempts e ON e.id=r.attempt_id AND e.user_id=p.id
 WHERE p.school_id=s AND upper(btrim(p.account_type))='STUDENT' AND (p.account_status='active' OR r.user_id IS NOT NULL)),'[]'::jsonb));
END $$;
ALTER TABLE public.tryouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_question_set ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_question_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_participants ENABLE ROW LEVEL SECURITY;
REVOKE INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER ON TABLE public.tryouts,public.tryout_question_set,public.tryout_question_config,public.tryout_participants FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.tryout_school(uuid),private.tryout_write(uuid,jsonb,timestamp,uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.school_tryouts_workspace(uuid,uuid,text,text),public.school_tryouts_create(jsonb,uuid),public.school_tryouts_update(uuid,jsonb,timestamp,uuid),public.school_tryouts_mutate(uuid,text,uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.school_tryouts_workspace(uuid,uuid,text,text),public.school_tryouts_create(jsonb,uuid),public.school_tryouts_update(uuid,jsonb,timestamp,uuid),public.school_tryouts_mutate(uuid,text,uuid,boolean) TO authenticated;

NOTIFY pgrst,'reload schema';
COMMIT;
