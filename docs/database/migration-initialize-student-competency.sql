-- Apply after migration-create-competency-tables.sql and profile account fields.
-- Run manually as postgres; no existing profiles are backfilled.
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

ALTER FUNCTION private.generate_student_competency(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.generate_student_competency(uuid, text) FROM PUBLIC, anon, authenticated, service_role;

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
END;
$$;
ALTER FUNCTION public.generate_student_competency(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.generate_student_competency(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.generate_student_competency(uuid, text) TO authenticated;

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
ALTER FUNCTION private.initialize_student_competency() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.initialize_student_competency() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS initialize_student_competency ON public.profiles;
CREATE TRIGGER initialize_student_competency
AFTER INSERT ON public.profiles
FOR EACH ROW EXECUTE FUNCTION private.initialize_student_competency();

NOTIFY pgrst, 'reload schema';
COMMIT;
