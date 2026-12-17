-- ============================================================
-- 02. Functions & RPCs (Latest Versions)
-- Consolidated fresh-database script
-- ============================================================

-- Permissions use the existing superadmin-managed operator permission store.
CREATE OR REPLACE FUNCTION private.valid_admin_permissions()
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path = pg_catalog AS $$
 SELECT ARRAY['bank_soal.view','bank_soal.review','bank_soal.edit','bank_soal.moderate','bank_soal.publish','bank_soal.import','education_level.review','school_onboarding.review']::text[];
$$;

CREATE OR REPLACE FUNCTION public.admin_has_permission(p_permission_code text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT auth.uid() IS NOT NULL AND p_permission_code = ANY(ARRAY['bank_soal.view','bank_soal.review','bank_soal.edit','bank_soal.moderate','bank_soal.publish','bank_soal.import','bank_soal.archive']::text[])
 AND private.has_admin_permission(p_permission_code);
$$;

-- A shared row lock synchronizes new dependency insertion with archival's FOR UPDATE.
-- The audit marker limits this new guard to this rollout, preserving legacy histories.
CREATE OR REPLACE FUNCTION private.guard_archived_question_reference()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s text;
BEGIN
 SELECT question_status INTO s FROM public.questions WHERE id=NEW.question_id FOR SHARE;
 IF s='ARCHIVED' AND EXISTS(SELECT 1 FROM public.question_archive_audit WHERE question_id=NEW.question_id) THEN
  RAISE EXCEPTION 'Soal telah diarsipkan. Pilih soal lain.' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.guard_archived_question_reference() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.archive_question(p_question_id uuid,p_expected_status text,p_expected_version_id uuid,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET lock_timeout='5s' AS $$
DECLARE u uuid:=private.school_actor(); q public.questions%ROWTYPE; latest uuid; audit_id uuid;
BEGIN
 IF NOT private.has_admin_permission('bank_soal.view') OR NOT private.has_admin_permission('bank_soal.archive') THEN
  RAISE EXCEPTION 'Izin arsip soal tidak mencukupi.' USING ERRCODE='42501';
 END IF;
 IF current_setting('transaction_isolation') <> 'read committed' THEN
  RAISE EXCEPTION 'Pengarsipan memerlukan isolasi read committed.' USING ERRCODE='25000';
 END IF;
 IF p_question_id IS NULL OR p_expected_status IS NULL OR p_expected_version_id IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 5 AND 2000 THEN
  RAISE EXCEPTION 'Identitas, versi, status dan alasan 5–2000 karakter wajib diisi.' USING ERRCODE='22023';
 END IF;
 SELECT * INTO q FROM public.questions WHERE id=p_question_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Soal tidak ditemukan.' USING ERRCODE='P0002'; END IF;
 IF q.question_status='ARCHIVED' THEN RAISE EXCEPTION 'Soal sudah diarsipkan.' USING ERRCODE='22023'; END IF;
 SELECT id INTO latest FROM public.question_versions WHERE question_id=q.id ORDER BY version_number DESC LIMIT 1;
 IF q.question_status IS DISTINCT FROM p_expected_status OR latest IS DISTINCT FROM p_expected_version_id THEN
  RAISE EXCEPTION 'Soal telah berubah. Muat ulang sebelum mengarsipkan.' USING ERRCODE='40001';
 END IF;
 IF EXISTS(SELECT 1 FROM public.exam_attempt_questions WHERE question_id=q.id)
 OR EXISTS(SELECT 1 FROM public.exam_attempt_answers WHERE question_id=q.id)
 OR EXISTS(SELECT 1 FROM public.school_assignment_questions WHERE question_id=q.id) THEN
  RAISE EXCEPTION 'Soal terkait attempt, jawaban, atau assignment tidak boleh diarsipkan.' USING ERRCODE='23503';
 END IF;
 INSERT INTO public.question_archive_audit(question_id,actor_id,reason,previous_status,latest_version_id)
 VALUES(q.id,u,btrim(p_reason),q.question_status,latest) RETURNING id INTO audit_id;
 UPDATE public.questions SET question_status='ARCHIVED' WHERE id=q.id;
 RETURN jsonb_build_object('success',true,'question_id',q.id,'question_status','ARCHIVED','audit_id',audit_id);
END $$;

-- Prevent old revision engines or import paths from reviving an archived question.
CREATE OR REPLACE FUNCTION private.guard_question_archive_status()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF OLD.question_status='ARCHIVED' AND NEW.question_status IS DISTINCT FROM OLD.question_status
 AND EXISTS(SELECT 1 FROM public.question_archive_audit WHERE question_id=OLD.id) THEN
  RAISE EXCEPTION 'Soal arsip tidak dapat diterbitkan kembali melalui workflow biasa.' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.guard_question_archive_status() FROM PUBLIC,anon,authenticated;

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
  IF to_regclass('public.a02_attempt_context') IS NOT NULL THEN
    EXECUTE 'SELECT jsonb_build_object(''mode'', mode, ''config_snapshot'', config_snapshot) FROM public.a02_attempt_context WHERE attempt_id = $1'
      INTO v_context USING p_attempt_id;
  END IF;
  IF to_regclass('public.a02_attempt_metadata') IS NOT NULL THEN
    EXECUTE 'SELECT coalesce(jsonb_object_agg(question_id::text, snapshot), ''{}''::jsonb) FROM public.a02_attempt_metadata WHERE attempt_id = $1'
      INTO v_snapshots USING p_attempt_id;
  END IF;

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

-- Fungsi workspace guru (pembuatan/penerbitan tugas dan ranking) dipensiunkan dari repositori.
CREATE OR REPLACE FUNCTION public.get_student_assignments()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE result jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Silakan login.' USING ERRCODE='42501'; END IF;
  SELECT COALESCE(jsonb_agg(x.row ORDER BY x.due_at DESC),'[]'::jsonb) INTO result FROM (
    SELECT a.due_at,jsonb_build_object('id',a.id,'title',a.title,'school_name',s.name,'subject_name',a.subject_name,
      'status',a.status,'opens_at',a.opens_at,'due_at',a.due_at,'question_count',a.question_count,'duration_minutes',a.duration_minutes,
      'attempt_id',e.id,'attempt_status',e.attempt_status,'score',CASE WHEN e.attempt_status='SUBMITTED' THEN e.score END) AS row
    FROM public.school_assignment_recipients r JOIN public.school_assignments a ON a.id=r.assignment_id
    JOIN public.schools s ON s.id=a.school_id LEFT JOIN public.exam_attempts e ON e.id=r.attempt_id
    WHERE r.user_id=auth.uid() AND a.status<>'draft'
      AND EXISTS(SELECT 1 FROM public.school_memberships m JOIN public.profiles p ON p.id=m.user_id WHERE m.school_id=a.school_id AND m.user_id=auth.uid() AND m.role='student' AND m.status='active' AND p.account_status='active')
    ORDER BY a.due_at DESC LIMIT 100
  ) x;
  RETURN result;
END;
$$;

-- RPC sesi belajar paket dan pembungkus start mandiri tidak lagi didefinisikan di repositori.

CREATE OR REPLACE FUNCTION public.start_school_assignment(p_assignment_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=private.school_actor(); result jsonb;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:'||u::text,0));
  result:=private.learning_legacy_assignment(p_assignment_id);
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION private.school_actor()
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE u uuid:=auth.uid();
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM auth.users a JOIN public.profiles p ON p.id=a.id
 WHERE a.id=u AND a.email_confirmed_at IS NOT NULL AND a.deleted_at IS NULL
 AND (a.banned_until IS NULL OR a.banned_until<=now()) AND p.account_status='active') THEN
 RAISE EXCEPTION 'Active verified account required' USING ERRCODE='42501'; END IF;
 RETURN u;
END $$;

CREATE OR REPLACE FUNCTION private.school_super()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.user_global_roles WHERE user_id=auth.uid() AND role='super_admin');
$$;

CREATE OR REPLACE FUNCTION private.school_reviewer()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
 SELECT private.school_super() OR EXISTS(SELECT 1 FROM public.admin_operator_accounts a
 JOIN public.admin_operator_permissions p ON p.user_id=a.user_id
 WHERE a.user_id=auth.uid() AND a.is_active AND p.permission_code='school_onboarding.review');
$$;

CREATE OR REPLACE FUNCTION private.school_role(p_school uuid,p_roles text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.school_memberships m JOIN public.schools s ON s.id=m.school_id
 WHERE m.school_id=p_school AND m.user_id=auth.uid() AND m.status='active' AND m.role=ANY(p_roles) AND s.status='active');
$$;

CREATE OR REPLACE FUNCTION private.school_require(p_school uuid,p_admin boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
 PERFORM private.school_actor();
 -- SHARE prevents deactivation and role changes while a mutation is in flight.
 PERFORM 1 FROM public.schools WHERE id=p_school AND status='active' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'School access denied' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.school_memberships WHERE school_id=p_school AND user_id=auth.uid() AND status='active'
 AND (NOT p_admin OR role='school_admin') FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'School access denied' USING ERRCODE='42501'; END IF;
END $$;

CREATE OR REPLACE FUNCTION private.school_text(p_data jsonb,p_key text,p_min integer,p_max integer)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog AS $$
DECLARE v text:=btrim(p_data->>p_key);
BEGIN
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' OR jsonb_typeof(p_data->p_key) IS DISTINCT FROM 'string'
 OR length(v) NOT BETWEEN p_min AND p_max THEN RAISE EXCEPTION 'Invalid field: %',p_key USING ERRCODE='22023'; END IF;
 RETURN v;
END $$;

CREATE OR REPLACE FUNCTION private.school_audit_trigger()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE o jsonb; n jsonb;
BEGIN
 IF TG_OP<>'INSERT' THEN o:=to_jsonb(OLD); END IF;
 IF TG_OP<>'DELETE' THEN n:=to_jsonb(NEW); END IF;
 -- Never retain bearer invite codes in the audit log.
 INSERT INTO public.school_onboarding_audit(actor_id,table_name,row_id,operation,old_data,new_data)
 VALUES(auth.uid(),TG_TABLE_NAME,COALESCE(n->>'id',n->>'school_id',n->>'user_id',o->>'id',o->>'school_id',o->>'user_id',n->>'message_id'),TG_OP,o-'invite_code',n-'invite_code');
 RETURN NULL;
END $$;

-- Exactly one designated active primary for stage-4 provisioned schools.
-- Legacy schools are deliberately not assigned an arbitrary primary.
CREATE OR REPLACE FUNCTION private.school_primary_constraint()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE sid uuid;
BEGIN
 IF TG_TABLE_NAME='school_onboarding_settings' THEN sid:=COALESCE(NEW.school_id,OLD.school_id);
 ELSE sid:=COALESCE(NEW.school_id,OLD.school_id); END IF;
 IF EXISTS(SELECT 1 FROM public.school_onboarding_settings x WHERE x.school_id=sid
 AND (x.application_id IS NOT NULL OR x.primary_user_id IS NOT NULL)
 AND (x.primary_user_id IS NULL OR NOT EXISTS(SELECT 1 FROM public.school_memberships m
 WHERE m.school_id=sid AND m.user_id=x.primary_user_id AND m.status='active' AND m.role='school_admin'))) THEN
 RAISE EXCEPTION 'Primary coordinator must remain active'; END IF;
 RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION private.a02_actor(p_permission text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=auth.uid() AND account_status='active') THEN
 RAISE EXCEPTION 'A02_AUTH_REQUIRED' USING ERRCODE='42501'; END IF;
 IF p_permission IS NOT NULL AND NOT private.has_admin_permission(p_permission) THEN RAISE EXCEPTION 'A02_PERMISSION_REQUIRED' USING ERRCODE='42501'; END IF;
 RETURN auth.uid();
END $$;

CREATE OR REPLACE FUNCTION private.a02_super() RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM private.a02_actor();
 IF NOT private.is_super_admin() THEN RAISE EXCEPTION 'A02_SUPERADMIN_REQUIRED' USING ERRCODE='42501'; END IF;
 RETURN auth.uid();
END $$;

CREATE OR REPLACE FUNCTION private.a02_whatsapp(p_number text) RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE n text;
BEGIN
 IF p_number IS NULL OR p_number !~ '^[+0-9 ()-]+$' THEN RAISE EXCEPTION 'A02_INVALID_WHATSAPP' USING ERRCODE='22023'; END IF;
 n:=regexp_replace(p_number,'[ ()-]','','g');
 IF n ~ '^08' THEN n:='+62'||substr(n,2); ELSIF n ~ '^628' THEN n:='+'||n; END IF;
 IF n !~ '^\+628[1-9][0-9]{7,10}$' THEN RAISE EXCEPTION 'A02_INVALID_WHATSAPP' USING ERRCODE='22023'; END IF;
 RETURN n;
END $$;

-- Preserve education-level initialization; existing auth UPDATE/login flows do not invoke INSERT trigger.
CREATE OR REPLACE FUNCTION private.handle_new_user() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE lvl text; wa text;
BEGIN
 wa:=private.a02_whatsapp(NEW.raw_user_meta_data->>'whatsapp_number');
 IF NEW.raw_user_meta_data->>'registration_method' IN('independent','school') AND NEW.raw_user_meta_data->>'education_level' IN('sd','smp','sma') THEN lvl:=NEW.raw_user_meta_data->>'education_level'; END IF;
 INSERT INTO public.profiles(id,full_name,education_level,education_level_locked_at,whatsapp_number)
 VALUES(NEW.id,coalesce(NEW.raw_user_meta_data->>'full_name',''),lvl,CASE WHEN lvl IS NOT NULL THEN now() END,wa) ON CONFLICT(id) DO NOTHING;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.a02_profile(p_update jsonb DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor(); p public.profiles%ROWTYPE; wa text;
BEGIN
 SELECT * INTO p FROM public.profiles WHERE id=uid FOR UPDATE;
 IF p_update IS NOT NULL THEN
 IF jsonb_typeof(p_update)<>'object' OR EXISTS(SELECT 1 FROM jsonb_object_keys(p_update) k WHERE k NOT IN('full_name','whatsapp_number','whatsapp_consent')) THEN RAISE EXCEPTION 'A02_INVALID_PROFILE_FIELDS' USING ERRCODE='22023'; END IF;
 IF p_update ? 'full_name' AND (jsonb_typeof(p_update->'full_name')<>'string' OR length(btrim(p_update->>'full_name')) NOT BETWEEN 1 AND 160) THEN RAISE EXCEPTION 'A02_INVALID_NAME' USING ERRCODE='22023'; END IF;
 IF p_update ? 'whatsapp_consent' AND jsonb_typeof(p_update->'whatsapp_consent')<>'boolean' THEN RAISE EXCEPTION 'A02_INVALID_CONSENT' USING ERRCODE='22023'; END IF;
 wa:=CASE WHEN p_update ? 'whatsapp_number' THEN private.a02_whatsapp(p_update->>'whatsapp_number') ELSE p.whatsapp_number END;
 UPDATE public.profiles SET full_name=CASE WHEN p_update ? 'full_name' THEN btrim(p_update->>'full_name') ELSE full_name END,
 whatsapp_number=wa, whatsapp_consent_at=CASE WHEN p_update->>'whatsapp_consent'='true' THEN coalesce(whatsapp_consent_at,clock_timestamp()) WHEN p_update->>'whatsapp_consent'='false' THEN NULL ELSE whatsapp_consent_at END,
 updated_at=clock_timestamp() WHERE id=uid RETURNING * INTO p;
 END IF;
 RETURN jsonb_build_object('user_id',p.id,'full_name',p.full_name,'education_level',p.education_level,'whatsapp_number',p.whatsapp_number,'whatsapp_consent_at',p.whatsapp_consent_at,'contact_verified',false,'contact_required',p.whatsapp_number IS NULL);
END $$;

-- Registry writes only via superadmin. Referenced versions/nodes are immutable except activation.
CREATE OR REPLACE FUNCTION public.a02_registry_mutate(p_kind text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_super(); idv uuid; t public.a02_taxonomy_versions%ROWTYPE; n public.a02_taxonomy_nodes%ROWTYPE; b public.a02_blueprints%ROWTYPE; r jsonb;
BEGIN
 IF p_data IS NULL OR jsonb_typeof(p_data)<>'object' THEN RAISE EXCEPTION 'A02_INVALID_OBJECT' USING ERRCODE='22023'; END IF;
 IF p_kind='source' THEN
 INSERT INTO public.a02_sources(code,title,url,sha256,issued_on,verified_at,evidence,active)
 VALUES(p_data->>'code',p_data->>'title',p_data->>'url',p_data->>'sha256',(p_data->>'issued_on')::date,(p_data->>'verified_at')::timestamptz,p_data->>'evidence',(p_data->>'active')::boolean)
 ON CONFLICT(code) DO UPDATE SET active=excluded.active WHERE public.a02_sources.title=excluded.title AND public.a02_sources.url=excluded.url AND public.a02_sources.sha256=excluded.sha256 AND public.a02_sources.evidence=excluded.evidence
 AND public.a02_sources.issued_on IS NOT DISTINCT FROM excluded.issued_on AND public.a02_sources.verified_at=excluded.verified_at
 RETURNING to_jsonb(a02_sources.*) INTO r;
 IF r IS NULL THEN RAISE EXCEPTION 'A02_SOURCE_IMMUTABLE'; END IF;
 ELSIF p_kind='taxonomy' THEN
 idv:=coalesce((p_data->>'id')::uuid,gen_random_uuid());
 SELECT * INTO t FROM public.a02_taxonomy_versions WHERE id=idv FOR UPDATE;
 IF FOUND THEN
 IF (p_data->>'expected_revision')::integer IS DISTINCT FROM t.revision THEN RAISE EXCEPTION 'A02_STALE_REVISION' USING ERRCODE='40001'; END IF;
 UPDATE public.a02_taxonomy_versions SET status=p_data->>'status',revision=revision+1 WHERE id=idv RETURNING to_jsonb(a02_taxonomy_versions.*) INTO r;
 ELSE
 INSERT INTO public.a02_taxonomy_versions(id,code,grade,subject_name,source_code,pdf_pages,status,created_by)
 VALUES(idv,p_data->>'code',(p_data->>'grade')::integer,p_data->>'subject_name',p_data->>'source_code',p_data->>'pdf_pages',p_data->>'status',uid) RETURNING to_jsonb(a02_taxonomy_versions.*) INTO r;
 END IF;
 ELSIF p_kind='node' THEN
 idv:=coalesce((p_data->>'id')::uuid,gen_random_uuid());
 SELECT * INTO n FROM public.a02_taxonomy_nodes WHERE id=idv FOR UPDATE;
 IF FOUND THEN
 -- Label/code/provenance changes require a new node/version, never rewrite historical meaning.
 IF (p_data->>'expected_revision')::integer IS DISTINCT FROM n.revision THEN RAISE EXCEPTION 'A02_STALE_REVISION' USING ERRCODE='40001'; END IF;
 UPDATE public.a02_taxonomy_nodes SET active=(p_data->>'active')::boolean,revision=revision+1 WHERE id=idv RETURNING to_jsonb(a02_taxonomy_nodes.*) INTO r;
 ELSE
 SELECT * INTO t FROM public.a02_taxonomy_versions WHERE id=(p_data->>'taxonomy_id')::uuid FOR UPDATE;
 IF NOT FOUND OR t.status<>'draft' THEN RAISE EXCEPTION 'A02_TAXONOMY_NOT_DRAFT'; END IF;
 IF (t.subject_name='Matematika' AND p_data->>'dimension' IN('text_type','reading_competency','reading_subcompetency')) OR (t.subject_name='Bahasa Indonesia' AND p_data->>'dimension' IN('math_domain','math_subdomain')) THEN RAISE EXCEPTION 'A02_DIMENSION_MISMATCH'; END IF;
 IF p_data->>'parent_id' IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=(p_data->>'parent_id')::uuid AND taxonomy_id=t.id) THEN RAISE EXCEPTION 'A02_PARENT_MISMATCH'; END IF;
 INSERT INTO public.a02_taxonomy_nodes(id,taxonomy_id,code,dimension,label,parent_id,pdf_pages,active)
 VALUES(idv,t.id,p_data->>'code',p_data->>'dimension',p_data->>'label',(p_data->>'parent_id')::uuid,p_data->>'pdf_pages',(p_data->>'active')::boolean) RETURNING to_jsonb(a02_taxonomy_nodes.*) INTO r;
 END IF;
 ELSIF p_kind='blueprint' THEN
 idv:=coalesce((p_data->>'id')::uuid,gen_random_uuid());
 SELECT * INTO b FROM public.a02_blueprints WHERE id=idv FOR UPDATE;
 IF FOUND THEN
 IF (p_data->>'expected_revision')::integer IS DISTINCT FROM b.revision THEN RAISE EXCEPTION 'A02_STALE_REVISION' USING ERRCODE='40001'; END IF;
 UPDATE public.a02_blueprints SET status=p_data->>'status',revision=revision+1 WHERE id=idv RETURNING to_jsonb(a02_blueprints.*) INTO r;
 ELSE
 INSERT INTO public.a02_blueprints(id,code,version,taxonomy_id,mode,total_questions,duration_minutes,topic_counts,status,policy_kind,official_evidence,created_by)
 VALUES(idv,p_data->>'code',(p_data->>'version')::integer,(p_data->>'taxonomy_id')::uuid,p_data->>'mode',(p_data->>'total_questions')::integer,(p_data->>'duration_minutes')::integer,p_data->'topic_counts',p_data->>'status',p_data->>'policy_kind',p_data->>'official_evidence',uid) RETURNING * INTO b;
 r:=to_jsonb(b);
 END IF;
 IF r->>'status'='active' THEN PERFORM private.a02_validate_blueprint(idv); END IF;
 ELSE RAISE EXCEPTION 'A02_INVALID_REGISTRY_KIND' USING ERRCODE='22023'; END IF;
 RETURN r;
END $$;

CREATE OR REPLACE FUNCTION public.a02_classify(p_version_id uuid,p_expected_revision integer,p_taxonomy_id uuid,p_topic_id uuid,p_node_ids uuid[]) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor('bank_soal.edit'); v public.question_versions%ROWTYPE; q public.questions%ROWTYPE; t public.a02_taxonomy_versions%ROWTYPE; snap jsonb; rev integer;
BEGIN
 SELECT q0.* INTO q FROM public.questions q0 JOIN public.question_versions v0 ON v0.question_id=q0.id WHERE v0.id=p_version_id FOR UPDATE OF q0;
 SELECT * INTO v FROM public.question_versions WHERE id=p_version_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'A02_VERSION_NOT_FOUND'; END IF;
 IF v.version_status NOT IN('DRAFT','NEEDS_REVISION') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions WHERE question_version_id=v.id) OR EXISTS(SELECT 1 FROM public.school_assignment_questions WHERE question_version_id=v.id) THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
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

CREATE OR REPLACE FUNCTION private.a02_metadata_valid(p_version_id uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.question_versions v JOIN public.questions q ON q.id=v.question_id JOIN public.a02_classifications c ON c.version_id=v.id
 JOIN public.a02_taxonomy_versions t ON t.id=c.taxonomy_id JOIN public.a02_sources s ON s.code=t.source_code
 WHERE v.id=p_version_id AND t.status='active' AND s.active AND t.grade=q.grade AND t.subject_name=q.subject_name
 AND q.grade IN(6,9) AND length(btrim(v.question_text))>0 AND length(btrim(v.explanation))>0 AND length(btrim(v.content_hash))>0
 AND length(btrim(q.source_reference))>0 AND q.usage_rights IN('ORISINAL','BERLISENSI','IZIN_TERTULIS','DOMAIN_PUBLIK') AND q.difficulty IN('MUDAH','SEDANG','SULIT')
 AND NOT coalesce((c.snapshot->>'invalidated')::boolean,false)
 AND c.snapshot->>'question_type'=q.question_type AND c.snapshot->>'difficulty'=q.difficulty
 AND c.snapshot->>'source_reference'=q.source_reference AND c.snapshot->>'usage_rights'=q.usage_rights
 AND NOT EXISTS(SELECT 1 FROM unnest(c.node_ids||ARRAY[c.topic_id]) x WHERE NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes n WHERE n.id=x AND n.active AND n.taxonomy_id=t.id))
 AND (v.stimulus_id IS NULL OR EXISTS(SELECT 1 FROM public.question_stimuli st WHERE st.id=v.stimulus_id AND st.stimulus_status='APPROVED' AND length(btrim(st.source_reference))>0 AND st.usage_rights IN('ORISINAL','BERLISENSI','IZIN_TERTULIS','DOMAIN_PUBLIK')))
 AND ((q.question_type IN('PG_TUNGGAL','PGK_MA') AND (SELECT count(*) FROM public.question_options o WHERE o.question_version_id=v.id)>=2
 AND (SELECT count(*) FROM public.question_options o WHERE o.question_version_id=v.id AND o.is_correct)>=1
 AND (q.question_type<>'PG_TUNGGAL' OR (SELECT count(*) FROM public.question_options o WHERE o.question_version_id=v.id AND o.is_correct)=1)
 AND NOT EXISTS(SELECT 1 FROM public.question_options o WHERE o.question_version_id=v.id AND length(btrim(o.option_text))=0))
 OR (q.question_type='PGK_KATEGORI' AND EXISTS(SELECT 1 FROM public.question_category_items ci WHERE ci.question_version_id=v.id)
 AND NOT EXISTS(SELECT 1 FROM public.question_category_items ci WHERE ci.question_version_id=v.id AND (length(btrim(ci.item_text))=0 OR cardinality(regexp_split_to_array(ci.category_label,'\s*/\s*'))<2 OR NOT(ci.correct_category=ANY(regexp_split_to_array(ci.category_label,'\s*/\s*'))))))))
$$;

CREATE OR REPLACE FUNCTION private.a02_eligible(p_taxonomy_id uuid DEFAULT NULL) RETURNS TABLE(question_id uuid,version_id uuid,topic_id uuid,grade integer,subject_name text) LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT q.id,v.id,c.topic_id,q.grade::integer,q.subject_name FROM public.questions q JOIN public.question_versions v ON v.question_id=q.id
 JOIN public.a02_classifications c ON c.version_id=v.id WHERE q.question_status='PUBLISHED' AND v.is_current AND v.version_status='PUBLISHED'
 AND (p_taxonomy_id IS NULL OR c.taxonomy_id=p_taxonomy_id) AND private.a02_metadata_valid(v.id)
 AND EXISTS(SELECT 1 FROM public.question_reviews r WHERE r.question_version_id=v.id AND r.question_id=q.id AND r.review_action='APPROVE' AND r.reviewer_id IS DISTINCT FROM v.created_by
 AND r.reviewed_at>=(SELECT max(e.created_at) FROM public.a02_editorial_events e WHERE e.version_id=v.id AND e.action='submit'))
$$;

CREATE OR REPLACE FUNCTION public.a02_inventory() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM private.a02_actor('bank_soal.view');
 RETURN (SELECT jsonb_agg(jsonb_build_object('grade',g,'subject_name',s,'target',100,'actual',actual,'eligible',eligible,'shortage',greatest(100-eligible,0)) ORDER BY g,s)
 FROM (SELECT g,s,(SELECT count(DISTINCT q.id) FROM public.questions q WHERE q.grade=g AND q.subject_name=s) actual,
 (SELECT count(DISTINCT e.question_id) FROM private.a02_eligible() e WHERE e.grade=g AND e.subject_name=s) eligible
 FROM unnest(ARRAY[6,9]) g CROSS JOIN unnest(ARRAY['Bahasa Indonesia','Matematika']) s) counts);
END $$;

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
 IF v.version_status NOT IN('DRAFT','NEEDS_REVISION') OR NOT private.a02_metadata_valid(v.id) THEN RAISE EXCEPTION 'A02_NOT_SUBMITTABLE'; END IF; ns:='PENDING_REVIEW';
 ELSIF p_action IN('approve','request_revision') THEN
 IF v.version_status<>'PENDING_REVIEW' OR NOT EXISTS(SELECT 1 FROM public.a02_editorial_events WHERE version_id=v.id AND action='submit') THEN RAISE EXCEPTION 'A02_NOT_REVIEWABLE'; END IF;
 IF v.created_by IS NULL OR v.created_by=uid OR EXISTS(SELECT 1 FROM public.a02_editorial_events WHERE version_id=v.id AND action='submit' AND actor_id=uid) THEN RAISE EXCEPTION 'A02_SELF_REVIEW_FORBIDDEN' USING ERRCODE='42501'; END IF;
 IF p_action='approve' AND NOT private.a02_metadata_valid(v.id) THEN RAISE EXCEPTION 'A02_METADATA_INVALID'; END IF;
 ns:=CASE p_action WHEN 'approve' THEN 'APPROVED' ELSE 'NEEDS_REVISION' END;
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

CREATE OR REPLACE FUNCTION public.a02_business_config(p_update jsonb DEFAULT NULL,p_expected_revision integer DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE b public.a02_business_settings%ROWTYPE;
BEGIN
 IF p_update IS NOT NULL THEN
 PERFORM private.a02_super();
 IF jsonb_typeof(p_update)<>'object' OR EXISTS(SELECT 1 FROM jsonb_object_keys(p_update) k WHERE k NOT IN('manager_whatsapp','individual_price_label','school_price_label','individual_template','school_template','legacy_start_enforcement')) THEN RAISE EXCEPTION 'A02_INVALID_SETTINGS' USING ERRCODE='22023'; END IF;
 SELECT * INTO b FROM public.a02_business_settings FOR UPDATE;
 IF b.revision IS DISTINCT FROM p_expected_revision THEN RAISE EXCEPTION 'A02_STALE_REVISION' USING ERRCODE='40001'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_each(p_update) e WHERE e.key NOT IN('legacy_start_enforcement') AND (jsonb_typeof(e.value)<>'string' OR length(btrim(e.value#>>'{}')) NOT BETWEEN 1 AND 2000)) OR (p_update ? 'legacy_start_enforcement' AND jsonb_typeof(p_update->'legacy_start_enforcement')<>'boolean') THEN RAISE EXCEPTION 'A02_INVALID_SETTINGS' USING ERRCODE='22023'; END IF;
 UPDATE public.a02_business_settings SET manager_whatsapp=CASE WHEN p_update ? 'manager_whatsapp' THEN private.a02_whatsapp(p_update->>'manager_whatsapp') ELSE manager_whatsapp END,
 individual_price_label=coalesce(p_update->>'individual_price_label',individual_price_label),school_price_label=coalesce(p_update->>'school_price_label',school_price_label),
 individual_template=coalesce(p_update->>'individual_template',individual_template),school_template=coalesce(p_update->>'school_template',school_template),
 legacy_start_enforcement=coalesce((p_update->>'legacy_start_enforcement')::boolean,legacy_start_enforcement),revision=revision+1;
 END IF;
 SELECT * INTO b FROM public.a02_business_settings;
 RETURN jsonb_build_object('manager_whatsapp',b.manager_whatsapp,'individual_price_label',b.individual_price_label,'school_price_label',b.school_price_label,'individual_template',b.individual_template,'school_template',b.school_template,'legacy_start_enforcement',b.legacy_start_enforcement,'revision',b.revision);
END $$;

CREATE OR REPLACE FUNCTION public.a02_subscription_set(p_user_id uuid,p_school_id uuid,p_status text,p_expires_at timestamptz,p_expected_revision integer,p_reason text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_super(); s public.a02_subscriptions%ROWTYPE; old jsonb;
BEGIN
 IF (p_user_id IS NULL)=(p_school_id IS NULL) OR p_status IS NULL OR p_status NOT IN('none','pending','active','inactive') OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 2000 OR (p_expires_at IS NOT NULL AND p_expires_at<=clock_timestamp() AND p_status='active') THEN RAISE EXCEPTION 'A02_INVALID_SUBSCRIPTION' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('a02:subscription:'||coalesce(p_user_id,p_school_id)::text,0));
 SELECT * INTO s FROM public.a02_subscriptions WHERE user_id=p_user_id OR school_id=p_school_id FOR UPDATE;
 IF coalesce(s.revision,0) IS DISTINCT FROM p_expected_revision THEN RAISE EXCEPTION 'A02_STALE_REVISION' USING ERRCODE='40001'; END IF;
 old:=CASE WHEN s.id IS NOT NULL THEN to_jsonb(s) END;
 IF s.id IS NULL THEN
 INSERT INTO public.a02_subscriptions(user_id,school_id,status,expires_at,updated_by) VALUES(p_user_id,p_school_id,p_status,p_expires_at,uid) RETURNING * INTO s;
 ELSE UPDATE public.a02_subscriptions SET status=p_status,expires_at=p_expires_at,revision=revision+1,updated_by=uid,updated_at=clock_timestamp() WHERE id=s.id RETURNING * INTO s; END IF;
 INSERT INTO public.a02_subscription_audit(subscription_id,actor_id,old_data,new_data,reason) VALUES(s.id,uid,old,to_jsonb(s),p_reason);
 RETURN to_jsonb(s);
END $$;

CREATE OR REPLACE FUNCTION private.a02_subscribed(p_user_id uuid,p_school_id uuid DEFAULT NULL) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.a02_subscriptions s WHERE s.status='active' AND (s.expires_at IS NULL OR s.expires_at>statement_timestamp()) AND
 ((p_school_id IS NULL AND s.user_id=p_user_id) OR (s.school_id IS NOT NULL AND (p_school_id IS NULL OR s.school_id=p_school_id) AND EXISTS(
 SELECT 1 FROM public.school_memberships m JOIN public.schools sc ON sc.id=m.school_id WHERE m.user_id=p_user_id AND m.school_id=s.school_id AND m.status='active' AND m.role='student' AND sc.status='active'))))
$$;

CREATE OR REPLACE FUNCTION public.a02_subscription_context() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

CREATE OR REPLACE FUNCTION public.a02_subscription_request(p_school_id uuid DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor(); rid uuid;
BEGIN
 IF p_school_id IS NOT NULL THEN PERFORM private.require_school_staff(p_school_id); END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('a02:request:'||coalesce(p_school_id,uid)::text,0));
 SELECT id INTO rid FROM public.a02_subscription_requests WHERE status='pending' AND ((p_school_id IS NULL AND school_id IS NULL AND user_id=uid) OR school_id=p_school_id);
 IF rid IS NOT NULL THEN RETURN rid; END IF;
 IF (SELECT count(*) FROM public.a02_subscription_requests WHERE user_id=uid AND created_at>clock_timestamp()-interval '1 day')>=5 THEN RAISE EXCEPTION 'A02_REQUEST_RATE_LIMIT'; END IF;
 INSERT INTO public.a02_subscription_requests(user_id,school_id) VALUES(uid,p_school_id) RETURNING id INTO rid;
 RETURN rid;
END $$;

-- No-op sengaja mempertahankan pemanggil internal sekolah; bukan blokir sekolah.
CREATE OR REPLACE FUNCTION private.a02_entitle(p_attempt_id uuid,p_mode text,p_school_id uuid DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RETURN;
END $$;

CREATE OR REPLACE FUNCTION private.a02_validate_blueprint(p_id uuid) RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE b public.a02_blueprints%ROWTYPE; x jsonb; total integer:=0; ids uuid[]:='{}'; tid uuid; cnt integer;
BEGIN
 SELECT * INTO b FROM public.a02_blueprints WHERE id=p_id;
 IF NOT FOUND OR b.total_questions IS NULL OR b.duration_minutes IS NULL OR jsonb_typeof(b.topic_counts)<>'array' OR jsonb_array_length(b.topic_counts)=0 THEN RAISE EXCEPTION 'A02_INVALID_BLUEPRINT'; END IF;
 -- Framework 047 does not establish official standalone counts/durations. No activation until separately verified policy is implemented.
 IF b.policy_kind='official' THEN RAISE EXCEPTION 'A02_OFFICIAL_POLICY_PENDING_VALIDATION' USING ERRCODE='0A000'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_versions WHERE id=b.taxonomy_id AND status='active') THEN RAISE EXCEPTION 'A02_TAXONOMY_INACTIVE'; END IF;
 FOR x IN SELECT value FROM jsonb_array_elements(b.topic_counts) LOOP
 IF jsonb_typeof(x)<>'object' OR x->>'count' IS NULL OR x->>'count' !~ '^[1-9][0-9]{0,2}$' OR x->>'topic_id' IS NULL OR EXISTS(SELECT 1 FROM jsonb_object_keys(x) k WHERE k NOT IN('topic_id','count')) THEN RAISE EXCEPTION 'A02_INVALID_TOPIC_COUNT'; END IF;
 tid:=(x->>'topic_id')::uuid; cnt:=(x->>'count')::integer;
 IF tid=ANY(ids) OR NOT EXISTS(SELECT 1 FROM public.a02_taxonomy_nodes WHERE id=tid AND taxonomy_id=b.taxonomy_id AND dimension='topic' AND active) THEN RAISE EXCEPTION 'A02_INVALID_BLUEPRINT_TOPIC'; END IF;
 ids:=array_append(ids,tid); total:=total+cnt;
 END LOOP;
 IF total<>b.total_questions THEN RAISE EXCEPTION 'A02_BLUEPRINT_TOTAL_MISMATCH'; END IF;
END $$;

CREATE OR REPLACE FUNCTION public.a02_catalog() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM private.a02_actor();
 RETURN jsonb_build_object('sources',coalesce((SELECT jsonb_agg(to_jsonb(s)) FROM public.a02_sources s WHERE active),'[]'::jsonb),
 'taxonomies',coalesce((SELECT jsonb_agg(to_jsonb(t)) FROM public.a02_taxonomy_versions t WHERE status='active'),'[]'::jsonb),
 'nodes',coalesce((SELECT jsonb_agg(to_jsonb(n)) FROM public.a02_taxonomy_nodes n JOIN public.a02_taxonomy_versions t ON t.id=n.taxonomy_id WHERE n.active AND t.status='active'),'[]'::jsonb),
 'blueprints',coalesce((SELECT jsonb_agg(to_jsonb(b)-'created_by') FROM public.a02_blueprints b WHERE status='active'),'[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION public.a02_start(p_blueprint_id uuid,p_adaptive boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

CREATE OR REPLACE FUNCTION public.get_student_exam_history(p_limit integer DEFAULT 50,p_before timestamptz DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor();
BEGIN
 RETURN (SELECT coalesce(jsonb_agg(x.data ORDER BY x.created_at DESC,x.id DESC),'[]'::jsonb) FROM (
 SELECT a.id,a.created_at,jsonb_build_object('attempt_id',a.id,'subject',a.subject_name,'grade',a.grade,'education_level',a.education_level,
 'status',a.attempt_status,'total_questions',a.total_questions,'correct_answers',a.correct_answers,
 'incorrect_or_unanswered',CASE WHEN a.attempt_status='SUBMITTED' THEN greatest(a.total_questions-coalesce(a.correct_answers,0),0) END,
 'score',a.score,'started_at',a.started_at,'submitted_at',a.submitted_at,'created_at',a.created_at,
 'mode',coalesce(c.mode,'legacy'),'config_snapshot',c.config_snapshot) data
 FROM public.exam_attempts a LEFT JOIN public.a02_attempt_context c ON c.attempt_id=a.id WHERE a.user_id=uid
 AND (p_before IS NULL OR a.created_at<p_before) ORDER BY a.created_at DESC,a.id DESC LIMIT least(greatest(coalesce(p_limit,50),1),100)) x);
END $$;

-- New strict import is additive. Existing TQBS/AI APIs are unchanged and never become eligible implicitly.
CREATE OR REPLACE FUNCTION public.a02_import(p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_super(); result jsonb; rowv record; qid uuid; vid uuid; cls jsonb; saved jsonb:='[]';
BEGIN
 IF p_payload IS NULL OR jsonb_typeof(p_payload)<>'object' OR jsonb_typeof(p_payload->'questions') IS DISTINCT FROM 'array'
 OR jsonb_array_length(p_payload->'questions') NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'A02_INVALID_IMPORT' USING ERRCODE='22023'; END IF;
 -- Legacy persistence is transactional; all rows are rolled back if any classification is invalid.
 result:=public.save_ai_question_draft_batch(p_payload);
 FOR rowv IN SELECT value,ordinality FROM jsonb_array_elements(p_payload->'questions') WITH ORDINALITY LOOP
 SELECT imported_record_id INTO qid FROM public.question_import_rows WHERE batch_id=(result->>'batch_id')::uuid AND source_row_number=rowv.ordinality;
 IF qid IS NULL THEN RAISE EXCEPTION 'A02_IMPORT_ROW_NOT_PERSISTED'; END IF;
 SELECT id INTO STRICT vid FROM public.question_versions WHERE question_id=qid AND version_number=1;
 UPDATE public.question_versions SET version_status='DRAFT',is_current=false WHERE id=vid;
 IF rowv.value->>'difficulty' IS NULL THEN RAISE EXCEPTION 'A02_IMPORT_DIFFICULTY_REQUIRED' USING ERRCODE='22023'; END IF;
 UPDATE public.questions SET difficulty=rowv.value->>'difficulty' WHERE id=qid;
 cls:=rowv.value->'classification';
 IF jsonb_typeof(cls) IS DISTINCT FROM 'object' OR jsonb_typeof(cls->'node_ids') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'A02_IMPORT_CLASSIFICATION_REQUIRED' USING ERRCODE='22023'; END IF;
 PERFORM public.a02_classify(vid,0,(cls->>'taxonomy_id')::uuid,(cls->>'topic_id')::uuid,ARRAY(SELECT value::uuid FROM jsonb_array_elements_text(cls->'node_ids')));
 saved:=saved||jsonb_build_array(jsonb_build_object('row',rowv.ordinality,'question_id',qid,'version_id',vid,'classification_revision',1,'status','DRAFT'));
 END LOOP;
 RETURN result||jsonb_build_object('rows',saved,'publication_status','DRAFT');
END $$;

CREATE OR REPLACE FUNCTION public.a02_evaluation(p_school_id uuid,p_grade integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

-- Immutable historical payloads: status/current flag transitions alone remain legal.
CREATE OR REPLACE FUNCTION private.a02_freeze() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE vid uuid; frozen boolean;
BEGIN
 IF TG_TABLE_NAME IN('a02_attempt_context','a02_attempt_metadata','a02_editorial_events','a02_subscription_audit') THEN RAISE EXCEPTION 'A02_AUDIT_IMMUTABLE'; END IF;
 IF TG_TABLE_NAME='question_versions' THEN
 vid:=OLD.id;
 frozen:=OLD.version_status NOT IN('DRAFT','NEEDS_REVISION') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions WHERE question_version_id=vid) OR EXISTS(SELECT 1 FROM public.school_assignment_questions WHERE question_version_id=vid);
 IF TG_OP='DELETE' AND frozen THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 IF TG_OP='UPDATE' AND frozen AND (to_jsonb(NEW)-ARRAY['version_status','is_current']) IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['version_status','is_current']) THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 IF TG_OP='UPDATE' AND OLD.version_status IN('PUBLISHED','SUPERSEDED') AND NEW.version_status NOT IN('PUBLISHED','SUPERSEDED') THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 ELSE
 IF TG_TABLE_NAME='a02_classifications' THEN
 IF TG_OP='INSERT' THEN vid:=NEW.version_id; ELSE vid:=OLD.version_id; END IF;
 ELSIF TG_OP='INSERT' THEN vid:=NEW.question_version_id; ELSE vid:=OLD.question_version_id; END IF;
 -- Legacy import/revision writes options after creating PENDING_REVIEW versions.
 -- Preserve those APIs, but never allow additions to approved/published/used payloads.
 SELECT CASE WHEN TG_OP='INSERT' AND TG_TABLE_NAME<>'a02_classifications' THEN version_status IN('APPROVED','PUBLISHED','SUPERSEDED') ELSE version_status NOT IN('DRAFT','NEEDS_REVISION') END
 INTO frozen FROM public.question_versions WHERE id=vid;
 IF frozen OR EXISTS(SELECT 1 FROM public.exam_attempt_questions WHERE question_version_id=vid) OR EXISTS(SELECT 1 FROM public.school_assignment_questions WHERE question_version_id=vid) THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;

CREATE OR REPLACE FUNCTION private.a02_freeze_shared() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE frozen boolean;
BEGIN
 IF TG_TABLE_NAME='questions' THEN
  IF current_setting('app.allow_import_update', true)='1' AND TG_OP='UPDATE' THEN
   RETURN NEW;
  END IF;
  SELECT EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=OLD.id AND
  (v.version_status NOT IN('DRAFT','NEEDS_REVISION') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions aq WHERE aq.question_version_id=v.id) OR EXISTS(SELECT 1 FROM public.school_assignment_questions sq WHERE sq.question_version_id=v.id))) INTO frozen;
  IF frozen AND (TG_OP='DELETE' OR (to_jsonb(NEW)-ARRAY['question_status','updated_at']) IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['question_status','updated_at'])) THEN RAISE EXCEPTION 'A02_SHARED_METADATA_FROZEN'; END IF;
 ELSE
  IF current_setting('app.allow_stimulus_edit', true)='1' AND TG_OP='UPDATE' THEN
   RETURN NEW;
  END IF;
  SELECT EXISTS(SELECT 1 FROM public.question_versions v WHERE v.stimulus_id=OLD.id AND
  (v.version_status NOT IN('DRAFT','NEEDS_REVISION') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions aq WHERE aq.question_version_id=v.id) OR EXISTS(SELECT 1 FROM public.school_assignment_questions sq WHERE sq.question_version_id=v.id))) INTO frozen;
  IF frozen THEN RAISE EXCEPTION 'A02_STIMULUS_FROZEN'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;

-- Additive revision path creates a real editable draft instead of stranding legacy PENDING_REVIEW.
CREATE OR REPLACE FUNCTION public.a02_revision(p_question_id uuid,p_expected_version_id uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE result jsonb; latest uuid;
BEGIN
 PERFORM private.a02_actor('bank_soal.edit');
 PERFORM 1 FROM public.questions WHERE id=p_question_id FOR UPDATE;
 SELECT id INTO latest FROM public.question_versions WHERE question_id=p_question_id ORDER BY version_number DESC LIMIT 1;
 IF latest IS DISTINCT FROM p_expected_version_id OR latest IS NULL THEN RAISE EXCEPTION 'A02_STALE_VERSION' USING ERRCODE='40001'; END IF;
 result:=public.save_question_revision(p_question_id,p_payload);
 UPDATE public.question_versions SET version_status='DRAFT' WHERE id=(result->>'version_id')::uuid;
 RETURN result||jsonb_build_object('version_status','DRAFT','classification_revision',0);
END $$;

CREATE OR REPLACE FUNCTION public.a02_stimulus_review(p_version_id uuid,p_expected_status text,p_note text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor('bank_soal.review'); st public.question_stimuli%ROWTYPE; v public.question_versions%ROWTYPE;
BEGIN
 PERFORM 1 FROM public.questions q JOIN public.question_versions qv ON qv.question_id=q.id WHERE qv.id=p_version_id FOR UPDATE OF q;
 SELECT * INTO v FROM public.question_versions WHERE id=p_version_id FOR UPDATE;
 IF NOT FOUND OR v.version_status NOT IN('DRAFT','NEEDS_REVISION') THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
 SELECT * INTO st FROM public.question_stimuli WHERE id=v.stimulus_id FOR UPDATE;
 IF NOT FOUND OR st.stimulus_status IS DISTINCT FROM p_expected_status THEN RAISE EXCEPTION 'A02_STALE_STIMULUS' USING ERRCODE='40001'; END IF;
 IF st.created_by IS NULL OR st.created_by=uid OR p_note IS NULL OR length(btrim(p_note)) NOT BETWEEN 3 AND 4000 OR length(btrim(st.source_reference))=0 OR st.usage_rights NOT IN('ORISINAL','BERLISENSI','IZIN_TERTULIS','DOMAIN_PUBLIK') THEN RAISE EXCEPTION 'A02_INVALID_STIMULUS_REVIEW' USING ERRCODE='42501'; END IF;
 UPDATE public.question_stimuli SET stimulus_status='APPROVED' WHERE id=st.id;
 INSERT INTO public.question_reviews(question_id,question_version_id,reviewer_id,review_action,review_notes) VALUES(v.question_id,v.id,uid,'COMMENT','Stimulus approved: '||p_note);
 RETURN jsonb_build_object('stimulus_id',st.id,'status','APPROVED');
END $$;

CREATE OR REPLACE FUNCTION public.a02_question_metadata(p_version_id uuid,p_expected_revision integer,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE v public.question_versions%ROWTYPE; rev integer; result jsonb;
BEGIN
 PERFORM private.a02_actor('bank_soal.edit');
 PERFORM 1 FROM public.questions q JOIN public.question_versions qv ON qv.question_id=q.id WHERE qv.id=p_version_id FOR UPDATE OF q;
 SELECT * INTO v FROM public.question_versions WHERE id=p_version_id FOR UPDATE;
 IF NOT FOUND OR v.version_status NOT IN('DRAFT','NEEDS_REVISION') THEN RAISE EXCEPTION 'A02_VERSION_FROZEN'; END IF;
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

CREATE OR REPLACE FUNCTION public.a02_editorial_context(p_version_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM private.a02_actor('bank_soal.view');
 IF NOT EXISTS(SELECT 1 FROM public.question_versions WHERE id=p_version_id) THEN RAISE EXCEPTION 'A02_VERSION_NOT_FOUND'; END IF;
 RETURN jsonb_build_object('version_id',p_version_id,'classification',(SELECT to_jsonb(c) FROM public.a02_classifications c WHERE version_id=p_version_id),
 'metadata_valid',private.a02_metadata_valid(p_version_id),'eligible',EXISTS(SELECT 1 FROM private.a02_eligible() WHERE version_id=p_version_id),
 'events',coalesce((SELECT jsonb_agg(to_jsonb(e) ORDER BY created_at,id) FROM public.a02_editorial_events e WHERE version_id=p_version_id),'[]'));
END $$;

CREATE OR REPLACE FUNCTION public.a02_registry_workspace() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM private.a02_super();
 RETURN jsonb_build_object('sources',coalesce((SELECT jsonb_agg(to_jsonb(s) ORDER BY code) FROM public.a02_sources s),'[]'),
 'taxonomies',coalesce((SELECT jsonb_agg(to_jsonb(t) ORDER BY code) FROM public.a02_taxonomy_versions t),'[]'),
 'nodes',coalesce((SELECT jsonb_agg(to_jsonb(n) ORDER BY taxonomy_id,dimension,code) FROM public.a02_taxonomy_nodes n),'[]'),
 'blueprints',coalesce((SELECT jsonb_agg(to_jsonb(b) ORDER BY code,version) FROM public.a02_blueprints b),'[]'),
 'subscriptions',coalesce((SELECT jsonb_agg(to_jsonb(s) ORDER BY updated_at DESC) FROM public.a02_subscriptions s),'[]'),
 'subscription_requests',coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY created_at DESC) FROM public.a02_subscription_requests r),'[]'));
END $$;

CREATE OR REPLACE FUNCTION private.learning_subscribed(p_user uuid,p_school uuid DEFAULT NULL) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
 SELECT EXISTS(SELECT 1 FROM public.learning_subscriptions s WHERE s.active AND (s.expires_at IS NULL OR s.expires_at>statement_timestamp())
 AND ((s.user_id=p_user) OR (s.school_id IS NOT NULL AND (p_school IS NULL OR s.school_id=p_school)
 AND EXISTS(SELECT 1 FROM public.schools sc JOIN public.school_memberships m ON m.school_id=sc.id
 WHERE sc.id=s.school_id AND sc.status='active' AND m.user_id=p_user AND m.status='active' AND m.role='student'))))
$$;

CREATE OR REPLACE FUNCTION public.learning_access_context() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=private.school_actor();
BEGIN
  RETURN jsonb_build_object(
    'subscribed',private.learning_subscribed(u),
    'unrestricted',true,
    'individual',(SELECT jsonb_build_object('active',active,'expires_at',expires_at)
      FROM public.learning_subscriptions WHERE user_id=u),
    'packages',coalesce((SELECT jsonb_agg(to_jsonb(x)) FROM (
      SELECT p.id,p.mode,p.grade,p.subjects,p.question_count,p.duration_minutes,p.expires_at,
        n.subject_index-1 AS current_subject_index
      FROM public.learning_packages p CROSS JOIN LATERAL (
        SELECT s.subject_index FROM unnest(p.subjects) WITH ORDINALITY s(subject_name,subject_index)
        LEFT JOIN public.learning_package_attempts pa ON pa.package_id=p.id AND pa.subject_name=s.subject_name
        LEFT JOIN public.exam_attempts a ON a.id=pa.attempt_id
        WHERE a.id IS NULL OR (a.attempt_status='IN_PROGRESS'
          AND a.started_at+a.duration_minutes*interval '1 minute'>statement_timestamp())
        ORDER BY s.subject_index LIMIT 1
      ) n WHERE p.user_id=u AND p.expires_at>statement_timestamp()
      ORDER BY p.created_at DESC LIMIT 20
    ) x),'[]'::jsonb)
  );
END $$;
GRANT EXECUTE ON FUNCTION public.learning_access_context(),public.start_school_assignment(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_student_history("p_limit" integer DEFAULT 10, "p_type" text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_types text[];
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF "p_limit" IS NULL OR "p_limit" < 0 THEN
    RAISE EXCEPTION 'p_limit harus berupa bilangan bulat non-negatif.' USING ERRCODE = '22023';
  END IF;

  SELECT array_agg(upper(token)) INTO v_types
  FROM (
    SELECT regexp_replace(value, '^[[:space:]]+|[[:space:]]+$', '', 'g') AS token
    FROM unnest(string_to_array("p_type", ',')) AS parts(value)
  ) AS tokens
  WHERE token <> '';

  RETURN (
    SELECT COALESCE(jsonb_agg(to_jsonb(h) ORDER BY h.started_at DESC, h.attempt_id DESC), '[]'::jsonb)
    FROM (
      SELECT a.id AS attempt_id, a.started_at, a.attempt_type, a.attempt_status, a.subject_name, a.score, a.gamification_app AS app
      FROM public.exam_attempts AS a
      WHERE a.user_id = v_user_id
        AND a.attempt_status IN ('SUBMITTED', 'EXPIRED')
        AND (v_types IS NULL OR upper(a.attempt_type::text) = ANY(v_types))
      ORDER BY a.started_at DESC, a.id DESC
      LIMIT NULLIF("p_limit", 0)
    ) AS h
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_school_competency()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_school uuid;
  v_account_type text;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT p.account_type, p.school_id INTO v_account_type, v_school
  FROM public.profiles p
  WHERE p.id = v_user;

  IF v_account_type IS DISTINCT FROM 'SCHOOL' THEN
    RAISE EXCEPTION 'Hanya akun sekolah yang dapat mengakses kompetensi sekolah.' USING ERRCODE = '42501';
  END IF;

  IF v_school IS NULL OR NOT EXISTS (SELECT 1 FROM public.schools s WHERE s.id = v_school) THEN
    RAISE EXCEPTION 'Profil akun harus terhubung dengan sekolah yang valid.' USING ERRCODE = '42501';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'subject_code', sc.subject_code,
      'subject_label', sc.subject_label,
      'theme', sc.theme,
      'topic', sc.topic,
      'no_of_students', sc.no_of_students,
      'no_of_valid_scores', sc.no_of_valid_scores,
      'average_score', sc.average_score,
      'competency_level', sc.competency_level
    ) ORDER BY sc.subject_label, sc.theme, sc.topic)
    FROM (
      SELECT
        coalesce(by_code.subject_code, by_name.subject_code, c.subject_name) AS subject_code,
        coalesce(
          by_code.name,
          by_name.name,
          (SELECT s.name FROM public.subjects s WHERE s.subject_code = c.subject_name),
          c.subject_name
        ) AS subject_label,
        c.theme,
        c.topic,
        c.no_of_students,
        c.no_of_valid_scores,
        c.average_score,
        c.competency_level
      FROM public.school_competency c
      LEFT JOIN LATERAL (
        SELECT s.subject_code, s.name FROM public.subjects s WHERE s.subject_code = c.subject_name LIMIT 1
      ) by_code ON true
      LEFT JOIN LATERAL (
        SELECT s.subject_code, s.name FROM public.subjects s WHERE s.name = c.subject_name LIMIT 1
      ) by_name ON true
      WHERE c.school_id = v_school
    ) sc
  ), '[]'::jsonb);
END;
$$;
COMMENT ON FUNCTION public.get_school_competency() IS
  'Ringkasan kompetensi sekolah pemanggil dari public.school_competency.';
REVOKE ALL ON FUNCTION public.get_school_competency() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_school_competency() TO authenticated;

-- =====================================================
-- 1. DAFTAR SISWA KELOLAAN LENGKAP
-- =====================================================

CREATE OR REPLACE FUNCTION public.get_school_students_detail(p_school_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_user;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat melihat daftar siswa.' USING ERRCODE = '42501';
  END IF;

  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;
  IF v_target IS NULL THEN
    RETURN '[]'::jsonb;
  END IF;

  -- Email yang ditampilkan selalu email login (auth.users.email);
  -- kolom profiles.email sudah dihapus dari skema.
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
             'user_id', s.id,
             'nisn', nullif(btrim(coalesce(s.nisn, '')), ''),
             'full_name', s.full_name,
             'email', nullif(btrim(coalesce(u.email, '')), ''),
             'wa_number', s.wa_number,
             'education_level', lower(btrim(coalesce(s.education_level, ''))),
             'profile_completed', s.profile_completed) ORDER BY s.full_name, s.id)
    FROM public.profiles s
    LEFT JOIN auth.users u ON u.id = s.id
    WHERE s.school_id = v_target
      AND upper(btrim(coalesce(s.account_type, ''))) = 'STUDENT'
      AND s.is_managed IS TRUE
  ), '[]'::jsonb);
END;
$$;

-- =====================================================
-- 2. BUAT AKUN SISWA BARU
-- =====================================================

CREATE OR REPLACE FUNCTION public.create_school_student(
  p_nisn text,
  p_email text,
  p_full_name text,
  p_wa_number text DEFAULT NULL,
  p_password text DEFAULT NULL,
  p_school_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
  v_level text;
  v_nisn text := btrim(coalesce(p_nisn, ''));
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_name text := btrim(coalesce(p_full_name, ''));
  v_wa text := nullif(regexp_replace(coalesce(p_wa_number, ''), '[^0-9+]', '', 'g'), '');
  v_id uuid := gen_random_uuid();
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat menambah siswa.' USING ERRCODE = '42501';
  END IF;

  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;
  IF v_target IS NULL OR NOT EXISTS (SELECT 1 FROM public.schools s WHERE s.id = v_target) THEN
    RAISE EXCEPTION 'Sekolah tujuan tidak valid.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(btrim(coalesce(el.education_level_id, ''))) INTO v_level
  FROM public.schools s
  LEFT JOIN public.school_types el ON el.id = s.school_type_id
  WHERE s.id = v_target;

  -- Validasi field wajib dan format.
  IF v_nisn = '' OR v_nisn !~ '^[0-9]{10}$' THEN
    RAISE EXCEPTION 'NISN wajib diisi dan tepat 10 digit angka.' USING ERRCODE = '22023';
  END IF;
  IF v_email = '' OR char_length(v_email) > 50
     OR v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Email wajib diisi dengan format yang valid.' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_name) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Nama lengkap wajib diisi, 2-160 karakter.' USING ERRCODE = '22023';
  END IF;
  IF p_password IS NULL OR char_length(p_password) < 8 THEN
    RAISE EXCEPTION 'Password minimal 8 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_wa IS NOT NULL THEN
    IF v_wa LIKE '00%' THEN
      v_wa := '+' || substring(v_wa FROM 3);
    ELSIF v_wa LIKE '0%' THEN
      v_wa := '+62' || substring(v_wa FROM 2);
    END IF;
    IF v_wa !~ '^\+62[1-9][0-9]{6,13}$' OR char_length(v_wa) > 20 THEN
      RAISE EXCEPTION 'Nomor WhatsApp tidak valid. Contoh: 081234567890.' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF EXISTS (SELECT 1 FROM auth.users u WHERE lower(u.email) = v_email) THEN
    RAISE EXCEPTION 'Email sudah digunakan.' USING ERRCODE = '23505';
  END IF;
  IF EXISTS (SELECT 1 FROM public.profiles p WHERE p.nisn = v_nisn) THEN
    RAISE EXCEPTION 'NISN sudah digunakan akun lain.' USING ERRCODE = '23505';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, is_sso_user
  )
  VALUES (
    v_id, 'authenticated', 'authenticated', v_email,
    crypt(p_password, gen_salt('bf')), now(),
    jsonb_build_object('provider', 'email', 'providers', ARRAY['email']),
    jsonb_build_object('full_name', v_name, 'registration_method', 'school'),
    now(), now(), '', '', false
  );

  -- Trigger handle_new_user mungkin sudah membuat baris profil; pastikan nilainya.
  -- Email tidak disimpan di profiles; cukup email login pada auth.users.
  INSERT INTO public.profiles (
    id, full_name, nisn, wa_number, account_type, is_managed,
    school_id, education_level, education_level_locked_at, profile_completed, updated_at
  )
  VALUES (
    v_id, v_name, v_nisn, v_wa, 'STUDENT', true,
    v_target, NULLIF(v_level, ''), CASE WHEN NULLIF(v_level, '') IS NULL THEN NULL ELSE now() END,
    false, now()
  )
  ON CONFLICT (id) DO UPDATE
  SET full_name = EXCLUDED.full_name,
      nisn = EXCLUDED.nisn,
      wa_number = EXCLUDED.wa_number,
      account_type = 'STUDENT',
      is_managed = true,
      school_id = EXCLUDED.school_id,
      education_level = COALESCE(public.profiles.education_level, EXCLUDED.education_level),
      updated_at = now();

  RETURN jsonb_build_object(
    'user_id', v_id,
    'nisn', v_nisn,
    'full_name', v_name,
    'email', v_email,
    'wa_number', v_wa,
    'school_id', v_target,
    'education_level', NULLIF(v_level, '')
  );
END;
$$;

-- =====================================================
-- 3. PERBARUI DATA SISWA (NISN dan EMAIL TIDAK BERUBAH)
-- =====================================================

CREATE OR REPLACE FUNCTION public.update_school_student(
  p_user_id uuid,
  p_full_name text,
  p_wa_number text DEFAULT NULL,
  p_school_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
  v_name text := btrim(coalesce(p_full_name, ''));
  v_wa text := nullif(regexp_replace(coalesce(p_wa_number, ''), '[^0-9+]', '', 'g'), '');
  v_email text;
  v_student public.profiles%ROWTYPE;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Siswa wajib dipilih.' USING ERRCODE = '22023';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat mengubah data siswa.' USING ERRCODE = '42501';
  END IF;

  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'Sekolah tujuan tidak valid.' USING ERRCODE = '42501';
  END IF;

  IF char_length(v_name) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Nama lengkap wajib diisi, 2-160 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_wa IS NOT NULL THEN
    IF v_wa LIKE '00%' THEN
      v_wa := '+' || substring(v_wa FROM 3);
    ELSIF v_wa LIKE '0%' THEN
      v_wa := '+62' || substring(v_wa FROM 2);
    END IF;
    IF v_wa !~ '^\+62[1-9][0-9]{6,13}$' OR char_length(v_wa) > 20 THEN
      RAISE EXCEPTION 'Nomor WhatsApp tidak valid. Contoh: 081234567890.' USING ERRCODE = '22023';
    END IF;
  END IF;

  SELECT * INTO v_student
  FROM public.profiles
  WHERE id = p_user_id
    AND school_id = v_target
    AND upper(btrim(coalesce(account_type, ''))) = 'STUDENT'
    AND is_managed IS TRUE
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Siswa tidak ditemukan pada sekolah ini.' USING ERRCODE = '42501';
  END IF;

  UPDATE public.profiles
  SET full_name = v_name,
      wa_number = v_wa,
      updated_at = now()
  WHERE id = p_user_id;

  SELECT * INTO v_student FROM public.profiles WHERE id = p_user_id;

  -- Email dikembalikan dari akun login, bukan dari profiles.
  SELECT nullif(btrim(coalesce(u.email, '')), '') INTO v_email
  FROM auth.users u
  WHERE u.id = p_user_id;

  RETURN jsonb_build_object(
    'user_id', v_student.id,
    'nisn', nullif(btrim(coalesce(v_student.nisn, '')), ''),
    'full_name', v_student.full_name,
    'email', v_email,
    'wa_number', v_student.wa_number,
    'education_level', lower(btrim(coalesce(v_student.education_level, '')))
  );
END;
$$;

-- =====================================================
-- 4. RESET PASSWORD SISWA
-- =====================================================

CREATE OR REPLACE FUNCTION public.reset_school_student_password(
  p_user_id uuid,
  p_password text,
  p_school_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
  v_email text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Siswa wajib dipilih.' USING ERRCODE = '22023';
  END IF;
  IF p_password IS NULL OR char_length(p_password) < 8 THEN
    RAISE EXCEPTION 'Password minimal 8 karakter.' USING ERRCODE = '22023';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat mengatur ulang password siswa.' USING ERRCODE = '42501';
  END IF;

  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'Sekolah tujuan tidak valid.' USING ERRCODE = '42501';
  END IF;

  -- Kunci perubahan pada siswa kelolaan sekolah aktif milik pemanggil.
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = p_user_id
      AND p.school_id = v_target
      AND upper(btrim(coalesce(p.account_type, ''))) = 'STUDENT'
      AND p.is_managed IS TRUE
  ) THEN
    RAISE EXCEPTION 'Siswa tidak ditemukan pada sekolah ini.' USING ERRCODE = '42501';
  END IF;

  SELECT nullif(btrim(coalesce(u.email, '')), '') INTO v_email
  FROM auth.users u
  WHERE u.id = p_user_id;

  UPDATE auth.users
  SET encrypted_password = crypt(p_password, gen_salt('bf')),
      updated_at = now()
  WHERE id = p_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Akun login siswa tidak ditemukan.' USING ERRCODE = '22023';
  END IF;

  RETURN jsonb_build_object('user_id', p_user_id, 'email', v_email, 'password_reset', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.update_student_profile(
  p_full_name text DEFAULT NULL,
  p_nickname text DEFAULT NULL,
  p_avatar_url text DEFAULT NULL,
  p_education_level text DEFAULT NULL,
  p_nisn text DEFAULT NULL,
  p_wa_number text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_full_name text := btrim(coalesce(p_full_name, ''));
  v_nickname text := nullif(btrim(coalesce(p_nickname, '')), '');
  v_avatar_url text := nullif(btrim(coalesce(p_avatar_url, '')), '');
  v_level text := lower(nullif(btrim(coalesce(p_education_level, '')), ''));
  v_nisn text := nullif(btrim(coalesce(p_nisn, '')), '');
  v_email text;
  v_wa text := nullif(regexp_replace(coalesce(p_wa_number, ''), '[^0-9+]', '', 'g'), '');
  v_completed boolean;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profil akun tidak ditemukan.' USING ERRCODE = '42501';
  END IF;

  -- Hanya siswa mandiri (bukan siswa kelolaan sekolah) yang dapat membuka halaman ini.
  IF lower(btrim(coalesce(v_profile.account_type, ''))) <> 'student'
     OR COALESCE(v_profile.is_managed, false) IS TRUE THEN
    RAISE EXCEPTION 'Hanya akun siswa mandiri yang dapat memperbarui profil ini.' USING ERRCODE = '42501';
  END IF;

  IF char_length(v_full_name) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Nama lengkap harus 2-160 karakter.' USING ERRCODE = '22023';
  END IF;

  IF v_nickname IS NOT NULL AND char_length(v_nickname) > 50 THEN
    RAISE EXCEPTION 'Nama panggilan maksimal 50 karakter.' USING ERRCODE = '22023';
  END IF;

  IF v_avatar_url IS NOT NULL
     AND (char_length(v_avatar_url) > 2048
          OR (v_avatar_url !~* '^https://' AND v_avatar_url !~* '^http://')) THEN
    RAISE EXCEPTION 'URL avatar tidak valid.' USING ERRCODE = '22023';
  END IF;

  IF v_level IS NOT NULL AND v_level NOT IN ('sd', 'smp', 'sma') THEN
    RAISE EXCEPTION 'Jenjang pendidikan harus sd, smp, atau sma.' USING ERRCODE = '22023';
  END IF;

  IF v_nisn IS NOT NULL AND v_nisn !~ '^[0-9]{10}$' THEN
    RAISE EXCEPTION 'NISN harus tepat 10 digit angka.' USING ERRCODE = '22023';
  END IF;

  IF v_wa IS NOT NULL THEN
    IF v_wa LIKE '00%' THEN
      v_wa := '+' || substring(v_wa FROM 3);
    ELSIF v_wa LIKE '0%' THEN
      v_wa := '+62' || substring(v_wa FROM 2);
    END IF;
    IF v_wa !~ '^\+62[1-9][0-9]{6,13}$' OR char_length(v_wa) > 20 THEN
      RAISE EXCEPTION 'Nomor WhatsApp tidak valid. Contoh: 081234567890.' USING ERRCODE = '22023';
    END IF;
  END IF;

  UPDATE public.profiles
  SET full_name = v_full_name,
      nickname = v_nickname,
      avatar_url = v_avatar_url,
      education_level = v_level,
      nisn = v_nisn,
      wa_number = v_wa,
      updated_at = now()
  WHERE id = v_user;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user;

  -- Email diambil dari akun login; tidak lagi disimpan di profiles.
  SELECT nullif(btrim(coalesce(u.email, '')), '') INTO v_email
  FROM auth.users u
  WHERE u.id = v_user;

  -- Kelengkapan profil: nama, email login, nomor WhatsApp, dan jenjang pendidikan.
  v_completed := char_length(btrim(coalesce(v_profile.full_name, ''))) > 0
    AND v_email IS NOT NULL
    AND nullif(btrim(coalesce(v_profile.wa_number, '')), '') IS NOT NULL
    AND lower(btrim(coalesce(v_profile.education_level, ''))) IN ('sd', 'smp', 'sma');

  IF v_profile.profile_completed IS DISTINCT FROM v_completed THEN
    UPDATE public.profiles
    SET profile_completed = v_completed,
        profile_completed_at = CASE WHEN v_completed THEN now() ELSE profile_completed_at END
    WHERE id = v_user;
  END IF;

  RETURN jsonb_build_object(
    'user_id', v_user,
    'full_name', v_profile.full_name,
    'nickname', v_profile.nickname,
    'avatar_url', v_profile.avatar_url,
    'education_level', v_profile.education_level,
    'nisn', nullif(btrim(coalesce(v_profile.nisn, '')), ''),
    'email', v_email,
    'wa_number', v_profile.wa_number,
    'profile_completed', v_completed
  );
END;
$$;

-- =====================================================
-- 1. BACA DATA SEKOLAH + OPERATOR + KANDIDAT
-- =====================================================

CREATE OR REPLACE FUNCTION public.get_school_profile(p_school_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
  v_types jsonb;
  v_school jsonb;
  v_operators jsonb := '[]'::jsonb;
  v_candidates jsonb := '[]'::jsonb;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_user;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat mengakses data sekolah.' USING ERRCODE = '42501';
  END IF;

  -- Tipe sekolah diurutkan menurut grade jenjang pendidikannya, lalu namanya.
  -- school_types.education_level_id berisi kode teks ('sd'/'smp'/'sma') yang sama
  -- dengan education_levels.id, jadi join memakai perbandingan teks dinormalisasi.
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name,
             'education_level_id', t.education_level_id, 'grade', t.grade)
           ORDER BY t.grade NULLS LAST, t.name), '[]'::jsonb)
    INTO v_types
  FROM (
    SELECT st.id, st.name, st.education_level_id, el.grade
    FROM public.school_types st
    LEFT JOIN public.education_levels el
      ON lower(btrim(el.id)) = lower(btrim(coalesce(st.education_level_id, '')))
  ) t;

  -- Admin boleh menyebut sekolah mana pun; akun sekolah terkunci pada school_id-nya.
  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;

  IF v_target IS NOT NULL THEN
    SELECT jsonb_build_object(
      'id', s.id,
      'name', s.name,
      'npsn', s.npsn,
      'school_type_id', s.school_type_id,
      'address', s.address,
      'city', s.city,
      'province', s.province,
      'status', s.status,
      'education_level', lower(btrim(coalesce(st.education_level_id, '')))
    ) INTO v_school
    FROM public.schools s
    LEFT JOIN public.school_types st ON st.id = s.school_type_id
    WHERE s.id = v_target;

    IF v_school IS NULL THEN
      RAISE EXCEPTION 'Sekolah tidak ditemukan.' USING ERRCODE = '22023';
    END IF;

    -- Operator = akun SCHOOL yang tertaut pada sekolah ini (siswa dikelola tidak ikut).
    -- Email diambil dari akun login (auth.users.email).
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
             'user_id', p.id, 'full_name', p.full_name,
             'email', nullif(btrim(coalesce(u.email, '')), ''),
             'account_type', p.account_type) ORDER BY p.full_name, p.id), '[]'::jsonb)
      INTO v_operators
    FROM public.profiles p
    LEFT JOIN auth.users u ON u.id = p.id
    WHERE p.school_id = v_target
      AND upper(btrim(coalesce(p.account_type, ''))) = 'SCHOOL';
  END IF;

  -- Calon operator: akun sekolah yang belum terhubung ke sekolah mana pun.
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'user_id', p.id, 'full_name', p.full_name,
           'email', nullif(btrim(coalesce(u.email, '')), '')) ORDER BY p.full_name, p.id), '[]'::jsonb)
    INTO v_candidates
  FROM public.profiles p
  LEFT JOIN auth.users u ON u.id = p.id
  WHERE upper(btrim(coalesce(p.account_type, ''))) = 'SCHOOL'
    AND p.school_id IS NULL;

  RETURN jsonb_build_object(
    'role', v_role,
    'school_id', v_target,
    'school', v_school,
    'school_types', v_types,
    'operators', v_operators,
    'candidates', v_candidates
  );
END;
$$;

-- =====================================================
-- 2. PERBARUI DATA SEKOLAH
-- =====================================================

CREATE OR REPLACE FUNCTION public.update_school_profile(
  p_school_id uuid DEFAULT NULL,
  p_name text DEFAULT NULL,
  p_npsn text DEFAULT NULL,
  p_school_type_id text DEFAULT NULL,
  p_address text DEFAULT NULL,
  p_city text DEFAULT NULL,
  p_province text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
  v_name text := btrim(coalesce(p_name, ''));
  v_npsn text := nullif(btrim(coalesce(p_npsn, '')), '');
  v_type text := nullif(btrim(coalesce(p_school_type_id, '')), '');
  v_address text := btrim(coalesce(p_address, ''));
  v_city text := btrim(coalesce(p_city, ''));
  v_province text := btrim(coalesce(p_province, ''));
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_user;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat memperbarui data sekolah.' USING ERRCODE = '42501';
  END IF;

  -- Akun sekolah selalu menulis ke sekolahnya sendiri.
  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;

  IF v_target IS NULL THEN
    RAISE EXCEPTION 'Akun belum terhubung ke sekolah mana pun.' USING ERRCODE = '42501';
  END IF;

  IF char_length(v_name) NOT BETWEEN 3 AND 160 THEN
    RAISE EXCEPTION 'Nama sekolah harus 3-160 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_npsn IS NOT NULL AND v_npsn !~ '^[0-9]{8}$' THEN
    RAISE EXCEPTION 'NPSN harus tepat 8 digit angka.' USING ERRCODE = '22023';
  END IF;
  IF v_type IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.school_types st WHERE st.id = v_type) THEN
    RAISE EXCEPTION 'Tipe sekolah tidak dikenali.' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_address) NOT BETWEEN 3 AND 500 THEN
    RAISE EXCEPTION 'Alamat harus 3-500 karakter.' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_city) NOT BETWEEN 2 AND 100 THEN
    RAISE EXCEPTION 'Kota/kabupaten harus 2-100 karakter.' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_province) NOT BETWEEN 2 AND 100 THEN
    RAISE EXCEPTION 'Provinsi harus 2-100 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_npsn IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.schools s WHERE s.npsn = v_npsn AND s.id <> v_target
  ) THEN
    RAISE EXCEPTION 'NPSN sudah digunakan sekolah lain.' USING ERRCODE = '23505';
  END IF;

  PERFORM 1 FROM public.schools s WHERE s.id = v_target FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sekolah tidak ditemukan.' USING ERRCODE = '22023';
  END IF;

  UPDATE public.schools
  SET name = v_name,
      npsn = coalesce(v_npsn, npsn),
      school_type_id = coalesce(v_type, school_type_id),
      address = v_address,
      city = v_city,
      province = v_province,
      updated_at = now()
  WHERE id = v_target;

  RETURN public.get_school_profile(v_target);
END;
$$;

-- =====================================================
-- 3. Tambah / HAPUS OPERATOR SEKOLAH
-- =====================================================

CREATE OR REPLACE FUNCTION public.set_school_operator(
  p_user_id uuid,
  p_assign boolean DEFAULT true,
  p_school_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
  v_level text;
  v_member public.profiles%ROWTYPE;
  v_result jsonb;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Akun target wajib dipilih.' USING ERRCODE = '22023';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_user;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat mengelola operator.' USING ERRCODE = '42501';
  END IF;

  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'Akun belum terhubung ke sekolah mana pun.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(btrim(coalesce(st.education_level_id, ''))) INTO v_level
  FROM public.schools s
  LEFT JOIN public.school_types st ON st.id = s.school_type_id
  WHERE s.id = v_target;

  SELECT * INTO v_member FROM public.profiles WHERE id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Akun target tidak ditemukan.' USING ERRCODE = '22023';
  END IF;
  IF upper(btrim(coalesce(v_member.account_type, ''))) <> 'SCHOOL' THEN
    RAISE EXCEPTION 'Hanya akun sekolah yang dapat menjadi operator.' USING ERRCODE = '42501';
  END IF;

  IF p_assign IS TRUE THEN
    -- Pindah antar sekolah harus dilakukan admin; akun sekolah hanya menambah yang kosong.
    IF v_role = 'SCHOOL' AND v_member.school_id IS NOT NULL AND v_member.school_id <> v_target THEN
      RAISE EXCEPTION 'Akun sudah terhubung ke sekolah lain.' USING ERRCODE = '42501';
    END IF;

    UPDATE public.profiles
    SET school_id = v_target,
        education_level = NULLIF(v_level, ''),
        updated_at = now()
    WHERE id = p_user_id;
  ELSE
    IF v_member.school_id IS DISTINCT FROM v_target THEN
      RAISE EXCEPTION 'Akun bukan operator sekolah ini.' USING ERRCODE = '42501';
    END IF;

    UPDATE public.profiles
    SET school_id = NULL,
        updated_at = now()
    WHERE id = p_user_id;
  END IF;

  SELECT jsonb_build_object(
    'user_id', p.id,
    'school_id', p.school_id,
    'education_level', p.education_level,
    'full_name', p.full_name,
    'email', nullif(btrim(coalesce(u.email, '')), '')
  ) INTO v_result
  FROM public.profiles p
  LEFT JOIN auth.users u ON u.id = p.id
  WHERE p.id = p_user_id;

  RETURN v_result;
END;
$$;

-- =====================================================
-- 4. PERBARUI PROFIL OPERATOR SEKOLAH
-- =====================================================

CREATE OR REPLACE FUNCTION public.update_operator_profile(
  p_full_name text DEFAULT NULL,
  p_nickname text DEFAULT NULL,
  p_avatar_url text DEFAULT NULL,
  p_wa_number text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_full_name text := btrim(coalesce(p_full_name, ''));
  v_nickname text := nullif(btrim(coalesce(p_nickname, '')), '');
  v_avatar_url text := nullif(btrim(coalesce(p_avatar_url, '')), '');
  v_email text;
  v_wa text := nullif(regexp_replace(coalesce(p_wa_number, ''), '[^0-9+]', '', 'g'), '');
  v_completed boolean;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profil akun tidak ditemukan.' USING ERRCODE = '42501';
  END IF;
  IF upper(btrim(coalesce(v_profile.account_type, ''))) NOT IN ('SCHOOL', 'ADMIN') THEN
    RAISE EXCEPTION 'Halaman ini hanya untuk akun sekolah atau admin.' USING ERRCODE = '42501';
  END IF;

  IF char_length(v_full_name) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Nama lengkap harus 2-160 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_nickname IS NOT NULL AND char_length(v_nickname) > 50 THEN
    RAISE EXCEPTION 'Nama panggilan maksimal 50 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_avatar_url IS NOT NULL
     AND (char_length(v_avatar_url) > 2048
          OR (v_avatar_url !~* '^https://' AND v_avatar_url !~* '^http://')) THEN
    RAISE EXCEPTION 'URL avatar tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF v_wa IS NOT NULL THEN
    IF v_wa LIKE '00%' THEN
      v_wa := '+' || substring(v_wa FROM 3);
    ELSIF v_wa LIKE '0%' THEN
      v_wa := '+62' || substring(v_wa FROM 2);
    END IF;
    IF v_wa !~ '^\+62[1-9][0-9]{6,13}$' OR char_length(v_wa) > 20 THEN
      RAISE EXCEPTION 'Nomor WhatsApp tidak valid. Contoh: 081234567890.' USING ERRCODE = '22023';
    END IF;
  END IF;

  -- Email tidak disimpan di profiles; perubahan email login tidak dilakukan dari sini.
  UPDATE public.profiles
  SET full_name = v_full_name,
      nickname = v_nickname,
      avatar_url = v_avatar_url,
      wa_number = v_wa,
      updated_at = now()
  WHERE id = v_user;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user;

  -- Kelengkapan: nama, email login, WhatsApp, dan jenjang (diisi saat sekolah ditautkan).
  SELECT nullif(btrim(coalesce(u.email, '')), '') INTO v_email
  FROM auth.users u
  WHERE u.id = v_user;

  v_completed := char_length(btrim(coalesce(v_profile.full_name, ''))) > 0
    AND v_email IS NOT NULL
    AND nullif(btrim(coalesce(v_profile.wa_number, '')), '') IS NOT NULL
    AND lower(btrim(coalesce(v_profile.education_level, ''))) IN ('sd', 'smp', 'sma');

  IF v_profile.profile_completed IS DISTINCT FROM v_completed THEN
    UPDATE public.profiles
    SET profile_completed = v_completed
    WHERE id = v_user;
  END IF;

  RETURN jsonb_build_object(
    'user_id', v_user,
    'full_name', v_profile.full_name,
    'nickname', v_profile.nickname,
    'avatar_url', v_profile.avatar_url,
    'email', v_email,
    'wa_number', v_profile.wa_number,
    'education_level', v_profile.education_level,
    'account_type', v_profile.account_type,
    'school_id', v_profile.school_id,
    'profile_completed', v_completed
  );
END;
$$;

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

CREATE OR REPLACE FUNCTION private.exam_answer_is_correct(
  p_question_version_id uuid,
  p_question_type text,
  p_answer_payload jsonb
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, private, pg_temp
AS $function$
  SELECT COALESCE(private.exam_answer_payload_is_valid(
    p_question_version_id, p_question_type, p_answer_payload
  ), false) AND CASE p_question_type
    WHEN 'PG_TUNGGAL' THEN
      EXISTS (SELECT 1 FROM public.question_options o
              WHERE o.question_version_id = p_question_version_id AND o.is_correct = true)
      AND COALESCE((
        SELECT array_agg(o.option_code ORDER BY o.option_code)
        FROM public.question_options o
        WHERE o.question_version_id = p_question_version_id
          AND o.is_correct = true
      ), ARRAY[]::text[])
      = COALESCE((
        SELECT array_agg(x.code ORDER BY x.code)
        FROM jsonb_array_elements_text(COALESCE(p_answer_payload->'option_codes','[]'::jsonb)) AS x(code)
      ), ARRAY[]::text[])
    WHEN 'PGK_MA' THEN
      EXISTS (SELECT 1 FROM public.question_options o
              WHERE o.question_version_id = p_question_version_id AND o.is_correct = true)
      AND COALESCE((
        SELECT array_agg(o.option_code ORDER BY o.option_code)
        FROM public.question_options o
        WHERE o.question_version_id = p_question_version_id
          AND o.is_correct = true
      ), ARRAY[]::text[])
      = COALESCE((
        SELECT array_agg(x.code ORDER BY x.code)
        FROM jsonb_array_elements_text(COALESCE(p_answer_payload->'option_codes','[]'::jsonb)) AS x(code)
      ), ARRAY[]::text[])
    WHEN 'PGK_KATEGORI' THEN
      EXISTS (SELECT 1 FROM public.question_category_items ci
              WHERE ci.question_version_id = p_question_version_id)
      AND NOT EXISTS (
        SELECT 1
        FROM public.question_category_items ci
        WHERE ci.question_version_id = p_question_version_id
          AND (p_answer_payload->'category_answers'->>ci.item_number::text)
              IS DISTINCT FROM ci.correct_category
      )
    ELSE false
  END;
$function$;

-- Memvalidasi payload terhadap snapshot question_version yang tersimpan pada
-- attempt. Fungsi berada di schema private dan hanya dipanggil oleh RPC.
CREATE OR REPLACE FUNCTION private.exam_answer_payload_is_valid(
  p_question_version_id uuid,
  p_question_type text,
  p_answer_payload jsonb
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, private, pg_temp
AS $function$
DECLARE
  v_option_codes jsonb := COALESCE(p_answer_payload->'option_codes', '[]'::jsonb);
  v_category_answers jsonb := COALESCE(p_answer_payload->'category_answers', '{}'::jsonb);
  v_item record;
BEGIN
  IF p_answer_payload IS NULL OR jsonb_typeof(p_answer_payload) <> 'object'
     OR jsonb_typeof(v_option_codes) <> 'array'
     OR jsonb_typeof(v_category_answers) <> 'object' THEN
    RETURN false;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(v_option_codes) AS item(value)
    WHERE jsonb_typeof(item.value) <> 'string'
       OR btrim(item.value #>> '{}') = ''
  ) THEN
    RETURN false;
  END IF;

  IF (
    SELECT COUNT(*) FROM jsonb_array_elements_text(v_option_codes)
  ) <> (
    SELECT COUNT(DISTINCT value)
    FROM jsonb_array_elements_text(v_option_codes) AS x(value)
  ) THEN
    RETURN false;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements_text(v_option_codes) AS x(code)
    WHERE NOT EXISTS (
      SELECT 1
      FROM public.question_options o
      WHERE o.question_version_id = p_question_version_id
        AND o.option_code = x.code
    )
  ) THEN
    RETURN false;
  END IF;

  IF p_question_type IN ('PG_TUNGGAL', 'PGK_MA')
     AND v_category_answers <> '{}'::jsonb THEN
    RETURN false;
  END IF;

  IF p_question_type = 'PG_TUNGGAL'
     AND jsonb_array_length(v_option_codes) <> 1 THEN
    RETURN false;
  END IF;

  IF p_question_type = 'PGK_KATEGORI'
     AND jsonb_array_length(v_option_codes) <> 0 THEN
    RETURN false;
  END IF;

  IF p_question_type = 'PGK_KATEGORI' THEN
    -- Jawaban parsial sah untuk autosave; kelengkapan diperiksa saat scoring.
    IF EXISTS (
      SELECT 1 FROM jsonb_each(v_category_answers) AS item(key, value)
      WHERE jsonb_typeof(item.value) <> 'string'
    ) THEN
      RETURN false;
    END IF;

    FOR v_item IN
      SELECT key AS item_number, value AS category
      FROM jsonb_each_text(v_category_answers)
    LOOP
      IF btrim(v_item.item_number) = '' OR btrim(v_item.category) = ''
         OR NOT EXISTS (
           SELECT 1
           FROM public.question_category_items ci
           WHERE ci.question_version_id = p_question_version_id
             AND ci.item_number::text = v_item.item_number
             AND EXISTS (
               SELECT 1
               FROM unnest(regexp_split_to_array(ci.category_label, '\s*/\s*')) AS allowed(category)
               WHERE upper(btrim(allowed.category)) = upper(btrim(v_item.category))
             )
         ) THEN
        RETURN false;
      END IF;
    END LOOP;
  END IF;

  RETURN p_question_type IN ('PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI');
END;
$function$;

-- Private transactional gate also blocks writes through unrelated legacy RPCs/RLS.
CREATE OR REPLACE FUNCTION private.bossfight_guard_exam() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE aid uuid; allowed boolean;
BEGIN
 IF TG_TABLE_NAME='exam_attempts' THEN
  aid:=OLD.id;
 ELSE
  aid:=CASE WHEN TG_OP='DELETE' THEN OLD.attempt_id ELSE NEW.attempt_id END;
  IF TG_OP='UPDATE' AND NEW.attempt_id IS DISTINCT FROM OLD.attempt_id AND EXISTS(SELECT 1 FROM private.bossfight_sessions WHERE attempt_id=OLD.attempt_id) THEN
   RAISE EXCEPTION 'BossFight records are immutable' USING ERRCODE='42501';
  END IF;
 END IF;
 SELECT writing_results INTO allowed FROM private.bossfight_sessions WHERE attempt_id=aid FOR UPDATE;
 IF FOUND AND NOT allowed THEN RAISE EXCEPTION 'Use BossFight endpoint' USING ERRCODE='42501'; END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.bossfight_guard_exam() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.bossfight_settings(p_patch jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=auth.uid(); k text; val text; d jsonb:='{"SHOW_TIPS":"1","SUBJECT":"Matematika","DIFFICULTY":"MUDAH","IS_PVP":"0","FIGHT_MODE":"Maksimal jumlah soal","MAX_QUESTIONS":"5","P1_NAME":"","P2_NAME":"Player2"}';
BEGIN
 IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_patch) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid settings' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('bossfight:settings:'||u::text,0));
 FOR k IN SELECT jsonb_object_keys(p_patch) LOOP
  IF NOT(d ? k) OR jsonb_typeof(p_patch->k)<>'string' THEN RAISE EXCEPTION 'Invalid setting' USING ERRCODE='22023'; END IF;
 END LOOP;
 FOR k,val IN SELECT key,value FROM jsonb_each_text(d) LOOP
  SELECT value INTO val FROM public.user_settings WHERE user_id=u AND "group"='BOSSFIGHT' AND name=k ORDER BY id LIMIT 1;
  val:=coalesce(p_patch->>k,val,d->>k);
  IF k='DIFFICULTY' THEN val:=upper(btrim(val)); END IF;
  IF length(val)>255 OR (btrim(val)='' AND k<>'P1_NAME') OR (k IN('SHOW_TIPS','IS_PVP') AND val NOT IN('0','1'))
   OR (k='DIFFICULTY' AND val NOT IN('MUDAH','SEDANG','SULIT'))
   OR (k='MAX_QUESTIONS' AND (val !~ '^[0-9]{1,3}$'))
   OR (k='FIGHT_MODE' AND val NOT IN('Maksimal jumlah soal','Fight to Death')) THEN
   RAISE EXCEPTION 'Invalid setting value' USING ERRCODE='22023'; END IF;
  IF k='MAX_QUESTIONS' AND val::integer NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid question limit' USING ERRCODE='22023'; END IF;
  UPDATE public.user_settings SET value=val WHERE user_id=u AND "group"='BOSSFIGHT' AND name=k;
  IF NOT FOUND THEN INSERT INTO public.user_settings(user_id,"group",name,value) VALUES(u,'BOSSFIGHT',k,val); END IF;
  d:=jsonb_set(d,ARRAY[k],to_jsonb(val));
 END LOOP;
 RETURN d;
END $$;

-- Adapt answer_keys from get_gamification_questions so BossFight UI receives {options, categories}
-- while retaining {option_codes, category_answers} for common snapshot grading.
CREATE OR REPLACE FUNCTION private.bossfight_format_pool(p_questions jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
  SELECT coalesce(jsonb_agg(
    jsonb_set(
      q,
      ARRAY['answer_keys'],
      coalesce(q->'answer_keys','{}'::jsonb) || jsonb_build_object(
        'options', coalesce(q->'answer_keys'->'option_codes','[]'::jsonb),
        'categories', coalesce(q->'answer_keys'->'category_answers','{}'::jsonb)
      )
    )
    ORDER BY ord
  ), '[]'::jsonb)
  FROM jsonb_array_elements(coalesce(p_questions,'[]'::jsonb)) WITH ORDINALITY AS e(q, ord);
$$;

-- View sesi: seluruh pool outstanding (termasuk answer_keys untuk umpan balik instan di
-- klien) + ringkasan records yang sudah diakui server untuk rekonsiliasi draft lokal.
CREATE OR REPLACE FUNCTION private.bossfight_view(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s private.bossfight_sessions%ROWTYPE; n integer; q jsonb; done jsonb;
BEGIN
 SELECT * INTO STRICT s FROM private.bossfight_sessions WHERE attempt_id=p_id AND user_id=auth.uid();
 n:=jsonb_array_length(s.records);
 SELECT coalesce(jsonb_agg(value||jsonb_build_object('order',ordinality,'player',CASE WHEN s.settings->>'IS_PVP'='1' THEN (ordinality-1)%2+1 ELSE 1 END) ORDER BY ordinality),'[]'::jsonb) INTO q
 FROM jsonb_array_elements(s.pool) WITH ORDINALITY WHERE NOT s.terminal AND ordinality>n;
 SELECT coalesce(jsonb_agg(jsonb_build_object(
     'question_id', r->'input'->>'question_id',
     'correct', r->'correct',
     'is_timeout', coalesce((r->'input'->>'is_timeout')::boolean, false),
     'heal', coalesce((r->'input'->>'heal')::boolean, false),
     'order', ord) ORDER BY ord), '[]'::jsonb) INTO done
 FROM jsonb_array_elements(s.records) WITH ORDINALITY x(r, ord);
 RETURN jsonb_build_object('attempt_id',p_id,'settings',s.settings,'hp',s.hp,'combo',s.combo,'healed',s.healed,'used',n,'correct',s.correct,'terminal',s.terminal,'questions',q,'answered',done,'result',s.result,
   'player_name',(SELECT coalesce(nullif(btrim(nickname),''),nullif(btrim(full_name),''),'Player 1') FROM public.profiles WHERE id=auth.uid()));
END $$;

CREATE OR REPLACE FUNCTION public.bossfight(p_action text,p_payload jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 u uuid:=auth.uid(); cfg jsonb; lvl text; subj text; sc text; aid uuid; pool jsonb;
 s private.bossfight_sessions%ROWTYPE; r jsonb; q jsonb; n integer; pos integer; actor integer; opponent integer;
 ok boolean; timeout boolean; heal boolean; payload jsonb; victory boolean; winner integer; xp integer; nick text;
 batch_limit integer; extra jsonb; v_answers jsonb; v_submit jsonb; previous_pos integer:=-1;
BEGIN
 IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>262144 THEN RAISE EXCEPTION 'Invalid payload' USING ERRCODE='22023'; END IF;
 IF p_action IN('bootstrap','settings') THEN
  cfg:=private.bossfight_settings(CASE WHEN p_action='settings' THEN coalesce(p_payload->'settings','{}') ELSE '{}' END);
  RETURN jsonb_build_object('settings',cfg,'player_name',(SELECT coalesce(nullif(btrim(nickname),''),nullif(btrim(full_name),''),'Player 1') FROM public.profiles WHERE id=u),
   'subjects',coalesce((
    SELECT jsonb_agg(jsonb_build_object('name',sub.name,'subject_code',sub.subject_code) ORDER BY sub.name,sub.subject_code)
    FROM public.subjects sub
    WHERE (lower(btrim(coalesce(to_jsonb(sub)->>'education_level_id','')))=(SELECT lower(btrim(p.education_level)) FROM public.profiles p WHERE p.id=u)
           OR sub.subject_code ILIKE '%-'||(SELECT lower(btrim(p.education_level)) FROM public.profiles p WHERE p.id=u))
      AND coalesce((to_jsonb(sub)->>'is_active')::boolean,true)
   ),'[]'::jsonb),
   'tip',CASE WHEN cfg->>'SHOW_TIPS'='1' THEN
   (SELECT jsonb_build_object('id',id,'message',message) FROM public.gamification_tips WHERE application='BOSSFIGHT' AND is_active ORDER BY random() LIMIT 1) ELSE NULL END);
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('bossfight:session:'||u::text,0));
 IF p_action='start' THEN
  SELECT bs.attempt_id INTO aid FROM private.bossfight_sessions bs WHERE bs.user_id=u AND bs.result IS NULL;
  IF FOUND THEN
   IF EXISTS (SELECT 1 FROM public.exam_attempts ea WHERE ea.id=aid AND ea.user_id=u AND ea.attempt_status='IN_PROGRESS') THEN
    RETURN private.bossfight_view(aid);
   END IF;
   UPDATE private.bossfight_sessions
   SET terminal=true,
       result=jsonb_build_object('victory',false,'winner',2,'xp',0,'correct',correct,'used',jsonb_array_length(records),'hp',hp,'stale',true)
   WHERE attempt_id=aid AND user_id=u AND result IS NULL;
  END IF;
  cfg:=private.bossfight_settings();
  SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
  IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') THEN RAISE EXCEPTION 'Education unavailable' USING ERRCODE='42501'; END IF;
  SELECT sub.subject_code,sub.name INTO sc,subj FROM public.subjects sub WHERE sub.name=cfg->>'SUBJECT' AND (lower(btrim(coalesce(to_jsonb(sub)->>'education_level_id','')))=lvl OR right(lower(sub.subject_code),length(lvl)+1)='-'||lvl) AND coalesce((to_jsonb(sub)->>'is_active')::boolean,true) ORDER BY sub.subject_code LIMIT 1;
  IF sc IS NULL THEN RAISE EXCEPTION 'Subject unavailable' USING ERRCODE='22023'; END IF;
  SELECT death_initial INTO batch_limit FROM private.bossfight_config WHERE singleton;
  IF cfg->>'FIGHT_MODE'='Maksimal jumlah soal' THEN
    batch_limit:=(cfg->>'MAX_QUESTIONS')::integer * CASE WHEN cfg->>'IS_PVP'='1' THEN 2 ELSE 1 END;
  END IF;
  INSERT INTO public.exam_attempts(user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,gamification_app,started_at,deadline_at)
   VALUES(u,upper(lvl),CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END,subj,60,0,'GAMIFICATION','BOSSFIGHT',clock_timestamp(),NULL) RETURNING id INTO aid;
  pool:=private.bossfight_format_pool((public.get_gamification_questions(aid,batch_limit,NULL,NULL,cfg->>'DIFFICULTY',false))->'questions');
  -- PvP terbatas wajib mendapat kuota penuh agar kedua pemain punya giliran sama.
  IF cfg->>'FIGHT_MODE'='Maksimal jumlah soal' AND cfg->>'IS_PVP'='1' AND jsonb_array_length(pool)<batch_limit THEN
    RAISE EXCEPTION 'Not enough published questions for PvP' USING ERRCODE='P0001'; END IF;
  INSERT INTO private.bossfight_sessions(attempt_id,user_id,settings,pool) VALUES(aid,u,cfg,pool);
  RETURN private.bossfight_view(aid);
 END IF;
 IF p_action NOT IN('batch','finish','refill') THEN RAISE EXCEPTION 'Invalid action' USING ERRCODE='22023'; END IF;
 aid:=(p_payload->>'attempt_id')::uuid;
 SELECT * INTO s FROM private.bossfight_sessions WHERE attempt_id=aid AND user_id=u FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Session unavailable' USING ERRCODE='42501'; END IF;
 IF s.result IS NOT NULL THEN RETURN private.bossfight_view(aid); END IF;
 -- REFILL (kontrak jawaban lokal): tambah batch soal unik TANPA menyentuh progres.
 -- Tidak ada penilaian, tidak ada damage, tidak ada penulisan tabel hasil. Karena
 -- klien mode lokal tidak pernah mengirim records per jawaban, server tidak dapat
 -- mengetahui posisi klien; refill diizinkan selama sesi belum terminal, dengan cap
 -- pool 200 soal agar spam tidak dapat menyedot seluruh bank soal.
 IF p_action='refill' THEN
  IF s.terminal OR s.settings->>'FIGHT_MODE' <> 'Fight to Death' THEN RETURN private.bossfight_view(aid); END IF;
  IF jsonb_array_length(s.pool) >= 200 THEN RAISE EXCEPTION 'Question pool limit reached' USING ERRCODE='22023'; END IF;
  SELECT death_additional INTO batch_limit FROM private.bossfight_config WHERE singleton;
  BEGIN
   extra:=private.bossfight_format_pool((public.get_gamification_questions(aid,batch_limit,NULL,NULL,s.settings->>'DIFFICULTY',true))->'questions');
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
   extra:='[]'::jsonb;
  END;
  s.pool:=s.pool||extra;
  s.terminal:=jsonb_array_length(extra)=0;
  UPDATE private.bossfight_sessions SET pool=s.pool,terminal=s.terminal WHERE attempt_id=aid;
  RETURN private.bossfight_view(aid);
 END IF;
 IF jsonb_typeof(coalesce(p_payload->'records','[]'))<>'array' OR jsonb_array_length(coalesce(p_payload->'records','[]'))>100 THEN RAISE EXCEPTION 'At most 100 ordered records required' USING ERRCODE='22023'; END IF;
 FOR r IN SELECT value FROM jsonb_array_elements(coalesce(p_payload->'records','[]')) LOOP
  n:=jsonb_array_length(s.records);
  SELECT ordinality::integer-1 INTO pos FROM jsonb_array_elements(s.pool) WITH ORDINALITY x(value,ordinality) WHERE value->>'id'=r->>'question_id';
  IF pos IS NULL OR pos>n THEN RAISE EXCEPTION 'Question order conflict'; END IF;
  IF pos<=previous_pos THEN RAISE EXCEPTION 'Question order conflict'; END IF;
  previous_pos:=pos;
  IF pos<n THEN
   IF s.records->pos->'input' IS DISTINCT FROM r THEN RAISE EXCEPTION 'Answer already locked'; END IF;
   CONTINUE;
  END IF;
  IF s.terminal THEN RAISE EXCEPTION 'Session terminal'; END IF;
  q:=s.pool->n; payload:=r->'answer_payload';
  IF jsonb_typeof(r->'is_timeout') IS DISTINCT FROM 'boolean' OR jsonb_typeof(r->'heal') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'Boolean flags required' USING ERRCODE='22023'; END IF;
  timeout:=(r->>'is_timeout')::boolean; heal:=(r->>'heal')::boolean;
  IF timeout THEN
   IF payload IS DISTINCT FROM '{}'::jsonb THEN RAISE EXCEPTION 'Timeout payload must be empty' USING ERRCODE='22023'; END IF;
  ELSIF NOT private.gamification_payload_is_valid_frozen(q,payload) THEN RAISE EXCEPTION 'Invalid answer' USING ERRCODE='22023'; END IF;
  -- Otoritas server: kebenaran dihitung ulang dari kunci beku, BUKAN dari klaim klien.
  ok:=NOT timeout AND private.gamification_grade_frozen(q,payload);
  actor:=CASE WHEN s.settings->>'IS_PVP'='1' THEN n%2+1 ELSE 1 END; opponent:=3-actor;
  IF heal THEN
   IF s.healed[actor] THEN RAISE EXCEPTION 'Heal already used'; END IF;
   s.healed[actor]:=true; s.hp[actor]:=least(100,s.hp[actor]+20);
  END IF;
  IF ok THEN
   s.correct:=s.correct+1; s.combo[actor]:=s.combo[actor]+1;
   s.hp[opponent]:=greatest(0,s.hp[opponent]-CASE WHEN s.combo[actor]>=3 THEN 30 ELSE 20 END);
  ELSE s.combo[actor]:=0; s.hp[actor]:=greatest(0,s.hp[actor]-20); END IF;
  s.records:=s.records||jsonb_build_array(jsonb_build_object('input',r,'correct',ok,'answered_at',clock_timestamp()));
  s.terminal:=s.hp[1]=0 OR s.hp[2]=0 OR (s.settings->>'FIGHT_MODE'='Maksimal jumlah soal' AND n+1=jsonb_array_length(s.pool));
 END LOOP;
 IF NOT s.terminal AND jsonb_array_length(s.records)=jsonb_array_length(s.pool) THEN
  SELECT death_additional INTO batch_limit FROM private.bossfight_config WHERE singleton;
  BEGIN
   extra:=private.bossfight_format_pool((public.get_gamification_questions(aid,batch_limit,NULL,NULL,s.settings->>'DIFFICULTY',true))->'questions');
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
   extra:='[]'::jsonb;
  END;
  s.pool:=s.pool||extra;
  s.terminal:=jsonb_array_length(extra)=0;
 END IF;
 UPDATE private.bossfight_sessions SET pool=s.pool,records=s.records,hp=s.hp,combo=s.combo,healed=s.healed,correct=s.correct,terminal=s.terminal WHERE attempt_id=aid;
 IF p_action='finish' THEN
  IF NOT s.terminal THEN RAISE EXCEPTION 'Session not terminal'; END IF;
  n:=jsonb_array_length(s.records);
  IF s.settings->>'IS_PVP'='1' THEN winner:=CASE WHEN s.hp[1]>s.hp[2] THEN 1 WHEN s.hp[2]>s.hp[1] THEN 2 ELSE 0 END;
  ELSE winner:=CASE WHEN s.hp[1]>0 AND (s.hp[2]=0 OR (s.settings->>'FIGHT_MODE'='Maksimal jumlah soal' AND s.correct*2>n)) THEN 1 ELSE 2 END; END IF;
  victory:=winner=1; xp:=CASE WHEN victory THEN 1 ELSE 0 END;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'question_id', rec->'input'->>'question_id',
    'answer_payload', rec->'input'->'answer_payload',
    'is_timeout', coalesce((rec->'input'->>'is_timeout')::boolean, false)
  ) ORDER BY ord), '[]'::jsonb)
  INTO v_answers
  FROM jsonb_array_elements(s.records) WITH ORDINALITY AS x(rec, ord);
  UPDATE private.bossfight_sessions SET writing_results=true WHERE attempt_id=aid;
  v_submit:=public.submit_gamification_attempt(aid,v_answers);
  IF victory THEN
   UPDATE public.profiles SET xp_score=xp_score+xp WHERE id=u RETURNING coalesce(to_jsonb(profiles)->>'nickname',to_jsonb(profiles)->>'full_name','Player 1') INTO nick;
   INSERT INTO public.gamification_log(user_id,activity,xp_score) VALUES(u,nick||' bertarung melawan Boss '||CASE WHEN s.settings->>'IS_PVP'='1' THEN s.settings->>'P2_NAME' ELSE s.settings->>'SUBJECT' END||' dan menang',xp);
  END IF;
  UPDATE private.bossfight_sessions SET writing_results=false,result=jsonb_build_object('victory',victory,'winner',winner,'xp',xp,'correct',(v_submit->>'correct_answers')::integer,'used',(v_submit->>'total_questions')::integer,'hp',s.hp) WHERE attempt_id=aid;
 END IF;
 RETURN private.bossfight_view(aid);
END $$;

CREATE OR REPLACE FUNCTION private.virtualpet_status(p_hunger integer,p_hydration integer,p_happiness integer)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
  SELECT CASE WHEN least(p_hunger,p_hydration)<=0 THEN 'fainted'
    WHEN least(p_hunger,p_hydration)<=15 THEN 'sick'
    WHEN least(p_hunger,p_hydration)<40 THEN 'hungry_thirsty'
    WHEN least(p_hunger,p_hydration)>=70 AND p_happiness>=70 THEN 'happy'
    ELSE 'normal' END;
$$;

-- Caller holds virtualpet:user advisory lock BEFORE any pet/session row lock.
CREATE OR REPLACE FUNCTION private.virtualpet_apply_decay(p_pet_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE p public.virtual_pets%ROWTYPE; c private.virtualpet_config%ROWTYPE;
  d private.virtualpet_decay%ROWTYPE; t timestamp:=clock_timestamp() AT TIME ZONE 'UTC';
  m bigint; h numeric; w numeric;
BEGIN
  SELECT * INTO STRICT p FROM public.virtual_pets WHERE id=p_pet_id AND user_id=auth.uid() AND is_active FOR UPDATE;
  SELECT * INTO STRICT c FROM private.virtualpet_config WHERE singleton;
  INSERT INTO private.virtualpet_decay(pet_id) VALUES(p.id) ON CONFLICT DO NOTHING;
  SELECT * INTO STRICT d FROM private.virtualpet_decay WHERE pet_id=p.id FOR UPDATE;
  m:=greatest(0,floor(extract(epoch FROM (t-coalesce(p.last_updated_at,t)))/60))::bigint;
  h:=m*c.hunger_per_hour/60+d.hunger_carry;
  w:=m*c.hydration_per_hour/60+d.hydration_carry;
  p.hunger:=greatest(0,least(100,p.hunger)-least(100,floor(h))::integer);
  p.hydration:=greatest(0,least(100,p.hydration)-least(100,floor(w))::integer);
  UPDATE public.virtual_pets SET hunger=p.hunger,hydration=p.hydration,
    happiness=greatest(0,least(100,p.happiness)),
    level=greatest(0,p.xp_score/10),
    status=private.virtualpet_status(p.hunger,p.hydration,greatest(0,least(100,p.happiness))),
    last_updated_at=CASE WHEN p.last_updated_at IS NULL OR p.last_updated_at>t THEN t
      ELSE p.last_updated_at + m*interval '1 minute' END WHERE id=p.id;
  UPDATE private.virtualpet_decay SET hunger_carry=h-floor(h),hydration_carry=w-floor(w) WHERE pet_id=p.id;
END $$;

CREATE OR REPLACE FUNCTION private.virtualpet_settings(p_patch jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE val text;
BEGIN
  IF jsonb_typeof(p_patch) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid settings' USING ERRCODE='22023'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_patch) k WHERE k<>'SHOW_TIPS') THEN
    RAISE EXCEPTION 'Only SHOW_TIPS is supported' USING ERRCODE='22023'; END IF;
  IF p_patch ? 'SHOW_TIPS' THEN
    IF jsonb_typeof(p_patch->'SHOW_TIPS') IS DISTINCT FROM 'string' OR p_patch->>'SHOW_TIPS' NOT IN('0','1') THEN
      RAISE EXCEPTION 'SHOW_TIPS must be string 0 or 1' USING ERRCODE='22023'; END IF;
  END IF;
  INSERT INTO public.user_settings(user_id,"group",name,value)
    VALUES(auth.uid(),'VIRTUALPET','SHOW_TIPS','1') ON CONFLICT DO NOTHING;
  IF p_patch ? 'SHOW_TIPS' THEN
    UPDATE public.user_settings SET value=p_patch->>'SHOW_TIPS'
      WHERE user_id=auth.uid() AND "group"='VIRTUALPET' AND name='SHOW_TIPS';
  END IF;
  SELECT value INTO STRICT val FROM public.user_settings
    WHERE user_id=auth.uid() AND "group"='VIRTUALPET' AND name='SHOW_TIPS';
  IF val NOT IN('0','1') THEN RAISE EXCEPTION 'Invalid persisted SHOW_TIPS; operator repair required' USING ERRCODE='P0001'; END IF;
  RETURN jsonb_build_object('SHOW_TIPS',val);
END $$;

-- Strict complete-answer snapshot validator/grader shared with MapAdventure per-question checks.
CREATE OR REPLACE FUNCTION private.virtualpet_grade(p_question jsonb,p_answer jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE codes jsonb; cats jsonb; item jsonb; k text; val text; correct boolean:=true;
BEGIN
  IF jsonb_typeof(p_answer) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Answer must be an object' USING ERRCODE='22023'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_answer) x WHERE x NOT IN('option_codes','category_answers')) THEN
    RAISE EXCEPTION 'Unknown answer field' USING ERRCODE='22023'; END IF;
  codes:=coalesce(p_answer->'option_codes','[]'); cats:=coalesce(p_answer->'category_answers','{}');
  IF jsonb_typeof(codes)<>'array' OR jsonb_typeof(cats)<>'object' THEN RAISE EXCEPTION 'Invalid answer structure' USING ERRCODE='22023'; END IF;
  IF p_question->>'type' IN('PG_TUNGGAL','PGK_MA') THEN
    IF cats<>'{}' OR (p_question->>'type'='PG_TUNGGAL' AND jsonb_array_length(codes)<>1)
      OR EXISTS(SELECT 1 FROM jsonb_array_elements(codes) x WHERE jsonb_typeof(x)<>'string')
      OR (SELECT count(*) FROM jsonb_array_elements(codes))<>(SELECT count(DISTINCT x) FROM jsonb_array_elements(codes) x)
      OR EXISTS(SELECT 1 FROM jsonb_array_elements_text(codes) x WHERE NOT EXISTS(
        SELECT 1 FROM jsonb_array_elements(p_question->'options') o WHERE o->>'option_code'=x)) THEN
      RAISE EXCEPTION 'Invalid option selection' USING ERRCODE='22023'; END IF;
    RETURN (SELECT coalesce(jsonb_agg(x ORDER BY x),'[]') FROM jsonb_array_elements_text(codes) x)
      = (SELECT coalesce(jsonb_agg(x ORDER BY x),'[]') FROM jsonb_array_elements_text(p_question->'answer_keys'->'option_codes') x);
  ELSIF p_question->>'type'='PGK_KATEGORI' THEN
    IF codes<>'[]' OR (SELECT count(*) FROM jsonb_object_keys(cats))<>jsonb_array_length(p_question->'category_items') THEN
      RAISE EXCEPTION 'Every category item must be answered exactly once' USING ERRCODE='22023'; END IF;
    FOR k,val IN SELECT key,value FROM jsonb_each_text(cats) LOOP
      IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_question->'category_items') c WHERE c->>'item_number'=k) THEN
        RAISE EXCEPTION 'Unknown category item' USING ERRCODE='22023'; END IF;
    END LOOP;
    FOR item IN SELECT value FROM jsonb_array_elements(p_question->'category_items') LOOP
      k:=item->>'item_number'; val:=cats->>k;
      IF jsonb_typeof(cats->k) IS DISTINCT FROM 'string' OR NOT EXISTS(
        SELECT 1 FROM regexp_split_to_table(item->>'category_label','\s*/\s*') allowed
        WHERE upper(btrim(allowed))=upper(btrim(val))) THEN
        RAISE EXCEPTION 'Invalid category selection' USING ERRCODE='22023'; END IF;
      correct:=correct AND upper(btrim(val))=upper(btrim(p_question->'answer_keys'->'category_answers'->>k));
    END LOOP;
    RETURN correct;
  END IF;
  RAISE EXCEPTION 'Unsupported question type' USING ERRCODE='22023';
END $$;

-- Both old and new membership are protected. No GUC supplied by a client is trusted.
-- Only the private session write window can authorize writes, including initial INSERT and common submit RPC.
CREATE OR REPLACE FUNCTION private.virtualpet_guard_exam() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE ids uuid[]:='{}'; aid uuid; tagged boolean:=false; s private.virtualpet_sessions%ROWTYPE;
BEGIN
  IF TG_TABLE_NAME='exam_attempts' THEN
    IF TG_OP<>'INSERT' THEN ids:=array_append(ids,OLD.id); tagged:=upper(btrim(coalesce(OLD.gamification_app,'')))='VIRTUALPET'; END IF;
    IF TG_OP<>'DELETE' THEN ids:=array_append(ids,NEW.id); tagged:=coalesce(tagged,false) OR upper(btrim(coalesce(NEW.gamification_app,'')))='VIRTUALPET'; END IF;
  ELSE
    IF TG_OP<>'INSERT' THEN ids:=array_append(ids,OLD.attempt_id); END IF;
    IF TG_OP<>'DELETE' THEN ids:=array_append(ids,NEW.attempt_id); END IF;
  END IF;
  FOREACH aid IN ARRAY ids LOOP
    SELECT * INTO s FROM private.virtualpet_sessions WHERE attempt_id=aid;
    IF FOUND OR coalesce(tagged,false) OR EXISTS(SELECT 1 FROM public.exam_attempts WHERE id=aid AND upper(btrim(coalesce(gamification_app,'')))='VIRTUALPET') THEN
      IF s.attempt_id IS NULL OR NOT s.writing_results OR s.result IS NOT NULL OR s.user_id IS DISTINCT FROM auth.uid() OR TG_OP='DELETE' THEN
        RAISE EXCEPTION 'Use VirtualPet RPC; exam snapshot is immutable' USING ERRCODE='42501'; END IF;
      IF TG_TABLE_NAME='exam_attempts' THEN
        IF NEW.id<>s.attempt_id OR NEW.user_id<>s.user_id OR NEW.attempt_type<>'GAMIFICATION'
          OR upper(btrim(coalesce(NEW.gamification_app,'')))<>'VIRTUALPET' OR NEW.deadline_at IS NOT NULL THEN
          RAISE EXCEPTION 'Invalid VirtualPet exam identity' USING ERRCODE='42501'; END IF;
      END IF;
    END IF;
  END LOOP;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION private.virtualpet_state(p_attempt uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE p public.virtual_pets%ROWTYPE; cfg jsonb; pet jsonb; inv jsonb; active jsonb;
BEGIN
  cfg:=private.virtualpet_settings();
  SELECT * INTO p FROM public.virtual_pets WHERE user_id=auth.uid() AND is_active;
  IF FOUND THEN
    pet:=(to_jsonb(p)-'type'-'name'-'xp_score')||jsonb_build_object('pet_type',p.type,'pet_name',p.name,'xp',p.xp_score);
    SELECT to_jsonb(i)-'id'-'virtual_pet_id' INTO inv FROM public.virtual_pet_items i WHERE virtual_pet_id=p.id;
  END IF;
  IF p_attempt IS NOT NULL THEN
    -- Kontrak jawaban lokal: proyeksi slot beku tanpa answer_keys/clue/explanation.
    SELECT jsonb_build_object('attempt_id',s.attempt_id,'pet_id',s.pet_id,'scenario',s.scenario,
      'subject',ea.subject_name,
      'questions',(SELECT coalesce(jsonb_agg(x.value-'answer_keys'-'clue'-'explanation' ORDER BY x.ord),'[]'::jsonb)
        FROM jsonb_array_elements(s.pool) WITH ORDINALITY x(value,ord)),
      'total',jsonb_array_length(s.pool),'deadline_at',NULL,'remaining_seconds',NULL)
      INTO active
    FROM private.virtualpet_sessions s
    JOIN public.exam_attempts ea ON ea.id=s.attempt_id
    WHERE s.attempt_id=p_attempt AND s.user_id=auth.uid() AND s.result IS NULL AND ea.attempt_status='IN_PROGRESS';
  END IF;
  RETURN jsonb_build_object('pet',pet,'inventory',inv,'settings',cfg,'session',active,
    'profile_xp',(SELECT xp_score FROM public.profiles WHERE id=auth.uid()),
    'tip',CASE WHEN cfg->>'SHOW_TIPS'='1' THEN (SELECT jsonb_build_object('id',id,'message',message)
      FROM public.gamification_tips WHERE application='VIRTUALPET' AND is_active ORDER BY random() LIMIT 1) ELSE NULL END);
END $$;

CREATE OR REPLACE FUNCTION private.virtualpet_state() RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog AS $$
  SELECT private.virtualpet_state(NULL::uuid);
$$;

CREATE OR REPLACE FUNCTION public.virtualpet(p_action text,p_payload jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE u uuid:=auth.uid(); lvl text; sc text; subj text; pid uuid; aid uuid; pointer uuid; p public.virtual_pets%ROWTYPE;
  s private.virtualpet_sessions%ROWTYPE; inv public.virtual_pet_items%ROWTYPE;
  v_pool jsonb; v_scenario text; n integer; correct integer:=0; passed boolean; xp integer:=0;
  q jsonb; a jsonb; r jsonb; v_submit jsonb; rewards jsonb; snack text; snacks jsonb:='[]'; i integer; item text;
  nick text; log_text text;
BEGIN
  IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.profiles pr JOIN auth.users au ON au.id=pr.id
    WHERE pr.id=u AND upper(btrim(pr.account_type))='STUDENT' AND pr.account_status='active'
      AND au.email_confirmed_at IS NOT NULL AND au.deleted_at IS NULL AND (au.banned_until IS NULL OR au.banned_until<=now())) THEN
    RAISE EXCEPTION 'Active authenticated STUDENT account required' USING ERRCODE='42501'; END IF;
  IF p_action IS NULL OR p_action NOT IN('bootstrap','settings','adopt','feed','start','finish') THEN
    RAISE EXCEPTION 'Invalid VirtualPet action' USING ERRCODE='22023'; END IF;
  IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>131072 THEN
    RAISE EXCEPTION 'Invalid VirtualPet payload' USING ERRCODE='22023'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE NOT(k=ANY(CASE p_action
    WHEN 'bootstrap' THEN ARRAY[]::text[] WHEN 'settings' THEN ARRAY['settings']
    WHEN 'adopt' THEN ARRAY['pet_type','pet_name'] WHEN 'feed' THEN ARRAY['item']
    WHEN 'start' THEN ARRAY['scenario'] ELSE ARRAY['attempt_id','answers'] END))) THEN
    RAISE EXCEPTION 'Unknown payload field; client scores/rewards are not accepted' USING ERRCODE='22023'; END IF;
  -- Universal lock ordering for every action: user advisory -> pet -> session -> exam.
  PERFORM pg_advisory_xact_lock(hashtextextended('virtualpet:user:'||u::text,0));
  SELECT id INTO pid FROM public.virtual_pets WHERE user_id=u AND is_active FOR UPDATE;
  IF pid IS NOT NULL THEN
    PERFORM private.virtualpet_apply_decay(pid);
    INSERT INTO public.virtual_pet_items(virtual_pet_id) VALUES(pid) ON CONFLICT DO NOTHING;
    SELECT * INTO STRICT p FROM public.virtual_pets WHERE id=pid;
  END IF;
  IF p_action='settings' THEN
    PERFORM private.virtualpet_settings(coalesce(p_payload->'settings','{}'));
  ELSIF p_action='adopt' THEN
    IF jsonb_typeof(p_payload->'pet_type') IS DISTINCT FROM 'string' OR jsonb_typeof(p_payload->'pet_name') IS DISTINCT FROM 'string'
      OR length(btrim(p_payload->>'pet_type')) NOT BETWEEN 1 AND 50 OR length(btrim(p_payload->>'pet_name')) NOT BETWEEN 1 AND 50 THEN
      RAISE EXCEPTION 'pet_type and pet_name must contain 1..50 characters' USING ERRCODE='22023'; END IF;
    IF pid IS NULL THEN
      IF EXISTS(SELECT 1 FROM public.virtual_pets WHERE user_id=u)
        OR EXISTS(SELECT 1 FROM private.virtualpet_sessions WHERE user_id=u AND result IS NULL) THEN
        RAISE EXCEPTION 'Existing pet requires operator recovery; adoption cannot reset it' USING ERRCODE='P0001'; END IF;
      INSERT INTO public.virtual_pets(user_id,type,name,level,xp_score,hunger,hydration,happiness,status,last_updated_at)
        VALUES(u,btrim(p_payload->>'pet_type'),btrim(p_payload->>'pet_name'),0,0,100,100,100,'happy',clock_timestamp() AT TIME ZONE 'UTC') RETURNING id INTO pid;
      INSERT INTO public.virtual_pet_items(virtual_pet_id) VALUES(pid); -- All six counts zero by foundation default.
    ELSE
      UPDATE public.virtual_pets SET type=btrim(p_payload->>'pet_type'),name=btrim(p_payload->>'pet_name') WHERE id=pid;
    END IF;
  ELSIF p_action='feed' THEN
    IF pid IS NULL THEN RAISE EXCEPTION 'Adopt a pet first' USING ERRCODE='P0001'; END IF;
    item:=p_payload->>'item';
    IF jsonb_typeof(p_payload->'item') IS DISTINCT FROM 'string' OR item NOT IN('water','rice','apple','donut','cake','vitamin') THEN
      RAISE EXCEPTION 'Invalid inventory item' USING ERRCODE='22023'; END IF;
    SELECT * INTO STRICT inv FROM public.virtual_pet_items WHERE virtual_pet_id=pid FOR UPDATE;
    IF (to_jsonb(inv)->>item)::integer<=0 THEN RAISE EXCEPTION 'Item inventory is empty' USING ERRCODE='P0001'; END IF;
    UPDATE public.virtual_pet_items SET water=water-CASE WHEN item='water' THEN 1 ELSE 0 END,
      rice=rice-CASE WHEN item='rice' THEN 1 ELSE 0 END,apple=apple-CASE WHEN item='apple' THEN 1 ELSE 0 END,
      donut=donut-CASE WHEN item='donut' THEN 1 ELSE 0 END,cake=cake-CASE WHEN item='cake' THEN 1 ELSE 0 END,
      vitamin=vitamin-CASE WHEN item='vitamin' THEN 1 ELSE 0 END WHERE virtual_pet_id=pid;
    UPDATE public.virtual_pets SET
      hunger=least(100,hunger+CASE item WHEN 'rice' THEN 30 WHEN 'apple' THEN 10 WHEN 'donut' THEN 15 WHEN 'cake' THEN 20 WHEN 'vitamin' THEN 5 ELSE 0 END),
      hydration=least(100,hydration+CASE item WHEN 'water' THEN 30 WHEN 'apple' THEN 10 WHEN 'vitamin' THEN 5 ELSE 0 END),
      happiness=least(100,happiness+CASE item WHEN 'apple' THEN 10 WHEN 'donut' THEN 15 WHEN 'cake' THEN 20 WHEN 'vitamin' THEN 5 ELSE 0 END)
      WHERE id=pid;
    PERFORM private.virtualpet_apply_decay(pid); -- Recompute canonical status; does not reset time/carry.
  ELSIF p_action='start' THEN
    IF pid IS NULL THEN RAISE EXCEPTION 'Adopt a pet first' USING ERRCODE='P0001'; END IF;
    v_scenario:=p_payload->>'scenario';
    IF jsonb_typeof(p_payload->'scenario') IS DISTINCT FROM 'string' OR v_scenario NOT IN('KUIZ','HOTS','PENYELAMATAN') THEN
      RAISE EXCEPTION 'Scenario must be KUIZ, HOTS or PENYELAMATAN' USING ERRCODE='22023'; END IF;
    pointer:=CASE v_scenario WHEN 'KUIZ' THEN p.quiz_attempt_id WHEN 'HOTS' THEN p.hots_attempt_id ELSE p.saving_attempt_id END;
    IF pointer IS NOT NULL THEN
      SELECT vs.* INTO s
      FROM private.virtualpet_sessions vs
      JOIN public.exam_attempts ea ON ea.id=vs.attempt_id
      WHERE vs.attempt_id=pointer AND vs.user_id=u AND vs.pet_id=pid AND vs.scenario=v_scenario AND vs.result IS NULL
        AND ea.user_id=u AND ea.attempt_type='GAMIFICATION'
        AND upper(btrim(coalesce(ea.gamification_app,'')))='VIRTUALPET'
        AND ea.attempt_status='IN_PROGRESS'
      FOR UPDATE OF vs;
      IF FOUND THEN
        RETURN private.virtualpet_state(s.attempt_id)||jsonb_build_object('resumed',true);
      END IF;
    END IF;
    -- Adopt any pre-pointer active session for the same scenario rather than rerolling its frozen pool.
    SELECT vs.* INTO s
    FROM private.virtualpet_sessions vs
    JOIN public.exam_attempts ea ON ea.id=vs.attempt_id
    WHERE vs.user_id=u AND vs.pet_id=pid AND vs.scenario=v_scenario AND vs.result IS NULL
      AND ea.user_id=u AND ea.attempt_type='GAMIFICATION'
      AND upper(btrim(coalesce(ea.gamification_app,'')))='VIRTUALPET'
      AND ea.attempt_status='IN_PROGRESS'
    FOR UPDATE OF vs;
    IF FOUND THEN
      UPDATE public.virtual_pets SET
        quiz_attempt_id=CASE WHEN v_scenario='KUIZ' THEN s.attempt_id ELSE quiz_attempt_id END,
        hots_attempt_id=CASE WHEN v_scenario='HOTS' THEN s.attempt_id ELSE hots_attempt_id END,
        saving_attempt_id=CASE WHEN v_scenario='PENYELAMATAN' THEN s.attempt_id ELSE saving_attempt_id END
      WHERE id=pid;
      RETURN private.virtualpet_state(s.attempt_id)||jsonb_build_object('resumed',true);
    END IF;
    -- Close any stale private session row whose exam_attempt is no longer IN_PROGRESS.
    UPDATE private.virtualpet_sessions vs
      SET result=jsonb_build_object('attempt_id',vs.attempt_id,'scenario',vs.scenario,'closed',true)
      WHERE vs.user_id=u AND vs.scenario=v_scenario AND vs.result IS NULL;
    SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
    IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') THEN RAISE EXCEPTION 'Persisted education level unavailable' USING ERRCODE='P0001'; END IF;
    IF v_scenario='PENYELAMATAN' AND p.status<>'fainted' THEN
      RAISE EXCEPTION 'Rescue requires a fainted pet' USING ERRCODE='P0001'; END IF;
    SELECT sub.subject_code,sub.name INTO sc,subj
    FROM public.subjects sub
    WHERE coalesce((to_jsonb(sub)->>'is_active')::boolean,true)
      AND (
        lower(btrim(coalesce(to_jsonb(sub)->>'education_level_id','')))=lvl
        OR (
          nullif(btrim(coalesce(to_jsonb(sub)->>'education_level_id','')),'') IS NULL
          AND right(lower(btrim(sub.subject_code)),length(lvl)+1)='-'||lvl
        )
      )
    ORDER BY random()
    LIMIT 1;
    IF sc IS NULL OR subj IS NULL THEN
      RAISE EXCEPTION 'Subject unavailable for education level %',lvl USING ERRCODE='P0001'; END IF;
    n:=CASE WHEN v_scenario='PENYELAMATAN' THEN 10 ELSE 5 END;
    aid:=gen_random_uuid();
    -- Deferred FK allows the private authorization row to precede guarded exam INSERT.
    INSERT INTO private.virtualpet_sessions(attempt_id,user_id,pet_id,scenario,pool,writing_results)
      VALUES(aid,u,pid,v_scenario,'[]'::jsonb,true);
    INSERT INTO public.exam_attempts(id,user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,gamification_app,started_at,deadline_at)
      VALUES(aid,u,upper(lvl),CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END,subj,60,0,'GAMIFICATION','VirtualPet',clock_timestamp(),NULL);
    -- Delegate question selection to common get_gamification_questions (total_questions stays 0; no exam_attempt_questions write yet).
    v_pool:=(public.get_gamification_questions(
      aid,
      n,
      NULL,
      NULL,
      CASE v_scenario WHEN 'KUIZ' THEN 'SEDANG' WHEN 'HOTS' THEN 'SULIT' ELSE 'MUDAH' END,
      false
    ))->'questions';
    UPDATE private.virtualpet_sessions SET pool=v_pool,writing_results=false WHERE attempt_id=aid;
    UPDATE public.virtual_pets SET
      quiz_attempt_id=CASE WHEN v_scenario='KUIZ' THEN aid ELSE quiz_attempt_id END,
      hots_attempt_id=CASE WHEN v_scenario='HOTS' THEN aid ELSE hots_attempt_id END,
      saving_attempt_id=CASE WHEN v_scenario='PENYELAMATAN' THEN aid ELSE saving_attempt_id END
      WHERE id=pid;
    RETURN private.virtualpet_state(aid)||jsonb_build_object('resumed',false);
  ELSIF p_action='finish' THEN
    IF jsonb_typeof(p_payload->'attempt_id') IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'attempt_id required' USING ERRCODE='22023'; END IF;
    aid:=(p_payload->>'attempt_id')::uuid;
    SELECT * INTO s FROM private.virtualpet_sessions WHERE attempt_id=aid AND user_id=u FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'VirtualPet session unavailable' USING ERRCODE='42501'; END IF;
    IF s.result IS NOT NULL THEN RETURN s.result||private.virtualpet_state(); END IF;
    IF pid IS DISTINCT FROM s.pet_id THEN RAISE EXCEPTION 'Session pet unavailable; operator recovery required' USING ERRCODE='P0001'; END IF;
    n:=jsonb_array_length(s.pool);
    IF jsonb_typeof(p_payload->'answers') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'answers array required' USING ERRCODE='22023'; END IF;
    IF jsonb_array_length(p_payload->'answers')<>n THEN RAISE EXCEPTION 'Exactly one answer per question required' USING ERRCODE='22023'; END IF;
    FOR a IN SELECT value FROM jsonb_array_elements(p_payload->'answers') LOOP
      IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid answer record' USING ERRCODE='22023'; END IF;
      IF EXISTS(SELECT 1 FROM jsonb_object_keys(a) k WHERE k NOT IN('question_id','answer_payload')) OR jsonb_typeof(a->'question_id') IS DISTINCT FROM 'string'
        OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(s.pool) x WHERE x->>'id'=a->>'question_id') THEN
        RAISE EXCEPTION 'Answer does not belong to frozen question pool' USING ERRCODE='22023'; END IF;
    END LOOP;
    IF (SELECT count(DISTINCT value->>'question_id') FROM jsonb_array_elements(p_payload->'answers'))<>n THEN
      RAISE EXCEPTION 'Duplicate question answers are forbidden' USING ERRCODE='22023'; END IF;
    -- Enforce full category completeness against the frozen pool before delegating persistence/scoring.
    FOR q IN SELECT value FROM jsonb_array_elements(s.pool) LOOP
      SELECT value->'answer_payload' INTO a FROM jsonb_array_elements(p_payload->'answers') WHERE value->>'question_id'=q->>'id';
      -- Finish requires a non-empty MA selection; keep the shared grader unchanged.
      IF q->>'type'='PGK_MA' AND (a->'option_codes' IS NULL OR a->'option_codes'='[]'::jsonb) THEN
        RAISE EXCEPTION 'Every question must be answered' USING ERRCODE='22023';
      END IF;
      PERFORM private.virtualpet_grade(q,a);
    END LOOP;
    UPDATE private.virtualpet_sessions SET writing_results=true WHERE attempt_id=aid;
    v_submit:=public.submit_gamification_attempt(aid,p_payload->'answers');
    correct:=(v_submit->>'correct_answers')::integer;
    n:=(v_submit->>'total_questions')::integer;
    passed:=correct*100>=n*80;
    rewards:='{"water":0,"rice":0,"apple":0,"donut":0,"cake":0,"vitamin":0,"hunger":0,"hydration":0,"profile_xp":0,"pet_xp":0}';
    IF passed THEN
      xp:=CASE s.scenario WHEN 'KUIZ' THEN 1 WHEN 'HOTS' THEN 5 ELSE 2 END;
      rewards:=rewards||jsonb_build_object('profile_xp',xp,'pet_xp',xp);
      IF s.scenario='KUIZ' THEN
        UPDATE public.virtual_pet_items SET water=water+1,rice=rice+1 WHERE virtual_pet_id=pid;
        rewards:=rewards||'{"water":1,"rice":1}';
      ELSIF s.scenario='HOTS' THEN
        FOR i IN 1..2 LOOP
          snack:=(ARRAY['apple','donut','cake','vitamin'])[1+floor(random()*4)::integer];
          snacks:=snacks||jsonb_build_array(snack);
          rewards:=jsonb_set(rewards,ARRAY[snack],to_jsonb((rewards->>snack)::integer+1));
        END LOOP;
        UPDATE public.virtual_pet_items SET apple=apple+(rewards->>'apple')::integer,donut=donut+(rewards->>'donut')::integer,
          cake=cake+(rewards->>'cake')::integer,vitamin=vitamin+(rewards->>'vitamin')::integer WHERE virtual_pet_id=pid;
      ELSE
        UPDATE public.virtual_pets SET hunger=least(100,hunger+50),hydration=least(100,hydration+50) WHERE id=pid;
        rewards:=rewards||jsonb_build_object('hunger',least(50,100-p.hunger),'hydration',least(50,100-p.hydration));
      END IF;
      UPDATE public.profiles SET xp_score=xp_score+xp WHERE id=u;
      UPDATE public.virtual_pets SET xp_score=xp_score+xp WHERE id=pid;
      SELECT coalesce(nullif(btrim(pr.nickname),''),nullif(btrim(pr.full_name),''),'Siswa') INTO nick
        FROM public.profiles pr WHERE pr.id=u;
      log_text:=CASE s.scenario
        WHEN 'KUIZ' THEN nick||' menyelesaikan quiz bersama '||p.name||'.'
        WHEN 'HOTS' THEN nick||' menyelesaikan soal-soal HOTS bersama '||p.name||'.'
        ELSE nick||' menyelamatkan '||p.name||' dari kepingsanan.' END;
      INSERT INTO public.gamification_log(user_id,activity,xp_score) VALUES(u,log_text,xp);
    END IF;
    -- Review otoritatif server: kunci + pembahasan hanya terbuka setelah finalisasi.
    r:=jsonb_build_object('attempt_id',aid,'scenario',s.scenario,'score',(v_submit->>'score')::numeric,'correct',correct,'total',n,'passed',passed,'rewards',rewards,'snacks',snacks,
      'review',(SELECT coalesce(jsonb_agg(jsonb_build_object(
          'question',(e.pdoc-'clue'),
          'answer_payload',coalesce(ans.value->'answer_payload','{}'::jsonb),
          'correct',private.virtualpet_grade(e.pdoc,coalesce(ans.value->'answer_payload','{}'::jsonb)),
          'is_timeout',coalesce((ans.value->>'is_timeout')::boolean,false)
        ) ORDER BY e.ord),'[]'::jsonb)
        FROM jsonb_array_elements(s.pool) WITH ORDINALITY e(pdoc,ord)
        LEFT JOIN LATERAL (SELECT value FROM jsonb_array_elements(p_payload->'answers') x0 WHERE x0.value->>'question_id'=e.pdoc->>'id' LIMIT 1) ans(value) ON true));
    UPDATE private.virtualpet_sessions SET result=r,writing_results=false WHERE attempt_id=aid;
    PERFORM private.virtualpet_apply_decay(pid);
    RETURN r||private.virtualpet_state();
  END IF;
  RETURN private.virtualpet_state();
END $$;

CREATE OR REPLACE FUNCTION public.admin_master_list(
  p_table text,
  p_search text DEFAULT NULL,
  p_limit integer DEFAULT 200,
  p_offset integer DEFAULT 0,
  p_sort_column text DEFAULT NULL,
  p_sort_direction text DEFAULT 'asc'
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_table text := lower(btrim(coalesce(p_table, '')));
  v_select text;
  v_from text;
  v_order text;
  v_search text;
  v_sort_allowed text[];
  v_sort_column text := p_sort_column;
  v_sort_direction text := lower(coalesce(p_sort_direction, 'asc'));
  v_where text := '';
  v_pattern text := nullif(btrim(coalesce(p_search, '')), '');
  v_like text;
  v_limit integer := LEAST(GREATEST(coalesce(p_limit, 200), 1), 500);
  v_offset integer := GREATEST(coalesce(p_offset, 0), 0);
  v_rows jsonb;
  v_total bigint;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat membuka master data.' USING ERRCODE = '42501';
  END IF;

  CASE v_table
    WHEN 'profiles' THEN
      v_select := 'x.id, x.full_name, x.nickname, x.education_level, x.account_type, '
        || 'x.account_status, x.nisn, x.wa_number, x.school_id, x.is_managed, '
        || 'x.is_subscribed, x.is_verified, x.profile_completed, x.created_at, '
        || 'nullif(btrim(coalesce(u.email, '''')), '''') AS email';
      v_from := 'public.profiles x LEFT JOIN auth.users u ON u.id = x.id';
      v_order := 'full_name NULLS LAST, id';
      v_search := 'x.full_name, x.nisn, x.account_type, x.nickname, u.email';
    WHEN 'subjects' THEN
      v_select := 'x.id, x.subject_code, x.name, x.education_level_id, x.is_active, x.created_at';
      v_from := 'public.subjects x';
      v_order := 'education_level_id NULLS LAST, name NULLS LAST, id';
      v_search := 'x.subject_code, x.name, x.education_level_id';
    WHEN 'subject_topics' THEN
      v_select := 'x.id, x.subject_code, x.theme, x.topic, x.syllabus, x.icon, x.learning_material, x.learning_material_url';
      v_from := 'public.subject_topics x';
      v_order := 'subject_code NULLS LAST, theme NULLS LAST, topic NULLS LAST, id';
      v_search := 'x.subject_code, x.theme, x.topic';
    WHEN 'settings' THEN
      v_select := 'x.id, x."group", x.name, x.value, x.type, x.options, x.description';
      v_from := 'public.settings x';
      v_order := '"group", name, id';
      v_search := 'x."group", x.name, x.description';
    WHEN 'schools' THEN
      v_select := 'x.id, x.name, x.npsn, x.school_type_id, x.address, x.city, x.province, '
        || 'x.status, x.created_by, x.created_at';
      v_from := 'public.schools x';
      v_order := 'name NULLS LAST, id';
      v_search := 'x.name, x.npsn, x.city, x.province';
    WHEN 'school_types' THEN
      v_select := 'x.id, x.name, x.education_level_id';
      v_from := 'public.school_types x';
      v_order := 'name NULLS LAST, id';
      v_search := 'x.id, x.name, x.education_level_id';
    WHEN 'education_levels' THEN
      v_select := 'x.id, x.name, x.grade, x.created_at';
      v_from := 'public.education_levels x';
      v_order := 'grade NULLS LAST, id';
      v_search := 'x.id, x.name';
    ELSE
      RAISE EXCEPTION 'Tabel master data tidak dikenal.' USING ERRCODE = '22023';
  END CASE;

  -- Only projected fields are sortable. Never interpolate a client expression.
  -- FK columns currently display raw codes/IDs; no label mapping is applied by UI.
  v_sort_allowed := CASE v_table
    WHEN 'profiles' THEN ARRAY['id', 'full_name', 'nickname', 'education_level', 'account_type',
      'account_status', 'nisn', 'wa_number', 'school_id', 'is_managed', 'is_subscribed',
      'is_verified', 'profile_completed', 'created_at', 'email']
    WHEN 'subjects' THEN ARRAY['id', 'subject_code', 'name', 'education_level_id', 'is_active', 'created_at']
    WHEN 'subject_topics' THEN ARRAY['id', 'subject_code', 'theme', 'topic', 'syllabus']
    WHEN 'settings' THEN ARRAY['id', 'group', 'name', 'value', 'type', 'options', 'description']
    WHEN 'schools' THEN ARRAY['id', 'name', 'npsn', 'school_type_id', 'address', 'city', 'province', 'status', 'created_by', 'created_at']
    WHEN 'school_types' THEN ARRAY['id', 'name', 'education_level_id']
    WHEN 'education_levels' THEN ARRAY['id', 'name', 'grade', 'created_at']
  END;
  IF v_sort_direction NOT IN ('asc', 'desc') THEN
    RAISE EXCEPTION 'Arah sorting tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF v_sort_column IS NOT NULL THEN
    IF NOT (v_sort_column = ANY(v_sort_allowed)) THEN
      RAISE EXCEPTION 'Kolom sorting tidak diizinkan untuk tabel %.', v_table USING ERRCODE = '22023';
    END IF;
    v_order := format('%I %s NULLS LAST, id ASC', v_sort_column, v_sort_direction);
  END IF;

  IF v_pattern IS NOT NULL THEN
    -- Kembangkan daftar kolom menjadi rangkaian OR ILIKE.
    SELECT string_agg(format('%s ILIKE $1', c), ' OR ') INTO v_where
    FROM unnest(string_to_array(v_search, ',')) AS c;
    v_where := ' WHERE (' || v_where || ')';
    v_like := '%' || v_pattern || '%';
  END IF;

  EXECUTE format('SELECT count(*) FROM %s%s', v_from, v_where)
    INTO v_total USING v_like;

  EXECUTE format(
    'SELECT COALESCE(jsonb_agg(row_to_json(q)::jsonb ORDER BY %s), ''[]''::jsonb) '
    || 'FROM (SELECT * FROM (SELECT %s FROM %s%s) filtered ORDER BY %s LIMIT $2 OFFSET $3) q',
    v_order, v_select, v_from, v_where, v_order
  ) INTO v_rows
  USING v_like, v_limit, v_offset;

  RETURN jsonb_build_object('rows', v_rows, 'total', v_total,
    'limit', v_limit, 'offset', v_offset);
END;
$$;

-- =====================================================
-- 2. SIMPAN (TAMBAH / UBAH)
-- =====================================================

CREATE OR REPLACE FUNCTION public.admin_master_save(
  p_table text,
  p_id text DEFAULT NULL,
  p_data jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_table text := lower(btrim(coalesce(p_table, '')));
  v_allowed text[];
  v_pk_is_text boolean;
  v_is_insert boolean := nullif(btrim(coalesce(p_id, '')), '') IS NULL;
  v_key text;
  v_cast text;
  v_cols text[] := '{}';
  v_vals text[] := '{}';
  v_set text[] := '{}';
  i integer;
  v_sql text;
  v_result jsonb;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat mengubah master data.' USING ERRCODE = '42501';
  END IF;

  v_allowed := CASE v_table
    WHEN 'profiles' THEN ARRAY['full_name', 'nickname', 'education_level', 'account_type',
      'account_status', 'nisn', 'wa_number', 'school_id', 'is_managed', 'is_subscribed', 'is_verified']
    WHEN 'subjects' THEN ARRAY['subject_code', 'name', 'education_level_id', 'is_active']
    WHEN 'subject_topics' THEN ARRAY['subject_code', 'theme', 'topic', 'syllabus', 'icon', 'learning_material', 'learning_material_url']
    WHEN 'settings' THEN ARRAY['group', 'name', 'value', 'type', 'options', 'description']
    WHEN 'schools' THEN ARRAY['name', 'npsn', 'school_type_id', 'address', 'city', 'province', 'status']
    WHEN 'school_types' THEN ARRAY['name', 'education_level_id']
    WHEN 'education_levels' THEN ARRAY['name', 'grade']
    ELSE NULL
  END;
  IF v_allowed IS NULL THEN
    RAISE EXCEPTION 'Tabel master data tidak dikenal.' USING ERRCODE = '22023';
  END IF;
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN
    RAISE EXCEPTION 'Payload tidak valid.' USING ERRCODE = '22023';
  END IF;

  SELECT (a.atttypid <> 'uuid'::regtype) INTO v_pk_is_text
  FROM pg_attribute a
  WHERE a.attrelid = ('public.' || v_table)::regclass
    AND a.attname = 'id' AND a.attnum > 0;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tabel master data tidak dikenal.' USING ERRCODE = '22023';
  END IF;

  -- Semua kunci payload harus ada di whitelist. 'id' ditangani terpisah
  -- (hanya untuk insert tabel ber-PK teks) sehingga tidak perlu diizinkan.
  FOR v_key IN SELECT jsonb_object_keys(p_data) LOOP
    IF v_key = 'id' THEN
      IF v_table = 'settings' THEN
        RAISE EXCEPTION 'UUID settings dibuat otomatis dan tidak dapat diubah.' USING ERRCODE = '22023';
      END IF;
      CONTINUE;
    END IF;
    IF NOT (v_key = ANY (v_allowed)) THEN
      RAISE EXCEPTION 'Kolom % tidak diizinkan untuk tabel %.', v_key, v_table USING ERRCODE = '22023';
    END IF;
  END LOOP;

  IF v_is_insert AND v_pk_is_text THEN
    -- Tabel dengan PK teks (school_types, education_levels) wajib membawa id.
    IF nullif(btrim(coalesce(p_data ->> 'id', '')), '') IS NULL THEN
      RAISE EXCEPTION 'ID wajib diisi untuk tabel %.', v_table USING ERRCODE = '22023';
    END IF;
    v_cols := v_cols || ARRAY['id'];
    v_vals := v_vals || ARRAY[format('($1->>%L)::text', 'id')];
  END IF;

  FOREACH v_key IN ARRAY v_allowed LOOP
    IF p_data ? v_key THEN
      SELECT format_type(a.atttypid, a.atttypmod) INTO v_cast
      FROM pg_attribute a
      WHERE a.attrelid = ('public.' || v_table)::regclass
        AND a.attname = v_key AND a.attnum > 0;
      IF v_table = 'settings' AND jsonb_typeof(p_data -> v_key) IS DISTINCT FROM 'string' THEN
        RAISE EXCEPTION 'Kolom settings % harus berupa teks.', v_key USING ERRCODE = '22023';
      END IF;
      -- Explicit varchar casts truncate silently; reject overflow before casting.
      IF v_table IN ('settings', 'subject_topics') AND EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid = ('public.' || v_table)::regclass AND a.attname = v_key
          AND a.atttypid = 'varchar'::regtype AND a.atttypmod > 4
          AND char_length(p_data ->> v_key) > a.atttypmod - 4
      ) THEN
        RAISE EXCEPTION 'Nilai kolom % terlalu panjang.', v_key USING ERRCODE = '22001';
      END IF;
      v_cols := v_cols || ARRAY[v_key];
      v_vals := v_vals || ARRAY[format('($1->>%L)::%s', v_key, v_cast)];
    END IF;
  END LOOP;

  IF v_is_insert AND v_table = 'schools' THEN
    v_cols := v_cols || ARRAY['created_by'];
    v_vals := v_vals || ARRAY['$2::uuid'];
  END IF;

  IF cardinality(v_cols) = 0 THEN
    RAISE EXCEPTION 'Tidak ada data yang dikirim.' USING ERRCODE = '22023';
  END IF;

  IF v_is_insert THEN
    v_sql := format('INSERT INTO public.%I AS x (%s) VALUES (%s) RETURNING to_jsonb(x)',
      v_table,
      (SELECT string_agg(quote_ident(c), ', ') FROM unnest(v_cols) AS c),
      array_to_string(v_vals, ', '));
    EXECUTE v_sql INTO v_result USING p_data, v_user;
  ELSE
    FOR i IN 1..cardinality(v_cols) LOOP
      v_set := v_set || ARRAY[quote_ident(v_cols[i]) || ' = ' || v_vals[i]];
    END LOOP;
    v_sql := format('UPDATE public.%I AS x SET %s WHERE x.id = $2::%s RETURNING to_jsonb(x)',
      v_table,
      array_to_string(v_set, ', '),
      CASE WHEN v_pk_is_text THEN 'text' ELSE 'uuid' END);
    EXECUTE v_sql INTO v_result USING p_data, p_id;
    IF v_result IS NULL THEN
      RAISE EXCEPTION 'Data tidak ditemukan.' USING ERRCODE = '22023';
    END IF;
  END IF;

  RETURN v_result;
END;
$$;

-- =====================================================
-- 3. HAPUS
-- =====================================================

CREATE OR REPLACE FUNCTION public.admin_master_delete(p_table text, p_id text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_table text := lower(btrim(coalesce(p_table, '')));
  v_pk_is_text boolean;
  v_id text := nullif(btrim(coalesce(p_id, '')), '');
  v_affected integer;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat menghapus master data.' USING ERRCODE = '42501';
  END IF;
  IF v_table NOT IN ('profiles', 'subjects', 'subject_topics', 'schools', 'school_types', 'education_levels', 'settings') THEN
    RAISE EXCEPTION 'Tabel master data tidak dikenal.' USING ERRCODE = '22023';
  END IF;
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'ID wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT (a.atttypid <> 'uuid'::regtype) INTO v_pk_is_text
  FROM pg_attribute a
  WHERE a.attrelid = ('public.' || v_table)::regclass
    AND a.attname = 'id' AND a.attnum > 0;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tabel master data tidak dikenal.' USING ERRCODE = '22023';
  END IF;

  EXECUTE format('DELETE FROM public.%I WHERE id = $1::%s', v_table,
    CASE WHEN v_pk_is_text THEN 'text' ELSE 'uuid' END) USING v_id;
  GET DIAGNOSTICS v_affected = ROW_COUNT;
  IF v_affected = 0 THEN
    RAISE EXCEPTION 'Data tidak ditemukan.' USING ERRCODE = '22023';
  END IF;

  RETURN jsonb_build_object('deleted', true, 'table', v_table, 'id', v_id);
END;
$$;

-- Existing subscription UI needs only these published, non-secret SYSTEM keys.
-- AUTO_CALC_COMPETENCY is also consumed by existing SECURITY DEFINER submit RPCs.
CREATE OR REPLACE FUNCTION public.get_setting(p_name text, p_group text DEFAULT 'SYSTEM')
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE grp text := coalesce(nullif(btrim(p_group), ''), 'SYSTEM'); result text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF NOT coalesce(private.is_super_admin(), false) AND NOT (
    grp = 'SYSTEM' AND btrim(p_name) IN ('WA_NUMBER', 'WA_MSG_SISWA', 'WA_MSG_SEKOLAH', 'AUTO_CALC_COMPETENCY', 'TRIAL_TRYOUT_COUNTER', 'TRIAL_GAMIFICATION_COUNTER')
  ) THEN
    RAISE EXCEPTION 'Setting restricted to super admin' USING ERRCODE = '42501';
  END IF;
  SELECT value INTO result FROM public.settings WHERE "group" = grp AND name = btrim(p_name) ORDER BY id LIMIT 1;
  RETURN result;
END $$;

-- Stage non-sidequest tidak pernah boleh membawa state timeout/lock: purge kondisi palsu.
CREATE OR REPLACE FUNCTION private.mapadventure_timer(p_attempt uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s private.mapadventure_sessions%ROWTYPE; i integer; entry jsonb; rec jsonb; slot record; deadline timestamptz;
BEGIN
 SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=p_attempt AND user_id=auth.uid() FOR UPDATE;
 IF NOT FOUND OR s.result IS NOT NULL THEN RETURN; END IF;
 i:=greatest(0,coalesce(s.question_index,0));

 IF s.stage<>'sidequest' THEN
  UPDATE private.mapadventure_sessions SET
   timing_before_untimed=coalesce(timing_before_untimed,jsonb_build_object('records',s.records,'ledger',s.question_ledger,'feedback',s.feedback,'deadline_at',s.question_deadline_at)),
   records=(SELECT coalesce(jsonb_agg((value-'locked'-'is_timeout')||jsonb_build_object('is_timeout',false)),'[]') FROM jsonb_array_elements(s.records)),
   question_index=i,question_deadline_at=NULL,feedback=NULL,
   -- Node tanpa timer: ledger hanya boleh membawa efek non-timing (deadline lama dibuang).
   question_ledger=(SELECT coalesce(jsonb_object_agg(e.key,e.value-'deadline_at'-'total_seconds'-'started_at'-'frozen'),'{}') FROM jsonb_each(s.question_ledger) e),
   effects=coalesce(s.question_ledger->i::text->'effects','{}')
  WHERE attempt_id=p_attempt;
  RETURN;
 END IF;
 -- Displayed-slot local timer: bootstrap must never start/expire unseen slots.
 UPDATE private.mapadventure_sessions SET question_index=i,question_deadline_at=NULL,feedback=NULL,
  question_ledger=(SELECT coalesce(jsonb_object_agg(e.key,e.value-'deadline_at'-'started_at'),'{}') FROM jsonb_each(s.question_ledger) e)
 WHERE attempt_id=p_attempt;
 RETURN;
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_state(p_attempt uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE cfg jsonb; lvl text; sc text; active jsonb; s private.mapadventure_sessions%ROWTYPE; q jsonb; idx integer;
BEGIN
 cfg:=private.mapadventure_settings();
 SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=auth.uid();
 SELECT subject_code INTO STRICT sc FROM public.subjects WHERE name=cfg->>'SUBJECT' AND lower(education_level_id)=lvl AND is_active;
 PERFORM private.mapadventure_timer(p_attempt);
 SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=p_attempt AND user_id=auth.uid() AND result IS NULL;
 IF FOUND THEN
  idx:=s.question_index; q:=s.pool->idx;
  active:=jsonb_build_object('attempt_id',s.attempt_id,'nodeId',s.node_id,'stage',s.stage,'index',idx,'total',jsonb_array_length(s.pool),
   'question',(q-'answer_keys'-'clue'-'explanation')||jsonb_build_object('has_clue',nullif(btrim(q->>'clue'),'') IS NOT NULL),'tools',s.tools,'effects',s.effects,'answered',jsonb_array_length(s.records),
   'answer_payload',(SELECT value->'answer_payload' FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=q->>'id'),
   'feedback',s.feedback,'deadline_at',s.question_deadline_at,'server_now',clock_timestamp(),
   'remaining_seconds',CASE WHEN s.stage='sidequest' THEN greatest(0,extract(epoch FROM s.question_deadline_at-clock_timestamp())) ELSE NULL END,
   'total_seconds',CASE WHEN s.stage='sidequest' THEN coalesce((s.question_ledger->idx::text->>'total_seconds')::numeric,greatest(1,coalesce((q->>'estimate_minutes')::numeric,2)*60)+CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=q->>'id') THEN 30 ELSE 0 END) ELSE NULL END,
   -- Kontrak jawaban lokal: proyeksi seluruh slot beku untuk navigasi/read-only di klien,
   -- termasuk answer_keys, clue, dan explanation agar tool berjalan 100% lokal.
   -- Non-sidequest dipaksa bebas timeout/lock (pertahanan lapis kedua terhadap state lama).
   'questions',(SELECT coalesce(jsonb_agg(x.value||jsonb_build_object(
     'has_clue',nullif(btrim(x.value->>'clue'),'') IS NOT NULL,
     'answer_payload',coalesce((SELECT rec.value->'answer_payload' FROM jsonb_array_elements(s.records) rec WHERE rec.value->>'question_id'=x.value->>'id' LIMIT 1),'{}'::jsonb),
     'locked',CASE WHEN s.stage='sidequest' THEN coalesce((SELECT (rec.value->>'locked')::boolean FROM jsonb_array_elements(s.records) rec WHERE rec.value->>'question_id'=x.value->>'id' LIMIT 1),false) ELSE false END,
     'is_timeout',CASE WHEN s.stage='sidequest' THEN coalesce((SELECT (rec.value->>'is_timeout')::boolean FROM jsonb_array_elements(s.records) rec WHERE rec.value->>'question_id'=x.value->>'id' LIMIT 1),false) ELSE false END,
     'effects',coalesce(s.question_ledger->((x.ord-1)::text)->'effects','{}'::jsonb),
     'total_seconds',CASE WHEN s.stage='sidequest' THEN coalesce((s.question_ledger->((x.ord-1)::text)->>'total_seconds')::numeric,greatest(1,coalesce((x.value->>'estimate_minutes')::numeric,2)*60)+CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=x.value->>'id') THEN 30 ELSE 0 END) ELSE NULL END,
     'deadline_at',CASE WHEN s.stage='sidequest' AND coalesce(s.question_ledger->((x.ord-1)::text),'{}') ? 'deadline_at' THEN to_jsonb((s.question_ledger->((x.ord-1)::text)->>'deadline_at')::timestamptz) ELSE NULL END
   ) ORDER BY x.ord),'[]')
   FROM jsonb_array_elements(s.pool) WITH ORDINALITY x(value,ord)));
 END IF;
 RETURN jsonb_build_object('settings',cfg,'education_level',lvl,'subject_code',sc,
  'subjects',(SELECT coalesce(jsonb_agg(jsonb_build_object('name',name,'subject_code',subject_code) ORDER BY name),'[]') FROM public.subjects WHERE lower(education_level_id)=lvl AND is_active),
  'islands',(SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.order_number,h.id),'[]') FROM public.map_adventure_themes h WHERE user_id=auth.uid() AND education_level=lvl AND subject_code=sc),
  'nodes',(SELECT coalesce(jsonb_agg(to_jsonb(n) ORDER BY h.order_number,n.order_number,n.id),'[]') FROM public.map_adventure_topics n JOIN public.map_adventure_themes h ON h.id=n.theme_id WHERE n.user_id=auth.uid() AND n.education_level=lvl AND n.subject_code=sc),
  'status',(SELECT jsonb_build_object('points',points,'stars',stars) FROM public.map_adventure_status WHERE user_id=auth.uid()),
  'wallet',(SELECT jsonb_build_object('points',points) FROM public.user_wallet WHERE user_id=auth.uid()),
  'inventory',(SELECT to_jsonb(t)-'id'-'user_id' FROM public.map_adventure_tools t WHERE user_id=auth.uid()),
  'profile_xp',(SELECT xp_score FROM public.profiles WHERE id=auth.uid()),'session',active,
  'sessions',(SELECT coalesce(jsonb_agg(jsonb_build_object('attempt_id',ms.attempt_id,'nodeId',ms.node_id,'stage',ms.stage,
   'subject_code',n.subject_code,'theme_id',n.theme_id,'index',coalesce(ms.question_index,0),'total',jsonb_array_length(ms.pool),'answered',jsonb_array_length(ms.records)) ORDER BY ms.attempt_id),'[]')
   FROM private.mapadventure_sessions ms JOIN public.map_adventure_topics n ON n.id=ms.node_id WHERE ms.user_id=auth.uid() AND ms.result IS NULL),
  'tip',CASE WHEN cfg->>'SHOW_TIPS'='1' THEN (SELECT jsonb_build_object('id',id,'message',message) FROM public.gamification_tips WHERE application='MAPADVENTURE' AND is_active ORDER BY random() LIMIT 1) ELSE NULL END);
END $$;

CREATE OR REPLACE FUNCTION public.mapadventure(p_action text,p_payload jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=auth.uid(); lvl text; sc text; cfg jsonb; n public.map_adventure_topics%ROWTYPE; s private.mapadventure_sessions%ROWTYPE;
 aid uuid; pointer uuid; v_pool jsonb; q jsonb; a jsonb; r jsonb; v_answers jsonb; v_submit jsonb; effect jsonb; tool text; stage text; idx integer; total integer; correct integer; stars integer; pts integer; xp integer;
 ok boolean; passed boolean; token uuid; tier text; draw double precision; amount integer; rewards jsonb; eliminated jsonb; price integer; nickname text; base timestamptz; eidx integer;
 slot record; entry jsonb; v_rec jsonb; v_qid text; v_tools jsonb:='[]'::jsonb; v_elim jsonb:='{}'::jsonb; v_stock jsonb;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.profiles p JOIN auth.users au ON au.id=p.id WHERE p.id=u AND upper(btrim(p.account_type))='STUDENT' AND p.account_status='active'
 AND au.email_confirmed_at IS NOT NULL AND au.deleted_at IS NULL AND (au.banned_until IS NULL OR au.banned_until<=now())) THEN
  RAISE EXCEPTION 'Active authenticated STUDENT account required' USING ERRCODE='42501'; END IF;
 IF p_action IS NULL OR p_action NOT IN('bootstrap','settings','material','read_complete','start','answer','timeout','next','previous','use_tool','submit','complete_node','complete_island','gacha','buy') THEN RAISE EXCEPTION 'Invalid action' USING ERRCODE='22023'; END IF;
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>65536 THEN RAISE EXCEPTION 'Invalid payload' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE NOT(k=ANY(CASE p_action
 WHEN 'bootstrap' THEN ARRAY['attempt_id'] WHEN 'settings' THEN ARRAY['settings'] WHEN 'material' THEN ARRAY['nodeId'] WHEN 'read_complete' THEN ARRAY['nodeId','readToken']
 WHEN 'start' THEN ARRAY['nodeId','stage','replay'] WHEN 'answer' THEN ARRAY['attempt_id','question_id','answer_payload'] WHEN 'timeout' THEN ARRAY['attempt_id','question_id'] WHEN 'use_tool' THEN ARRAY['attempt_id','question_id','tool']
 WHEN 'submit' THEN ARRAY['attempt_id','answers','timeouts','tools']
 WHEN 'next' THEN ARRAY['attempt_id','question_id'] WHEN 'previous' THEN ARRAY['attempt_id','question_id'] WHEN 'complete_node' THEN ARRAY['attempt_id'] WHEN 'complete_island' THEN ARRAY['islandId'] WHEN 'gacha' THEN ARRAY['nodeId','chestTier'] ELSE ARRAY['tool'] END))) THEN
  RAISE EXCEPTION 'Unknown payload field; client scores/user/tools/tier overrides forbidden' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('mapadventure:user:'||u::text,0));
 SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
 IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') THEN RAISE EXCEPTION 'Persisted education level unavailable'; END IF;
 IF p_action='settings' THEN
  -- Subject changes do not abandon or expire any unfinished stage.
  cfg:=private.mapadventure_settings(coalesce(p_payload->'settings','{}'));
 ELSE cfg:=private.mapadventure_settings(); END IF;
 SELECT subject_code INTO sc FROM public.subjects WHERE name=cfg->>'SUBJECT' AND lower(education_level_id)=lvl AND is_active;
 IF sc IS NULL THEN RAISE EXCEPTION 'Selected subject unavailable for profile level'; END IF;
 INSERT INTO public.map_adventure_status(user_id) VALUES(u) ON CONFLICT DO NOTHING;
 INSERT INTO public.map_adventure_tools(user_id) VALUES(u) ON CONFLICT DO NOTHING;
 INSERT INTO public.user_wallet(user_id,points) SELECT u,points FROM public.map_adventure_status WHERE user_id=u ON CONFLICT DO NOTHING;
 PERFORM private.mapadventure_seed(lvl,sc,cfg->>'SUBJECT');
 IF p_action IN('material','read_complete','start','gacha') THEN
  SELECT * INTO n FROM public.map_adventure_topics WHERE id=(p_payload->>'nodeId')::uuid AND user_id=u AND education_level=lvl AND subject_code=sc FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Node unavailable' USING ERRCODE='42501'; END IF;
 END IF;
 IF p_action='material' THEN
  IF n.material_status='LOCKED' THEN RAISE EXCEPTION 'Node locked'; END IF;
  INSERT INTO private.mapadventure_reads(node_id,user_id) VALUES(n.id,u) ON CONFLICT DO NOTHING;
  SELECT r1.token INTO token FROM private.mapadventure_reads r1 WHERE node_id=n.id AND user_id=u;
  RETURN private.mapadventure_state(aid)||jsonb_build_object('material',(SELECT jsonb_build_object('nodeId',n.id,'text',learning_material,'url',learning_material_url,'readToken',token) FROM public.subject_topics WHERE id=n.subject_topic_id));
 ELSIF p_action='read_complete' THEN
  IF NOT EXISTS(SELECT 1 FROM private.mapadventure_reads rd WHERE rd.node_id=n.id AND rd.user_id=u AND rd.token=(p_payload->>'readToken')::uuid) THEN RAISE EXCEPTION 'Open material first; valid readToken required' USING ERRCODE='42501'; END IF;
  PERFORM private.mapadventure_progress(n.id,'material',3);
 ELSIF p_action='start' THEN
  stage:=p_payload->>'stage';
  IF p_payload ? 'replay' AND jsonb_typeof(p_payload->'replay') IS DISTINCT FROM 'boolean' THEN
   RAISE EXCEPTION 'Invalid replay choice' USING ERRCODE='22023';
  END IF;
  IF stage IS NULL OR stage NOT IN('practice','sidequest','gatekeeper') THEN RAISE EXCEPTION 'Invalid stage' USING ERRCODE='22023'; END IF;
  IF coalesce(to_jsonb(n)->>(stage||'_status'),'LOCKED') NOT IN('UNLOCKED','COMPLETED') THEN RAISE EXCEPTION 'Node locked'; END IF;
  pointer:=(to_jsonb(n)->>(stage||'_attempt_id'))::uuid;
  IF pointer IS NOT NULL THEN
   SELECT ms.* INTO s FROM private.mapadventure_sessions ms JOIN public.exam_attempts e ON e.id=ms.attempt_id
    WHERE ms.attempt_id=pointer AND ms.user_id=u AND ms.node_id=n.id AND ms.stage=p_payload->>'stage'
    AND e.user_id=u AND e.attempt_type='GAMIFICATION' AND e.gamification_app='MAPADVENTURE' FOR UPDATE OF ms;
   IF NOT FOUND THEN RAISE EXCEPTION 'Attempt pointer unavailable' USING ERRCODE='42501'; END IF;
   IF p_payload->'replay'='false'::jsonb THEN
    IF s.result IS NULL OR to_jsonb(n)->>(stage||'_status') IS DISTINCT FROM 'COMPLETED'
      OR NOT EXISTS(SELECT 1 FROM public.exam_attempts e WHERE e.id=pointer AND e.user_id=u AND e.attempt_status='SUBMITTED') THEN
     RAISE EXCEPTION 'Submitted result unavailable' USING ERRCODE='22023';
    END IF;
    RETURN private.mapadventure_state(NULL::uuid)||jsonb_build_object('result',s.result);
   END IF;
   IF s.result IS NOT NULL AND to_jsonb(n)->>(stage||'_status')='UNLOCKED'
     AND coalesce((s.result->>'passed')::boolean,false) THEN
    -- Recover a stale successful status without paying first-completion rewards twice.
    -- Failed UNLOCKED attempts must retry, never fabricate a pass/unlock downstream.
    EXECUTE format('UPDATE public.map_adventure_topics SET %I=''COMPLETED'' WHERE id=$1',stage||'_status') USING n.id;
    PERFORM private.mapadventure_progress(n.id,stage,coalesce((s.result->>'stars')::integer,0));
    IF stage='practice' THEN
     UPDATE public.map_adventure_topics SET sidequest_status=CASE WHEN sidequest_status='LOCKED' THEN 'UNLOCKED' ELSE sidequest_status END,
      gatekeeper_status=CASE WHEN gatekeeper_status='LOCKED' THEN 'UNLOCKED' ELSE gatekeeper_status END WHERE id=n.id;
    ELSIF stage='sidequest' THEN
     UPDATE public.map_adventure_topics SET mysterychest_status='UNLOCKED' WHERE id=n.id AND mysterychest_status='LOCKED';
    ELSE
     UPDATE public.map_adventure_themes h SET status='COMPLETED',completed_at=coalesce(completed_at,clock_timestamp()) WHERE h.id=n.theme_id
      AND NOT EXISTS(SELECT 1 FROM public.map_adventure_topics WHERE theme_id=h.id AND gatekeeper_status<>'COMPLETED');
    END IF;
    PERFORM private.mapadventure_seed(lvl,sc,cfg->>'SUBJECT');
    RETURN private.mapadventure_state(aid)||jsonb_build_object('resumed',false);
   END IF;
  END IF;
  IF p_payload->'replay'='false'::jsonb THEN
   RAISE EXCEPTION 'Submitted result unavailable' USING ERRCODE='22023';
  END IF;
  SELECT * INTO s FROM private.mapadventure_sessions ms WHERE ms.user_id=u AND ms.node_id=n.id AND ms.stage=p_payload->>'stage' AND ms.result IS NULL FOR UPDATE;
  IF FOUND THEN
   aid:=s.attempt_id;
   IF pointer IS NOT NULL AND pointer<>s.attempt_id THEN RAISE EXCEPTION 'Attempt pointer conflicts with active session' USING ERRCODE='42501'; END IF;
   -- Adopt an owned pre-pointer legacy session rather than reroll its frozen questions.
   EXECUTE format('UPDATE public.map_adventure_topics SET %I=$1 WHERE id=$2',stage||'_attempt_id') USING s.attempt_id,n.id;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('resumed',true);
  END IF;
  total:=CASE WHEN stage='practice' THEN 3 ELSE 5 END;
  aid:=gen_random_uuid();
  INSERT INTO private.mapadventure_sessions(attempt_id,user_id,node_id,stage,pool,writing_results)
   VALUES(aid,u,n.id,stage,'[]'::jsonb,true);
  INSERT INTO public.exam_attempts(id,user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,gamification_app,started_at,deadline_at)
   VALUES(aid,u,upper(lvl),CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END,cfg->>'SUBJECT',60,0,'GAMIFICATION','MAPADVENTURE',clock_timestamp(),NULL);
  v_pool:=(public.get_gamification_questions(
   aid,
   total,
   n.theme,
   n.topic,
   CASE stage WHEN 'practice' THEN 'MUDAH' WHEN 'sidequest' THEN 'SULIT' ELSE 'SEDANG' END,
   false
  ))->'questions';
  UPDATE private.mapadventure_sessions SET pool=v_pool,writing_results=false WHERE attempt_id=aid;
  EXECUTE format('UPDATE public.map_adventure_topics SET %I=$1 WHERE id=$2',stage||'_attempt_id') USING aid,n.id;
  RETURN private.mapadventure_state(aid)||jsonb_build_object('resumed',false);
 ELSIF p_action='bootstrap' AND p_payload ? 'attempt_id' THEN
  aid:=(p_payload->>'attempt_id')::uuid;
  IF NOT EXISTS(SELECT 1 FROM private.mapadventure_sessions ms JOIN public.map_adventure_topics nd ON nd.id=ms.node_id
   WHERE ms.attempt_id=aid AND ms.user_id=u AND nd.user_id=u AND nd.education_level=lvl AND nd.subject_code=sc) THEN
   RAISE EXCEPTION 'Session unavailable' USING ERRCODE='42501'; END IF;
  SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=aid AND user_id=u;
  IF s.result IS NOT NULL THEN RETURN private.mapadventure_state(aid)||jsonb_build_object('result',s.result); END IF;
 ELSIF p_action IN('answer','timeout','next','previous','use_tool','submit','complete_node') THEN
  aid:=(p_payload->>'attempt_id')::uuid;
  IF aid IS NULL OR (p_action IN('answer','timeout','next','previous','use_tool') AND (p_payload->>'question_id') IS NULL) THEN RAISE EXCEPTION 'Missing session/question keys' USING ERRCODE='22023'; END IF;
  PERFORM private.mapadventure_timer(aid);
  SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=aid AND user_id=u FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Session unavailable' USING ERRCODE='42501'; END IF;
  IF p_action IN('complete_node','submit') AND s.result IS NOT NULL THEN RETURN private.mapadventure_state(aid)||jsonb_build_object('result',s.result); END IF;
  IF s.result IS NOT NULL THEN RAISE EXCEPTION 'Session already finished'; END IF;
  SELECT * INTO STRICT n FROM public.map_adventure_topics WHERE id=s.node_id AND user_id=u;
  IF n.education_level<>lvl OR n.subject_code<>sc THEN RAISE EXCEPTION 'Session profile/subject changed'; END IF;
  idx:=s.question_index; total:=jsonb_array_length(s.pool); q:=s.pool->idx;
  -- Eliminasi otoritatif per soal: efek ledger lama menang; sisanya dihitung deterministik.
  v_elim:='{}'::jsonb;
  FOR eidx IN 0..total-1 LOOP
   v_elim:=jsonb_set(v_elim,ARRAY[s.pool->eidx->>'id'],coalesce(s.question_ledger->eidx::text->'effects'->'eliminated','[]'::jsonb));
  END LOOP;
  IF p_action IN('next','previous') THEN
   IF q->>'id' IS DISTINCT FROM p_payload->>'question_id' THEN RAISE EXCEPTION 'Only current frozen question may be used' USING ERRCODE='22023'; END IF;
   UPDATE private.mapadventure_sessions SET question_index=greatest(0,least(total-1,idx+CASE WHEN p_action='next' THEN 1 ELSE -1 END)) WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid);
  END IF;
  IF p_action='submit' THEN
   -- Gabungkan draft lokal sekali di akhir. Otoritas server selalu menang atas klien.
   -- Timeout/lock HANYA mungkin pada sidequest; node tanpa timer tidak pernah dikunci.
   IF jsonb_typeof(p_payload->'tools')='array' THEN
    IF jsonb_array_length(p_payload->'tools')>10 THEN RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
    IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_payload->'tools') t WHERE jsonb_typeof(t)<>'object'
     OR EXISTS(SELECT 1 FROM jsonb_object_keys(t) k WHERE NOT(k=ANY(ARRAY['question_id','tool'])))
     OR NOT coalesce(t->>'tool' IN('clue','freezetime','fiftyfifty'),false) OR t->>'question_id' IS NULL) THEN
     RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
    IF EXISTS(SELECT 1 FROM (SELECT t->>'question_id' tq,t->>'tool' tt FROM jsonb_array_elements(p_payload->'tools') t GROUP BY 1,2 HAVING count(*)>1) d) THEN
     RAISE EXCEPTION 'Tool already used on question' USING ERRCODE='22023'; END IF;
    FOR slot IN SELECT value FROM jsonb_array_elements(p_payload->'tools') LOOP
     v_qid:=slot.value->>'question_id'; tool:=slot.value->>'tool';
     SELECT o.ord-1 INTO idx FROM jsonb_array_elements(s.pool) WITH ORDINALITY o(value,ord) WHERE o.value->>'id'=v_qid;
     IF NOT FOUND THEN RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023'; END IF;
     q:=s.pool->idx;
     IF tool='freezetime' THEN
      -- Freezetime lokal pada sidequest; validasi server cukup memastikan stage = sidequest.
      IF s.stage<>'sidequest' THEN
       RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
     ELSIF tool='clue' THEN
      IF nullif(btrim(q->>'clue'),'') IS NULL THEN RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
     ELSE
      IF q->>'type' NOT IN('PG_TUNGGAL','PGK_MA','PGK_KATEGORI') THEN RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
      IF coalesce(v_elim->v_qid,'[]'::jsonb)='[]'::jsonb THEN
       v_elim:=jsonb_set(v_elim,ARRAY[v_qid],coalesce((private.mapadventure_eliminated(aid,v_qid))->'eliminated','[]'::jsonb));
      END IF;
     END IF;
     v_tools:=v_tools||jsonb_build_array(jsonb_build_object('tool',tool,'question_id',v_qid,'question_index',idx));
    END LOOP;
   ELSIF p_payload ? 'tools' THEN RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023';
   END IF;
   -- Bukti server-side: freeze ledger dihitung sebagai pemakaian walau tidak dideklarasikan.
   FOR idx IN 0..total-1 LOOP
    IF coalesce((s.question_ledger->idx::text->>'frozen')::boolean,false)
     AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(v_tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=s.pool->idx->>'id') THEN
     v_tools:=v_tools||jsonb_build_array(jsonb_build_object('tool','freezetime','question_id',s.pool->idx->>'id','question_index',idx));
    END IF;
   END LOOP;
   IF jsonb_typeof(p_payload->'answers')='array' THEN
    FOR slot IN SELECT value FROM jsonb_array_elements(p_payload->'answers') LOOP
     v_qid:=slot.value->>'question_id';
     SELECT o.ord-1,o.value INTO idx,q FROM jsonb_array_elements(s.pool) WITH ORDINALITY o(value,ord) WHERE o.value->>'id'=v_qid;
     IF NOT FOUND THEN RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023'; END IF;
     SELECT value INTO v_rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=v_qid LIMIT 1;
     IF s.stage='sidequest' THEN
      IF coalesce((v_rec->>'locked')::boolean,false) OR coalesce((v_rec->>'is_timeout')::boolean,false) THEN CONTINUE; END IF;
      IF s.feedback IS NOT NULL AND s.feedback->>'question_id'=v_qid THEN CONTINUE; END IF;
     END IF;
     a:=slot.value->'answer_payload';
     IF NOT private.mapadventure_draft_valid(q,a) THEN RAISE EXCEPTION 'Invalid draft' USING ERRCODE='22023'; END IF;
     IF EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(v_elim->v_qid,'[]'::jsonb)) e
      JOIN jsonb_array_elements_text(coalesce(a->'option_codes','[]'::jsonb)) c ON c=e) THEN RAISE EXCEPTION 'Eliminated option cannot be selected'; END IF;
     v_rec:=jsonb_build_object('question_id',v_qid,'answer_payload',a,'is_timeout',false);
     SELECT coalesce(jsonb_agg(value),'[]') INTO s.records FROM jsonb_array_elements(s.records) WHERE value->>'question_id'<>v_qid;
     s.records:=s.records||jsonb_build_array(v_rec);
    END LOOP;
   END IF;
   IF s.stage='sidequest' AND jsonb_typeof(p_payload->'timeouts')='array' THEN
    FOR slot IN SELECT value FROM jsonb_array_elements(p_payload->'timeouts') LOOP
     v_qid:=slot.value#>>'{}';
     SELECT o.ord-1,o.value INTO idx,q FROM jsonb_array_elements(s.pool) WITH ORDINALITY o(value,ord) WHERE o.value->>'id'=v_qid;
     IF NOT FOUND THEN RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023'; END IF;
     SELECT value INTO v_rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=v_qid LIMIT 1;
     IF coalesce((v_rec->>'locked')::boolean,false) THEN CONTINUE; END IF;
     v_rec:=coalesce(v_rec,jsonb_build_object('question_id',v_qid,'answer_payload','{}'::jsonb));
     -- Timeout is terminal and counts as answered, never as a correct answer.
     v_rec:=v_rec||jsonb_build_object('locked',true,'is_timeout',true);
     SELECT coalesce(jsonb_agg(value),'[]') INTO s.records FROM jsonb_array_elements(s.records) WHERE value->>'question_id'<>v_qid;
     s.records:=s.records||jsonb_build_array(v_rec);
    END LOOP;
   ELSIF s.stage<>'sidequest' AND jsonb_typeof(p_payload->'timeouts')='array' AND jsonb_array_length(p_payload->'timeouts')>0 THEN
    -- Node tanpa timer: klaim timeout klien palsu ditolak; draft slot tetap dinilai normal.
    RAISE EXCEPTION 'Only sidequest questions can time out' USING ERRCODE='22023';
   END IF;
   s.tools:=v_tools;
   -- Defer persistence until the final batch is complete.
  ELSIF p_action IN('answer','timeout') THEN
   IF q->>'id' IS DISTINCT FROM p_payload->>'question_id' THEN RAISE EXCEPTION 'Only current frozen question may be used' USING ERRCODE='22023'; END IF;
   -- Retired tools fail closed before any replay/debit, even on already answered slots.
   IF s.feedback IS NOT NULL THEN
    RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',s.feedback);
   END IF;
  ELSIF p_action='use_tool' THEN
   -- Navigasi lokal: tool boleh dipakai pada soal mana pun milik pool beku attempt ini.
   SELECT o.ord-1 INTO idx FROM jsonb_array_elements(s.pool) WITH ORDINALITY o(value,ord) WHERE o.value->>'id'=p_payload->>'question_id';
   IF NOT FOUND THEN RAISE EXCEPTION 'Only current frozen question may be used' USING ERRCODE='22023'; END IF;
   q:=s.pool->idx;
   tool:=p_payload->>'tool';
   IF tool IS NULL OR tool NOT IN('clue','freezetime','fiftyfifty') THEN RAISE EXCEPTION 'Invalid tool' USING ERRCODE='22023'; END IF;
   SELECT value INTO v_rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=q->>'id' LIMIT 1;
   IF coalesce((v_rec->>'locked')::boolean,false) OR coalesce((v_rec->>'is_timeout')::boolean,false) THEN
    RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',coalesce(s.feedback,jsonb_build_object('question_id',q->>'id','accepted',true,'is_timeout',true)));
   END IF;
   IF s.feedback IS NOT NULL AND s.feedback->>'question_id'=q->>'id' THEN
    RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',s.feedback);
   END IF;
   -- Guard stok tetap real-time (UX tas peralatan), tetapi pengurangan ditunda ke submit.
   IF (SELECT (to_jsonb(t)->>tool)::integer FROM public.map_adventure_tools t WHERE user_id=u)<=0 THEN RAISE EXCEPTION 'Tool inventory empty'; END IF;
   effect:='{}';
   IF tool='freezetime' THEN
    IF s.stage<>'sidequest' THEN RAISE EXCEPTION 'Only sidequest is timed; freezetime unavailable' USING ERRCODE='22023'; END IF;
    entry:=coalesce(s.question_ledger->idx::text,'{}');
    IF coalesce((entry->>'frozen')::boolean,false) OR EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) x WHERE (x->>'question_id'=q->>'id' OR (x->>'question_index')::integer=idx) AND x->>'tool'=tool) THEN
     RAISE EXCEPTION 'Tool already used on question'; END IF;
     -- Read-only: runtime budget and frozen marker belong to browser sessionStorage.
     effect:=jsonb_build_object('frozen',true);
   ELSIF tool='clue' THEN
    IF nullif(btrim(q->>'clue'),'') IS NULL THEN RAISE EXCEPTION 'No clue available'; END IF;
    -- Proyeksi read-only: teks clue dikirim ke klien, tidak dipersist, stok utuh sampai submit.
    effect:=jsonb_build_object('clue',q->>'clue');
   ELSE
    IF q->>'type' NOT IN('PG_TUNGGAL','PGK_MA','PGK_KATEGORI') THEN RAISE EXCEPTION 'fiftyfifty unsupported question type' USING ERRCODE='22023'; END IF;
    -- Deterministik (md5 attempt+soal+kode): identik dengan komputasi ulang saat finalisasi.
    effect:=coalesce(private.mapadventure_eliminated(aid,q->>'id'),'{"eliminated":[]}'::jsonb);
    IF coalesce(jsonb_array_length(effect->'eliminated'),0)=0 THEN RAISE EXCEPTION 'No option to eliminate'; END IF;
   END IF;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('tool_effect',effect||jsonb_build_object('tool',tool,'question_id',q->>'id'));
  END IF;
  IF p_action='timeout' THEN RAISE EXCEPTION 'Current question has not expired' USING ERRCODE='22023'; END IF;
  IF p_action='answer' THEN
   a:=p_payload->'answer_payload'; IF NOT private.mapadventure_draft_valid(q,a) THEN RAISE EXCEPTION 'Invalid draft' USING ERRCODE='22023'; END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(s.effects->'eliminated','[]')) e JOIN jsonb_array_elements_text(coalesce(a->'option_codes','[]')) c ON c=e) THEN RAISE EXCEPTION 'Eliminated option cannot be selected'; END IF;
   effect:=jsonb_build_object('question_id',q->>'id','accepted',true);
   UPDATE private.mapadventure_sessions SET records=(SELECT coalesce(jsonb_agg(value),'[]') FROM jsonb_array_elements(records) WHERE value->>'question_id'<>q->>'id')||jsonb_build_array(jsonb_build_object('question_id',q->>'id','answer_payload',a,'is_timeout',false)) WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',effect);
  ELSE
   -- complete_node/submit: Return a normal state (not an exception) so expired locks and cursor persist.
   -- complete_node (legacy): bukti pemakaian = tools sesi lama + marker frozen ledger.
   IF p_action='complete_node' THEN
    v_tools:=s.tools;
    FOR idx IN 0..total-1 LOOP
     IF coalesce((s.question_ledger->idx::text->>'frozen')::boolean,false)
      AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(v_tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=s.pool->idx->>'id') THEN
      v_tools:=v_tools||jsonb_build_array(jsonb_build_object('tool','freezetime','question_id',s.pool->idx->>'id','question_index',idx));
     END IF;
    END LOOP;
    s.tools:=v_tools;
    UPDATE private.mapadventure_sessions SET tools=v_tools WHERE attempt_id=aid;
   END IF;
   FOR idx IN 0..total-1 LOOP
    q:=s.pool->idx;
    SELECT value INTO r FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=q->>'id';
    IF NOT coalesce((r->>'is_timeout')::boolean,false) AND NOT private.mapadventure_slot_complete(q,r->'answer_payload',coalesce(v_elim->(q->>'id'),'[]'::jsonb)) THEN
     -- Incomplete final input leaves the database snapshot unchanged.
     RETURN private.mapadventure_state(aid)||jsonb_build_object('notice','Lengkapi jawaban soal '||(idx+1)||' sebelum menyelesaikan sesi.');
    END IF;
   END LOOP;
   -- Konsumsi stok SEKALI di finalisasi (clamp ≥0 terhadap perubahan stok antar sesi),
   -- idempoten karena replay submit/complete_node pada sesi selesai mengembalikan result
   -- beku lebih awal tanpa mutasi kedua.
   IF jsonb_array_length(s.tools)>0 THEN
    PERFORM 1 FROM public.map_adventure_tools WHERE user_id=u FOR UPDATE;
    v_stock:=(SELECT to_jsonb(t) FROM public.map_adventure_tools t WHERE user_id=u);
    UPDATE public.map_adventure_tools SET
     clue=greatest(0,coalesce((v_stock->>'clue')::integer,0)-(SELECT count(*) FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='clue')),
     freezetime=greatest(0,coalesce((v_stock->>'freezetime')::integer,0)-(SELECT count(*) FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='freezetime')),
     fiftyfifty=greatest(0,coalesce((v_stock->>'fiftyfifty')::integer,0)-(SELECT count(*) FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='fiftyfifty'))
    WHERE user_id=u;
   END IF;
   SELECT jsonb_agg(rec.value||jsonb_build_object('correct',CASE WHEN coalesce((rec.value->>'is_timeout')::boolean,false) THEN false ELSE private.mapadventure_slot_grade((SELECT x FROM jsonb_array_elements(s.pool) x WHERE x->>'id'=rec.value->>'question_id'),rec.value->'answer_payload',coalesce(v_elim->(rec.value->>'question_id'),'[]'::jsonb)) END)) INTO s.records FROM jsonb_array_elements(s.records) rec;
   UPDATE private.mapadventure_sessions SET records=s.records WHERE attempt_id=aid;
   -- Baris exam harus lengkap: pernyataan PGK_KATEGORI tereliminasi diisi kunci oleh server
   -- (auto-benar) sehingga validator generik gamification tetap lulus tanpa bocor ke klien.
   SELECT coalesce(jsonb_agg(jsonb_build_object(
    'question_id', rec->>'question_id',
    'answer_payload', CASE WHEN qdoc->>'type'='PGK_KATEGORI' AND coalesce(jsonb_array_length(coalesce(v_elim->(qdoc->>'id'),'[]'::jsonb)),0)>0 THEN jsonb_build_object('category_answers',
      coalesce(rec->'answer_payload'->'category_answers','{}'::jsonb)
      ||(SELECT coalesce(jsonb_object_agg(c->>'item_number',qdoc->'answer_keys'->'category_answers'->>(c->>'item_number')),'{}'::jsonb)
         FROM jsonb_array_elements(qdoc->'category_items') c WHERE coalesce(v_elim->(qdoc->>'id'),'[]'::jsonb) ? (c->>'item_number')))
     ELSE coalesce(rec->'answer_payload','{}'::jsonb) END,
    'is_timeout', coalesce((rec->>'is_timeout')::boolean,false)
   ) ORDER BY ord),'[]'::jsonb)
   INTO v_answers
   FROM jsonb_array_elements(s.pool) WITH ORDINALITY AS p(qdoc,ord)
   JOIN LATERAL(SELECT value rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=qdoc->>'id' LIMIT 1) a0 ON true;
   UPDATE private.mapadventure_sessions SET writing_results=true WHERE attempt_id=aid;
   v_submit:=public.submit_gamification_attempt(aid,v_answers);
   correct:=(v_submit->>'correct_answers')::integer;
   total:=(v_submit->>'total_questions')::integer;
   -- Practice and sidequest require every answer correct; gatekeeper allows 80%.
   passed:=CASE WHEN s.stage='gatekeeper' THEN correct*100>=total*80 ELSE correct=total END;
   stars:=CASE WHEN NOT passed THEN 0 WHEN jsonb_array_length(s.tools)>0 THEN 2 ELSE 3 END;
   IF passed THEN
    PERFORM private.mapadventure_progress(n.id,s.stage,stars);
   END IF;
   pts:=CASE WHEN NOT passed OR to_jsonb(n)->>(s.stage||'_status')='COMPLETED' THEN 0 WHEN s.stage='practice' THEN 25 ELSE 50 END;
   xp:=CASE WHEN NOT passed OR to_jsonb(n)->>(s.stage||'_status')='COMPLETED' THEN 0 WHEN s.stage='sidequest' THEN 5 ELSE 1 END;
   r:=jsonb_build_object('attempt_id',aid,'nodeId',n.id,'stage',s.stage,'passed',passed,'correct',correct,'total',total,'score',(v_submit->>'score')::numeric,'stars',stars,
    'best_stars',greatest(stars,coalesce((to_jsonb(n)->>(s.stage||'_stars'))::integer,0)),
    'review',(SELECT jsonb_agg(jsonb_build_object('question',x-'clue','answer_payload',rec->'answer_payload','correct',rec->'correct','is_timeout',coalesce(rec->'is_timeout','false'::jsonb)) ORDER BY ord)
     FROM jsonb_array_elements(s.pool) WITH ORDINALITY e(x,ord)
     JOIN LATERAL(SELECT value rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=x->>'id') a1 ON true),
    'tools',s.tools,'points',pts,'xp',xp);
   INSERT INTO public.map_adventure_logs(user_id,topic_attempt_id,node_type,exam_attempt_id,stars)
    VALUES(u,n.id,upper(s.stage),aid,stars);
   UPDATE private.mapadventure_sessions SET result=r,writing_results=false WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('result',r);
  END IF;
 ELSIF p_action='gacha' THEN
  IF n.mysterychest_status='COMPLETED' THEN RETURN private.mapadventure_state(aid)||jsonb_build_object('reward',n.chest_reward); END IF;
  IF n.mysterychest_status<>'UNLOCKED' THEN RAISE EXCEPTION 'Chest locked'; END IF;
  SELECT CASE WHEN order_number=1 THEN 'wooden' WHEN order_number=2 THEN 'silver' ELSE 'golden' END INTO tier FROM public.map_adventure_themes WHERE id=n.theme_id;
  draw:=random(); rewards:=jsonb_build_object('tier',tier,'points',0,'tools','{}'::jsonb);
  IF (tier='wooden' AND draw<0.7) OR (tier='silver' AND draw<0.6) OR (tier='golden' AND draw<0.5) THEN
   amount:=CASE tier WHEN 'wooden' THEN 20+floor(random()*41)::integer WHEN 'silver' THEN 75+floor(random()*76)::integer ELSE 200+floor(random()*301)::integer END;
   PERFORM private.mapadventure_credit(amount,0,NULL); rewards:=jsonb_set(rewards,'{points}',to_jsonb(amount));
  ELSE
   IF tier='wooden' THEN tool:=CASE WHEN random()<0.5 THEN 'clue' ELSE 'freezetime' END; effect:=jsonb_build_object(tool,1);
   ELSIF tier='silver' THEN tool:=CASE WHEN random()<0.5 THEN 'fiftyfifty' ELSE 'clue' END; effect:=jsonb_build_object(tool,1);
   ELSE effect:=CASE WHEN random()<0.5 THEN '{"freezetime":1}'::jsonb ELSE '{"fiftyfifty":1,"clue":1}'::jsonb END; END IF;
   UPDATE public.map_adventure_tools SET clue=clue+coalesce((effect->>'clue')::integer,0),freezetime=freezetime+coalesce((effect->>'freezetime')::integer,0),
    fiftyfifty=fiftyfifty+coalesce((effect->>'fiftyfifty')::integer,0) WHERE user_id=u;
   rewards:=jsonb_set(rewards,'{tools}',effect);
  END IF;
  SELECT coalesce(nullif(btrim(p.nickname),''),nullif(btrim(p.full_name),''),'Siswa') INTO nickname FROM public.profiles p WHERE p.id=u;
  PERFORM private.mapadventure_credit(0,0,nickname||' menemukan kotak misteri di pulau '||n.theme);
  UPDATE public.map_adventure_topics SET mysterychest_status='COMPLETED',mysterychest_completed_at=clock_timestamp(),chest_reward=rewards WHERE id=n.id;
  RETURN private.mapadventure_state(aid)||jsonb_build_object('reward',rewards);
 ELSIF p_action='buy' THEN
  tool:=p_payload->>'tool'; price:=CASE tool WHEN 'clue' THEN 30 WHEN 'freezetime' THEN 40 WHEN 'fiftyfifty' THEN 50 ELSE NULL END;
  -- skipreplace/secondchance are retired entirely: their inventory columns are dropped by the canonical migration.
  IF price IS NULL THEN RAISE EXCEPTION 'Tool not for sale'; END IF;
  PERFORM private.mapadventure_credit(-price,0,NULL);
  UPDATE public.map_adventure_tools SET freezetime=freezetime+CASE WHEN tool='freezetime' THEN 1 ELSE 0 END,clue=clue+CASE WHEN tool='clue' THEN 1 ELSE 0 END,fiftyfifty=fiftyfifty+CASE WHEN tool='fiftyfifty' THEN 1 ELSE 0 END WHERE user_id=u;
 ELSIF p_action='complete_island' THEN
  IF NOT EXISTS(SELECT 1 FROM public.map_adventure_themes WHERE id=(p_payload->>'islandId')::uuid AND user_id=u AND education_level=lvl AND subject_code=sc AND status='COMPLETED') THEN RAISE EXCEPTION 'Island not complete or unavailable'; END IF;
  -- Gatekeepers already finalized island and unlocked next theme; no extra reward.
 END IF;
 RETURN private.mapadventure_state(aid);
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_settings(p_patch jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE cfg jsonb;
BEGIN
 IF jsonb_typeof(p_patch) IS DISTINCT FROM 'object' OR EXISTS(SELECT 1 FROM jsonb_object_keys(p_patch) k WHERE k NOT IN('SHOW_TIPS','SUBJECT')) THEN
  RAISE EXCEPTION 'Invalid settings' USING ERRCODE='22023'; END IF;
 IF p_patch ? 'SHOW_TIPS' AND (jsonb_typeof(p_patch->'SHOW_TIPS')<>'string' OR p_patch->>'SHOW_TIPS' NOT IN('0','1')) THEN
  RAISE EXCEPTION 'SHOW_TIPS must be string 0 or 1' USING ERRCODE='22023'; END IF;
 IF p_patch ? 'SUBJECT' AND (jsonb_typeof(p_patch->'SUBJECT')<>'string' OR NOT EXISTS(
  SELECT 1 FROM public.subjects s JOIN public.profiles p ON p.id=auth.uid()
  WHERE s.name=p_patch->>'SUBJECT' AND lower(s.education_level_id)=lower(btrim(p.education_level)) AND s.is_active)) THEN
  RAISE EXCEPTION 'Subject unavailable for profile level' USING ERRCODE='22023'; END IF;
 INSERT INTO public.user_settings(user_id,"group",name,value) VALUES(auth.uid(),'MAPADVENTURE','SHOW_TIPS','1'),(auth.uid(),'MAPADVENTURE','SUBJECT','Matematika') ON CONFLICT DO NOTHING;
 UPDATE public.user_settings s SET value=p.value FROM jsonb_each_text(p_patch) p WHERE s.user_id=auth.uid() AND s."group"='MAPADVENTURE' AND s.name=p.key;
 SELECT jsonb_object_agg(name,value) INTO cfg FROM public.user_settings WHERE user_id=auth.uid() AND "group"='MAPADVENTURE' AND name IN('SHOW_TIPS','SUBJECT');
 IF cfg->>'SHOW_TIPS' IS NULL OR cfg->>'SHOW_TIPS' NOT IN('0','1') THEN RAISE EXCEPTION 'Invalid persisted settings'; END IF;
 RETURN cfg;
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_seed(p_level text,p_code text,p_subject text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE h record; c record; pos integer; tid uuid; prev boolean:=true;
BEGIN
 IF EXISTS(SELECT 1 FROM public.subject_topics WHERE subject_code=p_code GROUP BY theme,topic HAVING count(*)>1) THEN
  RAISE EXCEPTION 'Ambiguous duplicate subject topic catalog; operator reconciliation required'; END IF;
 -- Preserve existing orders; new catalog rows append deterministically, never reset progress.
 SELECT coalesce(max(order_number),0) INTO pos FROM public.map_adventure_themes WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code;
 FOR h IN SELECT theme FROM (SELECT theme FROM public.subject_themes WHERE subject=p_code UNION SELECT theme FROM public.subject_topics WHERE subject_code=p_code) x ORDER BY theme LOOP
  IF NOT EXISTS(SELECT 1 FROM public.subject_topics WHERE subject_code=p_code AND theme=h.theme) THEN CONTINUE; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.map_adventure_themes WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code AND theme=h.theme) THEN
   pos:=pos+1;
   INSERT INTO public.map_adventure_themes(user_id,education_level,subject_code,subject,theme,order_number) VALUES(auth.uid(),p_level,p_code,p_subject,h.theme,pos);
  END IF;
 END LOOP;
 -- Assign missing legacy orders, not completed state.
 WITH ranked AS (SELECT id,row_number() OVER(ORDER BY theme,id)::integer r FROM public.map_adventure_themes WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code AND order_number IS NULL)
 UPDATE public.map_adventure_themes t SET order_number=pos+r.r FROM ranked r WHERE t.id=r.id;
 FOR h IN SELECT * FROM public.map_adventure_themes WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code ORDER BY order_number,id LOOP
  SELECT coalesce(max(order_number),0) INTO pos FROM public.map_adventure_topics WHERE theme_id=h.id;
  FOR c IN SELECT * FROM public.subject_topics WHERE subject_code=p_code AND theme=h.theme ORDER BY topic,id LOOP
   IF NOT EXISTS(SELECT 1 FROM public.map_adventure_topics WHERE user_id=auth.uid() AND education_level=p_level AND subject_topic_id=c.id) THEN
    pos:=pos+1;
    INSERT INTO public.map_adventure_topics(user_id,education_level,subject_code,subject,theme,topic,theme_id,subject_topic_id,order_number)
     VALUES(auth.uid(),p_level,p_code,p_subject,h.theme,c.topic,h.id,c.id,pos);
   END IF;
  END LOOP;
  WITH ranked AS (SELECT id,row_number() OVER(ORDER BY topic,id)::integer r FROM public.map_adventure_topics WHERE theme_id=h.id AND order_number IS NULL)
  UPDATE public.map_adventure_topics t SET order_number=pos+r.r FROM ranked r WHERE t.id=r.id;
  IF prev THEN
   UPDATE public.map_adventure_themes SET status='UNLOCKED' WHERE id=h.id AND status='LOCKED';
   UPDATE public.map_adventure_topics t SET material_status='UNLOCKED' WHERE t.theme_id=h.id AND t.material_status='LOCKED'
    AND NOT EXISTS(SELECT 1 FROM public.map_adventure_topics b WHERE b.theme_id=h.id AND (b.order_number,b.id)<(t.order_number,t.id) AND b.gatekeeper_status<>'COMPLETED');
  END IF;
  prev:=h.status='COMPLETED';
 END LOOP;
 UPDATE public.map_adventure_topics SET gatekeeper_status='UNLOCKED'
  WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code
  AND practice_status='COMPLETED' AND gatekeeper_status='LOCKED';
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_credit(p_points integer,p_xp integer,p_activity text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM 1 FROM public.user_wallet WHERE user_id=auth.uid() FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.user_wallet w JOIN public.map_adventure_status s USING(user_id) WHERE w.user_id=auth.uid() AND w.points<>s.points) THEN RAISE EXCEPTION 'Wallet/status balance conflict'; END IF;
 UPDATE public.user_wallet SET points=points+p_points WHERE user_id=auth.uid() AND points+p_points>=0;
 IF NOT FOUND THEN RAISE EXCEPTION 'Insufficient points'; END IF;
 UPDATE public.map_adventure_status SET points=points+p_points WHERE user_id=auth.uid();
 IF p_xp>0 THEN
  UPDATE public.profiles SET xp_score=xp_score+p_xp WHERE id=auth.uid();
 END IF;
 -- NULL activity is used for financial movements, not activity events.
 IF p_activity IS NOT NULL THEN
  INSERT INTO public.gamification_log(user_id,activity,xp_score) VALUES(auth.uid(),p_activity,p_xp);
 END IF;
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_progress(p_node uuid,p_stage text,p_stars integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE n public.map_adventure_topics%ROWTYPE; nickname text; best integer; delta integer;
BEGIN
 SELECT coalesce(nullif(btrim(p.nickname),''),nullif(btrim(p.full_name),''),'Siswa') INTO nickname FROM public.profiles p WHERE p.id=auth.uid();
 SELECT * INTO STRICT n FROM public.map_adventure_topics WHERE id=p_node AND user_id=auth.uid() FOR UPDATE;
 IF to_jsonb(n)->>(p_stage||'_status')='COMPLETED' THEN
  best:=coalesce((to_jsonb(n)->>(p_stage||'_stars'))::integer,0);
  delta:=greatest(best,p_stars)-best;
  IF delta>0 THEN
   EXECUTE format('UPDATE public.map_adventure_topics SET %I=$1 WHERE id=$2',p_stage||'_stars') USING best+delta,n.id;
   UPDATE public.map_adventure_status SET stars=stars+delta WHERE user_id=auth.uid();
   IF p_stage='gatekeeper' THEN
    UPDATE public.map_adventure_themes h SET stars=(SELECT coalesce(sum(gatekeeper_stars),0) FROM public.map_adventure_topics WHERE theme_id=h.id) WHERE h.id=n.theme_id;
   END IF;
  END IF;
  RETURN;
 END IF;
 IF to_jsonb(n)->>(p_stage||'_status') IS DISTINCT FROM 'UNLOCKED' THEN RAISE EXCEPTION 'Node locked'; END IF;
 best:=coalesce((to_jsonb(n)->>(p_stage||'_stars'))::integer,0);
 p_stars:=greatest(best,p_stars);
 delta:=p_stars-best;
 IF p_stage='material' THEN UPDATE public.map_adventure_topics SET material_status='COMPLETED',material_stars=3,material_completed_at=clock_timestamp(),practice_status='UNLOCKED' WHERE id=n.id;
 ELSIF p_stage='practice' THEN UPDATE public.map_adventure_topics SET practice_status='COMPLETED',practice_stars=p_stars,
  sidequest_status=CASE WHEN sidequest_status='LOCKED' THEN 'UNLOCKED' ELSE sidequest_status END,
  gatekeeper_status=CASE WHEN gatekeeper_status='LOCKED' THEN 'UNLOCKED' ELSE gatekeeper_status END WHERE id=n.id;
 ELSIF p_stage='sidequest' THEN UPDATE public.map_adventure_topics SET sidequest_status='COMPLETED',sidequest_stars=p_stars,mysterychest_status='UNLOCKED' WHERE id=n.id;
 ELSIF p_stage='gatekeeper' THEN
  UPDATE public.map_adventure_topics SET gatekeeper_status='COMPLETED',gatekeeper_stars=p_stars WHERE id=n.id;
  UPDATE public.map_adventure_themes h SET stars=(SELECT coalesce(sum(gatekeeper_stars),0) FROM public.map_adventure_topics WHERE theme_id=h.id) WHERE h.id=n.theme_id;
  UPDATE public.map_adventure_themes h SET status='COMPLETED',completed_at=clock_timestamp() WHERE h.id=n.theme_id
   AND h.status<>'COMPLETED'
   AND NOT EXISTS(SELECT 1 FROM public.map_adventure_topics WHERE theme_id=h.id AND gatekeeper_status<>'COMPLETED');
  IF FOUND THEN PERFORM private.mapadventure_credit(0,0,nickname||' selesai menjelajahi pulau '||n.theme); END IF;
 END IF;
 UPDATE public.map_adventure_status SET stars=stars+delta WHERE user_id=auth.uid();
 PERFORM private.mapadventure_credit(CASE WHEN p_stage IN('sidequest','gatekeeper') THEN 50 ELSE 25 END,CASE WHEN p_stage='sidequest' THEN 5 ELSE 1 END,
  nickname||' melewati '||CASE p_stage WHEN 'material' THEN 'Kemah Ilmu' WHEN 'practice' THEN 'Latihan' WHEN 'sidequest' THEN 'Misi Sampingan' ELSE 'Pos Penjaga' END||' di pulau '||n.theme);
 PERFORM private.mapadventure_seed(n.education_level,n.subject_code,n.subject);
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_guard_exam() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE ids uuid[]:='{}'; aid uuid; tagged boolean:=false; s private.mapadventure_sessions%ROWTYPE;
BEGIN
 IF TG_TABLE_NAME='exam_attempts' THEN
  IF TG_OP<>'INSERT' THEN ids:=array_append(ids,OLD.id); tagged:=OLD.gamification_app='MAPADVENTURE'; END IF;
  IF TG_OP<>'DELETE' THEN ids:=array_append(ids,NEW.id); tagged:=coalesce(tagged,false) OR NEW.gamification_app='MAPADVENTURE'; END IF;
 ELSE
  IF TG_OP<>'INSERT' THEN ids:=array_append(ids,OLD.attempt_id); END IF;
  IF TG_OP<>'DELETE' THEN ids:=array_append(ids,NEW.attempt_id); END IF;
 END IF;
 FOREACH aid IN ARRAY ids LOOP
  SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=aid;
  IF FOUND OR coalesce(tagged,false) OR EXISTS(SELECT 1 FROM public.exam_attempts WHERE id=aid AND gamification_app='MAPADVENTURE') THEN
   -- SecondChance/Ganti soal removed: stored answer rows are final, so DELETE stays forbidden.
   IF s.attempt_id IS NULL OR NOT s.writing_results OR s.result IS NOT NULL OR s.user_id IS DISTINCT FROM auth.uid()
    OR TG_OP='DELETE' THEN
    RAISE EXCEPTION 'Use MapAdventure RPC; immutable exam session' USING ERRCODE='42501'; END IF;
   IF TG_TABLE_NAME='exam_attempts' THEN
    IF NEW.id<>s.attempt_id OR NEW.user_id<>s.user_id OR NEW.attempt_type<>'GAMIFICATION' OR NEW.gamification_app IS DISTINCT FROM 'MAPADVENTURE' OR NEW.deadline_at IS NOT NULL THEN
     RAISE EXCEPTION 'Invalid MapAdventure exam identity' USING ERRCODE='42501'; END IF;
   END IF;
  END IF;
 END LOOP;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END $$;

-- Persistent first-visit deadlines; every visited slot expires even while away.
CREATE OR REPLACE FUNCTION private.mapadventure_complete(q jsonb,a jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF a IS NULL OR a='{}'::jsonb THEN RETURN false; END IF;
 IF q->>'type' IN('PG_TUNGGAL','PGK_MA') THEN
  RETURN jsonb_array_length(coalesce(a->'option_codes','[]'))>0 AND (q->>'type'<>'PG_TUNGGAL' OR jsonb_array_length(a->'option_codes')=1);
 END IF;
 RETURN q->>'type'='PGK_KATEGORI' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(q->'category_items') c WHERE NOT coalesce(a->'category_answers','{}') ? (c->>'item_number'));
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_draft_valid(q jsonb,a jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF jsonb_typeof(a) IS DISTINCT FROM 'object' OR EXISTS(SELECT 1 FROM jsonb_object_keys(a) k WHERE k NOT IN('option_codes','category_answers')) THEN RETURN false; END IF;
 IF q->>'type' IN('PG_TUNGGAL','PGK_MA') THEN
  IF a ? 'category_answers' OR jsonb_typeof(a->'option_codes') IS DISTINCT FROM 'array' THEN RETURN false; END IF;
  RETURN (q->>'type'<>'PG_TUNGGAL' OR jsonb_array_length(a->'option_codes')<=1)
   AND (SELECT count(*)=count(DISTINCT x) FROM jsonb_array_elements(a->'option_codes') x)
   AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(a->'option_codes') x WHERE jsonb_typeof(x)<>'string' OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(q->'options') o WHERE o->'option_code'=x));
 END IF;
 IF q->>'type'<>'PGK_KATEGORI' OR a ? 'option_codes' OR jsonb_typeof(a->'category_answers') IS DISTINCT FROM 'object' THEN RETURN false; END IF;
 RETURN NOT EXISTS(SELECT 1 FROM jsonb_each(a->'category_answers') e WHERE jsonb_typeof(e.value)<>'string' OR NOT EXISTS(
  SELECT 1 FROM jsonb_array_elements(q->'category_items') c, regexp_split_to_table(c->>'category_label','\s*/\s*') label
  WHERE c->>'item_number'=e.key AND upper(btrim(label))=upper(btrim(e.value#>>'{}'))));
END $$;

-- Retain/redefine the historical no-argument helper for safe upgrade; no global selection.
CREATE OR REPLACE FUNCTION private.mapadventure_state() RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$ SELECT private.mapadventure_state(NULL::uuid) $$;
REVOKE ALL ON FUNCTION private.mapadventure_state(),private.mapadventure_state(uuid) FROM PUBLIC,anon,authenticated;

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

-- Rich-text storage contract (independent of the older attribute-free client filter):
-- only the tags below; a[href], img[src,alt,width,height], sup/sub,
-- span[data-math,data-display]. Rendered KaTeX/MathML/SVG is NEVER stored/trusted.
-- URLs: ASCII http(s) with a DNS/IPv4-shaped host and optional 1-5 digit port,
-- or a single-leading-slash path (including '/'). Only the ASCII URL alphabet
-- below is accepted: no whitespace/controls, backslash, credentials/@, entities/&,
-- percent escapes of ANY kind (including nested encodings), or protocol-relative URLs.
-- This intentionally rejects even benign encoded URLs and '&' query separators;
-- callers must not decode/unescape rejected input or rely on client validation.
CREATE OR REPLACE FUNCTION private.learning_material_url_is_safe(p_value text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = pg_catalog AS $$
  SELECT coalesce(
    p_value ~* '^[a-z0-9._~:/?#=+!$(),;-]+$' AND (
      (left(p_value, 1) = '/' AND left(p_value, 2) <> '//') OR
      p_value ~* '^https?://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?([/?#][a-z0-9._~:/?#=+!$(),;-]*)?$'
    ), false)
$$;

-- Escape both text and attribute values. Preserve ONLY these six canonical
-- references, without decoding or recursively interpreting any entity. All other
-- ampersands become the canonical amp reference (unknown entities stay literal).
-- Quotes are escaped even in text; C0 except TAB/LF/CR and C1 controls are dropped.
-- Canonical references make the reconstructed HTML idempotent on subsequent edits.
CREATE OR REPLACE FUNCTION private.escape_learning_material_html(p_value text)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog AS $$
DECLARE
  s text := coalesce(p_value, ''); result text := ''; i integer := 1;
  c text; entity text; matched boolean;
BEGIN
  -- No markup/entity/quote/control can occur on this common path. Besides
  -- avoiding needless work, this keeps a maximum-sized plain lesson cheap.
  IF s !~ '[&<>"''[:cntrl:]]' AND s !~ U&'[\007F-\009F]' THEN RETURN s; END IF;
  WHILE i <= length(s) LOOP
    c := substr(s, i, 1);
    IF c = '&' THEN
      matched := false;
      FOREACH entity IN ARRAY ARRAY['&' || 'amp;', '&' || 'lt;', '&' || 'gt;',
        '&' || 'quot;', '&' || '#39;', '&' || 'nbsp;'] LOOP
        IF substr(s, i, length(entity)) = entity THEN
          result := result || entity; i := i + length(entity); matched := true; EXIT;
        END IF;
      END LOOP;
      IF matched THEN CONTINUE; END IF;
      result := result || '&' || 'amp;';
    ELSIF c = '<' THEN result := result || '&' || 'lt;';
    ELSIF c = '>' THEN result := result || '&' || 'gt;';
    ELSIF c = '"' THEN result := result || '&' || 'quot;';
    ELSIF c = '''' THEN result := result || '&' || '#39;';
    ELSIF ascii(c) >= 32 AND ascii(c) NOT BETWEEN 127 AND 159 OR c IN (E'\t', E'\n', E'\r') THEN
      result := result || c;
    END IF;
    i := i + 1;
  END LOOP;
  RETURN result;
END $$;

-- Keep vocabulary and limits in lockstep with learning-material.mjs.
CREATE OR REPLACE FUNCTION private.learning_material_math_is_safe(p_value text)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog AS $$
DECLARE
  commands constant text := 'frac|dfrac|tfrac|sqrt|pm|mp|times|div|cdot|le|ge|leq|geq|ne|neq|approx|equiv|infty|pi|theta|alpha|beta|gamma|delta|Delta|sigma|Sigma|omega|Omega|lambda|mu|rho|phi|varphi|sin|cos|tan|log|ln|exp|lim|sum|prod|int|left|right|big|Big|langle|rangle|lvert|rvert|lceil|rceil|lfloor|rfloor|overline|underline|vec|hat|bar|text|textasciicircum|mathrm|mathbf|mathit|mathbb|quad|qquad|begin|end|in|notin|subset|cup|cap|emptyset|forall|exists|rightarrow|Rightarrow|degree';
BEGIN
  RETURN coalesce(length(btrim(p_value)) > 0 AND length(p_value) <= 4096 AND octet_length(p_value) <= 8192
    AND p_value !~ '[<>[:cntrl:]]' AND p_value !~ U&'[\007F-\009F]'
    AND regexp_replace(p_value, '&(amp;|lt;|gt;|quot;|#39;|nbsp;)', '', 'g') !~ '&'
    AND regexp_replace(p_value, E'\\\\(' || commands || ')(?![A-Za-z])', '', 'g') !~ E'\\\\[A-Za-z]+', false);
END $$;

-- Quote-aware tokenizer, not HTML regex replacement. Unterminated tags/quotes
-- discard the remaining input. Structurally malformed tags are dropped whole;
-- unknown tags are unwrapped. Comments and raw/foreign subtrees are discarded,
-- including their contents; an unclosed subtree discards the remaining input.
-- Every emitted tag/attribute is reconstructed; input markup is never copied.
CREATE OR REPLACE FUNCTION private.sanitize_learning_material(p_value text)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog AS $$
DECLARE
  s text := coalesce(p_value, ''); n integer := length(s); i integer := 1;
  j integer; k integer; start_at integer; finish integer; c text; quote_char text;
  tag text; attr text; val text; result text := ''; attrs jsonb;
  closing boolean; self_closing boolean; valid boolean; spaced boolean;
  seen text[]; drop_tag text := ''; drop_depth integer := 0;
  allowed constant text[] := ARRAY['p','br','b','strong','i','em','u','ul','ol','li',
    'h1','h2','h3','h4','h5','h6','blockquote','div','table','thead','tbody','tfoot','tr','th','td','a','img','sup','sub','span'];
  raw_tags constant text[] := ARRAY['script','style','svg','math','iframe','object','embed',
    'template','textarea','title','xmp','noembed','noframes','noscript','plaintext'];
BEGIN
  WHILE i <= n LOOP
    IF substr(s, i, 1) <> '<' THEN
      j := strpos(substr(s, i), '<');
      IF j = 0 THEN j := n + 1; ELSE j := i + j - 1; END IF;
      IF drop_depth = 0 THEN
        result := result || private.escape_learning_material_html(substr(s, i, j - i));
      END IF;
      i := j; CONTINUE;
    END IF;
    IF substr(s, i, 4) = '<!--' THEN
      j := strpos(substr(s, i + 4), '-->');
      IF j = 0 THEN EXIT; END IF;
      i := i + 4 + j + 2; CONTINUE;
    END IF;

    -- Find '>' only outside quotes. Backslashes do NOT escape HTML quotes.
    j := i + 1; quote_char := ''; valid := true;
    WHILE j <= n LOOP
      c := substr(s, j, 1);
      IF quote_char <> '' THEN
        IF c = quote_char THEN quote_char := ''; END IF;
      ELSIF c IN ('"', '''') THEN quote_char := c;
      ELSIF c = '>' THEN EXIT;
      ELSIF c = '<' THEN valid := false;
      END IF;
      j := j + 1;
    END LOOP;
    IF j > n THEN EXIT; END IF;
    finish := j; k := i + 1; i := j + 1;
    closing := substr(s, k, 1) = '/';
    IF closing THEN k := k + 1; END IF;
    start_at := k;
    WHILE k < finish AND substr(s, k, 1) ~ '^[A-Za-z0-9]$' LOOP k := k + 1; END LOOP;
    tag := lower(substr(s, start_at, k - start_at));
    IF tag = '' OR substr(tag, 1, 1) !~ '^[a-z]$'
       OR (k < finish AND substr(s, k, 1) NOT IN (' ', E'\t', E'\n', E'\r', E'\f', '/')) THEN
      CONTINUE;
    END IF;

    -- Recognize raw names before attribute validation: even <script/bad> drops
    -- its contents. Nested same-name subtrees are counted conservatively.
    IF drop_depth > 0 THEN
      IF tag = drop_tag THEN
        IF closing THEN drop_depth := drop_depth - 1;
        ELSE drop_depth := drop_depth + 1; END IF;
      END IF;
      CONTINUE;
    END IF;
    IF NOT closing AND tag = ANY(raw_tags) THEN
      drop_tag := tag; drop_depth := 1; CONTINUE;
    END IF;
    IF NOT (tag = ANY(allowed)) THEN CONTINUE; END IF;
    attrs := '{}'::jsonb; seen := ARRAY[]::text[]; self_closing := false;
    WHILE k < finish LOOP
      start_at := k;
      WHILE k < finish AND substr(s, k, 1) IN (' ', E'\t', E'\n', E'\r', E'\f') LOOP k := k + 1; END LOOP;
      spaced := k > start_at;
      IF k = finish THEN EXIT; END IF;
      IF substr(s, k, 1) = '/' AND k = finish - 1 THEN self_closing := true; k := finish; EXIT; END IF;
      IF closing OR NOT spaced THEN valid := false; EXIT; END IF;
      start_at := k;
      WHILE k < finish AND substr(s, k, 1) ~ '^[A-Za-z0-9_:-]$' LOOP k := k + 1; END LOOP;
      attr := lower(substr(s, start_at, k - start_at));
      IF attr = '' OR attr = ANY(seen) THEN valid := false; EXIT; END IF;
      seen := array_append(seen, attr);
      WHILE k < finish AND substr(s, k, 1) IN (' ', E'\t', E'\n', E'\r', E'\f') LOOP k := k + 1; END LOOP;
      IF substr(s, k, 1) <> '=' THEN
        -- Boolean attributes are not part of the output vocabulary. Restore the
        -- delimiter so the next attribute still has to be whitespace-separated.
        k := start_at + length(attr); CONTINUE;
      END IF;
      k := k + 1;
      WHILE k < finish AND substr(s, k, 1) IN (' ', E'\t', E'\n', E'\r', E'\f') LOOP k := k + 1; END LOOP;
      IF k >= finish THEN valid := false; EXIT; END IF;
      quote_char := substr(s, k, 1);
      IF quote_char IN ('"', '''') THEN
        k := k + 1; start_at := k;
        WHILE k < finish AND substr(s, k, 1) <> quote_char LOOP k := k + 1; END LOOP;
        IF k >= finish THEN valid := false; EXIT; END IF;
        val := substr(s, start_at, k - start_at); k := k + 1;
      ELSE
        start_at := k;
        WHILE k < finish AND substr(s, k, 1) NOT IN (' ', E'\t', E'\n', E'\r', E'\f') LOOP
          IF substr(s, k, 1) IN ('"', '''', '<', '=', '`') THEN valid := false; END IF;
          k := k + 1;
        END LOOP;
        val := substr(s, start_at, k - start_at);
      END IF;
      IF (tag = 'a' AND attr = 'href') OR (tag = 'img' AND attr = 'src') THEN
        IF private.learning_material_url_is_safe(val) THEN attrs := attrs || jsonb_build_object(attr, val); END IF;
      ELSIF tag = 'span' AND attr = 'data-math' AND private.learning_material_math_is_safe(val) THEN
        attrs := attrs || jsonb_build_object(attr, private.escape_learning_material_html(val));
      ELSIF tag = 'span' AND attr = 'data-display' AND val IN ('inline', 'display') THEN
        attrs := attrs || jsonb_build_object(attr, val);
      ELSIF tag = 'img' AND attr = 'alt' THEN
        attrs := attrs || jsonb_build_object(attr, private.escape_learning_material_html(val));
      ELSIF tag = 'img' AND attr IN ('width', 'height') AND val ~ '^[1-9][0-9]{0,3}$' THEN
        attrs := attrs || jsonb_build_object(attr, val);
      END IF;
    END LOOP;
    IF NOT valid THEN CONTINUE; END IF;
    IF closing THEN
      IF tag NOT IN ('br', 'img') AND NOT self_closing THEN result := result || '</' || tag || '>'; END IF;
      CONTINUE;
    END IF;
    IF tag = 'img' AND NOT (attrs ? 'src') THEN CONTINUE; END IF;
    result := result || '<' || tag;
    IF tag = 'span' AND NOT (attrs ? 'data-math' AND attrs ? 'data-display') THEN
      attrs := attrs - 'data-math' - 'data-display';
    END IF;
    FOREACH attr IN ARRAY ARRAY['href','src','alt','width','height','data-math','data-display'] LOOP
      -- URL/dimension alphabets need no escaping; alt was escaped above.
      IF attrs ? attr THEN result := result || ' ' || attr || '="' || (attrs ->> attr) || '"'; END IF;
    END LOOP;
    result := result || '>';
    IF self_closing AND tag NOT IN ('br', 'img') THEN result := result || '</' || tag || '>'; END IF;
  END LOOP;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION private.master_topic_material_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  -- Only touched material is normalized; editing other fields retains existing values.
  IF TG_OP = 'INSERT' OR NEW.learning_material IS DISTINCT FROM OLD.learning_material THEN
    IF octet_length(coalesce(NEW.learning_material, '')) > 262144 THEN
      RAISE EXCEPTION 'Materi maksimal 256 KiB.' USING ERRCODE = '22023';
    END IF;
    NEW.learning_material := private.sanitize_learning_material(NEW.learning_material);
  END IF;
  NEW.learning_material_url := coalesce(NEW.learning_material_url, '');
  IF NEW.icon IS DISTINCT FROM OLD.icon AND coalesce(NEW.icon, '') <> ''
     AND NEW.icon !~* '^(https?://[^[:space:]\\]+|/[^/\\[:space:]][^\\[:space:]]*)$' THEN
    RAISE EXCEPTION 'URL ikon tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF NEW.learning_material_url IS DISTINCT FROM OLD.learning_material_url AND NEW.learning_material_url <> ''
     AND NEW.learning_material_url !~* '^(https?://[^[:space:]\\]+|/[^/\\[:space:]][^\\[:space:]]*)$' THEN
    RAISE EXCEPTION 'URL materi tidak valid.' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.master_topic_material_guard() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.master_setting_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  IF NEW.id IS DISTINCT FROM OLD.id AND TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'UUID settings tidak dapat diubah.' USING ERRCODE = '22023';
  END IF;
  IF nullif(btrim(NEW."group"), '') IS NULL OR nullif(btrim(NEW.name), '') IS NULL
    OR NEW.value IS NULL OR NEW.options IS NULL OR NEW.description IS NULL
    OR NEW.type IS NULL OR NEW.type NOT IN ('BOOL', 'TEXT', 'OPTIONS') THEN
    RAISE EXCEPTION 'Grup/nama wajib diisi dan tipe harus BOOL, TEXT, atau OPTIONS.' USING ERRCODE = '22023';
  END IF;
  IF NEW.type = 'BOOL' AND NEW.value NOT IN ('0', '1') THEN
    RAISE EXCEPTION 'Nilai BOOL harus berupa teks 0 atau 1.' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.master_setting_guard() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.validate_admin_profile_school()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  -- Preserve existing non-admin workflows and authorization.
  IF NOT coalesce(private.is_super_admin(), false) THEN
    RETURN NEW;
  END IF;
  -- Legacy inconsistencies do not prevent unrelated profile edits.
  IF TG_OP = 'UPDATE' THEN
    IF NEW.school_id IS NOT DISTINCT FROM OLD.school_id
       AND NEW.education_level IS NOT DISTINCT FROM OLD.education_level THEN
      RETURN NEW;
    END IF;
  END IF;
  -- Null remains an optional, unlinked school.
  IF NEW.school_id IS NULL THEN RETURN NEW; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.schools s
    JOIN public.school_types st ON st.id = s.school_type_id
    WHERE s.id = NEW.school_id
      AND nullif(lower(btrim(NEW.education_level)), '') IS NOT NULL
      AND lower(btrim(st.education_level_id)) = lower(btrim(NEW.education_level))
  ) THEN
    RAISE EXCEPTION 'Sekolah tidak tersedia atau tidak sesuai jenjang pendidikan.' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.validate_admin_profile_school() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_competency_level(p_score numeric)
RETURNS text
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = pg_catalog
AS $$
  SELECT CASE
    WHEN p_score >= 80 THEN 'KUAT'
    WHEN p_score >= 60 THEN 'CUKUP'
    WHEN p_score >= 0 THEN 'KURANG'
    ELSE 'NA'
  END;
$$;

CREATE OR REPLACE FUNCTION public.generate_student_competency(p_user_id uuid, p_subject text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  v_user_id uuid := COALESCE(p_user_id, auth.uid());
  v_actor uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL OR v_actor IS NULL THEN
    RAISE EXCEPTION 'User tidak ditemukan.' USING ERRCODE = '42501';
  END IF;
  IF v_user_id IS DISTINCT FROM v_actor
     AND NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Tidak berwenang membuat kompetensi siswa.' USING ERRCODE = '42501';
  END IF;
  PERFORM private.generate_student_competency(v_user_id, p_subject);

  INSERT INTO public.user_states (user_id, "group", name, value)
  VALUES (v_user_id, 'COMPETENCY', btrim(p_subject), NULL)
  ON CONFLICT (user_id, "group", name) DO NOTHING;
END;
$$;

CREATE OR REPLACE FUNCTION public.generate_school_competency(
  p_school_id uuid,
  p_subject text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_school_id uuid := p_school_id;
  v_account_type text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_subject IS NULL OR btrim(p_subject) = '' THEN
    RAISE EXCEPTION 'Subject wajib diisi.' USING ERRCODE = '22023';
  END IF;

  IF v_school_id IS NULL THEN
    SELECT p.account_type, p.school_id
    INTO v_account_type, v_school_id
    FROM public.profiles p
    WHERE p.id = v_actor;
    IF v_account_type IS DISTINCT FROM 'SCHOOL' OR v_school_id IS NULL THEN
      RAISE EXCEPTION 'Akun bukan akun sekolah yang valid.' USING ERRCODE = '42501';
    END IF;
  END IF;

  PERFORM private.school_require(v_school_id, true);

  DELETE FROM public.school_competency
  WHERE school_id = v_school_id AND subject_name = btrim(p_subject);

  INSERT INTO public.school_competency (
    school_id, subject_name, theme, topic, no_of_students,
    no_of_valid_scores, average_score, competency_level
  )
  SELECT
    v_school_id,
    btrim(p_subject),
    qt.theme,
    qt.topic,
    COALESCE(stats.students, 0),
    COALESCE(stats.valid_scores, 0),
    stats.average_score,
    public.get_competency_level(stats.average_score)
  FROM public.subject_topics qt
  LEFT JOIN LATERAL (
    SELECT
      count(*)::integer AS students,
      count(*) FILTER (WHERE s.score IS NOT NULL)::integer AS valid_scores,
      avg(s.score) FILTER (WHERE s.score IS NOT NULL) AS average_score
    FROM (
      SELECT
        ea.user_id,
        sum(
          CASE WHEN private.exam_answer_is_correct(
            qv.id, q.question_type, aa.answer_payload
          ) THEN 1 ELSE 0 END
        )::numeric * 100 / NULLIF(count(*), 0) AS score
      FROM public.exam_attempt_answers aa
      JOIN public.exam_attempts ea ON ea.id = aa.attempt_id
      JOIN public.exam_attempt_questions eaq
        ON eaq.attempt_id = aa.attempt_id
       AND eaq.question_id = aa.question_id
      JOIN public.questions q ON q.id = eaq.question_id
      JOIN public.question_versions qv ON qv.id = eaq.question_version_id
      JOIN public.profiles p ON p.id = ea.user_id
      WHERE p.school_id = v_school_id
        AND ea.attempt_status = 'SUBMITTED'
        AND ea.subject_name = btrim(p_subject)
        AND q.theme = qt.theme
        AND q.topic = qt.topic
        AND aa.answered_at IS NOT NULL
      GROUP BY ea.user_id
    ) s
  ) stats ON true
  WHERE qt.subject_code = btrim(p_subject);
END;
$$;

-- ============================================================
-- 2. private.generate_student_competency (body kanonik, kolom dibetulkan)
-- ============================================================
CREATE OR REPLACE FUNCTION private.generate_student_competency(p_user_id uuid, p_subject text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE v_user_id uuid := p_user_id;
BEGIN
  IF v_user_id IS NULL OR p_subject IS NULL OR btrim(p_subject) = '' THEN
    RAISE EXCEPTION 'User dan subject wajib diisi.' USING ERRCODE = '22023';
  END IF;
  PERFORM pg_advisory_xact_lock(
    hashtextextended('student_competency:' || v_user_id::text || ':' || btrim(p_subject), 0)
  );

  DELETE FROM public.student_competency
  WHERE user_id = v_user_id AND subject = btrim(p_subject);

  INSERT INTO public.student_competency (
    user_id, subject, theme, topic, no_of_questions,
    correct_answers, score, competency_level
  )
  SELECT
    v_user_id,
    btrim(p_subject),
    qt.theme,
    qt.topic,
    COALESCE(stats.answered, 0),
    COALESCE(stats.correct, 0),
    CASE WHEN COALESCE(stats.answered, 0) > 0
      THEN stats.correct::numeric * 100 / stats.answered
      ELSE NULL
    END,
    public.get_competency_level(
      CASE WHEN COALESCE(stats.answered, 0) > 0
        THEN stats.correct::numeric * 100 / stats.answered
        ELSE NULL
      END
    )
  FROM (
    SELECT DISTINCT theme, topic, subject_code
    FROM public.subject_topics
    WHERE subject_code = btrim(p_subject)
  ) qt
  LEFT JOIN LATERAL (
    SELECT
      count(*)::integer AS answered,
      count(*) FILTER (
        WHERE private.exam_answer_is_correct(
          qv.id, q.question_type, aa.answer_payload
        )
      )::integer AS correct
    FROM public.exam_attempt_answers aa
    JOIN public.exam_attempts ea ON ea.id = aa.attempt_id
    JOIN public.exam_attempt_questions eaq
      ON eaq.attempt_id = aa.attempt_id
     AND eaq.question_id = aa.question_id
    JOIN public.questions q ON q.id = eaq.question_id
    JOIN public.question_versions qv ON qv.id = eaq.question_version_id
    WHERE ea.user_id = v_user_id
      AND ea.attempt_status = 'SUBMITTED'
      AND q.subject_code = btrim(p_subject)
      AND q.theme = qt.theme
      AND q.topic = qt.topic
      AND aa.answered_at IS NOT NULL
  ) stats ON true
  WHERE qt.subject_code = btrim(p_subject);
END;
$$;

CREATE OR REPLACE FUNCTION private.initialize_student_competency()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  v_subject text;
  v_level text := NULLIF(lower(btrim(NEW.education_level)), '');
BEGIN
  IF upper(btrim(COALESCE(NEW.account_type, ''))) IS DISTINCT FROM 'STUDENT' THEN
    RETURN NEW;
  END IF;
  IF v_level IS NULL THEN
    RETURN NEW;
  END IF;
  FOR v_subject IN
    SELECT DISTINCT btrim(t.subject_code) FROM public.subject_topics t
    JOIN public.subjects s ON s.subject_code = t.subject_code
    WHERE NULLIF(btrim(t.subject_code), '') IS NOT NULL
      AND lower(btrim(s.education_level_id)) = v_level
    ORDER BY 1
  LOOP
    PERFORM private.generate_student_competency(NEW.id, v_subject);
  END LOOP;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.initialize_student_competency() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.recalc_student_competency(
  p_user_uid uuid,
  p_exam_attempt_uid uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_attempt record;
  v_subject text;
  v_has_rows boolean;
  v_summary_score text;
BEGIN
  IF p_user_uid IS NULL OR p_exam_attempt_uid IS NULL THEN
    RAISE EXCEPTION 'p_user_uid dan p_exam_attempt_uid wajib diisi.' USING ERRCODE = '22023';
  END IF;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_user_uid IS DISTINCT FROM v_actor
     AND NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Tidak berwenang mengubah kompetensi siswa.' USING ERRCODE = '42501';
  END IF;

  SELECT ea.user_id, ea.attempt_status
  INTO v_attempt
  FROM public.exam_attempts ea
  WHERE ea.id = p_exam_attempt_uid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi ujian tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;
  IF v_attempt.user_id IS DISTINCT FROM p_user_uid THEN
    RAISE EXCEPTION 'Sesi ujian bukan milik siswa ini.' USING ERRCODE = '42501';
  END IF;
  IF v_attempt.attempt_status <> 'SUBMITTED' THEN
    RAISE EXCEPTION 'Kompetensi hanya dapat dihitung ulang untuk sesi yang sudah disubmit.';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('student_competency:recalc:' || p_user_uid::text, 0)
  );

  SELECT EXISTS (
    SELECT 1 FROM public.student_competency WHERE user_id = p_user_uid
  )
  INTO v_has_rows;

  IF NOT v_has_rows THEN
    -- Generate penuh per subject yang muncul di attempt ini.
    FOR v_subject IN
      SELECT DISTINCT q.subject_code
      FROM public.exam_attempt_questions eaq
      JOIN public.questions q ON q.id = eaq.question_id
      WHERE eaq.attempt_id = p_exam_attempt_uid
        AND q.subject_code IS NOT NULL
    LOOP
      PERFORM public.generate_student_competency(p_user_uid, v_subject);
    END LOOP;
  ELSE
    -- Update incremental per subject/theme/topic yang disentuh attempt ini.
    INSERT INTO public.student_competency (
      user_id, subject, theme, topic, no_of_questions,
      correct_answers, score, competency_level
    )
    SELECT
      p_user_uid,
      stats.subject_code,
      stats.theme,
      stats.topic,
      stats.answered,
      stats.correct,
      CASE WHEN stats.answered > 0
        THEN stats.correct::numeric * 100 / stats.answered
        ELSE NULL
      END,
      public.get_competency_level(
        CASE WHEN stats.answered > 0
          THEN stats.correct::numeric * 100 / stats.answered
          ELSE NULL
        END
      )
    FROM (
      SELECT
        q.subject_code,
        q.theme,
        q.topic,
        count(*)::integer AS answered,
        count(*) FILTER (
          WHERE private.exam_answer_is_correct(
            qv.id, q.question_type, aa.answer_payload
          )
        )::integer AS correct
      FROM public.exam_attempt_answers aa
      JOIN public.exam_attempt_questions eaq
        ON eaq.attempt_id = aa.attempt_id
       AND eaq.question_id = aa.question_id
      JOIN public.questions q ON q.id = eaq.question_id
      JOIN public.question_versions qv ON qv.id = eaq.question_version_id
      WHERE aa.attempt_id = p_exam_attempt_uid
        AND aa.answered_at IS NOT NULL
        AND q.subject_code IS NOT NULL
        AND q.theme IS NOT NULL
        AND q.topic IS NOT NULL
      GROUP BY q.subject_code, q.theme, q.topic
    ) stats
    ON CONFLICT (user_id, subject, theme, topic) DO UPDATE
    SET
      no_of_questions = student_competency.no_of_questions + EXCLUDED.no_of_questions,
      correct_answers = student_competency.correct_answers + EXCLUDED.correct_answers,
      score = (student_competency.correct_answers + EXCLUDED.correct_answers)::numeric * 100
            / NULLIF(student_competency.no_of_questions + EXCLUDED.no_of_questions, 0),
      competency_level = public.get_competency_level(
        (student_competency.correct_answers + EXCLUDED.correct_answers)::numeric * 100
        / NULLIF(student_competency.no_of_questions + EXCLUDED.no_of_questions, 0)
      );
  END IF;

  -- Hitung nilai kompetensi per mapel yang disentuh attempt ini dan simpan ke user_states.
  FOR v_subject IN
    SELECT DISTINCT q.subject_code
    FROM public.exam_attempt_questions eaq
    JOIN public.questions q ON q.id = eaq.question_id
    WHERE eaq.attempt_id = p_exam_attempt_uid
      AND q.subject_code IS NOT NULL
  LOOP
    v_summary_score := public.recalc_student_overall_competency(p_user_uid, v_subject)::text;

    INSERT INTO public.user_states (user_id, "group", name, value)
    VALUES (p_user_uid, 'COMPETENCY', v_subject, v_summary_score)
    ON CONFLICT (user_id, "group", name) DO UPDATE
    SET value = EXCLUDED.value,
        updated_at = now(),
        updated_by = auth.uid();
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.recalc_school_competency(
  p_school_uid uuid,
  p_exam_attempt_uid uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_attempt record;
  v_subject text;
  v_has_rows boolean;
BEGIN
  IF p_school_uid IS NULL OR p_exam_attempt_uid IS NULL THEN
    RAISE EXCEPTION 'p_school_uid dan p_exam_attempt_uid wajib diisi.' USING ERRCODE = '22023';
  END IF;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  -- Aktor harus anggota aktif sekolah (role apa pun, termasuk siswa yang
  -- tryout-nya baru disubmit) atau super admin. Fungsi ini hanya menulis
  -- agregat turunan dari data sekolahnya sendiri.
  -- Managed students are profile-linked, not school operator memberships.
  IF EXISTS (SELECT 1 FROM public.profiles p JOIN public.exam_attempts e ON e.user_id=p.id
    JOIN public.schools school ON school.id=p.school_id
    WHERE p.id=v_actor AND p.is_managed IS TRUE
      AND upper(btrim(p.account_type))='STUDENT' AND p.account_status='active'
      AND p.school_id=p_school_uid AND school.status='active'
      AND e.id=p_exam_attempt_uid AND e.attempt_status='SUBMITTED') THEN
    PERFORM private.school_actor();
    PERFORM 1 FROM public.schools WHERE id=p_school_uid AND status='active' FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'School access denied' USING ERRCODE='42501'; END IF;
  ELSE
    PERFORM private.school_require(p_school_uid);
  END IF;

  SELECT ea.user_id, ea.attempt_status, p.school_id
  INTO v_attempt
  FROM public.exam_attempts ea
  JOIN public.profiles p ON p.id = ea.user_id
  WHERE ea.id = p_exam_attempt_uid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi ujian tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;
  IF v_attempt.attempt_status <> 'SUBMITTED' THEN
    RAISE EXCEPTION 'Kompetensi hanya dapat dihitung ulang untuk sesi yang sudah disubmit.';
  END IF;
  IF v_attempt.school_id IS DISTINCT FROM p_school_uid THEN
    RAISE EXCEPTION 'Sesi ujian bukan milik siswa sekolah ini.' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('school_competency:recalc:' || p_school_uid::text, 0)
  );

  SELECT EXISTS (
    SELECT 1 FROM public.school_competency WHERE school_id = p_school_uid
  )
  INTO v_has_rows;

  IF NOT v_has_rows THEN
    -- Generate penuh per subject yang muncul di attempt ini.
    FOR v_subject IN
      SELECT DISTINCT q.subject_code
      FROM public.exam_attempt_questions eaq
      JOIN public.questions q ON q.id = eaq.question_id
      WHERE eaq.attempt_id = p_exam_attempt_uid
        AND q.subject_code IS NOT NULL
    LOOP
      PERFORM private.generate_school_competency(p_school_uid, v_subject);
    END LOOP;
    RETURN;
  END IF;

  -- Hitung ulang penuh (idempoten) dari student_competency siswa sekolah ini:
  -- total siswa, siswa berskor non-NULL (termasuk 0), rata-rata skor valid, lalu level kompetensi.
  INSERT INTO public.school_competency (
    school_id, subject_name, theme, topic, no_of_students,
    no_of_valid_scores, average_score, competency_level
  )
  SELECT
    p_school_uid,
    stats.subject,
    stats.theme,
    stats.topic,
    stats.students,
    stats.valid_scores,
    stats.average_score,
    public.get_competency_level(stats.average_score)
  FROM (
    SELECT
      sc.subject AS subject,
      sc.theme,
      sc.topic,
      count(DISTINCT sc.user_id)::integer AS students,
      count(DISTINCT sc.user_id) FILTER (WHERE sc.score IS NOT NULL)::integer AS valid_scores,
      avg(sc.score) FILTER (WHERE sc.score IS NOT NULL) AS average_score
    FROM public.student_competency sc
    JOIN public.profiles p ON p.id = sc.user_id AND p.school_id = p_school_uid
    GROUP BY sc.subject, sc.theme, sc.topic
  ) stats
  ON CONFLICT (school_id, subject_name, theme, topic) DO UPDATE
  SET
    no_of_students = EXCLUDED.no_of_students,
    no_of_valid_scores = EXCLUDED.no_of_valid_scores,
    average_score = EXCLUDED.average_score,
    competency_level = EXCLUDED.competency_level;
END;
$$;

CREATE OR REPLACE FUNCTION private.is_game_exam_attempt(p_attempt_id uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE rel text; linked boolean;
BEGIN
  IF EXISTS(SELECT 1 FROM public.exam_attempts WHERE id=p_attempt_id AND attempt_type='GAMIFICATION') THEN
    RETURN true;
  END IF;
  -- -- No need to check older game attempts with legacy tags, we clean up the data
  -- FOREACH rel IN ARRAY ARRAY['private.bossfight_sessions','private.virtualpet_sessions','private.mapadventure_sessions'] LOOP
  --   IF to_regclass(rel) IS NOT NULL THEN
  --     EXECUTE format('SELECT EXISTS(SELECT 1 FROM %s WHERE attempt_id=$1)',rel)
  --       INTO linked USING p_attempt_id;
  --     IF linked THEN RETURN true; END IF;
  --   END IF;
  -- END LOOP;
  RETURN false;
END $$;

CREATE OR REPLACE FUNCTION private.subject_session_conflict(p_user_id uuid,p_grade integer,p_subject text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE a public.exam_attempts%ROWTYPE; conflict jsonb; game boolean;
BEGIN
  -- Internal only. Callers validate actor/access and share this lock with starts.
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:'||p_user_id::text,0));
  FOR a IN SELECT * FROM public.exam_attempts
    WHERE user_id=p_user_id AND grade=p_grade AND subject_name=p_subject AND attempt_status='IN_PROGRESS'
    ORDER BY started_at DESC,id FOR UPDATE
  LOOP
    -- no need to call is_game_exam_attempt. filter based on attempt_type is enough
    IF a.attempt_type='TRYOUT' AND a.started_at IS NOT NULL
       AND a.duration_minutes>0
       AND a.started_at+a.duration_minutes*interval '1 minute'<=clock_timestamp() THEN
      UPDATE public.exam_attempts SET attempt_status='EXPIRED' WHERE id=a.id;
      CONTINUE;
    END IF;

    -- Game sessions (GAMIFICATION) do not block generic CBT/exercise sessions.
    IF a.attempt_type='GAMIFICATION' THEN
      CONTINUE;
    END IF;

    IF conflict IS NULL THEN
      conflict:=jsonb_build_object('status','SUBJECT_SESSION_ACTIVE','reason','EXISTING_SESSION',
        'existing_session',jsonb_build_object('attempt_id',a.id,'attempt_type',a.attempt_type,
          'subject_name',a.subject_name,'tka_code',a.tka_code,
          'can_resume',a.attempt_type IN('EXERCISE','ASSIGNMENT') OR (a.attempt_type='TRYOUT' AND a.tka_code IS NOT NULL)));
    END IF;
  END LOOP;
  RETURN conflict;
END $$;

-- ============================================================
-- 4. public.get_student_results (v1; body kanonik, kolom dibetulkan)
-- ============================================================
CREATE OR REPLACE FUNCTION public.get_student_results(p_user_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_actor_type text;
  v_actor_school uuid;
  v_target uuid;
  v_target_type text;
  v_target_name text;
  v_target_school uuid;
  v_target_level text;
  v_students jsonb := '[]'::jsonb;
  v_subjects jsonb := '[]'::jsonb;
  v_attempts jsonb := '[]'::jsonb;
  v_competency jsonb := '[]'::jsonb;
  v_subject record;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(btrim(p.account_type)), p.school_id
    INTO v_actor_type, v_actor_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_actor_type IS NULL THEN
    RAISE EXCEPTION 'Profil akun tidak ditemukan.' USING ERRCODE = '42501';
  END IF;

  -- Akun siswa selalu membaca dirinya sendiri; sekolah/admin wajib menyebut target.
  -- v_actor_type sudah lowercase (lihat SELECT di atas), jadi literal pembanding ikut lowercase.
  v_target := COALESCE(
    p_user_id,
    CASE WHEN v_actor_type IN ('school', 'admin') THEN NULL ELSE v_actor END
  );

  IF v_target IS NOT NULL AND v_target <> v_actor THEN
    IF v_actor_type = 'admin' THEN
      NULL;
    ELSIF v_actor_type = 'school' AND v_actor_school IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.profiles t
        WHERE t.id = v_target
          AND lower(btrim(t.account_type)) = 'student'
          AND t.school_id = v_actor_school
      ) THEN
        RAISE EXCEPTION 'Siswa berada di luar sekolahmu.' USING ERRCODE = '42501';
      END IF;
    ELSE
      RAISE EXCEPTION 'Tidak berwenang melihat hasil siswa lain.' USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Daftar siswa hanya disertakan untuk akun sekolah/admin sebagai sumber pemilih.
  IF v_actor_type = 'school' AND v_actor_school IS NOT NULL THEN
    SELECT COALESCE(jsonb_agg(row_to_json(s)::jsonb ORDER BY s.full_name, s.id), '[]'::jsonb)
      INTO v_students
    FROM (
      SELECT p.id, nullif(btrim(p.full_name), '') AS full_name, p.nisn,
             lower(btrim(coalesce(p.education_level, ''))) AS education_level
      FROM public.profiles p
      WHERE lower(btrim(p.account_type)) = 'student'
        AND p.school_id = v_actor_school
    ) s;
  ELSIF v_actor_type = 'admin' THEN
    SELECT COALESCE(jsonb_agg(row_to_json(s)::jsonb ORDER BY s.full_name, s.id), '[]'::jsonb)
      INTO v_students
    FROM (
      SELECT p.id, nullif(btrim(p.full_name), '') AS full_name, p.nisn,
             lower(btrim(coalesce(p.education_level, ''))) AS education_level
      FROM public.profiles p
      WHERE lower(btrim(p.account_type)) = 'student'
      ORDER BY p.full_name, p.id
      LIMIT 500
    ) s;
  END IF;

  -- Sekolah/admin yang belum memilih siswa memperoleh daftar siswa saja.
  IF v_target IS NULL THEN
    RETURN jsonb_build_object(
      'viewer', NULL,
      'students', v_students,
      'subjects', '[]'::jsonb,
      'attempts', '[]'::jsonb,
      'competency', '[]'::jsonb
    );
  END IF;

  SELECT lower(btrim(p.account_type)), nullif(btrim(p.full_name), ''), p.school_id,
         lower(btrim(coalesce(p.education_level, '')))
    INTO v_target_type, v_target_name, v_target_school, v_target_level
  FROM public.profiles p
  WHERE p.id = v_target;

  IF v_target_type IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Hasil hanya tersedia untuk akun siswa.' USING ERRCODE = '22023';
  END IF;

  IF v_target_level IN ('sd', 'smp', 'sma') THEN
    SELECT COALESCE(jsonb_agg(row_to_json(x)::jsonb ORDER BY x.name, x.subject_code), '[]'::jsonb)
      INTO v_subjects
    FROM (
      SELECT s.name, s.subject_code
      FROM public.subjects s
      WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
             OR s.subject_code ILIKE '%-' || v_target_level)
        AND COALESCE(s.is_active, true)
    ) x;

    FOR v_subject IN
      SELECT s.subject_code
      FROM public.subjects s
      WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
             OR s.subject_code ILIKE '%-' || v_target_level)
        AND COALESCE(s.is_active, true)
    LOOP
      IF NOT EXISTS (
        SELECT 1
        FROM public.student_competency sc
        WHERE sc.user_id = v_target
          AND sc.subject = v_subject.subject_code
      ) THEN
        PERFORM private.generate_student_competency(v_target, v_subject.subject_code);
      END IF;
    END LOOP;
  END IF;

  SELECT COALESCE(jsonb_agg(a.item ORDER BY a.started_at, a.attempt_id), '[]'::jsonb)
    INTO v_attempts
  FROM (
    SELECT e.started_at,
           e.id AS attempt_id,
           jsonb_build_object(
             'attempt_id', e.id,
             'attempt_type', e.attempt_type,
             'subject_name', e.subject_name,
             'grade', e.grade,
             'score', e.score,
             'total_questions', e.total_questions,
             'correct_answers', e.correct_answers,
             'started_at', e.started_at,
             'submitted_at', e.submitted_at
           ) AS item
    FROM public.exam_attempts e
    WHERE e.user_id = v_target
      AND e.attempt_status = 'SUBMITTED'
      -- Jangan tampilkan hasil gamifikasi di halaman Hasil. 
      -- Riwayat gamifikasi tetap bisa dilihat di halaman Gamifikasi.
      AND e.attempt_type IN ('TRYOUT', 'EXERCISE', 'PRACTICE', 'ASSIGNMENT')
      AND (
        v_target_level NOT IN ('sd', 'smp', 'sma')
        OR (
          (
            e.grade IS NULL
            OR e.grade = COALESCE(
              (SELECT el.grade FROM public.education_levels el WHERE lower(el.id) = v_target_level LIMIT 1),
              CASE v_target_level WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END
            )
          )
          AND EXISTS (
            SELECT 1
            FROM public.subjects s
            WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
                   OR s.subject_code ILIKE '%-' || v_target_level)
              AND COALESCE(s.is_active, true)
              AND (
                lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(s.name))
                OR lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(s.subject_code))
              )
          )
        )
      )
    ORDER BY e.started_at DESC, e.id DESC
    LIMIT 200
  ) a;

  SELECT COALESCE(jsonb_agg(c.item ORDER BY c.theme, c.topic), '[]'::jsonb)
    INTO v_competency
  FROM (
    SELECT sc.theme, sc.topic,
           jsonb_build_object(
             'subject', sc.subject,
             'theme', sc.theme,
             'topic', sc.topic,
             'no_of_questions', sc.no_of_questions,
             'correct_answers', sc.correct_answers,
             'score', sc.score,
             'competency_level', sc.competency_level
           ) AS item
    FROM public.student_competency sc
    WHERE sc.user_id = v_target
      AND (
        v_target_level NOT IN ('sd', 'smp', 'sma')
        OR EXISTS (
          SELECT 1
          FROM public.subjects s
          WHERE s.subject_code = sc.subject
            AND (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
                 OR s.subject_code ILIKE '%-' || v_target_level)
            AND COALESCE(s.is_active, true)
        )
      )
  ) c;

  RETURN jsonb_build_object(
    'viewer', jsonb_build_object(
      'user_id', v_target,
      'full_name', v_target_name,
      'education_level', NULLIF(v_target_level, ''),
      'school_id', v_target_school
    ),
    'students', v_students,
    'subjects', v_subjects,
    'attempts', v_attempts,
    'competency', v_competency
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_student_subjects()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_level text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(trim(coalesce(p.education_level, '')))
  INTO v_level
  FROM public.profiles p
  WHERE p.id = auth.uid();

  IF v_level IS NULL OR v_level NOT IN ('sd', 'smp', 'sma') THEN
    RAISE EXCEPTION 'Jenjang pendidikan belum ditetapkan pada profilmu.' USING ERRCODE = '22023';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'name', s.name,
      'subject_code', s.subject_code,
      'configuration', configuration.value
    ) ORDER BY s.name, s.subject_code)
    FROM public.subjects s
    LEFT JOIN LATERAL (
      SELECT jsonb_build_object(
        'tka_code', c.tka_code,
        'total_questions', c.total_questions,
        'duration_minutes', c.duration_minutes,
        'type', c.type
      ) AS value
      FROM public.tka_configurations c
      WHERE c.subject_code = s.subject_code
        AND lower(trim(c.education_level)) = v_level
      ORDER BY CASE WHEN c.is_default = 1 THEN 0 ELSE 1 END, c.tka_code, c.id
      LIMIT 1
    ) configuration ON true
    WHERE (
      lower(trim(coalesce(s.education_level_id, ''))) = v_level
      OR s.subject_code ILIKE '%-' || v_level
    )
      AND COALESCE(s.is_active, true)
  ), '[]'::jsonb);
END;
$function$;
REVOKE ALL ON FUNCTION public.get_student_subjects() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_subjects() TO authenticated;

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

-- Urutan eliminasi deterministik berbasis urutan pool (WITH ORDINALITY), sehingga identik
-- 100% antara computeLocalToolEffect di klien, proyeksi use_tool, dan validasi submit server.
CREATE OR REPLACE FUNCTION private.mapadventure_eliminated(p_attempt uuid,p_qid text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE q jsonb; n integer; wrong integer; k integer; out jsonb;
BEGIN
 SELECT x INTO q FROM jsonb_array_elements((SELECT pool FROM private.mapadventure_sessions WHERE attempt_id=p_attempt)) x WHERE x->>'id'=p_qid;
 IF q IS NULL THEN RETURN NULL; END IF;
 IF q->>'type'='PGK_KATEGORI' THEN
  n:=jsonb_array_length(coalesce(q->'category_items','[]'::jsonb));
  IF n<2 THEN RETURN jsonb_build_object('eliminated','[]'::jsonb,'kind','statements'); END IF;
  k:=least(greatest(1,floor(n/2.0)::integer),n-1);
  SELECT coalesce(jsonb_agg(sel ORDER BY ord),'[]') INTO out FROM (
   SELECT c.val->>'item_number' sel, c.ord FROM jsonb_array_elements(q->'category_items') WITH ORDINALITY c(val,ord)
   ORDER BY c.ord LIMIT k) x;
  RETURN jsonb_build_object('eliminated',out,'kind','statements');
 END IF;
 n:=jsonb_array_length(coalesce(q->'options','[]'::jsonb));
 SELECT count(*) INTO wrong FROM jsonb_array_elements(q->'options') o WHERE NOT (q->'answer_keys'->'option_codes' ? (o->>'option_code'));
 IF n<=1 OR wrong<=0 THEN RETURN jsonb_build_object('eliminated','[]'::jsonb,'kind','options'); END IF;
 k:=least(floor(n/2.0)::integer,wrong);
 IF k<=0 THEN RETURN jsonb_build_object('eliminated','[]'::jsonb,'kind','options'); END IF;
 SELECT coalesce(jsonb_agg(sel ORDER BY ord),'[]') INTO out FROM (
  SELECT o.val->>'option_code' sel, o.ord FROM jsonb_array_elements(q->'options') WITH ORDINALITY o(val,ord)
  WHERE NOT (q->'answer_keys'->'option_codes' ? (o.val->>'option_code'))
  ORDER BY o.ord LIMIT k) x;
 RETURN jsonb_build_object('eliminated',out,'kind','options');
END $$;

-- Kelengkapan jawaban per slot dengan awareness eliminasi PGK_KATEGORI (auto-jawab).
CREATE OR REPLACE FUNCTION private.mapadventure_slot_complete(q jsonb,a jsonb,elim jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF q->>'type'<>'PGK_KATEGORI' THEN RETURN private.mapadventure_complete(q,a); END IF;
 IF q->'category_items' IS NULL OR jsonb_typeof(q->'category_items')<>'array' THEN RETURN false; END IF;
 RETURN jsonb_typeof(coalesce(a->'category_answers','{}'::jsonb))='object'
  AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(q->'category_items') c
   WHERE NOT (coalesce(elim,'[]'::jsonb) ? (c->>'item_number'))
    AND NOT coalesce(a->'category_answers','{}'::jsonb) ? (c->>'item_number'));
END $$;

-- Penilaian otoritatif per slot: pernyataan PGK_KATEGORI tereliminasi dihitung BENAR tanpa
-- input siswa; opsi tereliminasi yang tetap terpilih membuat jawaban dinilai salah.
CREATE OR REPLACE FUNCTION private.mapadventure_slot_grade(q jsonb,a jsonb,elim jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE k text; val text; correct boolean:=true; item jsonb;
BEGIN
 IF q->>'type'<>'PGK_KATEGORI' THEN
  IF coalesce(jsonb_array_length(elim),0)>0 AND q->'options' IS NOT NULL
   AND EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(a->'option_codes','[]'::jsonb)) c
    JOIN jsonb_array_elements_text(elim) e ON e=c) THEN RETURN false; END IF;
  RETURN private.virtualpet_grade(q,a);
 END IF;
 IF jsonb_typeof(a) IS DISTINCT FROM 'object' OR jsonb_typeof(a->'category_answers') IS DISTINCT FROM 'object' THEN RETURN false; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(q->'category_items') LOOP
  k:=item->>'item_number';
  IF elim ? k THEN CONTINUE; END IF;
  val:=a->'category_answers'->>k;
  IF val IS NULL OR NOT EXISTS(SELECT 1 FROM regexp_split_to_table(item->>'category_label','\s*/\s*') allowed
   WHERE upper(btrim(allowed))=upper(btrim(val))) THEN RETURN false; END IF;
  correct:=correct AND upper(btrim(val))=upper(btrim(q->'answer_keys'->'category_answers'->>k));
 END LOOP;
 RETURN correct;
END $$;

CREATE OR REPLACE FUNCTION public.get_mstudent_actions(p_kind text, p_page integer DEFAULT 1)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_result jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('ASSIGNMENT', 'SCHEDULED_TRYOUT') OR p_page IS NULL OR p_page < 1 THEN
    RAISE EXCEPTION 'Jenis atau halaman tidak valid.' USING ERRCODE = '22023';
  END IF;

  IF p_kind = 'ASSIGNMENT' THEN
    WITH filtered AS (
      SELECT a.id, a.subject_name, a.deadline_at AS event_at
      FROM public.exam_attempts a
      WHERE a.user_id = v_user_id
        AND a.attempt_type = 'ASSIGNMENT'
        AND a.attempt_status IN ('NOT_STARTED', 'IN_PROGRESS')
        AND a.deadline_at > now()
    ), paged AS (
      SELECT * FROM filtered ORDER BY event_at, id
      LIMIT 5 OFFSET ((p_page::bigint - 1) * 5)
    )
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM filtered),
      'rows', COALESCE((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.event_at, p.id) FROM paged p), '[]'::jsonb)
    ) INTO v_result;
  ELSE
    WITH filtered AS (
      SELECT s.tryout_id AS id,
        COALESCE((
          SELECT string_agg(subjects.subject_name, ', ' ORDER BY subjects.position)
          FROM (
            SELECT d.name as subject_name, min(codes.position) AS position
            FROM unnest(ARRAY[s.tka_code, s.tka_code1, s.tka_code2, s.tka_code3, s.tka_code4])
              WITH ORDINALITY AS codes(code, position)
            JOIN public.tka_configurations c ON c.tka_code = codes.code
            JOIN public.subjects d on d.subject_code=c.subject_code
            GROUP BY d.name
          ) subjects
        ), '-') AS subject_name,
        s.start_at AT TIME ZONE 'Asia/Jakarta' AS event_at
      FROM public.tryouts s
      WHERE s.status = 'ACTIVE'
        AND s.deadline_at > (now() AT TIME ZONE 'Asia/Jakarta')
        AND EXISTS (
          SELECT 1 FROM public.tryout_participants u
          WHERE u.tryout_id = s.tryout_id AND u.user_id = v_user_id
        )
    ), paged AS (
      SELECT * FROM filtered ORDER BY event_at, id
      LIMIT 5 OFFSET ((p_page::bigint - 1) * 5)
    )
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM filtered),
      'rows', COALESCE((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.event_at, p.id) FROM paged p), '[]'::jsonb)
    ) INTO v_result;
  END IF;
  RETURN v_result;
END;
$function$;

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

CREATE OR REPLACE FUNCTION private.generate_school_competency(
  p_school_id uuid,
  p_subject text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_school_id uuid := p_school_id;
  v_account_type text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_subject IS NULL OR btrim(p_subject) = '' THEN
    RAISE EXCEPTION 'Subject wajib diisi.' USING ERRCODE = '22023';
  END IF;

  IF v_school_id IS NULL THEN
    SELECT p.account_type, p.school_id
    INTO v_account_type, v_school_id
    FROM public.profiles p
    WHERE p.id = v_actor;
    IF v_account_type IS DISTINCT FROM 'SCHOOL' OR v_school_id IS NULL THEN
      RAISE EXCEPTION 'Akun bukan akun sekolah yang valid.' USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Private worker: authorization belongs to the submitted-attempt wrapper.

  DELETE FROM public.school_competency
  WHERE school_id = v_school_id AND subject_name = btrim(p_subject);

  INSERT INTO public.school_competency (
    school_id, subject_name, theme, topic, no_of_students,
    no_of_valid_scores, average_score, competency_level
  )
  SELECT
    v_school_id,
    btrim(p_subject),
    qt.theme,
    qt.topic,
    COALESCE(stats.students, 0),
    COALESCE(stats.valid_scores, 0),
    stats.average_score,
    public.get_competency_level(stats.average_score)
  FROM public.subject_topics qt
  LEFT JOIN LATERAL (
    SELECT
      count(*)::integer AS students,
      count(*) FILTER (WHERE s.score IS NOT NULL)::integer AS valid_scores,
      avg(s.score) FILTER (WHERE s.score IS NOT NULL) AS average_score
    FROM (
      SELECT
        ea.user_id,
        sum(
          CASE WHEN private.exam_answer_is_correct(
            qv.id, q.question_type, aa.answer_payload
          ) THEN 1 ELSE 0 END
        )::numeric * 100 / NULLIF(count(*), 0) AS score
      FROM public.exam_attempt_answers aa
      JOIN public.exam_attempts ea ON ea.id = aa.attempt_id
      JOIN public.exam_attempt_questions eaq
        ON eaq.attempt_id = aa.attempt_id
       AND eaq.question_id = aa.question_id
      JOIN public.questions q ON q.id = eaq.question_id
      JOIN public.question_versions qv ON qv.id = eaq.question_version_id
      JOIN public.profiles p ON p.id = ea.user_id
      WHERE p.school_id = v_school_id
        AND ea.attempt_status = 'SUBMITTED'
        AND ea.subject_name = btrim(p_subject)
        AND q.theme = qt.theme
        AND q.topic = qt.topic
        AND aa.answered_at IS NOT NULL
      GROUP BY ea.user_id
    ) s
  ) stats ON true
  WHERE qt.subject_code = btrim(p_subject);
END;
$$;

-- Inti penguncian. Dipanggil hanya oleh dua RPC publik di bawah (keduanya memeriksa kepemilikan lebih dulu).
CREATE OR REPLACE FUNCTION private.lock_tryout_attempt(p_attempt_id uuid, p_user uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  kind text;
  st text;
  graded jsonb;
BEGIN
  SELECT attempt_type, status INTO kind, st
  FROM public.exam_attempts WHERE id = p_attempt_id AND user_id = p_user FOR UPDATE;
  IF NOT FOUND OR kind <> 'TRYOUT' THEN
    RAISE EXCEPTION 'Attempt unavailable' USING ERRCODE = '42501';
  END IF;
  -- Sudah final (SUBMITTED/EXPIRED): tidak ada perubahan; idempotent.
  IF st <> 'IN_PROGRESS' THEN
    RETURN jsonb_build_object('locked', st = 'EXPIRED', 'already_final', true, 'status', st);
  END IF;
  -- Nilai jawaban yang sudah tersimpan memakai RPC resmi (auth.uid() pemanggil tetap berlaku).
  graded := public.submit_tka_attempt(p_attempt_id);
  UPDATE public.exam_attempts SET status = 'EXPIRED' WHERE id = p_attempt_id AND user_id = p_user;
  RETURN COALESCE(graded, '{}'::jsonb) || jsonb_build_object('locked', true, 'already_final', false, 'status', 'EXPIRED');
END $$;

CREATE OR REPLACE FUNCTION public.log_exam_event(p_attempt_id uuid, p_event_type text, p_details jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  u uuid := auth.uid();
  kind text;
  v_total integer;
  v_exits integer;
  v_lock jsonb := NULL;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501'; END IF;
  IF p_event_type NOT IN ('APP_EXIT', 'EXAM_LOCKED') THEN
    RAISE EXCEPTION 'Unsupported event type' USING ERRCODE = '22023';
  END IF;
  SELECT attempt_type INTO kind FROM public.exam_attempts WHERE id = p_attempt_id AND user_id = u;
  IF NOT FOUND OR kind <> 'TRYOUT' THEN RAISE EXCEPTION 'Attempt unavailable' USING ERRCODE = '42501'; END IF;

  SELECT count(*) INTO v_total FROM private.exam_app_events WHERE attempt_id = p_attempt_id;
  IF v_total < 50 THEN
    INSERT INTO private.exam_app_events (attempt_id, user_id, event_type, details)
    VALUES (p_attempt_id, u, p_event_type, COALESCE(p_details, '{}'::jsonb));
  END IF;

  -- Hitungan resmi ada di server: keluar-aplikasi ke-3 mengunci sesi walau klien dimatikan.
  SELECT count(*) INTO v_exits FROM private.exam_app_events WHERE attempt_id = p_attempt_id AND event_type = 'APP_EXIT';
  IF p_event_type = 'EXAM_LOCKED' OR v_exits >= 3 THEN
    v_lock := private.lock_tryout_attempt(p_attempt_id, u);
  END IF;

  RETURN jsonb_build_object('logged', v_total < 50, 'exits', v_exits, 'locked', COALESCE((v_lock ->> 'locked')::boolean, false), 'lock', v_lock);
END $$;

CREATE OR REPLACE FUNCTION public.lock_exam_attempt(p_attempt_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  u uuid := auth.uid();
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501'; END IF;
  RETURN private.lock_tryout_attempt(p_attempt_id, u);
END $$;

CREATE OR REPLACE FUNCTION public.get_student_competency(
  p_user_id uuid DEFAULT NULL,
  p_subject text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_actor_type text;
  v_actor_school uuid;
  v_target uuid;
  v_target_type text;
  v_target_school uuid;
  v_target_level text;
  v_code text := NULLIF(lower(btrim(coalesce(p_subject, ''))), '');
  v_subject record;
  v_missing_subject text;
  v_calc_overall integer;
  v_rows jsonb;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_actor_type, v_actor_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_actor_type IS NULL THEN
    RAISE EXCEPTION 'Profil akun tidak ditemukan.' USING ERRCODE = '42501';
  END IF;

  v_target := COALESCE(p_user_id, v_actor);

  SELECT lower(btrim(coalesce(t.account_type, ''))), t.school_id,
         lower(btrim(coalesce(t.education_level, '')))
    INTO v_target_type, v_target_school, v_target_level
  FROM public.profiles t
  WHERE t.id = v_target;

  IF v_target_type IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Kompetensi hanya tersedia untuk akun siswa.' USING ERRCODE = '22023';
  END IF;

  IF v_target <> v_actor THEN
    IF v_actor_type = 'admin' THEN
      NULL;
    ELSIF v_actor_type = 'school'
      AND v_actor_school IS NOT NULL
      AND v_target_school IS NOT NULL
      AND v_actor_school = v_target_school THEN
      NULL;
    ELSE
      RAISE EXCEPTION 'Tidak berwenang melihat kompetensi siswa ini.' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF v_target_level NOT IN ('sd', 'smp', 'sma') THEN
    RETURN '[]'::jsonb;
  END IF;

  FOR v_subject IN
    SELECT s.subject_code
    FROM public.subjects s
    WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
           OR s.subject_code ILIKE '%-' || v_target_level)
      AND COALESCE(s.is_active, true)
      AND (v_code IS NULL OR lower(btrim(s.subject_code)) = v_code)
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM public.student_competency sc
      WHERE sc.user_id = v_target AND sc.subject = v_subject.subject_code
    ) THEN
      PERFORM private.generate_student_competency(v_target, v_subject.subject_code);
    END IF;
  END LOOP;

  -- Jika overall_score untuk mapel target belum ada di user_states, hitung dan simpan.
  FOR v_missing_subject IN
    SELECT DISTINCT sc.subject
    FROM public.student_competency sc
    LEFT JOIN public.subjects s ON s.subject_code = sc.subject
    WHERE sc.user_id = v_target
      AND (v_code IS NULL
           OR lower(btrim(coalesce(s.subject_code, sc.subject))) = v_code
           OR lower(btrim(coalesce(s.name, ''))) = v_code)
      AND (
        EXISTS (
          SELECT 1
          FROM public.subjects f
          WHERE f.subject_code = sc.subject
            AND (lower(btrim(coalesce(f.education_level_id, ''))) = v_target_level
                 OR f.subject_code ILIKE '%-' || v_target_level)
            AND COALESCE(f.is_active, true)
        )
        OR NOT EXISTS (
          SELECT 1 FROM public.subjects g WHERE g.subject_code = sc.subject
        )
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.user_states us
        WHERE us.user_id = v_target
          AND us."group" = 'COMPETENCY'
          AND us.name = sc.subject
      )
  LOOP
    v_calc_overall := public.recalc_student_overall_competency(v_target, v_missing_subject);

    INSERT INTO public.user_states (user_id, "group", name, value)
    VALUES (v_target, 'COMPETENCY', v_missing_subject, v_calc_overall::text)
    ON CONFLICT (user_id, "group", name) DO NOTHING;
  END LOOP;

  SELECT COALESCE(jsonb_agg(subj.item ORDER BY subj.subject_label), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT sc.subject,
           coalesce(s.name, sc.subject) AS subject_label,
           jsonb_build_object(
             'subject', sc.subject,
             'subject_label', coalesce(s.name, sc.subject),
             'overall_score', (
               SELECT CASE
                 WHEN us.value IS NULL OR btrim(us.value) = '' THEN NULL
                 ELSE us.value::integer
               END
               FROM public.user_states us
               WHERE us.user_id = v_target
                 AND us."group" = 'COMPETENCY'
                 AND us.name = sc.subject
               LIMIT 1
             ),
             'details', jsonb_agg(
               jsonb_build_object(
                 'theme', sc.theme,
                 'topic', sc.topic,
                 'no_of_questions', sc.no_of_questions,
                 'correct_answers', sc.correct_answers,
                 'score', sc.score,
                 'competency_level', sc.competency_level
               )
               ORDER BY sc.theme, sc.topic
             )
           ) AS item
    FROM public.student_competency sc
    LEFT JOIN public.subjects s ON s.subject_code = sc.subject
    WHERE sc.user_id = v_target
      AND (v_code IS NULL
           OR lower(btrim(coalesce(s.subject_code, sc.subject))) = v_code
           OR lower(btrim(coalesce(s.name, ''))) = v_code)
      AND (
        EXISTS (
          SELECT 1
          FROM public.subjects f
          WHERE f.subject_code = sc.subject
            AND (lower(btrim(coalesce(f.education_level_id, ''))) = v_target_level
                 OR f.subject_code ILIKE '%-' || v_target_level)
            AND COALESCE(f.is_active, true)
        )
        OR NOT EXISTS (
          SELECT 1 FROM public.subjects g WHERE g.subject_code = sc.subject
        )
      )
    GROUP BY sc.subject, coalesce(s.name, sc.subject)
  ) subj;

  RETURN v_rows;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_student_results_v2(
  p_user_id uuid DEFAULT NULL,
  p_subject text DEFAULT NULL,
  p_limit integer DEFAULT 5
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_actor_type text;
  v_actor_school uuid;
  v_target uuid;
  v_target_type text;
  v_target_name text;
  v_target_school uuid;
  v_target_level text;
  v_students jsonb := '[]'::jsonb;
  v_subjects jsonb := '[]'::jsonb;
  v_tryouts jsonb := '[]'::jsonb;
  v_exercises jsonb := '[]'::jsonb;
  v_gamifications jsonb := '[]'::jsonb;
  v_competency jsonb := '[]'::jsonb;
  v_code text := NULLIF(lower(btrim(coalesce(p_subject, ''))), '');
  -- Batas per bucket; dibatasi 1..500 agar pemanggil tidak bisa meminta seluruh riwayat tanpa batas.
  v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 5), 1), 500);
  v_subject record;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_actor_type, v_actor_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_actor_type IS NULL THEN
    RAISE EXCEPTION 'Profil akun tidak ditemukan.' USING ERRCODE = '42501';
  END IF;

  -- p_user_id NULL berarti user yang login; siswa selalu membaca dirinya sendiri.
  v_target := COALESCE(
    p_user_id,
    CASE WHEN v_actor_type IN ('school', 'admin') THEN NULL ELSE v_actor END
  );

  IF v_target IS NOT NULL AND v_target <> v_actor THEN
    IF v_actor_type = 'admin' THEN
      NULL;
    ELSIF v_actor_type = 'school' AND v_actor_school IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.profiles t
        WHERE t.id = v_target
          AND lower(btrim(coalesce(t.account_type, ''))) = 'student'
          AND t.school_id = v_actor_school
      ) THEN
        RAISE EXCEPTION 'Siswa berada di luar sekolahmu.' USING ERRCODE = '42501';
      END IF;
    ELSE
      RAISE EXCEPTION 'Tidak berwenang melihat hasil siswa lain.' USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Daftar siswa (sumber pemilih) hanya untuk akun sekolah/admin, sama seperti v1.
  IF v_actor_type = 'school' AND v_actor_school IS NOT NULL THEN
    SELECT COALESCE(jsonb_agg(row_to_json(s)::jsonb ORDER BY s.full_name, s.id), '[]'::jsonb)
      INTO v_students
    FROM (
      SELECT p.id, nullif(btrim(p.full_name), '') AS full_name, p.nisn,
             lower(btrim(coalesce(p.education_level, ''))) AS education_level
      FROM public.profiles p
      WHERE lower(btrim(coalesce(p.account_type, ''))) = 'student'
        AND p.school_id = v_actor_school
    ) s;
  ELSIF v_actor_type = 'admin' THEN
    SELECT COALESCE(jsonb_agg(row_to_json(s)::jsonb ORDER BY s.full_name, s.id), '[]'::jsonb)
      INTO v_students
    FROM (
      SELECT p.id, nullif(btrim(p.full_name), '') AS full_name, p.nisn,
             lower(btrim(coalesce(p.education_level, ''))) AS education_level
      FROM public.profiles p
      WHERE lower(btrim(coalesce(p.account_type, ''))) = 'student'
      ORDER BY p.full_name, p.id
      LIMIT 500
    ) s;
  END IF;

  -- Sekolah/admin yang belum memilih siswa memperoleh daftar siswa saja.
  IF v_target IS NULL THEN
    RETURN jsonb_build_object(
      'viewer', NULL,
      'students', v_students,
      'subjects', v_subjects,
      'tryouts', v_tryouts,
      'exercises', v_exercises,
      'gamifications', v_gamifications,
      'competency', v_competency
    );
  END IF;

  SELECT lower(btrim(coalesce(p.account_type, ''))), nullif(btrim(p.full_name), ''), p.school_id,
         lower(btrim(coalesce(p.education_level, '')))
    INTO v_target_type, v_target_name, v_target_school, v_target_level
  FROM public.profiles p
  WHERE p.id = v_target;

  IF v_target_type IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Hasil hanya tersedia untuk akun siswa.' USING ERRCODE = '22023';
  END IF;

  IF v_target_level IN ('sd', 'smp', 'sma') THEN
    -- subjects: semua mapel aktif jenjang tsb, atau hanya p_subject bila diisi.
    SELECT COALESCE(jsonb_agg(row_to_json(x)::jsonb ORDER BY x.name, x.subject_code), '[]'::jsonb)
      INTO v_subjects
    FROM (
      SELECT s.name, s.subject_code
      FROM public.subjects s
      WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
             OR s.subject_code ILIKE '%-' || v_target_level)
        AND COALESCE(s.is_active, true)
        AND (v_code IS NULL OR lower(btrim(s.subject_code)) = v_code)
    ) x;

    -- Bangkitkan kompetensi yang masih kosong (perilaku sama seperti v1), hanya untuk mapel target.
    FOR v_subject IN
      SELECT s.subject_code
      FROM public.subjects s
      WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
             OR s.subject_code ILIKE '%-' || v_target_level)
        AND COALESCE(s.is_active, true)
        AND (v_code IS NULL OR lower(btrim(s.subject_code)) = v_code)
    LOOP
      IF NOT EXISTS (
        SELECT 1
        FROM public.student_competency sc
        WHERE sc.user_id = v_target
          AND sc.subject = v_subject.subject_code
      ) THEN
        PERFORM private.generate_student_competency(v_target, v_subject.subject_code);
      END IF;
    END LOOP;
  END IF;

  -- attempts dibangun dari satu scan tipe SUBMITTED lalu dipisah per bucket (masing-masing 5 terbaru).
  WITH scoped AS (
    SELECT e.started_at,
           e.id AS attempt_id,
           e.attempt_type,
           e.gamification_app,
           e.subject_name,
           e.grade,
           e.score,
           e.total_questions,
           e.correct_answers,
           e.submitted_at
    FROM public.exam_attempts e
    WHERE e.user_id = v_target
      AND e.attempt_status = 'SUBMITTED'
      AND (v_code IS NULL OR EXISTS (
        SELECT 1
        FROM public.subjects f
        WHERE lower(btrim(f.subject_code)) = v_code
          AND (lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(f.name))
               OR lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(f.subject_code)))
      ))
      AND (
        v_target_level NOT IN ('sd', 'smp', 'sma')
        OR e.attempt_type = 'GAMIFICATION'
        OR (
          (
            e.grade IS NULL
            OR e.grade = COALESCE(
              (SELECT el.grade FROM public.education_levels el WHERE lower(el.id) = v_target_level LIMIT 1),
              CASE v_target_level WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END
            )
          )
          AND EXISTS (
            SELECT 1
            FROM public.subjects s
            WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
                   OR s.subject_code ILIKE '%-' || v_target_level)
              AND COALESCE(s.is_active, true)
              AND (
                lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(s.name))
                OR lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(s.subject_code))
              )
          )
        )
      )
  ),
  ranked AS (
    -- Peringkat dihitung per (mata pelajaran, bucket): tiap mapel mendapat jatah p_limit terbaru.
    SELECT s.*,
           row_number() OVER (
             PARTITION BY lower(btrim(coalesce(s.subject_name, ''))),
                          CASE
                            WHEN s.attempt_type = 'TRYOUT' THEN 'tryouts'
                            WHEN s.attempt_type = 'GAMIFICATION' THEN 'gamifications'
                            ELSE 'exercises'
                          END
             ORDER BY s.started_at DESC, s.attempt_id DESC
           ) AS bucket_rank
    FROM scoped s
  )
  SELECT
    COALESCE(jsonb_agg(i.item ORDER BY i.started_at DESC, i.attempt_id DESC)
      FILTER (WHERE i.bucket = 'tryouts'), '[]'::jsonb),
    COALESCE(jsonb_agg(i.item ORDER BY i.started_at DESC, i.attempt_id DESC)
      FILTER (WHERE i.bucket = 'exercises'), '[]'::jsonb),
    COALESCE(jsonb_agg(i.item ORDER BY i.started_at DESC, i.attempt_id DESC)
      FILTER (WHERE i.bucket = 'gamifications'), '[]'::jsonb)
  INTO v_tryouts, v_exercises, v_gamifications
  FROM (
    SELECT r.bucket_rank,
           CASE WHEN r.attempt_type = 'TRYOUT' THEN 'tryouts'
                WHEN r.attempt_type = 'GAMIFICATION' THEN 'gamifications'
                ELSE 'exercises' END AS bucket,
           r.started_at,
           r.attempt_id,
           jsonb_build_object(
             'attempt_id', r.attempt_id,
             'attempt_type', r.attempt_type,
             'gamification_app', r.gamification_app,
             'subject_name', r.subject_name,
             'grade', r.grade,
             'score', r.score,
             'total_questions', r.total_questions,
             'correct_answers', r.correct_answers,
             'started_at', r.started_at,
             'submitted_at', r.submitted_at
           ) AS item
    FROM ranked r
    WHERE r.bucket_rank <= v_limit
  ) i;

  -- Kompetensi per tema/topik, mengikuti filter mapel target.
  SELECT COALESCE(jsonb_agg(c.item ORDER BY c.theme, c.topic), '[]'::jsonb)
    INTO v_competency
  FROM (
    SELECT sc.theme, sc.topic,
           jsonb_build_object(
             'subject', sc.subject,
             'subject_label', coalesce(s.name, sc.subject),
             'theme', sc.theme,
             'topic', sc.topic,
             'no_of_questions', sc.no_of_questions,
             'correct_answers', sc.correct_answers,
             'score', sc.score,
             'competency_level', sc.competency_level
           ) AS item
    FROM public.student_competency sc
    LEFT JOIN public.subjects s ON s.subject_code = sc.subject
    WHERE sc.user_id = v_target
      AND (v_code IS NULL
           OR lower(btrim(coalesce(s.subject_code, ''))) = v_code
           OR lower(btrim(coalesce(s.name, ''))) = v_code)
      AND (
        v_target_level NOT IN ('sd', 'smp', 'sma')
        OR s.subject_code IS NULL
        OR EXISTS (
          SELECT 1
          FROM public.subjects f
          WHERE f.subject_code = sc.subject
            AND (lower(btrim(coalesce(f.education_level_id, ''))) = v_target_level
                 OR f.subject_code ILIKE '%-' || v_target_level)
            AND COALESCE(f.is_active, true)
        )
      )
  ) c;

  RETURN jsonb_build_object(
    'viewer', jsonb_build_object(
      'user_id', v_target,
      'full_name', v_target_name,
      'education_level', NULLIF(v_target_level, ''),
      'school_id', v_target_school
    ),
    'students', v_students,
    'subjects', v_subjects,
    'tryouts', v_tryouts,
    'exercises', v_exercises,
    'gamifications', v_gamifications,
    'competency', v_competency
  );
END;
$function$;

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

CREATE OR REPLACE FUNCTION public.test_list_users(
  p_limit integer DEFAULT 100,
  p_offset integer DEFAULT 0,
  p_search text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_limit integer := LEAST(GREATEST(coalesce(p_limit, 100), 1), 500);
  v_offset integer := GREATEST(coalesce(p_offset, 0), 0);
  v_pattern text := nullif(btrim(coalesce(p_search, '')), '');
  v_like text;
  v_rows jsonb;
  v_total bigint;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat membuka daftar test user.' USING ERRCODE = '42501';
  END IF;

  v_like := CASE WHEN v_pattern IS NULL THEN NULL ELSE '%' || v_pattern || '%' END;

  SELECT count(*) INTO v_total
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
    AND (v_like IS NULL OR lower(btrim(u.email)) ILIKE v_like);

  SELECT coalesce(jsonb_agg(row_to_json(q)::jsonb), '[]'::jsonb) INTO v_rows
  FROM (
    SELECT
      u.id,
      (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@'))::int AS seq,
      lower(btrim(u.email)) AS email,
      coalesce(nullif(btrim(p.full_name), ''), '-') AS full_name,
      coalesce(nullif(btrim(p.education_level), ''), '-') AS education_level,
      coalesce(nullif(btrim(p.account_status), ''), '-') AS account_status,
      (SELECT count(*)::int FROM public.exam_attempts e WHERE e.user_id = u.id) AS attempts,
      u.created_at
    FROM auth.users u
    LEFT JOIN public.profiles p ON p.id = u.id
    WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
      AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
      AND (v_like IS NULL OR lower(btrim(u.email)) ILIKE v_like)
    ORDER BY seq
    LIMIT v_limit OFFSET v_offset
  ) q;

  RETURN jsonb_build_object('rows', v_rows, 'total', v_total, 'limit', v_limit, 'offset', v_offset);
END;
$$;

-- Running number berikutnya (max seq + 1) untuk pembuatan user via Admin API.
CREATE OR REPLACE FUNCTION public.test_next_seq()
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
  SELECT coalesce(max((substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@'))::int), 0) + 1
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL;
$$;
REVOKE ALL ON FUNCTION public.test_next_seq() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.test_next_seq() TO authenticated;

-- Samakan kolom profil SEMUA test user (dibuat via SQL lama maupun Admin API):
-- STUDENT, subscribed, profile_completed, jenjang dari metadata.
CREATE OR REPLACE FUNCTION public.test_sync_profiles()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_rows integer := 0;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat menjalankan fungsi performance test.' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.profiles (
    id, full_name, account_type, is_managed, is_subscribed,
    education_level, education_level_locked_at, profile_completed, updated_at
  )
  SELECT
    u.id,
    coalesce(nullif(btrim(u.raw_user_meta_data ->> 'full_name'), ''), 'Test User'),
    'STUDENT',
    false,
    true,
    'sd',
    now(),
    true,
    now()
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
  ON CONFLICT (id) DO UPDATE
  SET full_name = EXCLUDED.full_name,
      account_type = 'STUDENT',
      is_managed = false,
      is_subscribed = true,
      education_level = EXCLUDED.education_level,
      education_level_locked_at = COALESCE(public.profiles.education_level_locked_at, now()),
      profile_completed = true,
      updated_at = now();
  GET DIAGNOSTICS v_rows = ROW_COUNT;

  RETURN jsonb_build_object('success', true, 'synced', v_rows);
END;
$$;
REVOKE ALL ON FUNCTION public.test_sync_profiles() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.test_sync_profiles() TO authenticated;

CREATE OR REPLACE FUNCTION public.test_create_users(p_total_users integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions
SET statement_timeout = '10min'
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_pw_hash text;
  v_created integer := 0;
  v_skipped integer := 0;
  v_new_ids uuid[];
  v_start integer;
  v_end integer;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat menjalankan fungsi performance test.' USING ERRCODE = '42501';
  END IF;
  IF p_total_users IS NULL OR p_total_users < 1 OR p_total_users > 10000 THEN
    RAISE EXCEPTION 'p_total_users harus antara 1 dan 10000.' USING ERRCODE = '22023';
  END IF;

  -- Cegah dua pemanggilan bersamaan saling menyisipkan email yang sama.
  PERFORM pg_advisory_xact_lock(hashtext('perf-test-create-users'), 0);

  -- Lanjutkan dari running number tertinggi yang sudah ada (test-user-xxxx@jejakku.id),
  -- bukan mulai ulang dari 1.
  SELECT coalesce(max((substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@'))::int), 0) + 1
    INTO v_start
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL;

  IF v_start > 10000 THEN
    RAISE EXCEPTION 'Kuota 10000 test user sudah tercapai (seq terakhir 10000).' USING ERRCODE = '22023';
  END IF;
  v_end := least(v_start + p_total_users - 1, 10000);

  -- Hitung bcrypt hash sekali agar pembuatan ribuan user cepat.
  -- Cost 10 eksplisit: GoTrue/Supabase Auth menolak hash bcrypt ber-cost rendah
  -- (gen_salt('bf') default = cost 6 -> login "Invalid login credentials").
  v_pw_hash := crypt('2wsxZAQ!', gen_salt('bf', 10));

  -- lpad() PostgreSQL MEMOTONG string yang lebih panjang dari width:
  -- lpad('10000',4,'0') = '1000' sehingga bentrok dengan gs=1000
  -- (duplicate "users_email_partial_key"). Untuk gs > 9999 pakai angka apa adanya.
  WITH desired AS (
    SELECT
      gen_random_uuid() AS id,
      s.seq,
      'test-user-' || s.seq || '@jejakku.id' AS email,
      'Test User ' || s.seq AS full_name,
      'sd' AS edu_level
    FROM (
      SELECT
        gs,
        CASE WHEN gs <= 9999 THEN lpad(gs::text, 4, '0') ELSE gs::text END AS seq
      FROM generate_series(v_start, v_end) AS gs
    ) s
  ),
  to_insert AS (
    SELECT d.*
    FROM desired d
    WHERE NOT EXISTS (
      SELECT 1 FROM auth.users u WHERE lower(u.email) = lower(d.email)
    )
  ),
  inserted_auth AS (
    INSERT INTO auth.users (
      id, aud, role, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
      confirmation_token, recovery_token, is_sso_user
    )
    -- Token harus NULL, bukan '' (GoTrue memperlakukan string kosong sebagai token valid).
    SELECT
      t.id,
      'authenticated',
      'authenticated',
      t.email,
      v_pw_hash,
      now(),
      jsonb_build_object('provider', 'email', 'providers', ARRAY['email']),
      jsonb_build_object('full_name', t.full_name, 'registration_method', 'independent'),
      now(),
      now(),
      NULL,
      NULL,
      false
    FROM to_insert t
    RETURNING id
  ),
  upserted_profiles AS (
    INSERT INTO public.profiles (
      id, full_name, account_type, is_managed, is_subscribed,
      education_level, education_level_locked_at, profile_completed, updated_at
    )
    SELECT
      t.id,
      t.full_name,
      'STUDENT',
      false,
      true,
      t.edu_level,
      now(),
      true,
      now()
    FROM to_insert t
    ON CONFLICT (id) DO UPDATE
    SET full_name = EXCLUDED.full_name,
        account_type = 'STUDENT',
        is_managed = false,
        is_subscribed = true,
        education_level = EXCLUDED.education_level,
        education_level_locked_at = COALESCE(public.profiles.education_level_locked_at, now()),
        profile_completed = true,
        updated_at = now()
    RETURNING id
  )
  SELECT array_agg(id) INTO v_new_ids FROM upserted_profiles;

  -- Standarkan password SEMUA test user ke hash bcrypt cost-10 terbaru,
  -- termasuk akun buatan versi lama (hash cost-6 pernah ditolak GoTrue).
  UPDATE auth.users u
  SET encrypted_password = v_pw_hash, updated_at = now()
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
    AND u.encrypted_password IS DISTINCT FROM v_pw_hash;

  -- GoTrue modern menyimpan email kanonis di auth.emails; tanpa baris ini,
  -- lookup login "email not found" -> "Invalid login credentials" (terlihat seperti
  -- salah password). Backfill untuk SEMUA test user, termasuk buatan versi lama.
  IF to_regclass('auth.emails') IS NOT NULL AND EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'auth' AND table_name = 'emails' AND column_name = 'user_id'
  ) THEN
    INSERT INTO auth.emails (id, email, user_id, email_confirmed_at, created_at, updated_at)
    SELECT
      gen_random_uuid(),
      lower(btrim(u.email)),
      u.id,
      coalesce(u.email_confirmed_at, now()),
      now(),
      now()
    FROM auth.users u
    WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
      AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM auth.emails e WHERE lower(e.email) = lower(btrim(u.email))
      );
  END IF;

  -- Pastikan auth.identities ada untuk SEMUA test user (termasuk yang dibuat versi
  -- lama tanpa identity); ON CONFLICT menjaga agar tidak duplikat.
  IF to_regclass('auth.identities') IS NOT NULL AND EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'auth' AND table_name = 'identities' AND column_name = 'provider_id'
  ) THEN
    INSERT INTO auth.identities (
      id, provider_id, user_id, identity_data, provider,
      last_sign_in_at, created_at, updated_at
    )
    SELECT
      gen_random_uuid(),
      u.id::text,
      u.id,
      jsonb_build_object('sub', u.id::text, 'email', u.email, 'email_verified', true),
      'email',
      NULL,
      now(),
      now()
    FROM auth.users u
    WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
      AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM auth.identities i WHERE i.user_id = u.id AND i.provider = 'email'
      );
  END IF;

  v_created := COALESCE(array_length(v_new_ids, 1), 0);
  v_skipped := p_total_users - v_created;

  RETURN jsonb_build_object(
    'success', true,
    'requested', p_total_users,
    'created', v_created,
    'skipped', v_skipped,
    'from_seq', v_start,
    'to_seq', v_end
  );
END;
$$;

-- Hapus per batch (default 1.000 user/panggilan) agar tiap statement cepat dan
-- tidak menabrak statement_timeout. Panggil berulang sampai remaining = 0.
CREATE OR REPLACE FUNCTION public.test_destroy_users(p_limit integer DEFAULT 1000)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
SET statement_timeout = '10min'
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_user_ids uuid[];
  v_attempt_ids uuid[];
  v_pet_ids uuid[];
  v_deleted_users integer := 0;
  v_deleted_attempts integer := 0;
  v_rows integer := 0;
  v_remaining bigint := 0;
  v_limit integer := LEAST(GREATEST(coalesce(p_limit, 1000), 1), 5000);
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat menjalankan fungsi performance test.' USING ERRCODE = '42501';
  END IF;

  -- Cegah dua pemanggilan bersamaan.
  PERFORM pg_advisory_xact_lock(hashtext('perf-test-destroy-users'), 0);

  -- Sisa dihitung sekali di awal (index-assisted); setelah hapus dihitung
  -- aritmetis sehingga hemat satu scan penuh auth.users per panggilan.
  SELECT count(*) INTO v_remaining
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL;

  -- Ambil hanya p_limit user terkecil per batch (urut running number).
  SELECT array_agg(s.id)
  INTO v_user_ids
  FROM (
    SELECT u.id
    FROM auth.users u
    WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
      AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
    ORDER BY (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@'))::int
    LIMIT v_limit
  ) s;

  IF v_user_ids IS NULL OR array_length(v_user_ids, 1) IS NULL THEN
    RETURN jsonb_build_object(
      'success', true,
      'deleted_users', 0,
      'deleted_attempts', 0,
      'remaining', v_remaining
    );
  END IF;

  SELECT COALESCE(array_agg(ea.id), ARRAY[]::uuid[])
  INTO v_attempt_ids
  FROM public.exam_attempts ea
  WHERE ea.user_id = ANY(v_user_ids);

  SELECT COALESCE(array_agg(vp.id), ARRAY[]::uuid[])
  INTO v_pet_ids
  FROM public.virtual_pets vp
  WHERE vp.user_id = ANY(v_user_ids);

  -- 1. Hapus data gamifikasi (private sessions & public tables) sebelum exam_attempts.
  --    Hindari "OR ANY()" pada dua kolom berbeda: pecah dua DELETE agar tetap indeks-friendly.
  IF to_regclass('private.bossfight_sessions') IS NOT NULL THEN
    DELETE FROM private.bossfight_sessions WHERE user_id = ANY(v_user_ids);
    DELETE FROM private.bossfight_sessions WHERE attempt_id = ANY(v_attempt_ids);
  END IF;
  IF to_regclass('private.mapadventure_sessions') IS NOT NULL THEN
    DELETE FROM private.mapadventure_sessions WHERE user_id = ANY(v_user_ids);
    DELETE FROM private.mapadventure_sessions WHERE attempt_id = ANY(v_attempt_ids);
  END IF;
  IF to_regclass('private.mapadventure_reads') IS NOT NULL THEN
    DELETE FROM private.mapadventure_reads
    WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('private.virtualpet_sessions') IS NOT NULL THEN
    DELETE FROM private.virtualpet_sessions WHERE user_id = ANY(v_user_ids);
    DELETE FROM private.virtualpet_sessions WHERE attempt_id = ANY(v_attempt_ids);
  END IF;
  IF to_regclass('private.virtualpet_decay') IS NOT NULL AND array_length(v_pet_ids, 1) > 0 THEN
    DELETE FROM private.virtualpet_decay
    WHERE pet_id = ANY(v_pet_ids);
  END IF;
  IF to_regclass('public.virtual_pet_items') IS NOT NULL AND array_length(v_pet_ids, 1) > 0 THEN
    DELETE FROM public.virtual_pet_items
    WHERE virtual_pet_id = ANY(v_pet_ids);
  END IF;
  IF to_regclass('public.virtual_pets') IS NOT NULL THEN
    DELETE FROM public.virtual_pets WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_topics') IS NOT NULL THEN
    DELETE FROM public.map_adventure_topics WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_themes') IS NOT NULL THEN
    DELETE FROM public.map_adventure_themes WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_status') IS NOT NULL THEN
    DELETE FROM public.map_adventure_status WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_tools') IS NOT NULL THEN
    DELETE FROM public.map_adventure_tools WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_logs') IS NOT NULL THEN
    DELETE FROM public.map_adventure_logs WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.user_wallet') IS NOT NULL THEN
    DELETE FROM public.user_wallet WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.gamification_log') IS NOT NULL THEN
    DELETE FROM public.gamification_log WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.gamification_league_members') IS NOT NULL THEN
    DELETE FROM public.gamification_league_members WHERE user_id = ANY(v_user_ids);
  END IF;

  -- 2. Hapus exam_attempts beserta turunannya
  IF array_length(v_attempt_ids, 1) > 0 THEN
    IF to_regclass('public.exam_attempt_answers') IS NOT NULL THEN
      DELETE FROM public.exam_attempt_answers WHERE attempt_id = ANY(v_attempt_ids);
    END IF;
    IF to_regclass('public.exam_attempt_questions') IS NOT NULL THEN
      DELETE FROM public.exam_attempt_questions WHERE attempt_id = ANY(v_attempt_ids);
    END IF;
    IF to_regclass('public.exam_attempt_subjects') IS NOT NULL THEN
      DELETE FROM public.exam_attempt_subjects WHERE attempt_id = ANY(v_attempt_ids);
    END IF;
  END IF;
  DELETE FROM public.exam_attempts WHERE id = ANY(v_attempt_ids);
  GET DIAGNOSTICS v_deleted_attempts = ROW_COUNT;
  DELETE FROM public.exam_attempts WHERE user_id = ANY(v_user_ids);
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  v_deleted_attempts := v_deleted_attempts + v_rows;

  -- 3. Hapus user_settings & competency
  IF to_regclass('public.user_settings') IS NOT NULL THEN
    DELETE FROM public.user_settings WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.student_competency') IS NOT NULL THEN
    DELETE FROM public.student_competency WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.user_competency') IS NOT NULL THEN
    DELETE FROM public.user_competency WHERE user_id = ANY(v_user_ids);
  END IF;

  -- 4. Hapus profil & akun auth.users (identities/emails dibersihkan eksplisit
  --    agar aman meski cascade FK tidak tersedia di beberapa versi GoTrue)
  IF to_regclass('auth.identities') IS NOT NULL THEN
    DELETE FROM auth.identities WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('auth.emails') IS NOT NULL AND EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'auth' AND table_name = 'emails' AND column_name = 'user_id'
  ) THEN
    DELETE FROM auth.emails WHERE user_id = ANY(v_user_ids);
  END IF;
  DELETE FROM public.profiles WHERE id = ANY(v_user_ids);
  DELETE FROM auth.users WHERE id = ANY(v_user_ids);
  GET DIAGNOSTICS v_deleted_users = ROW_COUNT;

  v_remaining := greatest(0, v_remaining - v_deleted_users);

  RETURN jsonb_build_object(
    'success', true,
    'deleted_users', v_deleted_users,
    'deleted_attempts', v_deleted_attempts,
    'remaining', v_remaining
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_question_filter_options()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog
AS $$
  SELECT jsonb_build_object(
    'levels',   coalesce((SELECT jsonb_agg(DISTINCT q.education_level_id ORDER BY q.education_level_id)
                          FROM public.questions q
                          WHERE q.education_level_id IS NOT NULL), '[]'::jsonb),
    'grades',   coalesce((SELECT jsonb_agg(DISTINCT q.grade ORDER BY q.grade)
                          FROM public.questions q
                          WHERE q.grade IS NOT NULL), '[]'::jsonb),
    'subjects', coalesce((SELECT jsonb_agg(DISTINCT q.subject_name ORDER BY q.subject_name)
                          FROM public.questions q
                          WHERE nullif(btrim(q.subject_name), '') IS NOT NULL), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.get_question_filter_options() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_question_filter_options() TO authenticated;

CREATE OR REPLACE FUNCTION private.subject_session_conflict(p_user_id uuid, p_grade integer, p_subject text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  a public.exam_attempts%ROWTYPE;
  conflict jsonb;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:' || p_user_id::text, 0));
  FOR a IN
    SELECT * FROM public.exam_attempts
    WHERE user_id = p_user_id AND grade = p_grade AND subject_name = p_subject AND attempt_status = 'IN_PROGRESS'
    ORDER BY started_at DESC, id
    FOR UPDATE
  LOOP
    IF a.attempt_type = 'TRYOUT' AND a.started_at IS NOT NULL
       AND a.duration_minutes > 0
       AND a.started_at + a.duration_minutes * interval '1 minute' <= clock_timestamp() THEN
      UPDATE public.exam_attempts SET attempt_status = 'EXPIRED' WHERE id = a.id;
      CONTINUE;
    END IF;

    IF a.attempt_type = 'GAMIFICATION' THEN
      CONTINUE;
    END IF;

    IF conflict IS NULL THEN
      conflict := jsonb_build_object(
        'status', 'SUBJECT_SESSION_ACTIVE',
        'reason', 'EXISTING_SESSION',
        'existing_session', jsonb_build_object(
          'attempt_id', a.id,
          'attempt_type', a.attempt_type,
          'subject_name', a.subject_name,
          'tka_code', a.tka_code,
          'can_resume', a.attempt_type IN ('EXERCISE', 'ASSIGNMENT', 'ASSESSMENT')
            OR (a.attempt_type = 'TRYOUT' AND a.tka_code IS NOT NULL)
        )
      );
    END IF;
  END LOOP;
  RETURN conflict;
END $$;

-- Source: migration_generic_exam_attempt.sql (last definition wins)
CREATE OR REPLACE FUNCTION public.submit_exam_attempt(p_attempt_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
  u uuid := auth.uid();
  kind text;
  v_flag boolean;
  v_owner uuid;
  v_result jsonb;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  IF to_regclass('private.mapadventure_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.mapadventure_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use MapAdventure RPC' USING ERRCODE='42501'; END IF;
  END IF;
  IF to_regclass('private.virtualpet_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.virtualpet_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use VirtualPet RPC' USING ERRCODE='42501'; END IF;
  END IF;
  IF to_regclass('private.bossfight_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.bossfight_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use BossFight endpoint' USING ERRCODE='42501'; END IF;
  END IF;
  SELECT attempt_type,user_id INTO kind,v_owner FROM public.exam_attempts WHERE id=p_attempt_id AND user_id=u FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Attempt unavailable' USING ERRCODE='42501'; END IF;
  -- Tag gamification adalah pagar terakhir: sesi privat yang hilang tidak boleh
  -- membuat attempt game bisa disubmit lewat jalur generik.
  IF kind='GAMIFICATION' THEN RAISE EXCEPTION 'Use the game-specific RPC' USING ERRCODE='42501'; END IF;
  IF kind='EXERCISE' OR kind='ASSIGNMENT' OR kind='ASSESSMENT' THEN RETURN public.submit_exercise_attempt(p_attempt_id); END IF;
  -- All counters belong to delegated submit RPCs, never to this dispatcher.
  -- The attempt lock and downstream IN_PROGRESS guard serialize retries.
  RETURN public.submit_tka_attempt(p_attempt_id);
END $$;

CREATE OR REPLACE FUNCTION public.save_exam_answer(p_attempt_id uuid,p_question_id uuid,p_answer_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
  u uuid := auth.uid();
  kind text;
  v_flag boolean;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  IF to_regclass('private.mapadventure_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.mapadventure_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use MapAdventure RPC' USING ERRCODE='42501'; END IF;
  END IF;
  IF to_regclass('private.virtualpet_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.virtualpet_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use VirtualPet RPC' USING ERRCODE='42501'; END IF;
  END IF;
  IF to_regclass('private.bossfight_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.bossfight_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use BossFight endpoint' USING ERRCODE='42501'; END IF;
  END IF;
  SELECT attempt_type INTO kind FROM public.exam_attempts WHERE id=p_attempt_id AND user_id=u FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Attempt unavailable' USING ERRCODE='42501'; END IF;
  IF kind='GAMIFICATION' THEN RAISE EXCEPTION 'Use the game-specific RPC' USING ERRCODE='42501'; END IF;
  IF kind='EXERCISE' THEN RETURN public.save_exercise_answer(p_attempt_id,p_question_id,p_answer_payload); END IF;
  IF kind='ASSIGNMENT' THEN RETURN public.save_exercise_answer(p_attempt_id,p_question_id,p_answer_payload); END IF;
  IF kind='ASSESSMENT' THEN RETURN public.save_exercise_answer(p_attempt_id,p_question_id,p_answer_payload); END IF;
  RETURN public.save_tka_answer(p_attempt_id,p_question_id,p_answer_payload);
END $$;

CREATE OR REPLACE FUNCTION public.resume_exam_attempt(p_attempt_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid := auth.uid(); kind text; v_flag boolean;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  IF to_regclass('private.mapadventure_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.mapadventure_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use MapAdventure RPC' USING ERRCODE='42501'; END IF;
  END IF;
  IF to_regclass('private.virtualpet_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.virtualpet_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use VirtualPet RPC' USING ERRCODE='42501'; END IF;
  END IF;
  IF to_regclass('private.bossfight_sessions') IS NOT NULL THEN
    EXECUTE 'SELECT EXISTS(SELECT 1 FROM private.bossfight_sessions WHERE attempt_id=$1)'
      INTO v_flag USING p_attempt_id;
    IF v_flag THEN RAISE EXCEPTION 'Use BossFight endpoint' USING ERRCODE='42501'; END IF;
  END IF;
  SELECT attempt_type INTO kind FROM public.exam_attempts WHERE id=p_attempt_id AND user_id=u FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Attempt unavailable' USING ERRCODE='42501'; END IF;
  IF kind='GAMIFICATION' THEN RAISE EXCEPTION 'Use the game-specific RPC' USING ERRCODE='42501'; END IF;
  IF kind='EXERCISE' THEN RETURN public.resume_student_exercise(p_attempt_id); END IF;
  IF kind='ASSIGNMENT' THEN RETURN public.resume_student_exercise(p_attempt_id); END IF;
  IF kind='ASSESSMENT' THEN RETURN public.resume_student_exercise(p_attempt_id); END IF;
  RETURN public.resume_tka_tryout(p_attempt_id);
END $$;

CREATE OR REPLACE FUNCTION public.get_student_assessment_subjects()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_level text;
  v_grade integer;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(trim(coalesce(p.education_level, '')))
  INTO v_level
  FROM public.profiles p
  WHERE p.id = v_user_id;

  IF v_level IS NULL OR v_level NOT IN ('sd', 'smp', 'sma') THEN
    RAISE EXCEPTION 'Jenjang pendidikan belum ditetapkan pada profilmu.' USING ERRCODE = '22023';
  END IF;

  v_grade := CASE v_level WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END;

  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'name', s.name,
      'subject_code', s.subject_code,
      'configuration', configuration.value
    ) ORDER BY s.name, s.subject_code)
    FROM public.subjects s
    LEFT JOIN LATERAL (
      SELECT jsonb_build_object(
        'tka_code', c.tka_code,
        'total_questions', c.total_questions,
        'duration_minutes', c.duration_minutes,
        'type', c.type
      ) AS value
      FROM public.tka_configurations c
      WHERE c.subject_code = s.subject_code
        AND lower(trim(c.education_level)) = v_level
      ORDER BY CASE WHEN c.is_default = 1 THEN 0 ELSE 1 END, c.tka_code, c.id
      LIMIT 1
    ) configuration ON true
    WHERE (
      lower(trim(coalesce(s.education_level_id, ''))) = v_level
      OR s.subject_code ILIKE '%-' || v_level
    )
      AND COALESCE(s.is_active, true)
      AND NOT EXISTS (
        SELECT 1
        FROM public.exam_attempts ea
        WHERE ea.user_id = v_user_id
          AND ea.attempt_type = 'ASSESSMENT'
          AND ea.attempt_status = 'SUBMITTED'
          AND (ea.grade IS NULL OR ea.grade = v_grade)
          AND (
            lower(btrim(coalesce(ea.subject_name, ''))) = lower(btrim(s.name))
            OR lower(btrim(coalesce(ea.subject_name, ''))) = lower(btrim(s.subject_code))
          )
      )
  ), '[]'::jsonb);
END;
$function$;
REVOKE ALL ON FUNCTION public.get_student_assessment_subjects() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_assessment_subjects() TO authenticated;

CREATE OR REPLACE FUNCTION public.resume_student_exercise(p_attempt_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=auth.uid(); a public.exam_attempts%ROWTYPE; qs jsonb; ans jsonb;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  -- Helper ini melayani sesi latihan mandiri (EXERCISE) dan tugas sekolah (ASSIGNMENT).
  SELECT * INTO a FROM public.exam_attempts
  WHERE id=p_attempt_id AND user_id=u AND attempt_type IN('EXERCISE','ASSIGNMENT') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Practice session unavailable' USING ERRCODE='42501'; END IF;
  IF a.attempt_status<>'IN_PROGRESS' THEN RAISE EXCEPTION 'Practice session is not active'; END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'question_id',q.id,'question_version_id',v.id,'question_order',aq.question_order,
    'question_type',q.question_type,'question_text',v.question_text,'instruction',v.instruction,
    'stimulus',(SELECT jsonb_build_object('title',s.title,'content_text',s.content_text,
      'file_url',s.file_url,'media_description',s.media_description) FROM public.question_stimuli s WHERE s.id=v.stimulus_id),
    'options',coalesce((SELECT jsonb_agg(jsonb_build_object('option_code',o.option_code,'option_text',o.option_text)
      ORDER BY o.option_order,o.option_code) FROM public.question_options o WHERE o.question_version_id=v.id),'[]'::jsonb),
    'category_items',coalesce((SELECT jsonb_agg(jsonb_build_object('item_number',c.item_number,
      'item_text',c.item_text,'category_label',c.category_label) ORDER BY c.item_number)
      FROM public.question_category_items c WHERE c.question_version_id=v.id),'[]'::jsonb)
  ) ORDER BY aq.question_order),'[]'::jsonb) INTO qs
  FROM public.exam_attempt_questions aq JOIN public.questions q ON q.id=aq.question_id
  JOIN public.question_versions v ON v.id=aq.question_version_id AND v.question_id=q.id
  WHERE aq.attempt_id=a.id;
  SELECT coalesce(jsonb_object_agg(x.question_id::text,x.answer_payload),'{}'::jsonb) INTO ans
  FROM public.exam_attempt_answers x WHERE x.attempt_id=a.id;
  RETURN jsonb_build_object('attempt_id',a.id,'subject_name',a.subject_name,'grade',a.grade,
    'education_level',a.education_level,'attempt_type',a.attempt_type,'duration_minutes',a.duration_minutes,'total_questions',a.total_questions,
    'started_at',a.started_at,'tka_code',a.tka_code,'questions',qs,'answers',ans,
    'remaining_seconds',NULL);
END $$;

CREATE OR REPLACE FUNCTION public.save_exercise_answer(
  p_attempt_id uuid,
  p_question_id uuid,
  p_answer_payload jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_question_type text;
  v_question_version_id uuid;
  v_now timestamptz;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.';
  END IF;

  SELECT * INTO v_attempt
  FROM public.exam_attempts
  WHERE id = p_attempt_id AND user_id = v_user_id AND attempt_type IN('EXERCISE','ASSIGNMENT')
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi latihan tidak ditemukan.';
  END IF;
  IF (v_attempt.attempt_status <> 'IN_PROGRESS' OR v_attempt.attempt_type NOT IN('EXERCISE','ASSIGNMENT')) THEN
    RAISE EXCEPTION 'Sesi latihan sudah selesai atau tidak aktif.';
  END IF;
  v_now := clock_timestamp();


  SELECT q.question_type, aq.question_version_id
  INTO v_question_type, v_question_version_id
  FROM public.exam_attempt_questions aq
  JOIN public.questions q ON q.id = aq.question_id
  JOIN public.question_versions qv
    ON qv.id = aq.question_version_id AND qv.question_id = aq.question_id
  WHERE aq.attempt_id = p_attempt_id AND aq.question_id = p_question_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Soal tidak terdaftar dalam sesi ujian.';
  END IF;

  IF NOT private.exam_answer_payload_is_valid(
    v_question_version_id, v_question_type, p_answer_payload
  ) THEN
    RAISE EXCEPTION 'Jawaban tidak sesuai dengan struktur soal.';
  END IF;

  INSERT INTO public.exam_attempt_answers (attempt_id, question_id, answer_payload, answered_at)
  VALUES (p_attempt_id, p_question_id, p_answer_payload, v_now)
  ON CONFLICT (attempt_id, question_id) DO UPDATE SET
    answer_payload = EXCLUDED.answer_payload,
    answered_at = EXCLUDED.answered_at;

  RETURN jsonb_build_object(
    'saved', true,
    'attempt_id', p_attempt_id,
    'question_id', p_question_id,
    'question_type', v_question_type,
    'answered_at', v_now
  );
END;
$function$;

-- Source: migration-start-student-exercise.sql (last definition wins)
CREATE OR REPLACE FUNCTION public.submit_exercise_attempt(p_attempt_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_school_id uuid;
  v_total integer;
  v_correct integer;
  v_score numeric(6,2);
  v_submitted_after_deadline boolean := false;
  v_subject text;
  v_overall_score integer;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.';
  END IF;

  SELECT * INTO v_attempt
  FROM public.exam_attempts
  WHERE id = p_attempt_id AND user_id = v_user_id AND attempt_type IN ('EXERCISE', 'ASSIGNMENT', 'ASSESSMENT')
  FOR UPDATE;

  IF NOT FOUND OR v_attempt.attempt_status <> 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Sesi latihan tidak ditemukan atau sudah selesai.';
  END IF;

  -- Submit setelah deadline adalah auto-submit: nilai dihitung hanya dari
  -- jawaban yang sudah tersimpan. save_exam_answer tetap menolak jawaban baru.
  v_submitted_after_deadline := false;

  SELECT COUNT(*)::integer,
         COUNT(*) FILTER (
           WHERE private.exam_answer_is_correct(
             aq.question_version_id, q.question_type, COALESCE(a.answer_payload, '{}'::jsonb)
           )
         )::integer
  INTO v_total, v_correct
  FROM public.exam_attempt_questions aq
  JOIN public.questions q ON q.id = aq.question_id
  LEFT JOIN public.exam_attempt_answers a
    ON a.attempt_id = aq.attempt_id AND a.question_id = aq.question_id
  WHERE aq.attempt_id = v_attempt.id;

  v_score := CASE WHEN v_total = 0 THEN 0
                  ELSE ROUND((v_correct::numeric / v_total) * 100, 2)
             END;

  UPDATE public.exam_attempts
  SET attempt_status = 'SUBMITTED', correct_answers = v_correct,
      score = v_score, submitted_at = clock_timestamp()
  WHERE id = v_attempt.id AND user_id = v_user_id AND attempt_status = 'IN_PROGRESS';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi ujian sudah diproses oleh permintaan lain.';
  END IF;

  -- Same transaction as grading; only the first successful submit reaches here.
  UPDATE public.profiles
  SET tryout_counter = COALESCE(tryout_counter, 0) + 1
  WHERE id = v_attempt.user_id AND is_subscribed IS FALSE;

  -- Recalculate once after accounting, atomically with submission.
  IF public.get_setting('AUTO_CALC_COMPETENCY', 'SYSTEM') = '1' THEN
    PERFORM public.recalc_student_competency(v_attempt.user_id, v_attempt.id);
    SELECT p.school_id INTO v_school_id
    FROM public.profiles p WHERE p.id = v_attempt.user_id;
    IF v_school_id IS NOT NULL THEN
      PERFORM public.recalc_school_competency(v_school_id, v_attempt.id);
    END IF;
  END IF;

  SELECT q.subject_code
    INTO v_subject
  FROM public.exam_attempt_questions eaq
  JOIN public.questions q ON q.id = eaq.question_id
  WHERE eaq.attempt_id = v_attempt.id
    AND q.subject_code IS NOT NULL
  LIMIT 1;

  IF v_subject IS NOT NULL THEN
    SELECT CASE
      WHEN us.value IS NULL OR btrim(us.value) = '' THEN NULL
      ELSE us.value::integer
    END
      INTO v_overall_score
    FROM public.user_states us
    WHERE us.user_id = v_attempt.user_id
      AND us."group" = 'COMPETENCY'
      AND us.name = v_subject
    LIMIT 1;
  END IF;

  RETURN jsonb_build_object(
    'attempt_id', v_attempt.id,
    'total_questions', v_total,
    'correct_answers', v_correct,
    'incorrect_or_unanswered', v_total - v_correct,
    'score', v_score,
    'status', 'SUBMITTED',
    'submitted_after_deadline', v_submitted_after_deadline,
    'subject', v_subject,
    'overall_score', v_overall_score
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_student_assessment(p_subject_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  u uuid := auth.uid();
  lvl text;
  subj_lvl text;
  g integer;
  subj text;
  aid uuid;
  conflict jsonb;
  selected uuid[] := '{}';
  more uuid[];
  r record;
  actual integer;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501'; END IF;
  IF p_subject_code IS NULL OR btrim(p_subject_code) = '' THEN
    RAISE EXCEPTION 'Invalid assessment configuration' USING ERRCODE = '22023';
  END IF;

  SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id = u;
  IF lvl IS NULL OR lvl NOT IN ('sd', 'smp', 'sma') THEN
    RAISE EXCEPTION 'Education level mismatch' USING ERRCODE = '42501';
  END IF;

  SELECT name, lower(btrim(coalesce(education_level_id, ''))) INTO subj, subj_lvl
  FROM public.subjects
  WHERE subject_code = p_subject_code AND COALESCE(is_active, true);
  IF subj IS NULL THEN RAISE EXCEPTION 'Subject unavailable' USING ERRCODE = '22023'; END IF;
  IF subj_lvl <> lvl THEN
    RAISE EXCEPTION 'Education level mismatch' USING ERRCODE = '42501';
  END IF;

  g := CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END;
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:' || u::text, 0));

  SELECT id INTO aid FROM public.exam_attempts
  WHERE user_id = u AND grade = g AND subject_name = subj
    AND attempt_type = 'ASSESSMENT' AND attempt_status = 'IN_PROGRESS'
  ORDER BY started_at DESC, id LIMIT 1 FOR UPDATE;
  IF aid IS NOT NULL THEN
    RETURN public.resume_student_exercise(aid) || jsonb_build_object('resumed', true);
  END IF;

  conflict := private.subject_session_conflict(u, g, subj);
  IF conflict IS NOT NULL THEN RETURN conflict; END IF;

  IF EXISTS (
    SELECT 1 FROM public.exam_attempts
    WHERE user_id = u AND attempt_type = 'ASSESSMENT' AND attempt_status = 'SUBMITTED'
      AND (grade IS NULL OR grade = g)
      AND (lower(btrim(coalesce(subject_name, ''))) = lower(btrim(subj))
           OR lower(btrim(coalesce(subject_name, ''))) = lower(btrim(p_subject_code)))
  ) THEN
    RAISE EXCEPTION 'Penilaian awal untuk mata pelajaran ini sudah selesai.' USING ERRCODE = '22023';
  END IF;

  -- Pilih 1 soal MUDAH dan 1 soal SEDANG untuk setiap tema/topik sesuai mapel & level siswa.
  FOR r IN
    SELECT q.theme, q.topic
    FROM public.questions q
    WHERE q.subject_code = p_subject_code
      AND q.grade = g
      AND lower(q.education_level_id) = lvl
      AND q.question_status = 'PUBLISHED'
      AND EXISTS (
        SELECT 1 FROM public.question_versions v
        WHERE v.question_id = q.id AND v.version_status = 'PUBLISHED'
      )
    GROUP BY q.theme, q.topic
    ORDER BY random()
  LOOP
    SELECT coalesce(array_agg(x.id), '{}'::uuid[]) INTO more FROM (
      SELECT q.id FROM public.questions q
      WHERE q.subject_code = p_subject_code
        AND q.grade = g
        AND lower(q.education_level_id) = lvl
        AND q.question_status = 'PUBLISHED'
        AND q.theme IS NOT DISTINCT FROM r.theme
        AND q.topic IS NOT DISTINCT FROM r.topic
        AND upper(btrim(coalesce(q.difficulty, ''))) = 'MUDAH'
        AND NOT (q.id = ANY(selected))
        AND EXISTS (
          SELECT 1 FROM public.question_versions v
          WHERE v.question_id = q.id AND v.version_status = 'PUBLISHED'
        )
      ORDER BY random() LIMIT 1
    ) x;
    selected := selected || more;
    EXIT WHEN cardinality(selected) >= 30;

    SELECT coalesce(array_agg(x.id), '{}'::uuid[]) INTO more FROM (
      SELECT q.id FROM public.questions q
      WHERE q.subject_code = p_subject_code
        AND q.grade = g
        AND lower(q.education_level_id) = lvl
        AND q.question_status = 'PUBLISHED'
        AND q.theme IS NOT DISTINCT FROM r.theme
        AND q.topic IS NOT DISTINCT FROM r.topic
        AND upper(btrim(coalesce(q.difficulty, ''))) = 'SEDANG'
        AND NOT (q.id = ANY(selected))
        AND EXISTS (
          SELECT 1 FROM public.question_versions v
          WHERE v.question_id = q.id AND v.version_status = 'PUBLISHED'
        )
      ORDER BY random() LIMIT 1
    ) x;
    selected := selected || more;
    EXIT WHEN cardinality(selected) >= 30;
  END LOOP;

  -- Jika masih ada sisa slot (< 30), isi secara acak dengan difficulty = SEDANG.
  IF cardinality(selected) < 30 THEN
    SELECT coalesce(array_agg(x.id), '{}'::uuid[]) INTO more FROM (
      SELECT q.id FROM public.questions q
      WHERE q.subject_code = p_subject_code
        AND q.grade = g
        AND lower(q.education_level_id) = lvl
        AND q.question_status = 'PUBLISHED'
        AND upper(btrim(coalesce(q.difficulty, ''))) = 'SEDANG'
        AND NOT (q.id = ANY(selected))
        AND EXISTS (
          SELECT 1 FROM public.question_versions v
          WHERE v.question_id = q.id AND v.version_status = 'PUBLISHED'
        )
      ORDER BY random()
      LIMIT 30 - cardinality(selected)
    ) x;
    selected := selected || more;
  END IF;

  IF cardinality(selected) > 30 THEN
    selected := selected[1:30];
  END IF;

  IF cardinality(selected) = 0 THEN
    RAISE EXCEPTION 'No published questions available';
  END IF;

  INSERT INTO public.exam_attempts(
    user_id, education_level, grade, subject_name, duration_minutes,
    total_questions, attempt_type, started_at, deadline_at
  )
  VALUES (
    u, upper(lvl), g, subj, 60,
    cardinality(selected), 'ASSESSMENT', clock_timestamp(), NULL
  )
  RETURNING id INTO aid;

  INSERT INTO public.exam_attempt_questions(attempt_id, question_id, question_version_id, question_order)
  SELECT aid, q.id, v.id, row_number() OVER (ORDER BY random())::integer
  FROM public.questions q
  JOIN LATERAL (
    SELECT id FROM public.question_versions
    WHERE question_id = q.id AND version_status = 'PUBLISHED'
    ORDER BY version_number DESC, id DESC LIMIT 1
  ) v ON true
  WHERE q.id = ANY(selected);

  GET DIAGNOSTICS actual = ROW_COUNT;
  IF actual = 0 THEN RAISE EXCEPTION 'No published questions available'; END IF;

  UPDATE public.exam_attempts SET total_questions = actual WHERE id = aid;
  RETURN public.resume_student_exercise(aid) || jsonb_build_object('resumed', false);
END $$;

CREATE OR REPLACE FUNCTION public.admin_stimuli(p_action text, p_payload jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
SET lock_timeout = '5s'
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_search text;
  v_level text;
  v_subject text;
  v_offset integer;
  v_limit integer := 25;
  v_locked public.question_stimuli%ROWTYPE;
  v_type text;
  v_usage text;
  v_result jsonb;
BEGIN
  IF v_actor IS NULL
     OR NOT EXISTS (
       SELECT 1
       FROM public.profiles pr
       JOIN auth.users u ON u.id = pr.id
       WHERE pr.id = v_actor
         AND pr.account_type = 'ADMIN'
         AND pr.account_status = 'active'
         AND u.email_confirmed_at IS NOT NULL
         AND u.deleted_at IS NULL
         AND (u.banned_until IS NULL OR u.banned_until <= now())
     )
     OR NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat mengakses manajemen stimulus.' USING ERRCODE = '42501';
  END IF;

  IF p_action = 'metadata' THEN
    RETURN jsonb_build_object(
      'education_levels', COALESCE((
        SELECT jsonb_agg(to_jsonb(e) ORDER BY e.grade)
        FROM public.education_levels e
      ), '[]'::jsonb),
      'subjects', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', s.id,
            'subject_code', s.subject_code,
            'subject_name', s.name,
            'education_level_id', s.education_level_id
          )
          ORDER BY s.education_level_id, s.name
        )
        FROM public.subjects s
        WHERE s.is_active
      ), '[]'::jsonb)
    );
  END IF;

  IF p_action = 'search' THEN
    IF p_payload ? 'filters' AND jsonb_typeof(p_payload->'filters') IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'Filter tidak valid.';
    END IF;
    v_search := NULLIF(btrim(coalesce(p_payload->>'search', '')), '');
    v_level := NULLIF(btrim(coalesce(p_payload->'filters'->>'education_level_id', '')), '');
    v_subject := NULLIF(btrim(coalesce(p_payload->'filters'->>'subject_code', '')), '');
    v_offset := greatest(0, coalesce((p_payload->>'offset')::integer, 0));

    WITH matched AS MATERIALIZED (
      SELECT s.id, s.stimulus_code, s.created_at
      FROM public.question_stimuli s
      WHERE (
        v_level IS NULL OR EXISTS (
          SELECT 1
          FROM public.question_versions qv
          JOIN public.questions q ON q.id = qv.question_id
          WHERE qv.stimulus_id = s.id
            AND q.question_status <> 'ARCHIVED'
            AND q.education_level_id = v_level
        )
      )
      AND (
        v_subject IS NULL OR EXISTS (
          SELECT 1
          FROM public.question_versions qv
          JOIN public.questions q ON q.id = qv.question_id
          WHERE qv.stimulus_id = s.id
            AND q.question_status <> 'ARCHIVED'
            AND q.subject_code = v_subject
        )
      )
      AND (
        v_search IS NULL
        OR strpos(lower(concat_ws(' ', s.stimulus_code, s.title, s.content_text, s.source_reference)), lower(v_search)) > 0
        OR EXISTS (
          SELECT 1
          FROM public.question_versions qv
          JOIN public.questions q ON q.id = qv.question_id
          WHERE qv.stimulus_id = s.id
            AND q.question_status <> 'ARCHIVED'
            AND strpos(lower(concat_ws(' ', q.question_code, q.subject_code, q.subject_name)), lower(v_search)) > 0
        )
      )
      ORDER BY s.created_at DESC NULLS LAST, s.stimulus_code ASC, s.id ASC
      LIMIT 501
    ),
    capped AS MATERIALIZED (
      SELECT * FROM matched LIMIT 500
    ),
    page AS (
      SELECT * FROM capped LIMIT v_limit OFFSET v_offset
    ),
    hydrated AS (
      SELECT
        to_jsonb(s) || jsonb_build_object(
          'education_levels', COALESCE((
            SELECT jsonb_agg(DISTINCT q.education_level_id ORDER BY q.education_level_id)
            FROM public.question_versions qv
            JOIN public.questions q ON q.id = qv.question_id
            WHERE qv.stimulus_id = s.id
              AND q.question_status <> 'ARCHIVED'
              AND q.education_level_id IS NOT NULL
          ), '[]'::jsonb),
          'subjects', COALESCE((
            SELECT jsonb_agg(DISTINCT q.subject_name ORDER BY q.subject_name)
            FROM public.question_versions qv
            JOIN public.questions q ON q.id = qv.question_id
            WHERE qv.stimulus_id = s.id
              AND q.question_status <> 'ARCHIVED'
              AND q.subject_name IS NOT NULL
          ), '[]'::jsonb),
          'linked_questions_count', (
            SELECT count(DISTINCT q.id)
            FROM public.question_versions qv
            JOIN public.questions q ON q.id = qv.question_id
            WHERE qv.stimulus_id = s.id
              AND q.question_status <> 'ARCHIVED'
          ),
          'question_codes', COALESCE((
            SELECT jsonb_agg(DISTINCT q.question_code ORDER BY q.question_code)
            FROM public.question_versions qv
            JOIN public.questions q ON q.id = qv.question_id
            WHERE qv.stimulus_id = s.id
              AND q.question_status <> 'ARCHIVED'
              AND q.question_code IS NOT NULL
          ), '[]'::jsonb)
        ) AS data,
        p.created_at,
        p.stimulus_code,
        p.id
      FROM page p
      JOIN public.question_stimuli s ON s.id = p.id
    )
    SELECT jsonb_build_object(
      'rows', COALESCE((
        SELECT jsonb_agg(h.data ORDER BY h.created_at DESC NULLS LAST, h.stimulus_code ASC, h.id ASC)
        FROM hydrated h
      ), '[]'::jsonb),
      'total', (SELECT count(*) FROM capped),
      'capped', (SELECT count(*) > 500 FROM matched),
      'cap', 500,
      'limit', v_limit,
      'offset', v_offset
    ) INTO v_result;

    RETURN v_result;
  END IF;

  IF p_action = 'save' THEN
    SELECT * INTO v_locked
    FROM public.question_stimuli
    WHERE id = (p_payload->>'id')::uuid
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stimulus tidak ditemukan.';
    END IF;

    v_type := upper(btrim(coalesce(p_payload->>'stimulus_type', v_locked.stimulus_type, 'TEKS')));
    IF v_type NOT IN ('TEKS', 'GAMBAR', 'TABEL', 'CAMPURAN') THEN
      RAISE EXCEPTION 'Tipe stimulus tidak valid.';
    END IF;

    v_usage := upper(btrim(coalesce(p_payload->>'usage_rights', v_locked.usage_rights, 'ORISINAL')));
    IF v_usage NOT IN ('ORISINAL', 'BERLISENSI', 'IZIN_TERTULIS', 'DOMAIN_PUBLIK') THEN
      RAISE EXCEPTION 'Hak penggunaan stimulus tidak valid.';
    END IF;

    PERFORM set_config('app.allow_stimulus_edit', '1', true);

    UPDATE public.question_stimuli
    SET
      stimulus_type = v_type,
      title = NULLIF(btrim(coalesce(p_payload->>'title', '')), ''),
      content_text = coalesce(p_payload->>'content_text', ''),
      file_url = NULLIF(btrim(coalesce(p_payload->>'file_url', '')), ''),
      media_description = NULLIF(btrim(coalesce(p_payload->>'media_description', '')), ''),
      source_reference = NULLIF(btrim(coalesce(p_payload->>'source_reference', '')), ''),
      usage_rights = v_usage
    WHERE id = v_locked.id
    RETURNING to_jsonb(question_stimuli) INTO v_result;

    RETURN jsonb_build_object('success', true, 'stimulus', v_result);
  END IF;

  RAISE EXCEPTION 'Tindakan tidak didukung.';
END;
$$;

CREATE OR REPLACE FUNCTION private.trg_questions_auto_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  IF NEW.question_code IS NULL OR btrim(NEW.question_code) = '' THEN
    NEW.question_code := 'SOAL-' || lpad(nextval('public.seq_questions')::text, 6, '0');
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION
  private.trg_questions_auto_code(),
  private.trg_question_stimuli_auto_code(),
  private.trg_tka_configurations_auto_code(),
  private.trg_tryouts_auto_code()
FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.trg_question_stimuli_auto_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  IF NEW.stimulus_code IS NULL OR btrim(NEW.stimulus_code) = '' THEN
    NEW.stimulus_code := 'STIM-' || lpad(nextval('public.seq_question_stimuli')::text, 6, '0');
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION private.trg_tka_configurations_auto_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  IF NEW.tka_code IS NULL OR btrim(NEW.tka_code) = '' THEN
    NEW.tka_code := 'TKA-' || lpad(nextval('public.seq_tka_configurations')::text, 4, '0');
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION private.trg_tryouts_auto_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  IF NEW.tryout_code IS NULL OR btrim(NEW.tryout_code) = '' THEN
    NEW.tryout_code := 'TRYOUT-' || lpad(nextval('public.seq_tryouts')::text, 4, '0');
  END IF;
  RETURN NEW;
END;
$$;

-- Snapshot-safe grading helper used when a game stores a frozen pool in private.*_sessions.
CREATE OR REPLACE FUNCTION private.gamification_grade_frozen(p_question jsonb, p_answer jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog
AS $$
DECLARE
  v_codes jsonb;
  v_cats jsonb;
  v_keys jsonb := coalesce(p_question->'answer_keys', '{}'::jsonb);
  v_expected_codes jsonb := coalesce(v_keys->'option_codes', v_keys->'options', '[]'::jsonb);
  v_expected_cats jsonb := coalesce(v_keys->'category_answers', v_keys->'categories', '{}'::jsonb);
  v_type text := coalesce(p_question->>'type', p_question->>'question_type');
  v_item jsonb;
  v_k text;
  v_val text;
  v_ok boolean := true;
BEGIN
  IF p_answer IS NULL OR jsonb_typeof(p_answer) <> 'object' THEN
    RETURN false;
  END IF;
  v_codes := coalesce(p_answer->'option_codes', '[]'::jsonb);
  v_cats := coalesce(p_answer->'category_answers', '{}'::jsonb);
  IF jsonb_typeof(v_codes) <> 'array' OR jsonb_typeof(v_cats) <> 'object' THEN
    RETURN false;
  END IF;

  IF v_type IN ('PG_TUNGGAL', 'PGK_MA') THEN
    IF v_cats <> '{}'::jsonb
       OR (v_type = 'PG_TUNGGAL' AND jsonb_array_length(v_codes) <> 1)
       OR jsonb_array_length(v_expected_codes) = 0 THEN
      RETURN false;
    END IF;
    RETURN (
      SELECT coalesce(jsonb_agg(x ORDER BY x), '[]'::jsonb)
      FROM jsonb_array_elements_text(v_codes) AS x
    ) = (
      SELECT coalesce(jsonb_agg(x ORDER BY x), '[]'::jsonb)
      FROM jsonb_array_elements_text(v_expected_codes) AS x
    );
  ELSIF v_type = 'PGK_KATEGORI' THEN
    IF v_codes <> '[]'::jsonb
       OR jsonb_array_length(coalesce(p_question->'category_items', '[]'::jsonb)) = 0 THEN
      RETURN false;
    END IF;
    FOR v_item IN SELECT value FROM jsonb_array_elements(p_question->'category_items') LOOP
      v_k := v_item->>'item_number';
      v_val := v_cats->>v_k;
      IF v_val IS NULL
         OR upper(btrim(v_val)) IS DISTINCT FROM upper(btrim(coalesce(v_expected_cats->>v_k, ''))) THEN
        v_ok := false;
      END IF;
    END LOOP;
    RETURN v_ok;
  END IF;
  RETURN false;
END;
$$;

CREATE OR REPLACE FUNCTION private.gamification_payload_is_valid_frozen(p_question jsonb, p_answer jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog
AS $$
DECLARE
  v_codes jsonb := coalesce(p_answer->'option_codes', '[]'::jsonb);
  v_cats jsonb := coalesce(p_answer->'category_answers', '{}'::jsonb);
  v_type text := coalesce(p_question->>'type', p_question->>'question_type');
  v_key text;
  v_val text;
BEGIN
  IF p_answer IS NULL OR jsonb_typeof(p_answer) <> 'object'
     OR jsonb_typeof(v_codes) <> 'array'
     OR jsonb_typeof(v_cats) <> 'object' THEN
    RETURN false;
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_object_keys(p_answer) AS k
    WHERE k NOT IN ('option_codes', 'category_answers')
  ) THEN
    RETURN false;
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_codes) AS x(val)
    WHERE jsonb_typeof(x.val) <> 'string' OR btrim(x.val #>> '{}') = ''
  ) THEN
    RETURN false;
  END IF;
  IF (SELECT count(*) FROM jsonb_array_elements_text(v_codes))
     <> (SELECT count(DISTINCT x) FROM jsonb_array_elements_text(v_codes) AS x) THEN
    RETURN false;
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements_text(v_codes) AS x(code)
    WHERE NOT EXISTS (
      SELECT 1 FROM jsonb_array_elements(coalesce(p_question->'options', '[]'::jsonb)) AS o
      WHERE o->>'option_code' = x.code
    )
  ) THEN
    RETURN false;
  END IF;
  IF v_type IN ('PG_TUNGGAL', 'PGK_MA') AND v_cats <> '{}'::jsonb THEN
    RETURN false;
  END IF;
  IF v_type = 'PG_TUNGGAL' AND jsonb_array_length(v_codes) <> 1 THEN
    RETURN false;
  END IF;
  IF v_type = 'PGK_KATEGORI' THEN
    IF jsonb_array_length(v_codes) <> 0 THEN
      RETURN false;
    END IF;
    IF EXISTS (
      SELECT 1 FROM jsonb_each(v_cats) AS item(k, v)
      WHERE jsonb_typeof(item.v) <> 'string'
    ) THEN
      RETURN false;
    END IF;
    FOR v_key, v_val IN SELECT key, value FROM jsonb_each_text(v_cats) LOOP
      IF btrim(v_key) = '' OR btrim(v_val) = ''
         OR NOT EXISTS (
           SELECT 1
           FROM jsonb_array_elements(coalesce(p_question->'category_items', '[]'::jsonb)) AS ci
           WHERE ci->>'item_number' = v_key
             AND EXISTS (
               SELECT 1
               FROM regexp_split_to_table(coalesce(ci->>'category_label', ''), '\s*/\s*') AS allowed
               WHERE upper(btrim(allowed)) = upper(btrim(v_val))
             )
         ) THEN
        RETURN false;
      END IF;
    END LOOP;
  END IF;
  RETURN v_type IN ('PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI');
END;
$$;

CREATE OR REPLACE FUNCTION public.get_gamification_questions(
  p_exam_id uuid,
  p_question_count integer DEFAULT 20,
  p_theme text DEFAULT NULL,
  p_topic text DEFAULT NULL,
  p_difficulty text DEFAULT NULL,
  p_is_additional boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_profile_level text;
  v_exam_level text;
  v_theme text := nullif(btrim(coalesce(p_theme, '')), '');
  v_topic text := nullif(btrim(coalesce(p_topic, '')), '');
  v_diff text := upper(btrim(coalesce(p_difficulty, '')));
  v_excluded uuid[] := '{}'::uuid[];
  v_rel text;
  v_pool_ids uuid[];
  v_candidates jsonb;
  v_primary jsonb := '[]'::jsonb;
  v_fallback jsonb := '[]'::jsonb;
  v_selected jsonb := '[]'::jsonb;
  v_questions jsonb := '[]'::jsonb;
  v_answers jsonb := '{}'::jsonb;
  v_need integer;
BEGIN
  -- 1. Validasi & identitas (fail closed)
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_exam_id IS NULL OR p_question_count IS NULL OR p_question_count NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Invalid gamification question request' USING ERRCODE = '22023';
  END IF;

  IF v_topic IS NOT NULL AND v_theme IS NULL THEN
    RAISE EXCEPTION 'Topic requires theme' USING ERRCODE = '22023';
  END IF;

  IF v_diff <> '' AND v_diff NOT IN ('MUDAH', 'SEDANG', 'SULIT', 'HOTS') THEN
    RAISE EXCEPTION 'Invalid difficulty parameter' USING ERRCODE = '22023';
  END IF;

  -- 2. Serialisasi & idempotensi per siswa
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:' || v_uid::text, 0));

  SELECT * INTO v_attempt
  FROM public.exam_attempts
  WHERE id = p_exam_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Exam attempt unavailable' USING ERRCODE = '22023';
  END IF;

  IF v_attempt.user_id IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'Forbidden exam attempt access' USING ERRCODE = '42501';
  END IF;

  IF v_attempt.attempt_type IS DISTINCT FROM 'GAMIFICATION'
     OR v_attempt.attempt_status IS DISTINCT FROM 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Gamification exam attempt must be IN_PROGRESS' USING ERRCODE = '22023';
  END IF;

  SELECT lower(btrim(coalesce(p.education_level, '')))
  INTO v_profile_level
  FROM public.profiles p
  WHERE p.id = v_uid;

  v_exam_level := lower(btrim(coalesce(v_attempt.education_level, '')));
  IF v_profile_level = '' OR v_profile_level NOT IN ('sd', 'smp', 'sma')
     OR v_exam_level <> v_profile_level THEN
    RAISE EXCEPTION 'Education level mismatch' USING ERRCODE = '42501';
  END IF;

  -- Jika p_is_additional = true, kecualikan soal yang sudah ada di pool sesi aktif attempt ini
  -- agar batch tambahan (mis. Fight to Death) tidak menduplikasi soal sebelumnya.
  IF coalesce(p_is_additional, false) THEN
    SELECT coalesce(array_agg(aq.question_id), '{}'::uuid[])
    INTO v_excluded
    FROM public.exam_attempt_questions aq
    WHERE aq.attempt_id = p_exam_id;

    FOREACH v_rel IN ARRAY ARRAY['private.bossfight_sessions', 'private.virtualpet_sessions', 'private.mapadventure_sessions'] LOOP
      IF to_regclass(v_rel) IS NOT NULL THEN
        EXECUTE format(
          'SELECT coalesce(array_agg((x->>''id'')::uuid), ''{}''::uuid[]) '
          || 'FROM %s s CROSS JOIN LATERAL jsonb_array_elements(coalesce(to_jsonb(s)->''pool'', ''[]''::jsonb)) x '
          || 'WHERE s.attempt_id = $1 AND (x->>''id'') ~* ''^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$''',
          v_rel
        ) INTO v_pool_ids USING p_exam_id;
        v_excluded := v_excluded || coalesce(v_pool_ids, '{}'::uuid[]);
      END IF;
    END LOOP;
  END IF;

  -- 3. Pemilihan soal: hanya PUBLISHED dengan versi PUBLISHED terbaru yang valid,
  -- sesuai subject_name, grade, jenjang, serta opsional theme/topic.
  WITH raw_candidates AS MATERIALIZED (
    SELECT
      q.id,
      q.question_type,
      CASE upper(btrim(coalesce(to_jsonb(q)->>'difficulty', '')))
        WHEN 'SUSAH' THEN 'SULIT'
        ELSE upper(btrim(coalesce(to_jsonb(q)->>'difficulty', '')))
      END AS norm_difficulty,
      jsonb_build_object(
        'id', q.id,
        'question_id', q.id,
        'version', v.id,
        'question_version_id', v.id,
        'type', q.question_type,
        'question_type', q.question_type,
        'text', v.question_text,
        'question_text', v.question_text,
        'instruction', v.instruction,
        'clue', to_jsonb(v)->>'clue',
        'explanation', to_jsonb(v)->>'explanation',
        'difficulty', to_jsonb(q)->>'difficulty',
        'estimate_minutes', coalesce((to_jsonb(v)->>'estimate_minutes')::numeric, 2),
        'subject', coalesce(nullif(btrim(coalesce(to_jsonb(q)->>'subject_name', '')), ''), v_attempt.subject_name),
        'subject_code', to_jsonb(q)->>'subject_code',
        'education_level', q.education_level_id,
        'theme', to_jsonb(q)->>'theme',
        'topic', to_jsonb(q)->>'topic',
        'stimulus', (
          SELECT jsonb_build_object(
            'title', s.title,
            'content_text', s.content_text,
            'file_url', s.file_url,
            'media_description', s.media_description
          )
          FROM public.question_stimuli s
          WHERE s.id = v.stimulus_id
        ),
        'options', coalesce((
          SELECT jsonb_agg(
            jsonb_build_object('option_code', o.option_code, 'option_text', o.option_text)
            ORDER BY o.option_order, o.option_code
          )
          FROM public.question_options o
          WHERE o.question_version_id = v.id
        ), '[]'::jsonb),
        'category_items', coalesce((
          SELECT jsonb_agg(
            jsonb_build_object('item_number', c.item_number, 'item_text', c.item_text, 'category_label', c.category_label)
            ORDER BY c.item_number
          )
          FROM public.question_category_items c
          WHERE c.question_version_id = v.id
        ), '[]'::jsonb),
        'answer_keys', jsonb_build_object(
          'option_codes', coalesce((
            SELECT jsonb_agg(o.option_code ORDER BY o.option_code)
            FROM public.question_options o
            WHERE o.question_version_id = v.id AND o.is_correct
          ), '[]'::jsonb),
          'category_answers', coalesce((
            SELECT jsonb_object_agg(c.item_number::text, c.correct_category)
            FROM public.question_category_items c
            WHERE c.question_version_id = v.id
          ), '{}'::jsonb)
        )
      ) AS doc
    FROM public.questions q
    JOIN LATERAL (
      SELECT *
      FROM public.question_versions qv
      WHERE qv.question_id = q.id AND qv.version_status = 'PUBLISHED'
      ORDER BY qv.version_number DESC, qv.id DESC
      LIMIT 1
    ) v ON true
    WHERE q.question_status = 'PUBLISHED'
      AND q.question_type IN ('PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI')
      AND lower(btrim(coalesce(q.education_level_id, ''))) = v_exam_level
      AND (
        to_jsonb(q)->>'grade' IS NULL
        OR v_attempt.grade IS NULL
        OR (to_jsonb(q)->>'grade')::integer = v_attempt.grade
      )
      AND (
        CASE
          WHEN nullif(btrim(coalesce(to_jsonb(q)->>'subject_code', '')), '') IS NOT NULL
               AND EXISTS (
                 SELECT 1
                 FROM public.subjects sub
                 WHERE btrim(sub.name) = btrim(coalesce(v_attempt.subject_name, ''))
                   AND (
                     lower(btrim(coalesce(to_jsonb(sub)->>'education_level_id', ''))) = v_exam_level
                     OR right(lower(btrim(sub.subject_code)), length(v_exam_level) + 1) = '-' || v_exam_level
                   )
               )
          THEN EXISTS (
            SELECT 1
            FROM public.subjects sub
            WHERE btrim(sub.name) = btrim(coalesce(v_attempt.subject_name, ''))
              AND lower(btrim(sub.subject_code)) = lower(btrim(coalesce(to_jsonb(q)->>'subject_code', '')))
          )
          ELSE btrim(coalesce(to_jsonb(q)->>'subject_name', '')) = btrim(coalesce(v_attempt.subject_name, ''))
        END
      )
      AND (v_theme IS NULL OR to_jsonb(q)->>'theme' = v_theme)
      AND (v_topic IS NULL OR to_jsonb(q)->>'topic' = v_topic)
      AND NOT (q.id = ANY(v_excluded))
  ),
  usable AS (
    SELECT id, norm_difficulty, doc
    FROM raw_candidates
    WHERE CASE
      WHEN question_type IN ('PG_TUNGGAL', 'PGK_MA') THEN
        jsonb_array_length(doc->'options') >= 2
        AND (SELECT count(DISTINCT o->>'option_code') FROM jsonb_array_elements(doc->'options') o)
            = jsonb_array_length(doc->'options')
        AND NOT EXISTS (
          SELECT 1 FROM jsonb_array_elements(doc->'options') o
          WHERE nullif(btrim(coalesce(o->>'option_code', '')), '') IS NULL
        )
        AND CASE
          WHEN question_type = 'PG_TUNGGAL' THEN jsonb_array_length(doc->'answer_keys'->'option_codes') = 1
          ELSE jsonb_array_length(doc->'answer_keys'->'option_codes') >= 1
        END
      ELSE
        jsonb_array_length(doc->'category_items') > 0
        AND (SELECT count(DISTINCT c->>'item_number') FROM jsonb_array_elements(doc->'category_items') c)
            = jsonb_array_length(doc->'category_items')
        AND NOT EXISTS (
          SELECT 1 FROM jsonb_array_elements(doc->'category_items') c
          WHERE nullif(btrim(coalesce(doc->'answer_keys'->'category_answers'->>(c->>'item_number'), '')), '') IS NULL
            OR NOT EXISTS (
              SELECT 1
              FROM regexp_split_to_table(coalesce(c->>'category_label', ''), '\s*/\s*') allowed
              WHERE upper(btrim(allowed)) = upper(btrim(doc->'answer_keys'->'category_answers'->>(c->>'item_number')))
            )
        )
    END
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'norm_difficulty', norm_difficulty, 'doc', doc)), '[]'::jsonb)
  INTO v_candidates
  FROM usable;

  IF v_diff = '' THEN
    SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
    INTO v_selected
    FROM (
      SELECT cand.elem AS x
      FROM jsonb_array_elements(v_candidates) AS cand(elem)
      ORDER BY random()
      LIMIT p_question_count
    ) picked;
  ELSIF v_diff = 'MUDAH' THEN
    SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
    INTO v_primary
    FROM (
      SELECT cand.elem AS x
      FROM jsonb_array_elements(v_candidates) AS cand(elem)
      WHERE cand.elem->>'norm_difficulty' = 'MUDAH'
      ORDER BY random()
      LIMIT p_question_count
    ) p1;
    v_need := p_question_count - jsonb_array_length(v_primary);
    IF v_need > 0 THEN
      SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
      INTO v_fallback
      FROM (
        SELECT cand.elem AS x
        FROM jsonb_array_elements(v_candidates) AS cand(elem)
        WHERE cand.elem->>'norm_difficulty' IN ('SEDANG', '')
          AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_primary) AS prim(doc)
            WHERE prim.doc->>'id' = cand.elem->>'id'
          )
        ORDER BY random()
        LIMIT v_need
      ) p2;
    END IF;
    v_selected := v_primary || v_fallback;
  ELSIF v_diff = 'SEDANG' THEN
    SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
    INTO v_primary
    FROM (
      SELECT cand.elem AS x
      FROM jsonb_array_elements(v_candidates) AS cand(elem)
      WHERE cand.elem->>'norm_difficulty' = 'SEDANG'
      ORDER BY random()
      LIMIT p_question_count
    ) p1;
    v_need := p_question_count - jsonb_array_length(v_primary);
    IF v_need > 0 THEN
      SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
      INTO v_fallback
      FROM (
        SELECT cand.elem AS x
        FROM jsonb_array_elements(v_candidates) AS cand(elem)
        WHERE cand.elem->>'norm_difficulty' IN ('MUDAH', '')
          AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_primary) AS prim(doc)
            WHERE prim.doc->>'id' = cand.elem->>'id'
          )
        ORDER BY random()
        LIMIT v_need
      ) p2;
    END IF;
    v_selected := v_primary || v_fallback;
  ELSE
    -- SULIT atau HOTS: filter difficulty = SULIT, lalu fallback ke SEDANG / NULL / EMPTY bila kurang.
    SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
    INTO v_primary
    FROM (
      SELECT cand.elem AS x
      FROM jsonb_array_elements(v_candidates) AS cand(elem)
      WHERE cand.elem->>'norm_difficulty' = 'SULIT'
      ORDER BY random()
      LIMIT p_question_count
    ) p1;
    v_need := p_question_count - jsonb_array_length(v_primary);
    IF v_need > 0 THEN
      SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
      INTO v_fallback
      FROM (
        SELECT cand.elem AS x
        FROM jsonb_array_elements(v_candidates) AS cand(elem)
        WHERE cand.elem->>'norm_difficulty' IN ('SEDANG', '')
          AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_primary) AS prim(doc)
            WHERE prim.doc->>'id' = cand.elem->>'id'
          )
        ORDER BY random()
        LIMIT v_need
      ) p2;
    END IF;
    v_selected := v_primary || v_fallback;
  END IF;

  IF jsonb_array_length(v_selected) = 0 THEN
    RAISE EXCEPTION 'No published questions available' USING ERRCODE = 'P0001';
  END IF;

  -- Acak urutan tampil dengan row_number() OVER (ORDER BY random())
  SELECT coalesce(
    jsonb_agg(
      (shuffled.doc || jsonb_build_object('question_order', shuffled.ord))
      ORDER BY shuffled.ord
    ),
    '[]'::jsonb
  )
  INTO v_questions
  FROM (
    SELECT value AS doc, row_number() OVER (ORDER BY random())::integer AS ord
    FROM jsonb_array_elements(v_selected)
  ) shuffled;

  -- 4. Persistensi attempt: TIDAK menulis ke exam_attempt_questions;
  -- exam_attempts.total_questions tetap 0 sampai submit_gamification_attempt dipanggil.
  IF v_attempt.total_questions IS DISTINCT FROM 0 THEN
    UPDATE public.exam_attempts
    SET total_questions = 0
    WHERE id = p_exam_id AND attempt_status = 'IN_PROGRESS';
  END IF;

  SELECT coalesce(jsonb_object_agg(aa.question_id::text, aa.answer_payload), '{}'::jsonb)
  INTO v_answers
  FROM public.exam_attempt_answers aa
  WHERE aa.attempt_id = p_exam_id;

  -- 5. Respons lengkap dengan soal beku + kunci jawaban
  RETURN jsonb_build_object(
    'attempt_id', v_attempt.id,
    'subject_name', v_attempt.subject_name,
    'grade', v_attempt.grade,
    'education_level', v_attempt.education_level,
    'attempt_type', v_attempt.attempt_type,
    'gamification_app', v_attempt.gamification_app,
    'duration_minutes', v_attempt.duration_minutes,
    'total_questions', 0,
    'started_at', v_attempt.started_at,
    'is_additional', coalesce(p_is_additional, false),
    'questions', v_questions,
    'answers', v_answers,
    'remaining_seconds', NULL
  );
END;
$$;

-- Source: migration-gamification-common.sql (last definition wins)
CREATE OR REPLACE FUNCTION public.submit_gamification_attempt(
  p_attempt_id uuid,
  p_answers jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_school_id uuid;
  v_exam_level text;
  v_frozen_pool jsonb;
  v_rel text;
  v_item jsonb;
  v_qid uuid;
  v_vid uuid;
  v_qtype text;
  v_frozen_q jsonb;
  v_is_timeout boolean;
  v_payload jsonb;
  v_now timestamptz := clock_timestamp();
  v_total integer := 0;
  v_correct integer := 0;
  v_score numeric(6,2) := 0;
  v_subject text;
  v_overall_score integer;
BEGIN
  -- 1. Auth
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  -- 2. Validasi bentuk payload (fail closed, 22023)
  IF p_attempt_id IS NULL
     OR p_answers IS NULL
     OR jsonb_typeof(p_answers) <> 'array'
     OR jsonb_array_length(p_answers) < 1
     OR jsonb_array_length(p_answers) > 100 THEN
    RAISE EXCEPTION 'p_answers must be a non-empty array of at most 100 items' USING ERRCODE = '22023';
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_answers) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR EXISTS (
         SELECT 1 FROM jsonb_object_keys(v_item) AS k
         WHERE k NOT IN ('question_id', 'answer_payload', 'is_timeout')
       )
       OR jsonb_typeof(v_item->'question_id') <> 'string'
       OR (v_item->>'question_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR jsonb_typeof(v_item->'answer_payload') <> 'object'
       OR (v_item ? 'is_timeout' AND jsonb_typeof(v_item->'is_timeout') <> 'boolean') THEN
      RAISE EXCEPTION 'Invalid answer item format' USING ERRCODE = '22023';
    END IF;
  END LOOP;

  IF (SELECT count(*) FROM jsonb_array_elements(p_answers))
     <> (SELECT count(DISTINCT lower(value->>'question_id')) FROM jsonb_array_elements(p_answers)) THEN
    RAISE EXCEPTION 'Duplicate question_id in batch' USING ERRCODE = '22023';
  END IF;

  -- 3. Kunci dan verifikasi kepemilikan sesi
  SELECT * INTO v_attempt
  FROM public.exam_attempts
  WHERE id = p_attempt_id
    AND user_id = v_uid
    AND attempt_type = 'GAMIFICATION'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Gamification attempt unavailable' USING ERRCODE = '42501';
  END IF;

  IF v_attempt.attempt_status IS DISTINCT FROM 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Gamification attempt is not in progress' USING ERRCODE = '22023';
  END IF;

  v_exam_level := lower(btrim(coalesce(v_attempt.education_level, '')));

  -- Cek apakah ada snapshot beku sesi pada tabel privat game (tidak dapat disentuh klien).
  FOREACH v_rel IN ARRAY ARRAY['private.virtualpet_sessions', 'private.mapadventure_sessions', 'private.bossfight_sessions'] LOOP
    IF v_frozen_pool IS NULL AND to_regclass(v_rel) IS NOT NULL THEN
      EXECUTE format('SELECT to_jsonb(s)->''pool'' FROM %s s WHERE s.attempt_id = $1', v_rel)
      INTO v_frozen_pool
      USING p_attempt_id;
    END IF;
  END LOOP;

  -- 6. Validasi membership & struktur tiap item (hanya non-timeout divalidasi payloadnya; satu invalid -> batal)
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_answers) LOOP
    v_qid := (v_item->>'question_id')::uuid;
    v_payload := v_item->'answer_payload';
    v_is_timeout := coalesce((v_item->>'is_timeout')::boolean, false);

    IF v_frozen_pool IS NOT NULL THEN
      SELECT value INTO v_frozen_q
      FROM jsonb_array_elements(v_frozen_pool)
      WHERE (value->>'id')::uuid = v_qid;

      IF v_frozen_q IS NULL THEN
        RAISE EXCEPTION 'Answer does not belong to frozen question pool' USING ERRCODE = '22023';
      END IF;

      v_vid := (coalesce(v_frozen_q->>'version', v_frozen_q->>'question_version_id'))::uuid;
      v_qtype := coalesce(v_frozen_q->>'type', v_frozen_q->>'question_type');

      IF NOT v_is_timeout AND NOT private.gamification_payload_is_valid_frozen(v_frozen_q, v_payload) THEN
        RAISE EXCEPTION 'Invalid answer_payload structure' USING ERRCODE = '22023';
      END IF;
    ELSE
      SELECT q.question_type, v.id
      INTO v_qtype, v_vid
      FROM public.questions q
      JOIN LATERAL (
        SELECT qv.id
        FROM public.question_versions qv
        WHERE qv.question_id = q.id AND qv.version_status = 'PUBLISHED'
        ORDER BY qv.version_number DESC, qv.id DESC
        LIMIT 1
      ) v ON true
      WHERE q.id = v_qid
        AND q.question_status = 'PUBLISHED'
        AND (v_exam_level = '' OR lower(btrim(coalesce(q.education_level_id, ''))) = v_exam_level);

      IF v_vid IS NULL THEN
        RAISE EXCEPTION 'Question unavailable for gamification attempt' USING ERRCODE = '22023';
      END IF;

      IF NOT v_is_timeout AND NOT coalesce(private.exam_answer_payload_is_valid(v_vid, v_qtype, v_payload), false) THEN
        RAISE EXCEPTION 'Invalid answer_payload structure' USING ERRCODE = '22023';
      END IF;
    END IF;
  END LOOP;

  -- 4. INSERT ke exam_attempt_questions
  INSERT INTO public.exam_attempt_questions (attempt_id, question_id, question_version_id, question_order)
  SELECT
    p_attempt_id,
    (elem.value->>'question_id')::uuid,
    CASE
      WHEN v_frozen_pool IS NOT NULL THEN (
        SELECT (coalesce(fq->>'version', fq->>'question_version_id'))::uuid
        FROM jsonb_array_elements(v_frozen_pool) fq
        WHERE (fq->>'id')::uuid = (elem.value->>'question_id')::uuid
        LIMIT 1
      )
      ELSE (
        SELECT qv.id
        FROM public.question_versions qv
        WHERE qv.question_id = (elem.value->>'question_id')::uuid
          AND qv.version_status = 'PUBLISHED'
        ORDER BY qv.version_number DESC, qv.id DESC
        LIMIT 1
      )
    END,
    elem.ord::integer
  FROM jsonb_array_elements(p_answers) WITH ORDINALITY AS elem(value, ord)
  ON CONFLICT (attempt_id, question_id) DO UPDATE SET
    question_version_id = EXCLUDED.question_version_id,
    question_order = EXCLUDED.question_order;

  -- 7. Upsert sekali jalan ke exam_attempt_answers dengan satu answered_at (clock_timestamp())
  INSERT INTO public.exam_attempt_answers (attempt_id, question_id, answer_payload, answered_at, is_timeout)
  SELECT
    p_attempt_id,
    (elem.value->>'question_id')::uuid,
    elem.value->'answer_payload',
    v_now,
    coalesce((elem.value->>'is_timeout')::boolean, false)
  FROM jsonb_array_elements(p_answers) AS elem(value)
  ON CONFLICT (attempt_id, question_id) DO UPDATE SET
    answer_payload = EXCLUDED.answer_payload,
    answered_at = EXCLUDED.answered_at,
    is_timeout = EXCLUDED.is_timeout;

  -- 8. Penilaian server side dari snapshot beku sesi (tidak dijawab / timeout dianggap salah)
  SELECT count(*)::integer
  INTO v_total
  FROM public.exam_attempt_questions aq
  WHERE aq.attempt_id = p_attempt_id;

  IF v_frozen_pool IS NOT NULL THEN
    SELECT count(*)::integer
    INTO v_correct
    FROM public.exam_attempt_questions aq
    LEFT JOIN public.exam_attempt_answers aa
      ON aa.attempt_id = aq.attempt_id AND aa.question_id = aq.question_id
    LEFT JOIN LATERAL (
      SELECT value AS fq
      FROM jsonb_array_elements(v_frozen_pool)
      WHERE (value->>'id')::uuid = aq.question_id
      LIMIT 1
    ) snap ON true
    WHERE aq.attempt_id = p_attempt_id
      AND aa.question_id IS NOT NULL
      AND NOT coalesce(aa.is_timeout, false)
      AND snap.fq IS NOT NULL
      AND private.gamification_grade_frozen(snap.fq, aa.answer_payload);
  ELSE
    SELECT count(*)::integer
    INTO v_correct
    FROM public.exam_attempt_questions aq
    JOIN public.questions q ON q.id = aq.question_id
    LEFT JOIN public.exam_attempt_answers aa
      ON aa.attempt_id = aq.attempt_id AND aa.question_id = aq.question_id
    WHERE aq.attempt_id = p_attempt_id
      AND aa.question_id IS NOT NULL
      AND NOT coalesce(aa.is_timeout, false)
      AND coalesce(private.exam_answer_is_correct(aq.question_version_id, q.question_type, aa.answer_payload), false);
  END IF;

  -- 9. Perhitungan skor (0 jika total = 0, selain itu ROUND(correct / total * 100, 2))
  v_score := CASE
    WHEN v_total = 0 THEN 0
    ELSE round((v_correct::numeric / v_total::numeric) * 100, 2)
  END;

  -- 10. Update exam_attempts ke SUBMITTED dengan guard double submit
  UPDATE public.exam_attempts
  SET total_questions = v_total,
      correct_answers = v_correct,
      score = v_score,
      attempt_status = 'SUBMITTED',
      submitted_at = v_now
  WHERE id = p_attempt_id
    AND attempt_status = 'IN_PROGRESS';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Gamification attempt already submitted' USING ERRCODE = '22023';
  END IF;

  -- Count the attempt owner, not the caller; no account-type exemption.
  -- The locked IN_PROGRESS transition above makes retry/concurrent debit impossible.
  UPDATE public.profiles
  SET gamification_counter = COALESCE(gamification_counter, 0) + 1
  WHERE id = v_attempt.user_id AND is_subscribed IS FALSE;

  -- Recalculate once after accounting, atomically with submission.
  IF public.get_setting('AUTO_CALC_COMPETENCY', 'SYSTEM') = '1' THEN
    PERFORM public.recalc_student_competency(v_attempt.user_id, v_attempt.id);
    SELECT p.school_id INTO v_school_id
    FROM public.profiles p WHERE p.id = v_attempt.user_id;
    IF v_school_id IS NOT NULL THEN
      PERFORM public.recalc_school_competency(v_school_id, v_attempt.id);
    END IF;
  END IF;

  SELECT q.subject_code
    INTO v_subject
  FROM public.exam_attempt_questions eaq
  JOIN public.questions q ON q.id = eaq.question_id
  WHERE eaq.attempt_id = v_attempt.id
    AND q.subject_code IS NOT NULL
  LIMIT 1;

  IF v_subject IS NOT NULL THEN
    SELECT CASE
      WHEN us.value IS NULL OR btrim(us.value) = '' THEN NULL
      ELSE us.value::integer
    END
      INTO v_overall_score
    FROM public.user_states us
    WHERE us.user_id = v_attempt.user_id
      AND us."group" = 'COMPETENCY'
      AND us.name = v_subject
    LIMIT 1;
  END IF;

  -- 11. Respons
  RETURN jsonb_build_object(
    'attempt_id', p_attempt_id,
    'total_questions', v_total,
    'correct_answers', v_correct,
    'incorrect_or_unanswered', v_total - v_correct,
    'score', v_score,
    'status', 'SUBMITTED',
    'submitted_after_deadline', false,
    'subject', v_subject,
    'overall_score', v_overall_score
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.start_student_exercise(
  p_subject_code text,
  p_question_count integer DEFAULT 20,
  p_theme text DEFAULT NULL,
  p_topic text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  u uuid := auth.uid();
  lvl text;
  subj_lvl text;
  g integer;
  subj text;
  aid uuid;
  conflict jsonb;
  v_theme text := nullif(btrim(coalesce(p_theme, '')), '');
  v_topic text := nullif(btrim(coalesce(p_topic, '')), '');
  selected uuid[] := '{}';
  more uuid[];
  r record;
  actual integer;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  IF p_question_count IS NULL OR p_question_count NOT BETWEEN 1 AND 100 OR p_subject_code IS NULL THEN
    RAISE EXCEPTION 'Invalid exercise configuration' USING ERRCODE='22023';
  END IF;
  IF v_topic IS NOT NULL AND v_theme IS NULL THEN
    RAISE EXCEPTION 'Invalid exercise configuration' USING ERRCODE='22023';
  END IF;
  SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
  IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') THEN
    RAISE EXCEPTION 'Education level mismatch' USING ERRCODE='42501';
  END IF;
  SELECT name, lower(btrim(coalesce(education_level_id, ''))) INTO subj, subj_lvl
  FROM public.subjects WHERE subject_code=p_subject_code;
  IF subj IS NULL THEN RAISE EXCEPTION 'Subject unavailable' USING ERRCODE='22023'; END IF;
  IF subj_lvl <> lvl THEN
    RAISE EXCEPTION 'Education level mismatch' USING ERRCODE='42501';
  END IF;

  g := CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END;
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:'||u::text,0));

  SELECT id INTO aid FROM public.exam_attempts WHERE user_id=u AND grade=g AND subject_name=subj
    AND attempt_type='EXERCISE' AND attempt_status='IN_PROGRESS'
    -- no need to check so throughly. just use attempt_type
    -- AND NOT private.is_game_exam_attempt(id)
    ORDER BY started_at DESC,id LIMIT 1 FOR UPDATE;
  IF aid IS NOT NULL THEN RETURN public.resume_student_exercise(aid)||jsonb_build_object('resumed',true); END IF;
  conflict:=private.subject_session_conflict(u,g,subj);
  IF conflict IS NOT NULL THEN RETURN conflict; END IF;

  IF v_theme IS NOT NULL THEN
    -- Mode theme/topic: soal acak (versi terbaru PUBLISHED) dalam theme, opsional per topic.
    SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO selected FROM (
      SELECT q.id FROM public.questions q
      WHERE q.subject_code=p_subject_code AND q.grade=g
        AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
        AND q.theme=v_theme
        AND (v_topic IS NULL OR q.topic=v_topic)
        AND EXISTS(SELECT 1 FROM public.question_versions v
          WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
      ORDER BY random() LIMIT p_question_count
    ) x;
  ELSE
    -- Mode adaptif lama: kompetensi yang hilang (NA) didahulukan, lalu KURANG, lalu CUKUP.
    FOR r IN
      SELECT t.theme,t.topic,CASE coalesce(c.competency_level,'NA')
        WHEN 'NA' THEN 0 WHEN 'KURANG' THEN 1 ELSE 2 END AS priority
      FROM public.subject_topics t LEFT JOIN public.student_competency c
        ON c.user_id=u AND c.subject=p_subject_code AND c.theme=t.theme AND c.topic=t.topic
      WHERE t.subject_code=p_subject_code AND coalesce(c.competency_level,'NA') IN('NA','KURANG','CUKUP')
      GROUP BY t.theme,t.topic,c.competency_level
      ORDER BY priority,random()
    LOOP
      SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
        SELECT q.id FROM public.questions q WHERE q.subject_code=p_subject_code AND q.grade=g
          AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
          AND q.theme=r.theme AND q.topic=r.topic AND NOT(q.id=ANY(selected))
          AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
        ORDER BY random() LIMIT 1
      ) x;
      selected := selected||more;
      EXIT WHEN cardinality(selected)>=p_question_count;
    END LOOP;
    SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
      SELECT q.id FROM public.questions q WHERE q.subject_code=p_subject_code AND q.grade=g
        AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED' AND NOT(q.id=ANY(selected))
        AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
      ORDER BY random() LIMIT greatest(0,p_question_count-cardinality(selected))
    ) x;
    selected := selected||more;
  END IF;

  IF cardinality(selected)=0 THEN RAISE EXCEPTION 'No published questions available'; END IF;

  INSERT INTO public.exam_attempts(user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,started_at,deadline_at)
  VALUES(u,upper(lvl),g,subj,60,cardinality(selected),'EXERCISE',clock_timestamp(),NULL) RETURNING id INTO aid;

  INSERT INTO public.exam_attempt_questions(attempt_id,question_id,question_version_id,question_order)

  SELECT aid,q.id,v.id,row_number() OVER(ORDER BY random())::integer FROM public.questions q
  JOIN LATERAL(SELECT id FROM public.question_versions WHERE question_id=q.id AND version_status='PUBLISHED'
    ORDER BY version_number DESC,id DESC LIMIT 1) v ON true WHERE q.id=ANY(selected);

  GET DIAGNOSTICS actual=ROW_COUNT;

  IF actual=0 THEN RAISE EXCEPTION 'No published questions available'; END IF;

  UPDATE public.exam_attempts SET total_questions=actual WHERE id=aid;
  RETURN public.resume_student_exercise(aid)||jsonb_build_object('resumed',false);
END $$;

-- Deliberately NO element/material backfill.

CREATE OR REPLACE FUNCTION public.resume_tka_tryout(p_attempt_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=private.school_actor(); a public.exam_attempts%ROWTYPE; qs jsonb; ans jsonb;
BEGIN
  SELECT * INTO a FROM public.exam_attempts
  WHERE id=p_attempt_id AND user_id=u AND tka_code IS NOT NULL AND attempt_type='TRYOUT' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Tryout unavailable' USING ERRCODE='42501'; END IF;
  IF a.attempt_status<>'IN_PROGRESS' THEN RAISE EXCEPTION 'Tryout is not active'; END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'question_id',q.id,'question_version_id',v.id,'question_order',aq.question_order,
    'question_type',q.question_type,'question_text',v.question_text,'instruction',v.instruction,
    'stimulus',(SELECT jsonb_build_object('title',s.title,'content_text',s.content_text,
      'file_url',s.file_url,'media_description',s.media_description) FROM public.question_stimuli s WHERE s.id=v.stimulus_id),
    'options',coalesce((SELECT jsonb_agg(jsonb_build_object('option_code',o.option_code,'option_text',o.option_text)
      ORDER BY o.option_order,o.option_code) FROM public.question_options o WHERE o.question_version_id=v.id),'[]'::jsonb),
    'category_items',coalesce((SELECT jsonb_agg(jsonb_build_object('item_number',c.item_number,
      'item_text',c.item_text,'category_label',c.category_label) ORDER BY c.item_number)
      FROM public.question_category_items c WHERE c.question_version_id=v.id),'[]'::jsonb)
  ) ORDER BY aq.question_order),'[]'::jsonb) INTO qs
  FROM public.exam_attempt_questions aq JOIN public.questions q ON q.id=aq.question_id
  JOIN public.question_versions v ON v.id=aq.question_version_id AND v.question_id=q.id
  WHERE aq.attempt_id=a.id;
  SELECT coalesce(jsonb_object_agg(x.question_id::text,x.answer_payload),'{}'::jsonb) INTO ans
  FROM public.exam_attempt_answers x WHERE x.attempt_id=a.id;
  RETURN jsonb_build_object('attempt_id',a.id,'subject_name',a.subject_name,'grade',a.grade,
    'education_level',a.education_level,'attempt_type',a.attempt_type,'duration_minutes',a.duration_minutes,'total_questions',a.total_questions,
    'started_at',a.started_at,'tka_code',a.tka_code,'questions',qs,'answers',ans,
    'remaining_seconds',greatest(0,floor(extract(epoch FROM
      (a.started_at+a.duration_minutes*interval '1 minute'-clock_timestamp())))));
END $$;

CREATE OR REPLACE FUNCTION public.start_tka_tryout(p_tka_code text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
  u uuid:=private.school_actor(); cfg public.tka_configurations%ROWTYPE; lvl text; g integer;
  aid uuid; selected uuid[]:='{}'; more uuid[]; r record; actual integer; access jsonb; subj text; conflict jsonb;
BEGIN
  IF p_tka_code IS NULL OR btrim(p_tka_code)='' THEN RAISE EXCEPTION 'Invalid TKA code' USING ERRCODE='22023'; END IF;
  -- Share the learning engine's user lock and also serialize this user/config pair.
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:'||u::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended('tka:'||u::text||':'||p_tka_code,0));
  SELECT * INTO cfg FROM public.tka_configurations WHERE tka_code=p_tka_code FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'TKA configuration unavailable' USING ERRCODE='22023'; END IF;
  SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
  IF lvl NOT IN('sd','smp','sma') OR lvl IS NULL OR lvl<>lower(btrim(cfg.education_level)) THEN
    RAISE EXCEPTION 'TKA education level mismatch' USING ERRCODE='42501';
  END IF;
  g:=CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END;
  IF cfg.total_questions<=0 OR cfg.duration_minutes<=0 OR cfg.type NOT IN('RANDOM','SET') THEN
    RAISE EXCEPTION 'Invalid TKA configuration' USING ERRCODE='22023';
  END IF;
  SELECT id INTO aid FROM public.exam_attempts WHERE user_id=u AND tka_code=cfg.tka_code
    AND attempt_type='TRYOUT' AND attempt_status='IN_PROGRESS'
    AND clock_timestamp()<started_at+duration_minutes*interval '1 minute'
    -- no need to check so throughly. just use attempt_type
    -- AND NOT private.is_game_exam_attempt(id)
    ORDER BY started_at DESC,id LIMIT 1 FOR UPDATE;
  IF aid IS NOT NULL THEN RETURN public.resume_tka_tryout(aid)||jsonb_build_object('resumed',true); END IF;
  -- Respect the installed entitlement policy; stage 9 intentionally removes subscription gates.
  access:=public.learning_access_context();
  IF NOT coalesce((access->>'unrestricted')::boolean,false)
     AND NOT coalesce((access->>'subscribed')::boolean,false) THEN
    RAISE EXCEPTION 'LEARNING_SUBSCRIPTION_REQUIRED' USING ERRCODE='42501';
  END IF;
  SELECT name INTO subj FROM public.subjects WHERE subject_code=cfg.subject_code LIMIT 1;
  IF subj IS NULL THEN RAISE EXCEPTION 'TKA subject unavailable'; END IF;
  -- Keep the legacy uniqueness contract; offer an explicit, typed resume instead.
  conflict:=private.subject_session_conflict(u,g,subj);
  IF conflict IS NOT NULL THEN RETURN conflict; END IF;
  IF cfg.type='RANDOM' THEN
    FOR r IN SELECT * FROM public.tka_question_config WHERE tka_code=cfg.tka_code ORDER BY id LOOP
      SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
        SELECT q.id FROM public.questions q WHERE q.subject_code=cfg.subject_code AND q.grade=g
          AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
          AND q.theme=r.theme AND q.topic=r.topic AND NOT(q.id=ANY(selected))
          AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
        ORDER BY random() LIMIT greatest(0,least(r.no_of_questions,cfg.total_questions-cardinality(selected)))
      ) x;
      selected:=selected||more;
      EXIT WHEN cardinality(selected)>=cfg.total_questions;
    END LOOP;
  ELSE
    SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO selected FROM (
      SELECT q.id FROM public.questions q WHERE q.subject_code=cfg.subject_code AND q.grade=g
        AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
        AND EXISTS(SELECT 1 FROM public.tka_question_set s WHERE s.tka_code=cfg.tka_code AND s.question_code=q.question_code)
        AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
      ORDER BY random() LIMIT cfg.total_questions
    ) x;
  END IF;
  SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
    SELECT q.id FROM public.questions q WHERE q.subject_code=cfg.subject_code AND q.grade=g
      AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED' AND NOT(q.id=ANY(selected))
      AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
    ORDER BY random() LIMIT greatest(0,cfg.total_questions-cardinality(selected))
  ) x;
  selected:=selected||more;
  IF cardinality(selected)=0 THEN RAISE EXCEPTION 'No published questions available'; END IF;
  INSERT INTO public.exam_attempts(user_id,education_level,grade,subject_name,duration_minutes,total_questions,
    attempt_type,tka_code,started_at,deadline_at)
  VALUES(u,upper(lvl),g,subj,cfg.duration_minutes,cardinality(selected),'TRYOUT',cfg.tka_code,
    clock_timestamp(),NULL) RETURNING id INTO aid;
  INSERT INTO public.exam_attempt_questions(attempt_id,question_id,question_version_id,question_order)
  SELECT aid,q.id,v.id,row_number() OVER(ORDER BY random())::integer
  FROM public.questions q JOIN LATERAL (
    SELECT id FROM public.question_versions WHERE question_id=q.id AND version_status='PUBLISHED'
    ORDER BY version_number DESC,id DESC LIMIT 1
  ) v ON true WHERE q.id=ANY(selected);
  GET DIAGNOSTICS actual=ROW_COUNT;
  IF actual=0 THEN RAISE EXCEPTION 'No published questions available'; END IF;
  UPDATE public.exam_attempts SET total_questions=actual,
    deadline_at=started_at+duration_minutes*interval '1 minute' WHERE id=aid;
  RETURN public.resume_tka_tryout(aid)||jsonb_build_object('resumed',false);
END $$;

-- Source: migration-start-tka-tryout.sql (last definition wins)
CREATE OR REPLACE FUNCTION public.submit_tka_attempt(p_attempt_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
  u uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_school_id uuid;
  v_total integer;
  v_correct integer;
  v_score numeric(6,2);
  v_submitted_after_deadline boolean := false;
  v_subject text;
  v_overall_score integer;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;

  -- Jalur spesifik tryout: hanya attempt TRYOUT milik siswa yang boleh diproses.
  SELECT * INTO v_attempt
  FROM public.exam_attempts
  WHERE id = p_attempt_id AND user_id = u AND attempt_type = 'TRYOUT'
  FOR UPDATE;

  IF NOT FOUND OR v_attempt.attempt_status <> 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Sesi tryout tidak ditemukan atau sudah selesai.';
  END IF;

  -- Submit setelah deadline adalah auto-submit: nilai dihitung hanya dari
  -- jawaban yang sudah tersimpan. save_tka_answer tetap menolak jawaban baru.
  IF v_attempt.started_at IS NULL OR v_attempt.duration_minutes IS NULL
    OR v_attempt.duration_minutes <= 0 THEN
    RAISE EXCEPTION 'Konfigurasi waktu ujian tidak valid.';
  END IF;
  v_submitted_after_deadline := clock_timestamp() >= v_attempt.started_at
    + (v_attempt.duration_minutes * interval '1 minute');

  SELECT COUNT(*)::integer,
         COUNT(*) FILTER (
           WHERE private.exam_answer_is_correct(
             aq.question_version_id, q.question_type, COALESCE(a.answer_payload, '{}'::jsonb)
           )
         )::integer
  INTO v_total, v_correct
  FROM public.exam_attempt_questions aq
  JOIN public.questions q ON q.id = aq.question_id
  LEFT JOIN public.exam_attempt_answers a
    ON a.attempt_id = aq.attempt_id AND a.question_id = aq.question_id
  WHERE aq.attempt_id = v_attempt.id;

  v_score := CASE WHEN v_total = 0 THEN 0
                  ELSE ROUND((v_correct::numeric / v_total) * 100, 2)
             END;

  UPDATE public.exam_attempts
  SET attempt_status = 'SUBMITTED', correct_answers = v_correct,
      score = v_score, submitted_at = clock_timestamp()
  WHERE id = v_attempt.id AND user_id = u AND attempt_status = 'IN_PROGRESS';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi ujian sudah diproses oleh permintaan lain.';
  END IF;

  -- Same transaction as grading; only the first successful submit reaches here.
  UPDATE public.profiles
  SET tryout_counter = COALESCE(tryout_counter, 0) + 1
  WHERE id = v_attempt.user_id AND is_subscribed IS FALSE;

  -- Recalculate once after accounting, atomically with submission.
  IF public.get_setting('AUTO_CALC_COMPETENCY', 'SYSTEM') = '1' THEN
    PERFORM public.recalc_student_competency(v_attempt.user_id, v_attempt.id);
    SELECT p.school_id INTO v_school_id
    FROM public.profiles p WHERE p.id = v_attempt.user_id;
    IF v_school_id IS NOT NULL THEN
      PERFORM public.recalc_school_competency(v_school_id, v_attempt.id);
    END IF;
  END IF;

  SELECT q.subject_code
    INTO v_subject
  FROM public.exam_attempt_questions eaq
  JOIN public.questions q ON q.id = eaq.question_id
  WHERE eaq.attempt_id = v_attempt.id
    AND q.subject_code IS NOT NULL
  LIMIT 1;

  IF v_subject IS NOT NULL THEN
    SELECT CASE
      WHEN us.value IS NULL OR btrim(us.value) = '' THEN NULL
      ELSE us.value::integer
    END
      INTO v_overall_score
    FROM public.user_states us
    WHERE us.user_id = v_attempt.user_id
      AND us."group" = 'COMPETENCY'
      AND us.name = v_subject
    LIMIT 1;
  END IF;

  RETURN jsonb_build_object(
    'attempt_id', v_attempt.id,
    'total_questions', v_total,
    'correct_answers', v_correct,
    'incorrect_or_unanswered', v_total - v_correct,
    'score', v_score,
    'status', 'SUBMITTED',
    'submitted_after_deadline', v_submitted_after_deadline,
    'subject', v_subject,
    'overall_score', v_overall_score
  );
END $$;

CREATE OR REPLACE FUNCTION public.save_tka_answer(p_attempt_id uuid,p_question_id uuid,p_answer_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
  u uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_question_type text;
  v_question_version_id uuid;
  v_now timestamptz;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;

  -- Jalur spesifik tryout: hanya attempt TRYOUT milik siswa yang boleh disimpan.
  SELECT * INTO v_attempt
  FROM public.exam_attempts
  WHERE id = p_attempt_id AND user_id = u AND attempt_type = 'TRYOUT'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi tryout tidak ditemukan.';
  END IF;
  IF v_attempt.attempt_status <> 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Sesi tryout sudah selesai atau tidak aktif.';
  END IF;
  v_now := clock_timestamp();
  IF v_attempt.started_at IS NULL OR v_attempt.duration_minutes IS NULL
    OR v_attempt.duration_minutes <= 0
    OR v_now >= v_attempt.started_at + (v_attempt.duration_minutes * interval '1 minute') THEN
    RAISE EXCEPTION 'Waktu ujian telah habis.';
  END IF;

  SELECT q.question_type, aq.question_version_id
  INTO v_question_type, v_question_version_id
  FROM public.exam_attempt_questions aq
  JOIN public.questions q ON q.id = aq.question_id
  JOIN public.question_versions qv
    ON qv.id = aq.question_version_id AND qv.question_id = aq.question_id
  WHERE aq.attempt_id = p_attempt_id AND aq.question_id = p_question_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Soal tidak terdaftar dalam sesi ujian.';
  END IF;

  IF NOT private.exam_answer_payload_is_valid(
    v_question_version_id, v_question_type, p_answer_payload
  ) THEN
    RAISE EXCEPTION 'Jawaban tidak sesuai dengan struktur soal.';
  END IF;

  INSERT INTO public.exam_attempt_answers (attempt_id, question_id, answer_payload, answered_at)
  VALUES (p_attempt_id, p_question_id, p_answer_payload, v_now)
  ON CONFLICT (attempt_id, question_id) DO UPDATE SET
    answer_payload = EXCLUDED.answer_payload,
    answered_at = EXCLUDED.answered_at;

  RETURN jsonb_build_object(
    'saved', true,
    'attempt_id', p_attempt_id,
    'question_id', p_question_id,
    'question_type', v_question_type,
    'answered_at', v_now
  );
END $$;
REVOKE ALL ON FUNCTION public.save_tka_answer(p_attempt_id uuid,p_question_id uuid,p_answer_payload jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.save_tka_answer(p_attempt_id uuid,p_question_id uuid,p_answer_payload jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.recalc_student_overall_competency(
  p_user_id uuid,
  p_subject text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_overall integer;
BEGIN
  IF p_user_id IS NULL OR NULLIF(btrim(coalesce(p_subject, '')), '') IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT
    CASE
      WHEN count(sc.score) FILTER (WHERE sc.score IS NOT NULL) = 0 THEN NULL
      ELSE round(sum(COALESCE(sc.score, 0))::numeric / NULLIF(count(*), 0))::integer
    END
  INTO v_overall
  FROM public.student_competency sc
  WHERE sc.user_id = p_user_id
    AND sc.subject = p_subject;

  RETURN v_overall;
END;
$$;
