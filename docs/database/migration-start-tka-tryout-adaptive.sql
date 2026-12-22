-- Pembaruan public.start_tka_tryout: seleksi difficulty pada mode RANDOM dan fallback
-- berdasarkan nilai kompetensi rata-rata siswa di user_states (COMPETENCY / <subject_code>).
BEGIN;

CREATE OR REPLACE FUNCTION public.start_tka_tryout(p_tka_code text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
  u uuid:=private.school_actor(); cfg public.tka_configurations%ROWTYPE; lvl text; g integer;
  aid uuid; selected uuid[]:='{}'; more uuid[]; r record; actual integer; access jsonb; subj text; conflict jsonb;
  v_state_val text; v_comp_score numeric;
BEGIN
  IF p_tka_code IS NULL OR btrim(p_tka_code)='' THEN
    RAISE EXCEPTION 'Invalid TKA code' USING ERRCODE='22023';
  END IF;
  SELECT * INTO cfg FROM public.tka_configurations WHERE tka_code=p_tka_code;
  IF NOT FOUND THEN RAISE EXCEPTION 'TKA configuration unavailable' USING ERRCODE='22023'; END IF;
  SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
  IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') OR lower(btrim(cfg.education_level))<>lvl THEN
    RAISE EXCEPTION 'Education level mismatch' USING ERRCODE='42501';
  END IF;
  g:=CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END;
  IF cfg.total_questions<=0 OR cfg.duration_minutes<=0 OR cfg.type NOT IN('RANDOM','SET') THEN
    RAISE EXCEPTION 'Invalid TKA configuration' USING ERRCODE='22023';
  END IF;
  SELECT id INTO aid FROM public.exam_attempts WHERE user_id=u AND tka_code=cfg.tka_code
    AND attempt_type='TRYOUT' AND attempt_status='IN_PROGRESS'
    AND clock_timestamp()<started_at+duration_minutes*interval '1 minute'
    ORDER BY started_at DESC,id LIMIT 1 FOR UPDATE;
  IF aid IS NOT NULL THEN RETURN public.resume_tka_tryout(aid)||jsonb_build_object('resumed',true); END IF;
  access:=public.learning_access_context();
  IF NOT coalesce((access->>'unrestricted')::boolean,false)
     AND NOT coalesce((access->>'subscribed')::boolean,false) THEN
    RAISE EXCEPTION 'LEARNING_SUBSCRIPTION_REQUIRED' USING ERRCODE='42501';
  END IF;
  SELECT name INTO subj FROM public.subjects WHERE subject_code=cfg.subject_code LIMIT 1;
  IF subj IS NULL THEN RAISE EXCEPTION 'TKA subject unavailable'; END IF;
  conflict:=private.subject_session_conflict(u,g,subj);
  IF conflict IS NOT NULL THEN RETURN conflict; END IF;

  SELECT us.value INTO v_state_val
  FROM public.user_states us
  WHERE us.user_id=u AND us."group"='COMPETENCY' AND us.name=cfg.subject_code
  LIMIT 1;

  IF v_state_val IS NOT NULL AND btrim(v_state_val) ~ '^-?[0-9]+(\.[0-9]+)?$' THEN
    v_comp_score := btrim(v_state_val)::numeric;
  ELSE
    v_comp_score := NULL;
  END IF;

  IF cfg.type='RANDOM' THEN
    FOR r IN SELECT * FROM public.tka_question_config WHERE tka_code=cfg.tka_code ORDER BY id LOOP
      SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
        SELECT q.id FROM public.questions q WHERE q.subject_code=cfg.subject_code AND q.grade=g
          AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED'
          AND q.theme=r.theme AND q.topic=r.topic AND NOT(q.id=ANY(selected))
          AND (
            (coalesce(v_comp_score, 0) <= 60 AND upper(btrim(coalesce(q.difficulty,''))) IN ('MUDAH','SEDANG'))
            OR (v_comp_score > 60 AND upper(btrim(coalesce(q.difficulty,''))) IN ('SEDANG','SULIT'))
          )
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

  IF cardinality(selected) < cfg.total_questions THEN
    SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
      SELECT q.id FROM public.questions q WHERE q.subject_code=cfg.subject_code AND q.grade=g
        AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED' AND NOT(q.id=ANY(selected))
        AND (
          (coalesce(v_comp_score, 0) <= 60 AND upper(btrim(coalesce(q.difficulty,''))) IN ('MUDAH','SEDANG'))
          OR (v_comp_score > 60 AND upper(btrim(coalesce(q.difficulty,''))) IN ('SEDANG','SULIT'))
        )
        AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
      ORDER BY random() LIMIT greatest(0,cfg.total_questions-cardinality(selected))
    ) x;
    selected:=selected||more;
  END IF;

  IF cardinality(selected) < cfg.total_questions THEN
    SELECT coalesce(array_agg(x.id),'{}'::uuid[]) INTO more FROM (
      SELECT q.id FROM public.questions q WHERE q.subject_code=cfg.subject_code AND q.grade=g
        AND lower(q.education_level_id)=lvl AND q.question_status='PUBLISHED' AND NOT(q.id=ANY(selected))
        AND EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=q.id AND v.version_status='PUBLISHED')
      ORDER BY random() LIMIT greatest(0,cfg.total_questions-cardinality(selected))
    ) x;
    selected:=selected||more;
  END IF;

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

NOTIFY pgrst, 'reload schema';
COMMIT;
