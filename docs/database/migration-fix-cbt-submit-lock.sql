-- Perbaikan RPC CBT (/m/ujian & /student/challenge):
-- 1. private.lock_tryout_attempt memakai kolom attempt_status (bukan status yang tidak ada di exam_attempts).
-- 2. public.resume_student_exercise & public.save_exercise_answer mendukung attempt_type = 'ASSESSMENT'.
BEGIN;

CREATE OR REPLACE FUNCTION private.lock_tryout_attempt(p_attempt_id uuid, p_user uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  kind text;
  st text;
  graded jsonb;
BEGIN
  SELECT attempt_type, attempt_status INTO kind, st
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
  UPDATE public.exam_attempts SET attempt_status = 'EXPIRED' WHERE id = p_attempt_id AND user_id = p_user;
  RETURN COALESCE(graded, '{}'::jsonb) || jsonb_build_object('locked', true, 'already_final', false, 'status', 'EXPIRED');
END $$;

CREATE OR REPLACE FUNCTION public.resume_student_exercise(p_attempt_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=auth.uid(); a public.exam_attempts%ROWTYPE; qs jsonb; ans jsonb;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  SELECT * INTO a FROM public.exam_attempts
  WHERE id=p_attempt_id AND user_id=u AND attempt_type IN('EXERCISE','ASSIGNMENT','ASSESSMENT') FOR UPDATE;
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
  WHERE id = p_attempt_id AND user_id = v_user_id AND attempt_type IN('EXERCISE','ASSIGNMENT','ASSESSMENT')
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi latihan tidak ditemukan.';
  END IF;
  IF (v_attempt.attempt_status <> 'IN_PROGRESS' OR v_attempt.attempt_type NOT IN('EXERCISE','ASSIGNMENT','ASSESSMENT')) THEN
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

NOTIFY pgrst, 'reload schema';
COMMIT;
