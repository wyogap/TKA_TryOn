-- Perbaikan typo kolom: public.student_competency.correct_anwers -> correct_answers.
-- STATUS: DRAFT, belum diterapkan. Jalankan manual di Supabase SQL Editor sebagai postgres.
--
-- Isi:
--   1) RENAME COLUMN idempoten (DO guard via information_schema.columns; lewati bila sudah benar).
--   2) CREATE OR REPLACE lima fungsi terdampak dengan body kanonik yang sama, hanya nama kolomnya
--      dibetulkan (sumber: migration-fix-competency-no-scores.sql, migration-get-student-results.sql,
--      migration-competency-rpc-and-results-v2.sql):
--        - private.generate_student_competency(uuid, text)
--        - public.recalc_student_competency(uuid, uuid)
--        - public.get_student_results(uuid)
--        - public.get_student_competency(uuid, text)
--        - public.get_student_results_v2(uuid, text, integer)
--   3) Verifikasi fail-closed: kolom lama hilang, kolom baru ada, dan tidak ada fungsi di schema
--      public/private yang masih merujuk 'correct_anwers' (cek pg_proc.prosrc).
--   4) DROP overload get_student_results_v2(uuid, text) draft lama (milik fungsi baru ini sendiri)
--      agar signature final tetap satu; ACL di-assert ulang.
--
-- Urutan penerapan pada database live yang sudah memakai draft lama:
--   migration-competency-rpc-and-results-v2.sql -> migration ini -> migration-student-competency-lockdown.sql.
-- Pada fresh install, jalankan migration ini SETELAH draft lama (create/initialize/recalc/fix/v2)
-- agar kolom final bernama correct_answers. Blok verifikasi fail-closed akan membatalkan transaksi
-- bila masih ada fungsi lain (di luar lima fungsi di atas) yang merujuk nama kolom lama.
-- Aman dijalankan ulang (rename dilewati, fungsi REPLACE, verifikasi tetap lolos).
-- Tidak ada objek lain yang diubah: tanpa DROP tabel/policy/trigger, tanpa GRANT/REVOKE tabel.
BEGIN;
SET LOCAL lock_timeout = '10s';

-- ============================================================
-- 1. Rename kolom (idempoten)
-- ============================================================
DO $rename$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'student_competency'
      AND column_name = 'correct_anwers'
  ) THEN
    EXECUTE 'ALTER TABLE public.student_competency RENAME COLUMN correct_anwers TO correct_answers';
  END IF;
END;
$rename$;

COMMENT ON COLUMN public.student_competency.correct_answers IS
  'Jumlah jawaban benar; typo nama lama (correct_anwers) diperbaiki lewat migration-rename-correct-anwers.sql.';

-- ============================================================
-- 2. private.generate_student_competency (body kanonik, kolom dibetulkan)
-- ============================================================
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
    correct_answers, score, competency_level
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

-- ============================================================
-- 3. public.recalc_student_competency (body kanonik, kolom dibetulkan)
-- ============================================================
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
END;
$$;

COMMENT ON FUNCTION public.recalc_student_competency(uuid, uuid) IS
  'Generate atau update incremental student_competency berdasarkan satu exam attempt yang sudah disubmit.';
