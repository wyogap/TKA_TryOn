-- Manual upgrade as postgres after create, recalc, and initialize migrations.
-- Definitions only: no backfill, no classifier or public student wrapper changes.
-- public.recalc_school_competency is maintained in migration-managed-submit-competency.sql.
BEGIN;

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
    correct_anwers, score, competency_level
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
    RETURN;
  END IF;

  -- Update incremental per subject/theme/topic yang disentuh attempt ini.
  INSERT INTO public.student_competency (
    user_id, subject, theme, topic, no_of_questions,
    correct_anwers, score, competency_level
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
    correct_anwers = student_competency.correct_anwers + EXCLUDED.correct_anwers,
    score = (student_competency.correct_anwers + EXCLUDED.correct_anwers)::numeric * 100
          / NULLIF(student_competency.no_of_questions + EXCLUDED.no_of_questions, 0),
    competency_level = public.get_competency_level(
      (student_competency.correct_anwers + EXCLUDED.correct_anwers)::numeric * 100
      / NULLIF(student_competency.no_of_questions + EXCLUDED.no_of_questions, 0)
    );
END;
$$;

ALTER FUNCTION private.generate_student_competency(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.generate_student_competency(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.generate_school_competency(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.generate_school_competency(uuid, text) TO authenticated;
REVOKE ALL ON FUNCTION public.recalc_student_competency(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.recalc_student_competency(uuid, uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
