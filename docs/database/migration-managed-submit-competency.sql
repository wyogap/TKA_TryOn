-- Manual deployment only. Requires competency tables, school onboarding and recalc migrations.
BEGIN;
CREATE OR REPLACE FUNCTION private.generate_school_competency(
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

  -- Private worker: authorization belongs to the submitted-attempt wrapper.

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
ALTER FUNCTION private.generate_school_competency(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.generate_school_competency(uuid,text) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.recalc_school_competency(
  p_school_uid uuid,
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
  IF p_school_uid IS NULL OR p_exam_attempt_uid IS NULL THEN
    RAISE EXCEPTION 'p_school_uid dan p_exam_attempt_uid wajib diisi.' USING ERRCODE = '22023';
  END IF;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  -- Aktor harus anggota aktif sekolah (role apa pun, termasuk siswa yang
  -- tryout-nya baru disubmit) atau super admin. Fungsi ini hanya menulis
  -- agregat turunan dari data sekolahnya sendiri.
  -- Managed students are profile-linked, not school operator memberships.
  IF EXISTS (SELECT 1 FROM public.profiles p JOIN public.exam_attempts e ON e.user_id=p.id
    JOIN public.schools school ON school.id=p.school_id
    WHERE p.id=v_actor AND p.is_managed IS TRUE
      AND upper(btrim(p.account_type))='STUDENT' AND p.account_status='active'
      AND p.school_id=p_school_uid AND school.status='active'
      AND e.id=p_exam_attempt_uid AND e.attempt_status='SUBMITTED') THEN
    PERFORM private.school_actor();
    PERFORM 1 FROM public.schools WHERE id=p_school_uid AND status='active' FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'School access denied' USING ERRCODE='42501'; END IF;
  ELSE
    PERFORM private.school_require(p_school_uid);
  END IF;

  SELECT ea.user_id, ea.attempt_status, p.school_id
  INTO v_attempt
  FROM public.exam_attempts ea
  JOIN public.profiles p ON p.id = ea.user_id
  WHERE ea.id = p_exam_attempt_uid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sesi ujian tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;
  IF v_attempt.attempt_status <> 'SUBMITTED' THEN
    RAISE EXCEPTION 'Kompetensi hanya dapat dihitung ulang untuk sesi yang sudah disubmit.';
  END IF;
  IF v_attempt.school_id IS DISTINCT FROM p_school_uid THEN
    RAISE EXCEPTION 'Sesi ujian bukan milik siswa sekolah ini.' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended('school_competency:recalc:' || p_school_uid::text, 0)
  );

  SELECT EXISTS (
    SELECT 1 FROM public.school_competency WHERE school_id = p_school_uid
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
      PERFORM private.generate_school_competency(p_school_uid, v_subject);
    END LOOP;
    RETURN;
  END IF;

  -- Hitung ulang penuh (idempoten) dari student_competency siswa sekolah ini:
  -- total siswa, siswa berskor non-NULL (termasuk 0), rata-rata skor valid, lalu level kompetensi.
  INSERT INTO public.school_competency (
    school_id, subject_name, theme, topic, no_of_students,
    no_of_valid_scores, average_score, competency_level
  )
  SELECT
    p_school_uid,
    stats.subject,
    stats.theme,
    stats.topic,
    stats.students,
    stats.valid_scores,
    stats.average_score,
    public.get_competency_level(stats.average_score)
  FROM (
    SELECT
      sc.subject AS subject,
      sc.theme,
      sc.topic,
      count(DISTINCT sc.user_id)::integer AS students,
      count(DISTINCT sc.user_id) FILTER (WHERE sc.score IS NOT NULL)::integer AS valid_scores,
      avg(sc.score) FILTER (WHERE sc.score IS NOT NULL) AS average_score
    FROM public.student_competency sc
    JOIN public.profiles p ON p.id = sc.user_id AND p.school_id = p_school_uid
    GROUP BY sc.subject, sc.theme, sc.topic
  ) stats
  ON CONFLICT (school_id, subject_name, theme, topic) DO UPDATE
  SET
    no_of_students = EXCLUDED.no_of_students,
    no_of_valid_scores = EXCLUDED.no_of_valid_scores,
    average_score = EXCLUDED.average_score,
    competency_level = EXCLUDED.competency_level;
END;
$$;
REVOKE ALL ON FUNCTION public.recalc_school_competency(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.recalc_school_competency(uuid,uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
