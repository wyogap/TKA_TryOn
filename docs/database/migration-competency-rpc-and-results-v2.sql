-- RPC pendukung layar mobile /m dan halaman Hasil Belajar web: kompetensi per siswa + hasil ringan.
-- STATUS: DRAFT, belum diterapkan. Tinjau lalu jalankan lewat Supabase SQL Editor sebagai postgres.
--
-- Berisi:
--   1) public.get_student_competency(p_user_id uuid DEFAULT NULL, p_subject text DEFAULT NULL)
--      -> jsonb  (fungsi baru; public.generate_student_competency(uuid, text) yang lama TIDAK diubah)
--      - p_user_id NULL  -> user yang login (harus account_type='student')
--      - p_subject NULL  -> semua mapel aktif untuk jenjang siswa target; selain itu hanya mapel tsb
--      - bila kompetensi mapel target masih kosong -> panggil private.generate_student_competency()
--      - mengembalikan daftar student_competency (subject, subject_label, theme, topic, counters,
--        score, competency_level) untuk mapel dan jenjang yang dimaksud
--      - hanya admin, akun/operator sekolah asal siswa, atau siswa yang bersangkutan yang bisa melihat
--   2) public.get_student_results_v2(p_user_id uuid DEFAULT NULL, p_subject text DEFAULT NULL,
--      p_limit integer DEFAULT 5)  -> jsonb  (fungsi baru)
--      Logika sama dengan public.get_student_results() ditambah filter p_subject, dengan attempts
--      dipisah menjadi tiga kunci: tryouts, exercises (EXERCISE/PRACTICE/ASSIGNMENT), gamifications,
--      masing-masing maksimal p_limit attempt SUBMITTED terbaru PER MATA PELAJARAN (default 5).
--
-- Tidak mengubah tabel, RLS, policy, trigger, maupun objek lain. Satu-satunya DROP adalah overload
-- get_student_results_v2(uuid, text) milik draft ini sendiri, agar tidak menjadi dua fungsi ambigu.
-- Catatan: fungsi di bawah sudah memakai nama kolom hasil perbaikan typo "correct_answers".
-- Untuk database yang terlanjur menerapkan versi draft lama (kolom "correct_anwers"), jalankan
-- migration-rename-correct-anwers.sql SETELAH draft ini: ia me-rename kolom dan mendefinisikan
-- ulang fungsi-fungsi ini dengan body yang sama.
-- Aman dijalankan ulang.
BEGIN;
SET LOCAL lock_timeout = '10s';

-- ============================================================
-- 1. get_student_competency: daftar kompetensi + bangkitkan bila kosong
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
-- 2. get_student_results_v2: filter mapel + attempts terpisah per tipe
-- ============================================================
-- Drop overload draft 2-argumen lebih dulu (bukan objek lain) supaya signature akhirnya hanya satu.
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

NOTIFY pgrst, 'reload schema';

COMMIT;

-- ============================================================
-- Verifikasi setelah commit (jalankan manual dengan sesi login siswa):
--   SELECT count(*) FROM public.get_student_competency(NULL, NULL);
--   SELECT count(*) FROM public.get_student_competency(NULL, 'mat-sd');
--   SELECT jsonb_object_keys(public.get_student_results_v2(NULL, NULL));
--     -- viewer, students, subjects, tryouts, exercises, gamifications, competency
--   SELECT jsonb_array_length(public.get_student_results_v2(NULL, 'mat-sd')->'gamifications') <= 5;
--   SELECT jsonb_array_length(public.get_student_results_v2(NULL, NULL, 20)->'tryouts') <= 20 * 3;
--   -- Batas berlaku PER mapel: 2 mapel x 5 = hingga 10 tryouts dengan p_limit default.
-- ============================================================