REVOKE ALL ON FUNCTION public.recalc_student_competency(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.recalc_student_competency(uuid, uuid) TO authenticated;

-- ============================================================
-- 4. public.get_student_results (v1; body kanonik, kolom dibetulkan)
-- ============================================================
CREATE OR REPLACE FUNCTION public.get_student_results(p_user_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_actor_type text;
  v_actor_school uuid;
  v_target uuid;
  v_target_type text;
  v_target_name text;
  v_target_school uuid;
  v_target_level text;
  v_students jsonb := '[]'::jsonb;
  v_subjects jsonb := '[]'::jsonb;
  v_attempts jsonb := '[]'::jsonb;
  v_competency jsonb := '[]'::jsonb;
  v_subject record;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(btrim(p.account_type)), p.school_id
    INTO v_actor_type, v_actor_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_actor_type IS NULL THEN
    RAISE EXCEPTION 'Profil akun tidak ditemukan.' USING ERRCODE = '42501';
  END IF;

  -- Akun siswa selalu membaca dirinya sendiri; sekolah/admin wajib menyebut target.
  -- v_actor_type sudah lowercase (lihat SELECT di atas), jadi literal pembanding ikut lowercase.
  v_target := COALESCE(
    p_user_id,
    CASE WHEN v_actor_type IN ('school', 'admin') THEN NULL ELSE v_actor END
  );

  IF v_target IS NOT NULL AND v_target <> v_actor THEN
    IF v_actor_type = 'admin' THEN
      NULL;
    ELSIF v_actor_type = 'school' AND v_actor_school IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.profiles t
        WHERE t.id = v_target
          AND lower(btrim(t.account_type)) = 'student'
          AND t.school_id = v_actor_school
      ) THEN
        RAISE EXCEPTION 'Siswa berada di luar sekolahmu.' USING ERRCODE = '42501';
      END IF;
    ELSE
      RAISE EXCEPTION 'Tidak berwenang melihat hasil siswa lain.' USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Daftar siswa hanya disertakan untuk akun sekolah/admin sebagai sumber pemilih.
  IF v_actor_type = 'school' AND v_actor_school IS NOT NULL THEN
    SELECT COALESCE(jsonb_agg(row_to_json(s)::jsonb ORDER BY s.full_name, s.id), '[]'::jsonb)
      INTO v_students
    FROM (
      SELECT p.id, nullif(btrim(p.full_name), '') AS full_name, p.nisn,
             lower(btrim(coalesce(p.education_level, ''))) AS education_level
      FROM public.profiles p
      WHERE lower(btrim(p.account_type)) = 'student'
        AND p.school_id = v_actor_school
    ) s;
  ELSIF v_actor_type = 'admin' THEN
    SELECT COALESCE(jsonb_agg(row_to_json(s)::jsonb ORDER BY s.full_name, s.id), '[]'::jsonb)
      INTO v_students
    FROM (
      SELECT p.id, nullif(btrim(p.full_name), '') AS full_name, p.nisn,
             lower(btrim(coalesce(p.education_level, ''))) AS education_level
      FROM public.profiles p
      WHERE lower(btrim(p.account_type)) = 'student'
      ORDER BY p.full_name, p.id
      LIMIT 500
    ) s;
  END IF;

  -- Sekolah/admin yang belum memilih siswa memperoleh daftar siswa saja.
  IF v_target IS NULL THEN
    RETURN jsonb_build_object(
      'viewer', NULL,
      'students', v_students,
      'subjects', '[]'::jsonb,
      'attempts', '[]'::jsonb,
      'competency', '[]'::jsonb
    );
  END IF;

  SELECT lower(btrim(p.account_type)), nullif(btrim(p.full_name), ''), p.school_id,
         lower(btrim(coalesce(p.education_level, '')))
    INTO v_target_type, v_target_name, v_target_school, v_target_level
  FROM public.profiles p
  WHERE p.id = v_target;

  IF v_target_type IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Hasil hanya tersedia untuk akun siswa.' USING ERRCODE = '22023';
  END IF;

  IF v_target_level IN ('sd', 'smp', 'sma') THEN
    SELECT COALESCE(jsonb_agg(row_to_json(x)::jsonb ORDER BY x.name, x.subject_code), '[]'::jsonb)
      INTO v_subjects
    FROM (
      SELECT s.name, s.subject_code
      FROM public.subjects s
      WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
             OR s.subject_code ILIKE '%-' || v_target_level)
        AND COALESCE(s.is_active, true)
    ) x;

    FOR v_subject IN
      SELECT s.subject_code
      FROM public.subjects s
      WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
             OR s.subject_code ILIKE '%-' || v_target_level)
        AND COALESCE(s.is_active, true)
    LOOP
      IF NOT EXISTS (
        SELECT 1
        FROM public.student_competency sc
        WHERE sc.user_id = v_target
          AND sc.subject = v_subject.subject_code
      ) THEN
        PERFORM private.generate_student_competency(v_target, v_subject.subject_code);
      END IF;
    END LOOP;
  END IF;

  SELECT COALESCE(jsonb_agg(a.item ORDER BY a.started_at, a.attempt_id), '[]'::jsonb)
    INTO v_attempts
  FROM (
    SELECT e.started_at,
           e.id AS attempt_id,
           jsonb_build_object(
             'attempt_id', e.id,
             'attempt_type', e.attempt_type,
             'subject_name', e.subject_name,
             'grade', e.grade,
             'score', e.score,
             'total_questions', e.total_questions,
             'correct_answers', e.correct_answers,
             'started_at', e.started_at,
             'submitted_at', e.submitted_at
           ) AS item
    FROM public.exam_attempts e
    WHERE e.user_id = v_target
      AND e.attempt_status = 'SUBMITTED'
      -- Jangan tampilkan hasil gamifikasi di halaman Hasil. 
      -- Riwayat gamifikasi tetap bisa dilihat di halaman Gamifikasi.
      AND e.attempt_type IN ('TRYOUT', 'EXERCISE', 'PRACTICE', 'ASSIGNMENT')
      AND (
        v_target_level NOT IN ('sd', 'smp', 'sma')
        OR (
          (
            e.grade IS NULL
            OR e.grade = COALESCE(
              (SELECT el.grade FROM public.education_levels el WHERE lower(el.id) = v_target_level LIMIT 1),
              CASE v_target_level WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END
            )
          )
          AND EXISTS (
            SELECT 1
            FROM public.subjects s
            WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
                   OR s.subject_code ILIKE '%-' || v_target_level)
              AND COALESCE(s.is_active, true)
              AND (
                lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(s.name))
                OR lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(s.subject_code))
              )
          )
        )
      )
    ORDER BY e.started_at DESC, e.id DESC
    LIMIT 200
  ) a;

  SELECT COALESCE(jsonb_agg(c.item ORDER BY c.theme, c.topic), '[]'::jsonb)
    INTO v_competency
  FROM (
    SELECT sc.theme, sc.topic,
           jsonb_build_object(
             'subject', sc.subject,
             'theme', sc.theme,
             'topic', sc.topic,
             'no_of_questions', sc.no_of_questions,
             'correct_answers', sc.correct_answers,
             'score', sc.score,
             'competency_level', sc.competency_level
           ) AS item
    FROM public.student_competency sc
    WHERE sc.user_id = v_target
      AND (
        v_target_level NOT IN ('sd', 'smp', 'sma')
        OR EXISTS (
          SELECT 1
          FROM public.subjects s
          WHERE s.subject_code = sc.subject
            AND (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
                 OR s.subject_code ILIKE '%-' || v_target_level)
            AND COALESCE(s.is_active, true)
        )
      )
  ) c;

  RETURN jsonb_build_object(
    'viewer', jsonb_build_object(
      'user_id', v_target,
      'full_name', v_target_name,
      'education_level', NULLIF(v_target_level, ''),
      'school_id', v_target_school
    ),
    'students', v_students,
    'subjects', v_subjects,
    'attempts', v_attempts,
    'competency', v_competency
  );
