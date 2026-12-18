BEGIN;

CREATE OR REPLACE FUNCTION public.get_exam_attempt_review(p_attempt_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_review jsonb;
  v_context jsonb := '{}'::jsonb;
  v_snapshots jsonb := '{}'::jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_attempt FROM public.exam_attempts a
  WHERE a.id = p_attempt_id AND a.user_id = v_user_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi ujian tidak ditemukan.' USING ERRCODE = '42501';
  END IF;
  IF v_attempt.attempt_status IS DISTINCT FROM 'SUBMITTED' THEN
    RAISE EXCEPTION 'Pembahasan hanya tersedia setelah ujian diakhiri.' USING ERRCODE = '42501';
  END IF;

  -- Optional snapshots are queried dynamically: no dependency on absent tables.

  SELECT jsonb_build_object(
    'attempt_id', p_attempt_id,
    'status', v_attempt.attempt_status,
    'score', coalesce(v_attempt.score, 0),
    'total_questions', v_attempt.total_questions,
    'correct_answers', coalesce(v_attempt.correct_answers, 0),
    'started_at', v_attempt.started_at,
    'submitted_at', v_attempt.submitted_at,
    'mode', coalesce(v_context->>'mode', 'legacy'),
    'config_snapshot', v_context->'config_snapshot',
    'questions', coalesce(jsonb_agg(jsonb_build_object(
      'question_id', q.id,
      'question_version_id', aq.question_version_id,
      'question_code', q.question_code,
      'question_order', aq.question_order,
      'question_type', q.question_type,
      'question_text', v.question_text,
      'instruction', v.instruction,
      'explanation', v.explanation,
      'source_metadata', jsonb_set(
        jsonb_build_object(
          'material', q.material,
          'sub_material', q.sub_material,
          'provenance', 'question_metadata'
        ) || coalesce(nullif(v.scoring_rule->'source_metadata', 'null'::jsonb), '{}'::jsonb),
        '{element}',
        to_jsonb(coalesce(q.element, v.scoring_rule->'source_metadata'->>'element')),
        true
      ),
      'classification', coalesce(v_snapshots->(q.id::text),
        jsonb_build_object('provenance', 'legacy_unclassified', 'historical_classification_available', false)),
      'is_correct', private.exam_answer_is_correct(aq.question_version_id, q.question_type, coalesce(a.answer_payload, '{}'::jsonb)),
      'stimulus', CASE WHEN s.id IS NULL THEN NULL ELSE jsonb_build_object(
        'title', s.title, 'content_text', s.content_text, 'file_url', s.file_url) END,
      'answer_payload', coalesce(a.answer_payload, '{}'::jsonb),
      'options', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'option_code', o.option_code, 'option_text', o.option_text,
        'is_correct', o.is_correct, 'explanation', o.explanation
      ) ORDER BY o.option_order) FROM public.question_options o
        WHERE o.question_version_id = aq.question_version_id), '[]'::jsonb),
      'category_items', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'item_number', ci.item_number, 'item_text', ci.item_text,
        'category_label', ci.category_label, 'category_options', to_jsonb(ci)->'category_options',
        'correct_category', ci.correct_category, 'explanation', ci.explanation
      ) ORDER BY ci.item_number) FROM public.question_category_items ci
        WHERE ci.question_version_id = aq.question_version_id), '[]'::jsonb)
    ) ORDER BY aq.question_order), '[]'::jsonb)
  ) INTO v_review
  FROM public.exam_attempt_questions aq
  JOIN public.questions q ON q.id = aq.question_id
  JOIN public.question_versions v ON v.id = aq.question_version_id
  LEFT JOIN public.question_stimuli s ON s.id = v.stimulus_id
  LEFT JOIN public.exam_attempt_answers a ON a.attempt_id = aq.attempt_id AND a.question_id = aq.question_id
  WHERE aq.attempt_id = p_attempt_id;
  RETURN v_review;
END;
$function$;

