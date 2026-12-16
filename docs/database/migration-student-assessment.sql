-- Penilaian Awal (ASSESSMENT): migrasi RPC dan dukungan sesi tanpa timer.
-- Jalankan setelah migration-start-student-exercise.sql, migration-submit-attempt-counters.sql,
-- migration-subject-session-conflict.sql, dan migration_generic_exam_attempt.sql.
BEGIN;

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

CREATE OR REPLACE FUNCTION public.resume_student_exercise(p_attempt_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  u uuid := auth.uid();
  a public.exam_attempts%ROWTYPE;
  qs jsonb;
  ans jsonb;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501'; END IF;
  SELECT * INTO a FROM public.exam_attempts
  WHERE id = p_attempt_id AND user_id = u AND attempt_type IN ('EXERCISE', 'ASSIGNMENT', 'ASSESSMENT')
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Practice session unavailable' USING ERRCODE = '42501'; END IF;
  IF a.attempt_status <> 'IN_PROGRESS' THEN RAISE EXCEPTION 'Practice session is not active'; END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'question_id', q.id, 'question_version_id', v.id, 'question_order', aq.question_order,
    'question_type', q.question_type, 'question_text', v.question_text, 'instruction', v.instruction,
    'stimulus', (SELECT jsonb_build_object('title', s.title, 'content_text', s.content_text,
      'file_url', s.file_url, 'media_description', s.media_description) FROM public.question_stimuli s WHERE s.id = v.stimulus_id),
    'options', coalesce((SELECT jsonb_agg(jsonb_build_object('option_code', o.option_code, 'option_text', o.option_text)
      ORDER BY o.option_order, o.option_code) FROM public.question_options o WHERE o.question_version_id = v.id), '[]'::jsonb),
    'category_items', coalesce((SELECT jsonb_agg(jsonb_build_object('item_number', c.item_number,
      'item_text', c.item_text, 'category_label', c.category_label) ORDER BY c.item_number)
      FROM public.question_category_items c WHERE c.question_version_id = v.id), '[]'::jsonb)
  ) ORDER BY aq.question_order), '[]'::jsonb) INTO qs
  FROM public.exam_attempt_questions aq
  JOIN public.questions q ON q.id = aq.question_id
  JOIN public.question_versions v ON v.id = aq.question_version_id AND v.question_id = q.id
  WHERE aq.attempt_id = a.id;

  SELECT coalesce(jsonb_object_agg(x.question_id::text, x.answer_payload), '{}'::jsonb) INTO ans
  FROM public.exam_attempt_answers x WHERE x.attempt_id = a.id;

  RETURN jsonb_build_object(
    'attempt_id', a.id, 'subject_name', a.subject_name, 'grade', a.grade,
    'education_level', a.education_level, 'attempt_type', a.attempt_type,
    'duration_minutes', a.duration_minutes, 'total_questions', a.total_questions,
    'started_at', a.started_at, 'tka_code', a.tka_code,
    'questions', qs, 'answers', ans, 'remaining_seconds', NULL
  );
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
  WHERE id = p_attempt_id AND user_id = v_user_id AND attempt_type IN ('EXERCISE', 'ASSIGNMENT', 'ASSESSMENT')
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi latihan tidak ditemukan.';
  END IF;
  IF (v_attempt.attempt_status <> 'IN_PROGRESS' OR v_attempt.attempt_type NOT IN ('EXERCISE', 'ASSIGNMENT', 'ASSESSMENT')) THEN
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
    'attempt_id', p_attempt_id,
    'question_id', p_question_id,
    'saved_at', v_now
  );
END;
$function$;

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

  UPDATE public.profiles
  SET tryout_counter = COALESCE(tryout_counter, 0) + 1
  WHERE id = v_attempt.user_id AND is_subscribed IS FALSE;

  IF public.get_setting('AUTO_CALC_COMPETENCY', 'SYSTEM') = '1' THEN
    PERFORM public.recalc_student_competency(v_attempt.user_id, v_attempt.id);
    SELECT p.school_id INTO v_school_id
    FROM public.profiles p WHERE p.id = v_attempt.user_id;
    IF v_school_id IS NOT NULL THEN
      PERFORM public.recalc_school_competency(v_school_id, v_attempt.id);
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'attempt_id', v_attempt.id,
    'total_questions', v_total,
    'correct_answers', v_correct,
    'incorrect_or_unanswered', v_total - v_correct,
    'score', v_score,
    'status', 'SUBMITTED',
    'submitted_after_deadline', v_submitted_after_deadline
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

REVOKE ALL ON FUNCTION public.get_student_assessment_subjects() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_assessment_subjects() TO authenticated;

REVOKE ALL ON FUNCTION public.start_student_assessment(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_student_assessment(text) TO authenticated;

REVOKE ALL ON FUNCTION private.subject_session_conflict(uuid, integer, text) FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