END;
$$;

COMMENT ON FUNCTION public.get_student_results(uuid) IS
  'Hasil dan kompetensi satu siswa untuk pemilik akun, sekolah asal, atau admin.';
REVOKE ALL ON FUNCTION public.get_student_results(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_results(uuid) TO authenticated;

-- ============================================================
-- 5. public.get_student_competency (body identik dengan draft v2 terkoreksi)
-- ============================================================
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

  -- p_user_id NULL berarti user yang login.
  v_target := COALESCE(p_user_id, v_actor);

  SELECT lower(btrim(coalesce(t.account_type, ''))), t.school_id,
         lower(btrim(coalesce(t.education_level, '')))
    INTO v_target_type, v_target_school, v_target_level
  FROM public.profiles t
  WHERE t.id = v_target;

  IF v_target_type IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Kompetensi hanya tersedia untuk akun siswa.' USING ERRCODE = '22023';
  END IF;

  -- Otorisasi: siswa yang bersangkutan, admin, atau operator sekolah asal siswa target.
  -- Definisi operator sekolah: profiles.account_type='SCHOOL' dengan school_id = sekolah yang
  -- dimaksud (lihat public.set_school_operator), sehingga cukup dibandingkan school_id-nya.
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

  -- Bangkitkan kompetensi yang masih kosong untuk mapel target (jenjang siswa).
  -- Pencocokan mapel mengikuti konvensi get_student_results(): education_level_id atau sufiks kode.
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

  -- Daftar kompetensi untuk mapel dan jenjang yang dimaksud (kode atau nama mapel boleh dipakai
  -- sebagai p_subject; baris tanpa mapel terdaftar tetap dikembalikan agar tidak hilang diam-diam).
  SELECT COALESCE(jsonb_agg(c.item ORDER BY c.subject_label, c.theme, c.topic), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT coalesce(s.name, sc.subject) AS subject_label,
           sc.theme AS theme,
           sc.topic AS topic,
           jsonb_build_object(
             'subject', sc.subject,
             'subject_label', coalesce(s.name, sc.subject),
             'theme', sc.theme,
             'topic', sc.topic,
             'no_of_questions', sc.no_of_questions,
             'correct_answers', sc.correct_answers,
             'score', sc.score,
             'competency_level', sc.competency_level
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
  ) c;

  RETURN v_rows;
END;
$function$;

COMMENT ON FUNCTION public.get_student_competency(uuid, text) IS
  'Daftar kompetensi siswa per jenjang (opsi per mapel); bangkitkan lebih dulu bila kosong; hanya siswa terkait, akun sekolah asal, atau admin.';
REVOKE ALL ON FUNCTION public.get_student_competency(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_competency(uuid, text) TO authenticated;

-- ============================================================
-- 6. public.get_student_results_v2 (body identik dengan draft v2 terkoreksi)
-- ============================================================
-- Drop overload draft 2-argumen (milik fungsi baru ini sendiri) bila masih tersisa di database.
DROP FUNCTION IF EXISTS public.get_student_results_v2(uuid, text);

CREATE OR REPLACE FUNCTION public.get_student_results_v2(
  p_user_id uuid DEFAULT NULL,
  p_subject text DEFAULT NULL,
  p_limit integer DEFAULT 5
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
  v_target_name text;
  v_target_school uuid;
  v_target_level text;
  v_students jsonb := '[]'::jsonb;
  v_subjects jsonb := '[]'::jsonb;
  v_tryouts jsonb := '[]'::jsonb;
  v_exercises jsonb := '[]'::jsonb;
  v_gamifications jsonb := '[]'::jsonb;
  v_competency jsonb := '[]'::jsonb;
  v_code text := NULLIF(lower(btrim(coalesce(p_subject, ''))), '');
  -- Batas per bucket; dibatasi 1..500 agar pemanggil tidak bisa meminta seluruh riwayat tanpa batas.
  v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 5), 1), 500);
  v_subject record;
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

  -- p_user_id NULL berarti user yang login; siswa selalu membaca dirinya sendiri.
  v_target := COALESCE(
    p_user_id,
    CASE WHEN v_actor_type IN ('school', 'admin') THEN NULL ELSE v_actor END
  );

  IF v_target IS NOT NULL AND v_target <> v_actor THEN
    IF v_actor_type = 'admin' THEN
      NULL;
    ELSIF v_actor_type = 'school' AND v_actor_school IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.profiles t
        WHERE t.id = v_target
          AND lower(btrim(coalesce(t.account_type, ''))) = 'student'
          AND t.school_id = v_actor_school
      ) THEN
        RAISE EXCEPTION 'Siswa berada di luar sekolahmu.' USING ERRCODE = '42501';
      END IF;
    ELSE
      RAISE EXCEPTION 'Tidak berwenang melihat hasil siswa lain.' USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Daftar siswa (sumber pemilih) hanya untuk akun sekolah/admin, sama seperti v1.
  IF v_actor_type = 'school' AND v_actor_school IS NOT NULL THEN
    SELECT COALESCE(jsonb_agg(row_to_json(s)::jsonb ORDER BY s.full_name, s.id), '[]'::jsonb)
      INTO v_students
    FROM (
      SELECT p.id, nullif(btrim(p.full_name), '') AS full_name, p.nisn,
             lower(btrim(coalesce(p.education_level, ''))) AS education_level
      FROM public.profiles p
      WHERE lower(btrim(coalesce(p.account_type, ''))) = 'student'
        AND p.school_id = v_actor_school
    ) s;
  ELSIF v_actor_type = 'admin' THEN
    SELECT COALESCE(jsonb_agg(row_to_json(s)::jsonb ORDER BY s.full_name, s.id), '[]'::jsonb)
      INTO v_students
    FROM (
      SELECT p.id, nullif(btrim(p.full_name), '') AS full_name, p.nisn,
             lower(btrim(coalesce(p.education_level, ''))) AS education_level
      FROM public.profiles p
      WHERE lower(btrim(coalesce(p.account_type, ''))) = 'student'
      ORDER BY p.full_name, p.id
      LIMIT 500
    ) s;
  END IF;

  -- Sekolah/admin yang belum memilih siswa memperoleh daftar siswa saja.
  IF v_target IS NULL THEN
    RETURN jsonb_build_object(
      'viewer', NULL,
      'students', v_students,
      'subjects', v_subjects,
      'tryouts', v_tryouts,
      'exercises', v_exercises,
      'gamifications', v_gamifications,
      'competency', v_competency
    );
  END IF;

  SELECT lower(btrim(coalesce(p.account_type, ''))), nullif(btrim(p.full_name), ''), p.school_id,
         lower(btrim(coalesce(p.education_level, '')))
    INTO v_target_type, v_target_name, v_target_school, v_target_level
  FROM public.profiles p
  WHERE p.id = v_target;

  IF v_target_type IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Hasil hanya tersedia untuk akun siswa.' USING ERRCODE = '22023';
  END IF;

  IF v_target_level IN ('sd', 'smp', 'sma') THEN
    -- subjects: semua mapel aktif jenjang tsb, atau hanya p_subject bila diisi.
    SELECT COALESCE(jsonb_agg(row_to_json(x)::jsonb ORDER BY x.name, x.subject_code), '[]'::jsonb)
      INTO v_subjects
    FROM (
      SELECT s.name, s.subject_code
      FROM public.subjects s
      WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
             OR s.subject_code ILIKE '%-' || v_target_level)
        AND COALESCE(s.is_active, true)
        AND (v_code IS NULL OR lower(btrim(s.subject_code)) = v_code)
    ) x;

    -- Bangkitkan kompetensi yang masih kosong (perilaku sama seperti v1), hanya untuk mapel target.
    FOR v_subject IN
      SELECT s.subject_code
      FROM public.subjects s
      WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
             OR s.subject_code ILIKE '%-' || v_target_level)
        AND COALESCE(s.is_active, true)
        AND (v_code IS NULL OR lower(btrim(s.subject_code)) = v_code)
    LOOP
      IF NOT EXISTS (
        SELECT 1
        FROM public.student_competency sc
        WHERE sc.user_id = v_target
          AND sc.subject = v_subject.subject_code
      ) THEN
        PERFORM private.generate_student_competency(v_target, v_subject.subject_code);
      END IF;
    END LOOP;
  END IF;

  -- attempts dibangun dari satu scan tipe SUBMITTED lalu dipisah per bucket (masing-masing 5 terbaru).
  WITH scoped AS (
    SELECT e.started_at,
           e.id AS attempt_id,
           e.attempt_type,
           e.gamification_app,
           e.subject_name,
           e.grade,
           e.score,
           e.total_questions,
           e.correct_answers,
           e.submitted_at
    FROM public.exam_attempts e
    WHERE e.user_id = v_target
      AND e.attempt_status = 'SUBMITTED'
      AND (v_code IS NULL OR EXISTS (
        SELECT 1
        FROM public.subjects f
        WHERE lower(btrim(f.subject_code)) = v_code
          AND (lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(f.name))
               OR lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(f.subject_code)))
      ))
      AND (
        v_target_level NOT IN ('sd', 'smp', 'sma')
        OR e.attempt_type = 'GAMIFICATION'
        OR (
          (
            e.grade IS NULL
            OR e.grade = COALESCE(
              (SELECT el.grade FROM public.education_levels el WHERE lower(el.id) = v_target_level LIMIT 1),
              CASE v_target_level WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 WHEN 'sma' THEN 12 END
            )
          )
          AND EXISTS (
            SELECT 1
            FROM public.subjects s
            WHERE (lower(btrim(coalesce(s.education_level_id, ''))) = v_target_level
                   OR s.subject_code ILIKE '%-' || v_target_level)
              AND COALESCE(s.is_active, true)
              AND (
                lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(s.name))
                OR lower(btrim(coalesce(e.subject_name, ''))) = lower(btrim(s.subject_code))
              )
          )
        )
      )
  ),
  ranked AS (
    -- Peringkat dihitung per (mata pelajaran, bucket): tiap mapel mendapat jatah p_limit terbaru.
    SELECT s.*,
           row_number() OVER (
             PARTITION BY lower(btrim(coalesce(s.subject_name, ''))),
                          CASE
                            WHEN s.attempt_type = 'TRYOUT' THEN 'tryouts'
                            WHEN s.attempt_type = 'GAMIFICATION' THEN 'gamifications'
                            ELSE 'exercises'
                          END
             ORDER BY s.started_at DESC, s.attempt_id DESC
           ) AS bucket_rank
    FROM scoped s
  )
  SELECT
    COALESCE(jsonb_agg(i.item ORDER BY i.started_at DESC, i.attempt_id DESC)
      FILTER (WHERE i.bucket = 'tryouts'), '[]'::jsonb),
    COALESCE(jsonb_agg(i.item ORDER BY i.started_at DESC, i.attempt_id DESC)
      FILTER (WHERE i.bucket = 'exercises'), '[]'::jsonb),
    COALESCE(jsonb_agg(i.item ORDER BY i.started_at DESC, i.attempt_id DESC)
      FILTER (WHERE i.bucket = 'gamifications'), '[]'::jsonb)
  INTO v_tryouts, v_exercises, v_gamifications
  FROM (
    SELECT r.bucket_rank,
           CASE WHEN r.attempt_type = 'TRYOUT' THEN 'tryouts'
                WHEN r.attempt_type = 'GAMIFICATION' THEN 'gamifications'
                ELSE 'exercises' END AS bucket,
           r.started_at,
           r.attempt_id,
           jsonb_build_object(
             'attempt_id', r.attempt_id,
             'attempt_type', r.attempt_type,
             'gamification_app', r.gamification_app,
             'subject_name', r.subject_name,
             'grade', r.grade,
             'score', r.score,
             'total_questions', r.total_questions,
             'correct_answers', r.correct_answers,
             'started_at', r.started_at,
             'submitted_at', r.submitted_at
           ) AS item
    FROM ranked r
    WHERE r.bucket_rank <= v_limit
  ) i;

  -- Kompetensi per tema/topik, mengikuti filter mapel target.
  SELECT COALESCE(jsonb_agg(c.item ORDER BY c.theme, c.topic), '[]'::jsonb)
    INTO v_competency
  FROM (
    SELECT sc.theme, sc.topic,
           jsonb_build_object(
             'subject', sc.subject,
             'subject_label', coalesce(s.name, sc.subject),
             'theme', sc.theme,
             'topic', sc.topic,
             'no_of_questions', sc.no_of_questions,
             'correct_answers', sc.correct_answers,
             'score', sc.score,
             'competency_level', sc.competency_level
           ) AS item
    FROM public.student_competency sc
    LEFT JOIN public.subjects s ON s.subject_code = sc.subject
    WHERE sc.user_id = v_target
      AND (v_code IS NULL
           OR lower(btrim(coalesce(s.subject_code, ''))) = v_code
           OR lower(btrim(coalesce(s.name, ''))) = v_code)
      AND (
        v_target_level NOT IN ('sd', 'smp', 'sma')
        OR s.subject_code IS NULL
        OR EXISTS (
          SELECT 1
          FROM public.subjects f
          WHERE f.subject_code = sc.subject
            AND (lower(btrim(coalesce(f.education_level_id, ''))) = v_target_level
                 OR f.subject_code ILIKE '%-' || v_target_level)
            AND COALESCE(f.is_active, true)
        )
      )
  ) c;

  RETURN jsonb_build_object(
    'viewer', jsonb_build_object(
      'user_id', v_target,
      'full_name', v_target_name,
      'education_level', NULLIF(v_target_level, ''),
      'school_id', v_target_school
    ),
    'students', v_students,
    'subjects', v_subjects,
    'tryouts', v_tryouts,
    'exercises', v_exercises,
    'gamifications', v_gamifications,
    'competency', v_competency
  );