CREATE OR REPLACE FUNCTION private.has_admin_permission(p_permission_code text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $f$
 SELECT p_permission_code = ANY(private.valid_admin_permissions()) AND EXISTS (
 SELECT 1 FROM auth.users u JOIN public.profiles pr ON pr.id=u.id
 WHERE u.id=auth.uid() AND u.email_confirmed_at IS NOT NULL AND u.deleted_at IS NULL
 AND (u.banned_until IS NULL OR u.banned_until<=now()) AND pr.account_status='active'
 AND (private.is_super_admin() OR EXISTS (
 SELECT 1 FROM public.admin_operator_accounts a JOIN public.admin_operator_permissions p ON p.user_id=a.user_id
 WHERE a.user_id=u.id AND a.is_active AND p.permission_code=p_permission_code)))
$f$;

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

CREATE OR REPLACE FUNCTION public.get_student_dashboard_history("limit" integer DEFAULT 10)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  IF "limit" IS NULL OR "limit" < 0 THEN
    RAISE EXCEPTION 'Limit harus berupa bilangan bulat non-negatif.' USING ERRCODE = '22023';
  END IF;

  RETURN (
    SELECT COALESCE(jsonb_agg(to_jsonb(h) ORDER BY h.started_at DESC, h.attempt_id DESC), '[]'::jsonb)
    FROM (
      SELECT a.id AS attempt_id, a.started_at, a.attempt_type, a.subject_name, a.score
      FROM public.exam_attempts AS a
      WHERE a.user_id = v_user_id AND a.attempt_type = 'TRYOUT'
      ORDER BY a.started_at DESC, a.id DESC
      LIMIT NULLIF("limit", 0)
    ) AS h
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_school_subject_topics()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user uuid;
  v_level text;
BEGIN
  v_user := auth.uid();
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT upper(coalesce(p.education_level, ''))
  INTO v_level
  FROM public.profiles p
  WHERE p.id = v_user;

  RETURN COALESCE(
    (
      SELECT jsonb_agg(
        jsonb_build_object(
          'subject_code', st.subject_code,
          'theme', st.theme,
          'topic', st.topic,
          'syllabus', st.syllabus,
          'subject_label', coalesce(s.name, st.subject_code)
        )
        ORDER BY st.subject_code, st.theme, st.topic
      )
      FROM public.subject_topics st
      LEFT JOIN public.subjects s ON s.subject_code = st.subject_code
      WHERE v_level = '' OR st.subject_code ILIKE '%' || '-' || v_level
    ),
    '[]'::jsonb
  );
END;
$function$;
REVOKE ALL ON FUNCTION public.get_school_subject_topics() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_school_subject_topics() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_school_students()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user uuid;
  v_school uuid;
  v_account_type text;
BEGIN
  v_user := auth.uid();
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  SELECT p.school_id, p.account_type INTO v_school, v_account_type
  FROM public.profiles p WHERE p.id = v_user;
  IF v_account_type IS DISTINCT FROM 'SCHOOL' THEN
    RAISE EXCEPTION 'Hanya akun sekolah yang dapat mengakses dashboard sekolah.' USING ERRCODE = '42501';
  END IF;
  IF v_school IS NULL OR NOT EXISTS (SELECT 1 FROM public.schools s WHERE s.id = v_school) THEN
    RAISE EXCEPTION 'Profil akun harus terhubung dengan sekolah yang valid.' USING ERRCODE = '42501';
  END IF;
  RETURN jsonb_build_object(
    'school', (SELECT jsonb_build_object('id', s.id, 'name', s.name, 'city', s.city, 'province', s.province) FROM public.schools s WHERE s.id = v_school),
    'students', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', p.id, 'nisn', p.nisn, 'full_name', p.full_name) ORDER BY p.full_name, p.id), '[]'::jsonb)
      FROM public.profiles p WHERE p.school_id = v_school AND p.is_managed = true)
  );
END;
$function$;
REVOKE ALL ON FUNCTION public.get_school_students() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_school_students() TO authenticated;

CREATE OR REPLACE FUNCTION private.require_school_staff(p_school_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.school_memberships m JOIN public.profiles p ON p.id=m.user_id
    WHERE m.school_id=p_school_id AND m.user_id=auth.uid() AND m.status='active'
      AND m.role IN ('school_admin','teacher') AND p.account_status='active'
  ) THEN RAISE EXCEPTION 'Akses staf sekolah aktif diperlukan.' USING ERRCODE='42501'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_student_exam_history(
  p_limit integer DEFAULT 50,
  p_before timestamptz DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 50), 1), 100);
  v_rows jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.';
  END IF;

  SELECT COALESCE(jsonb_agg(row_data ORDER BY created_at DESC, id DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      a.id,
      a.id AS attempt_id,
      a.education_level,
      a.grade,
      a.subject_name,
      a.attempt_status,
      a.duration_minutes,
      a.total_questions,
      a.correct_answers,
      a.score,
      a.started_at,
      a.submitted_at,
      a.created_at,
      jsonb_build_object(
        'attempt_id', a.id,
        'subject', a.subject_name,
        'grade', a.grade,
        'education_level', a.education_level,
        'status', a.attempt_status,
        'total_questions', a.total_questions,
        'correct_answers', COALESCE(a.correct_answers, 0),
        'incorrect_or_unanswered', GREATEST(a.total_questions - COALESCE(a.correct_answers, 0), 0),
        'score', COALESCE(a.score, 0),
        'started_at', a.started_at,
        'submitted_at', a.submitted_at,
        'created_at', a.created_at
      ) AS row_data
    FROM public.exam_attempts a
    WHERE a.user_id = v_user_id
      AND (p_before IS NULL OR (a.created_at, a.id) < (p_before, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid))
    ORDER BY a.created_at DESC, a.id DESC
    LIMIT v_limit
  ) history;

  RETURN v_rows;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_student_active_attempts()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_rows jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.';
  END IF;

  SELECT COALESCE(jsonb_agg(row_data ORDER BY created_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      a.created_at,
      jsonb_build_object(
        'attempt_id', a.id,
        'attempt_type', a.attempt_type,
        'gamification_app', a.gamification_app,
        'subject', a.subject_name,
        'grade', a.grade,
        'education_level', a.education_level,
        'status', a.attempt_status,
        'duration_minutes', a.duration_minutes,
        'total_questions', a.total_questions,
        'started_at', a.started_at,
        'created_at', a.created_at,
        'remaining_seconds', GREATEST(0, CEIL(EXTRACT(EPOCH FROM (
          a.started_at + (a.duration_minutes * interval '1 minute') - clock_timestamp()
        )))::integer)
      ) AS row_data
    FROM public.exam_attempts a
    WHERE a.user_id = v_user_id
      AND a.attempt_status = 'IN_PROGRESS'
      AND a.started_at + (a.duration_minutes * interval '1 minute') > clock_timestamp()
    ORDER BY a.created_at DESC
  ) active_attempts;

  RETURN v_rows;
END;
$function$;
-- ACL dipertahankan sama seperti migrasi stage-2 (tidak ada grant baru).
REVOKE ALL ON FUNCTION public.get_student_active_attempts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_active_attempts() TO authenticated;

-- Repair review independently of optional A02 installation.
CREATE OR REPLACE FUNCTION public.get_exam_attempt_review(p_attempt_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_review jsonb;
  v_context jsonb := '{}'::jsonb;
  v_snapshots jsonb := '{}'::jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_attempt FROM public.exam_attempts a
  WHERE a.id = p_attempt_id AND a.user_id = v_user_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi ujian tidak ditemukan.' USING ERRCODE = '42501';
  END IF;
  IF v_attempt.attempt_status IS DISTINCT FROM 'SUBMITTED' THEN
    RAISE EXCEPTION 'Pembahasan hanya tersedia setelah ujian diakhiri.' USING ERRCODE = '42501';
  END IF;

  -- Optional snapshots are queried dynamically: no dependency on absent tables.

  SELECT jsonb_build_object(
    'attempt_id', p_attempt_id,
    'status', v_attempt.attempt_status,
    'score', coalesce(v_attempt.score, 0),
    'total_questions', v_attempt.total_questions,
    'correct_answers', coalesce(v_attempt.correct_answers, 0),
    'started_at', v_attempt.started_at,
    'submitted_at', v_attempt.submitted_at,
    'mode', coalesce(v_context->>'mode', 'legacy'),
    'config_snapshot', v_context->'config_snapshot',
    'questions', coalesce(jsonb_agg(jsonb_build_object(
      'question_id', q.id,
      'question_version_id', aq.question_version_id,
      'question_code', q.question_code,
      'question_order', aq.question_order,
      'question_type', q.question_type,
      'question_text', v.question_text,
      'instruction', v.instruction,
      'explanation', v.explanation,
      'source_metadata', jsonb_set(
        jsonb_build_object(
          'material', q.material,
          'sub_material', q.sub_material,
          'provenance', 'question_metadata'
        ) || coalesce(nullif(v.scoring_rule->'source_metadata', 'null'::jsonb), '{}'::jsonb),
        '{element}',
        to_jsonb(coalesce(q.element, v.scoring_rule->'source_metadata'->>'element')),
        true
      ),
      'classification', coalesce(v_snapshots->(q.id::text),
        jsonb_build_object('provenance', 'legacy_unclassified', 'historical_classification_available', false)),
      'is_correct', private.exam_answer_is_correct(aq.question_version_id, q.question_type, coalesce(a.answer_payload, '{}'::jsonb)),
      'stimulus', CASE WHEN s.id IS NULL THEN NULL ELSE jsonb_build_object(
        'title', s.title, 'content_text', s.content_text, 'file_url', s.file_url) END,
      'answer_payload', coalesce(a.answer_payload, '{}'::jsonb),
      'options', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'option_code', o.option_code, 'option_text', o.option_text,
        'is_correct', o.is_correct, 'explanation', o.explanation
      ) ORDER BY o.option_order) FROM public.question_options o
        WHERE o.question_version_id = aq.question_version_id), '[]'::jsonb),
      'category_items', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'item_number', ci.item_number, 'item_text', ci.item_text,
        'category_label', ci.category_label, 'category_options', to_jsonb(ci)->'category_options',
        'correct_category', ci.correct_category, 'explanation', ci.explanation
      ) ORDER BY ci.item_number) FROM public.question_category_items ci
        WHERE ci.question_version_id = aq.question_version_id), '[]'::jsonb)
    ) ORDER BY aq.question_order), '[]'::jsonb)
  ) INTO v_review
  FROM public.exam_attempt_questions aq
  JOIN public.questions q ON q.id = aq.question_id
  JOIN public.question_versions v ON v.id = aq.question_version_id
  LEFT JOIN public.question_stimuli s ON s.id = v.stimulus_id
  LEFT JOIN public.exam_attempt_answers a ON a.attempt_id = aq.attempt_id AND a.question_id = aq.question_id
  WHERE aq.attempt_id = p_attempt_id;
  RETURN v_review;
