BEGIN;

CREATE INDEX IF NOT EXISTS exam_attempts_user_status_submitted_idx
  ON public.exam_attempts (user_id, attempt_status, submitted_at);

CREATE OR REPLACE FUNCTION private.get_student_effective_uid(p_user_id uuid DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
STABLE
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

  SELECT lower(btrim(coalesce(t.account_type, ''))), t.school_id
    INTO v_target_type, v_target_school
  FROM public.profiles t
  WHERE t.id = v_target;

  IF v_target_type IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Hanya tersedia untuk akun siswa.' USING ERRCODE = '22023';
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
      RAISE EXCEPTION 'Tidak berwenang melihat siswa ini.' USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN v_target;
END;
$function$;
REVOKE ALL ON FUNCTION private.get_student_effective_uid(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_student_activity(
  p_user_id uuid DEFAULT NULL,
  p_days integer DEFAULT 10
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_target uuid := private.get_student_effective_uid(p_user_id);
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_days integer := GREATEST(1, COALESCE(p_days, 10));
  v_result jsonb;
BEGIN

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'date', to_char(d.day, 'YYYY-MM-DD'),
      'active', EXISTS (
        SELECT 1
        FROM public.exam_attempts a
        WHERE a.user_id = v_target
          AND a.attempt_status = 'SUBMITTED'
          AND (a.submitted_at AT TIME ZONE 'Asia/Jakarta')::date = d.day
      )
    )
    ORDER BY d.day ASC
  ), '[]'::jsonb)
  INTO v_result
  FROM generate_series(v_today - (v_days - 1), v_today, interval '1 day') AS d(day);

  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_student_activity(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_activity(uuid, integer) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
