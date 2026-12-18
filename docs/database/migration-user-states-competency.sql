-- Sinkronisasi nilai kompetensi per mata pelajaran ke public.user_states
-- (group = 'COMPETENCY', name = subject_code, value = skor bulat atau NULL).
BEGIN;

ALTER TABLE public.user_states
  ALTER COLUMN value DROP NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS user_states_user_group_name_uidx
  ON public.user_states (user_id, "group", name);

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
ALTER FUNCTION public.generate_student_competency(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.generate_student_competency(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.generate_student_competency(uuid, text) TO authenticated;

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
REVOKE ALL ON FUNCTION public.recalc_student_competency(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.recalc_student_competency(uuid, uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;

BEGIN;

CREATE INDEX IF NOT EXISTS user_states_user_group_name_idx
  ON public.user_states (user_id, "group", name);

CREATE INDEX IF NOT EXISTS user_settings_user_group_name_idx
  ON public.user_settings (user_id, "group", name);

CREATE INDEX IF NOT EXISTS student_competency_user_subject_idx
  ON public.student_competency (user_id, subject);

CREATE INDEX IF NOT EXISTS student_competency_user_subject_theme_topic_idx
  ON public.student_competency (user_id, subject, theme, topic);

NOTIFY pgrst, 'reload schema';

COMMIT;


BEGIN;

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

REVOKE ALL ON FUNCTION public.recalc_student_overall_competency(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.recalc_student_overall_competency(uuid, text) TO authenticated;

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

COMMENT ON FUNCTION public.get_student_competency(uuid, text) IS
  'Daftar kompetensi siswa per mapel (overall_score + details); bangkitkan lebih dulu bila kosong; hanya siswa terkait, akun sekolah asal, atau admin.';
REVOKE ALL ON FUNCTION public.get_student_competency(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_competency(uuid, text) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