END;
$function$;

CREATE OR REPLACE FUNCTION private.has_admin_permission(p_permission_code text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $f$
 SELECT p_permission_code = ANY(private.valid_admin_permissions()) AND EXISTS (
 SELECT 1 FROM auth.users u JOIN public.profiles pr ON pr.id=u.id
 WHERE u.id=auth.uid() AND u.email_confirmed_at IS NOT NULL AND u.deleted_at IS NULL
 AND (u.banned_until IS NULL OR u.banned_until<=now()) AND pr.account_status='active'
 AND (private.is_super_admin() OR EXISTS (
 SELECT 1 FROM public.admin_operator_accounts a JOIN public.admin_operator_permissions p ON p.user_id=a.user_id
 WHERE a.user_id=u.id AND a.is_active AND p.permission_code=p_permission_code)))
$f$;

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

CREATE OR REPLACE FUNCTION public.get_student_dashboard_history("limit" integer DEFAULT 10)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  IF "limit" IS NULL OR "limit" < 0 THEN
    RAISE EXCEPTION 'Limit harus berupa bilangan bulat non-negatif.' USING ERRCODE = '22023';
  END IF;

  RETURN (
    SELECT COALESCE(jsonb_agg(to_jsonb(h) ORDER BY h.started_at DESC, h.attempt_id DESC), '[]'::jsonb)
    FROM (
      SELECT a.id AS attempt_id, a.started_at, a.attempt_type, a.subject_name, a.score
      FROM public.exam_attempts AS a
      WHERE a.user_id = v_user_id AND a.attempt_type = 'TRYOUT'
      ORDER BY a.started_at DESC, a.id DESC
      LIMIT NULLIF("limit", 0)
    ) AS h
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_school_subject_topics()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user uuid;
  v_level text;
BEGIN
  v_user := auth.uid();
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT upper(coalesce(p.education_level, ''))
  INTO v_level
  FROM public.profiles p
  WHERE p.id = v_user;

  RETURN COALESCE(
    (
      SELECT jsonb_agg(
        jsonb_build_object(
          'subject_code', st.subject_code,
          'theme', st.theme,
          'topic', st.topic,
          'syllabus', st.syllabus,
          'subject_label', coalesce(s.name, st.subject_code)
        )
        ORDER BY st.subject_code, st.theme, st.topic
      )
      FROM public.subject_topics st
      LEFT JOIN public.subjects s ON s.subject_code = st.subject_code
      WHERE v_level = '' OR st.subject_code ILIKE '%' || '-' || v_level
    ),
    '[]'::jsonb
  );
END;
$function$;
REVOKE ALL ON FUNCTION public.get_school_subject_topics() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_school_subject_topics() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_school_students()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user uuid;
  v_school uuid;
  v_account_type text;
BEGIN
  v_user := auth.uid();
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  SELECT p.school_id, p.account_type INTO v_school, v_account_type
  FROM public.profiles p WHERE p.id = v_user;
  IF v_account_type IS DISTINCT FROM 'SCHOOL' THEN
    RAISE EXCEPTION 'Hanya akun sekolah yang dapat mengakses dashboard sekolah.' USING ERRCODE = '42501';
  END IF;
  IF v_school IS NULL OR NOT EXISTS (SELECT 1 FROM public.schools s WHERE s.id = v_school) THEN
    RAISE EXCEPTION 'Profil akun harus terhubung dengan sekolah yang valid.' USING ERRCODE = '42501';
  END IF;
  RETURN jsonb_build_object(
    'school', (SELECT jsonb_build_object('id', s.id, 'name', s.name, 'city', s.city, 'province', s.province) FROM public.schools s WHERE s.id = v_school),
    'students', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', p.id, 'nisn', p.nisn, 'full_name', p.full_name) ORDER BY p.full_name, p.id), '[]'::jsonb)
      FROM public.profiles p WHERE p.school_id = v_school AND p.is_managed = true)
  );
END;
$function$;
REVOKE ALL ON FUNCTION public.get_school_students() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_school_students() TO authenticated;

CREATE OR REPLACE FUNCTION private.require_school_staff(p_school_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.school_memberships m JOIN public.profiles p ON p.id=m.user_id
    WHERE m.school_id=p_school_id AND m.user_id=auth.uid() AND m.status='active'
      AND m.role IN ('school_admin','teacher') AND p.account_status='active'
  ) THEN RAISE EXCEPTION 'Akses staf sekolah aktif diperlukan.' USING ERRCODE='42501'; END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;
