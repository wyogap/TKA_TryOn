-- Sesi aktif mobile (/m/beranda): "Lanjut" perlu tahu attempt_type dan gamification_app
-- agar sesi GAMIFICATION diarahkan ke layar game (m/boss, m/sahabat, m/peta), bukan m/ujian.
-- STATUS: DRAFT, belum diterapkan. Tinjau lalu jalankan lewat Supabase SQL Editor.
--
-- Kontrak: signature, owner, ACL, urutan, dan filter get_student_active_attempts() TIDAK berubah.
-- Hanya payload jsonb yang diperluas dengan dua kunci baru:
--   'attempt_type'     -> TRYOUT | EXERCISE | PRACTICE | ASSIGNMENT | GAMIFICATION
--   'gamification_app' -> BOSSFIGHT | VIRTUALPET | MAPADVENTURE (null untuk selain game)
-- Klien lama yang mengabaikan kunci baru tetap berfungsi. Tunggu reload cache PostgREST sesudah commit.
BEGIN;

CREATE OR REPLACE FUNCTION public.get_student_active_attempts()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_rows jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.';
  END IF;

  SELECT COALESCE(jsonb_agg(row_data ORDER BY created_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      a.created_at,
      jsonb_build_object(
        'attempt_id', a.id,
        'attempt_type', a.attempt_type,
        'gamification_app', a.gamification_app,
        'subject', a.subject_name,
        'grade', a.grade,
        'education_level', a.education_level,
        'status', a.attempt_status,
        'duration_minutes', a.duration_minutes,
        'total_questions', a.total_questions,
        'started_at', a.started_at,
        'created_at', a.created_at,
        'remaining_seconds', GREATEST(0, CEIL(EXTRACT(EPOCH FROM (
          a.started_at + (a.duration_minutes * interval '1 minute') - clock_timestamp()
        )))::integer)
      ) AS row_data
    FROM public.exam_attempts a
    WHERE a.user_id = v_user_id
      AND a.attempt_status = 'IN_PROGRESS'
      AND a.started_at + (a.duration_minutes * interval '1 minute') > clock_timestamp()
    ORDER BY a.created_at DESC
  ) active_attempts;

  RETURN v_rows;
END;
$function$;

-- ACL dipertahankan sama seperti migrasi stage-2 (tidak ada grant baru).
REVOKE ALL ON FUNCTION public.get_student_active_attempts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_active_attempts() TO authenticated;

-- Muat ulang schema cache PostgREST saat transaksi commit (konvensi repo).
NOTIFY pgrst, 'reload schema';

COMMIT;
