-- Pembaruan public.start_student_exercise: seleksi difficulty berdasarkan level kompetensi
-- (mode theme/topic maupun mode adaptif + user_states COMPETENCY).
BEGIN;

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
  v_comp_level text;
  v_comp_score numeric;
  v_state_val text;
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
    ORDER BY started_at DESC,id LIMIT 1 FOR UPDATE;
  IF aid IS NOT NULL THEN RETURN public.resume_student_exercise(aid)||jsonb_build_object('resumed',true); END IF;
  conflict:=private.subject_session_conflict(u,g,subj);
  IF conflict IS NOT NULL THEN RETURN conflict; END IF;

  IF v_theme IS NOT NULL THEN
    -- Ambil level kompetensi siswa untuk theme/topic tersebut.
    SELECT upper(btrim(c.competency_level)) INTO v_comp_level
    FROM public.student_competency c
    WHERE c.user_id=u AND c.subject=p_subject_code AND c.theme=v_theme
      AND (v_topic IS NULL OR c.topic=v_topic)
    ORDER BY CASE upper(btrim(coalesce(c.competency_level,'')))
      WHEN 'KURANG' THEN 0 WHEN 'CUKUP' THEN 1 WHEN 'KUAT' THEN 2 ELSE 3 END
    LIMIT 1;

    -- Mode theme/topic: filter difficulty sesuai kompetensi, lalu fallback jika slot masih kurang.
    SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO selected FROM (
      SELECT q.id FROM public.questions q
      WHERE q.subject_code=p_subject_code AND q.grade=g
        AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
        AND q.theme=v_theme
        AND (v_topic IS NULL OR q.topic=v_topic)
        AND (
          (v_comp_level = 'KURANG' AND upper(btrim(coalesce(q.difficulty,''))) IN ('MUDAH','SEDANG'))
          OR (v_comp_level = 'CUKUP' AND upper(btrim(coalesce(q.difficulty,''))) IN ('SEDANG','SULIT'))
          OR (v_comp_level = 'KUAT' AND upper(btrim(coalesce(q.difficulty,''))) = 'SULIT')
          -- fallback: random difficulty level
          OR (coalesce(v_comp_level,'NA') NOT IN ('KURANG','CUKUP','KUAT'))
        )
        AND EXISTS(SELECT 1 FROM public.question_versions v
          WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
      ORDER BY random() LIMIT p_question_count
    ) x;

    IF cardinality(selected) < p_question_count THEN
      SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
        SELECT q.id FROM public.questions q
        WHERE q.subject_code=p_subject_code AND q.grade=g
          AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
          AND q.theme=v_theme
          AND (v_topic IS NULL OR q.topic=v_topic)
          AND NOT(q.id=ANY(selected))
          AND EXISTS(SELECT 1 FROM public.question_versions v
            WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
        ORDER BY random() LIMIT p_question_count - cardinality(selected)
      ) x;
      selected := selected || more;
    END IF;
  ELSE
    -- Mode adaptif: prioritas NA (SEDANG) -> KURANG (MUDAH) -> CUKUP (SEDANG).
    FOR r IN
      SELECT t.theme,t.topic,
        upper(btrim(coalesce(c.competency_level,'NA'))) AS comp_level,
        CASE upper(btrim(coalesce(c.competency_level,'NA')))
          WHEN 'NA' THEN 0 WHEN 'KURANG' THEN 1 ELSE 2 END AS priority
      FROM public.subject_topics t LEFT JOIN public.student_competency c
        ON c.user_id=u AND c.subject=p_subject_code AND c.theme=t.theme AND c.topic=t.topic
      WHERE t.subject_code=p_subject_code AND upper(btrim(coalesce(c.competency_level,'NA'))) IN('NA','KURANG','CUKUP')
      GROUP BY t.theme,t.topic,c.competency_level
      ORDER BY priority,random()
    LOOP
      SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
        SELECT q.id FROM public.questions q WHERE q.subject_code=p_subject_code AND q.grade=g
          AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
          AND q.theme=r.theme AND q.topic=r.topic AND NOT(q.id=ANY(selected))
          AND upper(btrim(coalesce(q.difficulty,''))) = CASE r.comp_level
            WHEN 'KURANG' THEN 'MUDAH'
            ELSE 'SEDANG'
          END
          AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
        ORDER BY random() LIMIT 1
      ) x;
      selected := selected||more;
      EXIT WHEN cardinality(selected)>=p_question_count;
    END LOOP;

    -- Sisa slot acak berdasarkan nilai kompetensi rata-rata di user_states (COMPETENCY / <subject_code>).
    IF cardinality(selected) < p_question_count THEN
      SELECT us.value INTO v_state_val
      FROM public.user_states us
      WHERE us.user_id=u AND us."group"='COMPETENCY' AND us.name=p_subject_code
      LIMIT 1;

      IF v_state_val IS NOT NULL AND btrim(v_state_val) ~ '^-?[0-9]+(\.[0-9]+)?$' THEN
        v_comp_score := btrim(v_state_val)::numeric;
      ELSE
        v_comp_score := NULL;
      END IF;

      SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
        SELECT q.id FROM public.questions q WHERE q.subject_code=p_subject_code AND q.grade=g
          AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED' AND NOT(q.id=ANY(selected))
          AND (
            (coalesce(v_comp_score, 0) <= 60 AND upper(btrim(coalesce(q.difficulty,''))) IN ('MUDAH','SEDANG'))
            OR (v_comp_score > 60 AND upper(btrim(coalesce(q.difficulty,''))) IN ('SEDANG','SULIT'))
          )
          AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
        ORDER BY random() LIMIT greatest(0,p_question_count-cardinality(selected))
      ) x;
      selected := selected||more;
    END IF;

    -- Fallback jika bank soal belum mencukupi filter difficulty di atas.
    IF cardinality(selected) < p_question_count THEN
      SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
        SELECT q.id FROM public.questions q WHERE q.subject_code=p_subject_code AND q.grade=g
          AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED' AND NOT(q.id=ANY(selected))
          AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
        ORDER BY random() LIMIT greatest(0,p_question_count-cardinality(selected))
      ) x;
      selected := selected||more;
    END IF;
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

NOTIFY pgrst, 'reload schema';
COMMIT;
