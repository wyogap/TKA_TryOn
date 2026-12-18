BEGIN;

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
  v_target uuid := private.get_student_effective_uid(p_user_id);
  v_target_level text;
  v_code text := NULLIF(lower(btrim(coalesce(p_subject, ''))), '');
  v_subject record;
  v_missing_subject text;
  v_calc_overall integer;
  v_rows jsonb;
BEGIN
  SELECT lower(btrim(coalesce(t.education_level, '')))
    INTO v_target_level
  FROM public.profiles t
  WHERE t.id = v_target;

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

REVOKE ALL ON FUNCTION public.get_student_competency(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_competency(uuid, text) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
