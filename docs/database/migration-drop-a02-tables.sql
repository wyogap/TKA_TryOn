-- Migrasi additive; tidak dijalankan otomatis. Lihat DROP_A02_TABLES.md.
BEGIN;
CREATE OR REPLACE FUNCTION public.a02_start(p_blueprint_id uuid,p_adaptive boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

CREATE OR REPLACE FUNCTION public.a02_evaluation(p_school_id uuid,p_grade integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

CREATE OR REPLACE FUNCTION public.a02_subscription_context() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

-- No-op sengaja mempertahankan pemanggil internal sekolah; bukan blokir sekolah.
CREATE OR REPLACE FUNCTION private.a02_entitle(p_attempt_id uuid,p_mode text,p_school_id uuid DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RETURN;
END $$;

REVOKE EXECUTE ON FUNCTION public.a02_start(uuid,boolean),
  public.a02_evaluation(uuid,integer), public.a02_subscription_context(),
  private.a02_entitle(uuid,text,uuid) FROM PUBLIC,anon,authenticated;

DO $guard$ BEGIN
 IF to_regprocedure('private.learning_legacy_assignment(uuid)') IS NOT NULL THEN
 IF (SELECT prosrc FROM pg_proc WHERE oid=to_regprocedure('private.learning_legacy_assignment(uuid)')) = $known$
DECLARE uid uuid:=private.a02_actor(); a public.school_assignments%ROWTYPE; aid uuid; result jsonb; enabled boolean;
BEGIN
 SELECT * INTO a FROM public.school_assignments WHERE id=p_assignment_id FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'A02_ASSIGNMENT_NOT_FOUND'; END IF;
 SELECT attempt_id INTO aid FROM public.school_assignment_recipients WHERE assignment_id=a.id AND user_id=uid FOR UPDATE;
 SELECT legacy_start_enforcement INTO enabled FROM public.a02_business_settings;
 IF enabled AND aid IS NULL THEN
 IF NOT EXISTS(SELECT 1 FROM public.school_assignment_recipients WHERE assignment_id=a.id AND user_id=uid) OR NOT private.is_active_student_member(a.school_id,uid) THEN RAISE EXCEPTION 'A02_RECIPIENT_REQUIRED' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.questions q JOIN public.question_versions v ON v.question_id=q.id JOIN public.school_assignment_questions sq ON sq.question_version_id=v.id WHERE sq.assignment_id=a.id ORDER BY q.id FOR SHARE OF q,v;
 IF (SELECT count(*) FROM public.school_assignment_questions sq JOIN private.a02_eligible() e ON e.question_id=sq.question_id AND e.version_id=sq.question_version_id WHERE sq.assignment_id=a.id)<>a.question_count THEN RAISE EXCEPTION 'A02_ASSIGNMENT_INELIGIBLE'; END IF;
 END IF;
 result:=private.a02_legacy_school_start(p_assignment_id);
 IF enabled AND aid IS NULL THEN
 aid:=(result->>'attempt_id')::uuid;
 PERFORM private.a02_entitle(aid,'school',a.school_id);
 INSERT INTO public.a02_attempt_context(attempt_id,mode,school_id,config_snapshot) VALUES(aid,'school',a.school_id,jsonb_build_object('assignment_id',a.id,'question_count',a.question_count,'duration_minutes',a.duration_minutes));
 INSERT INTO public.a02_attempt_metadata(attempt_id,question_id,version_id,snapshot) SELECT aid,sq.question_id,sq.question_version_id,c.snapshot FROM public.school_assignment_questions sq JOIN public.a02_classifications c ON c.version_id=sq.question_version_id WHERE sq.assignment_id=a.id;
 END IF;
 RETURN result;
END $known$ THEN
 EXECUTE $definition$CREATE OR REPLACE FUNCTION private.learning_legacy_assignment(p_assignment_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor(); a public.school_assignments%ROWTYPE; aid uuid; result jsonb; enabled boolean;
BEGIN
 SELECT * INTO a FROM public.school_assignments WHERE id=p_assignment_id FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'A02_ASSIGNMENT_NOT_FOUND'; END IF;
 SELECT attempt_id INTO aid FROM public.school_assignment_recipients WHERE assignment_id=a.id AND user_id=uid FOR UPDATE;
 SELECT legacy_start_enforcement INTO enabled FROM public.a02_business_settings;
 IF enabled AND aid IS NULL THEN
 IF NOT EXISTS(SELECT 1 FROM public.school_assignment_recipients WHERE assignment_id=a.id AND user_id=uid) OR NOT private.is_active_student_member(a.school_id,uid) THEN RAISE EXCEPTION 'A02_RECIPIENT_REQUIRED' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.questions q JOIN public.question_versions v ON v.question_id=q.id JOIN public.school_assignment_questions sq ON sq.question_version_id=v.id WHERE sq.assignment_id=a.id ORDER BY q.id FOR SHARE OF q,v;
 IF (SELECT count(*) FROM public.school_assignment_questions sq JOIN private.a02_eligible() e ON e.question_id=sq.question_id AND e.version_id=sq.question_version_id WHERE sq.assignment_id=a.id)<>a.question_count THEN RAISE EXCEPTION 'A02_ASSIGNMENT_INELIGIBLE'; END IF;
 END IF;
 result:=private.a02_legacy_school_start(p_assignment_id);
 -- Snapshot A02 dipensiunkan; seluruh guard dan lock di atas tetap berlaku.
 RETURN result;
END $$;$definition$;
 END IF;
 END IF;
END $guard$;
DO $guard$ BEGIN
 IF to_regprocedure('public.get_student_exam_history(integer,timestamptz)') IS NOT NULL THEN
 IF (SELECT prosrc FROM pg_proc WHERE oid=to_regprocedure('public.get_student_exam_history(integer,timestamptz)')) = $known$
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
END $known$ THEN
 EXECUTE $definition$CREATE OR REPLACE FUNCTION public.get_student_exam_history(p_limit integer DEFAULT 50,p_before timestamptz DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor();
BEGIN
 RETURN (SELECT coalesce(jsonb_agg(x.data ORDER BY x.created_at DESC,x.id DESC),'[]'::jsonb) FROM (
 SELECT a.id,a.created_at,jsonb_build_object('attempt_id',a.id,'subject',a.subject_name,'grade',a.grade,'education_level',a.education_level,
 'status',a.attempt_status,'total_questions',a.total_questions,'correct_answers',a.correct_answers,
 'incorrect_or_unanswered',CASE WHEN a.attempt_status='SUBMITTED' THEN greatest(a.total_questions-coalesce(a.correct_answers,0),0) END,
 'score',a.score,'started_at',a.started_at,'submitted_at',a.submitted_at,'created_at',a.created_at,
 'mode','legacy','config_snapshot',NULL) data
 FROM public.exam_attempts a WHERE a.user_id=uid
 AND (p_before IS NULL OR a.created_at<p_before) ORDER BY a.created_at DESC,a.id DESC LIMIT least(greatest(coalesce(p_limit,50),1),100)) x);
END $$;$definition$;
 END IF;
 END IF;
END $guard$;
DO $guard$ BEGIN
 IF to_regprocedure('public.get_student_tryout_history(integer,timestamptz)') IS NOT NULL THEN
 IF (SELECT prosrc FROM pg_proc WHERE oid=to_regprocedure('public.get_student_tryout_history(integer,timestamptz)')) = $known$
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
END $known$ THEN
 EXECUTE $definition$CREATE OR REPLACE FUNCTION public.get_student_tryout_history(p_limit integer DEFAULT 50,p_before timestamptz DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE uid uuid:=private.a02_actor();
BEGIN
 RETURN (SELECT coalesce(jsonb_agg(x.data ORDER BY x.created_at DESC,x.id DESC),'[]'::jsonb) FROM (
 SELECT a.id,a.created_at,jsonb_build_object('attempt_id',a.id,'subject',a.subject_name,'grade',a.grade,'education_level',a.education_level,
 'status',a.attempt_status,'total_questions',a.total_questions,'correct_answers',a.correct_answers,
 'incorrect_or_unanswered',CASE WHEN a.attempt_status='SUBMITTED' THEN greatest(a.total_questions-coalesce(a.correct_answers,0),0) END,
 'score',a.score,'started_at',a.started_at,'submitted_at',a.submitted_at,'created_at',a.created_at,
 'mode','legacy','config_snapshot',NULL) data
 FROM public.exam_attempts a WHERE a.user_id=uid
 AND (p_before IS NULL OR a.created_at<p_before) ORDER BY a.created_at DESC,a.id DESC LIMIT least(greatest(coalesce(p_limit,50),1),100)) x);
END $$;$definition$;
 END IF;
 END IF;
END $guard$;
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
REVOKE ALL ON FUNCTION public.get_exam_attempt_review(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_exam_attempt_review(uuid) TO authenticated;

-- Referensi badan fungsi tidak selalu tercatat sebagai dependensi katalog.
DO $audit$ DECLARE refs text; BEGIN
 SELECT string_agg(p.oid::regprocedure::text,', ') INTO refs
 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname NOT IN ('pg_catalog','information_schema')
 AND p.prokind IN ('f','p')
 AND p.prosrc ~ 'a02_(attempt_context|attempt_metadata|trial_uses)'
 -- Lookup opsional tidak boleh gagal atau membuat audit UNKNOWN saat fungsi absen.
 AND p.oid IS DISTINCT FROM to_regprocedure('private.a02_freeze()')
 AND p.oid IS DISTINCT FROM to_regprocedure('public.get_exam_attempt_review(uuid)');
 IF refs IS NOT NULL THEN RAISE EXCEPTION 'A02_DROP_UNRECONCILED_FUNCTIONS: %. Rekonsiliasi definisi dan ACL; jangan pakai CASCADE.',refs; END IF;
END $audit$;
DROP TABLE IF EXISTS public.a02_attempt_metadata RESTRICT;
DROP TABLE IF EXISTS public.a02_attempt_context RESTRICT;
DROP TABLE IF EXISTS public.a02_trial_uses RESTRICT;
NOTIFY pgrst,'reload schema';
COMMIT;