END;
$function$;

COMMENT ON FUNCTION public.get_student_results_v2(uuid, text, integer) IS
  'Hasil siswa per jenjang dengan filter mapel opsional; attempts dipisah tryouts/exercises/gamifications (masing-masing p_limit terbaru per mapel, default 5, SUBMITTED).';
REVOKE ALL ON FUNCTION public.get_student_results_v2(uuid, text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_results_v2(uuid, text, integer) TO authenticated;

-- ============================================================
-- 7. Verifikasi fail-closed (berhenti sebelum COMMIT bila state tidak benar)
-- ============================================================
DO $verify$
DECLARE
  v_bad text;
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'student_competency'
      AND column_name = 'correct_anwers'
  ) THEN
    RAISE EXCEPTION 'Rename gagal: kolom correct_anwers masih ada.' USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'student_competency'
      AND column_name = 'correct_answers'
  ) THEN
    RAISE EXCEPTION 'Kolom correct_answers tidak ditemukan setelah rename.' USING ERRCODE = 'P0001';
  END IF;
  -- Tidak boleh ada lagi fungsi (di schema public/private) yang merujuk nama kolom lama.
  SELECT string_agg(n.nspname || '.' || p.proname, ', ' ORDER BY n.nspname, p.proname)
    INTO v_bad
  FROM pg_catalog.pg_proc p
  JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname IN ('public', 'private')
    AND p.prosrc LIKE '%correct_anwers%';
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 'Fungsi masih merujuk kolom lama correct_anwers: %', v_bad USING ERRCODE = 'P0001';
  END IF;
END;
$verify$;

NOTIFY pgrst, 'reload schema';

COMMIT;

-- ============================================================
-- Verifikasi setelah commit (opsional):
--   SELECT column_name FROM information_schema.columns
--   WHERE table_name = 'student_competency' AND column_name IN ('correct_anwers', 'correct_answers');
--     -- hanya 'correct_answers'
--   SELECT p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
--   WHERE n.nspname IN ('public', 'private') AND p.prosrc LIKE '%correct_anwers%';
--     -- kosong
-- ============================================================
