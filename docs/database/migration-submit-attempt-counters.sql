-- Additive rollout; canonical bodies mirrored verbatim. Apply LAST after dependencies. See SUBMIT_COUNTERS.md.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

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
  WHERE id = p_attempt_id AND user_id = v_user_id AND attempt_type IN('EXERCISE','ASSIGNMENT')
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

COMMIT;
