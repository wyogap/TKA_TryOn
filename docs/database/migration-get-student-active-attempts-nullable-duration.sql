-- Perbarui public.get_student_active_attempts() agar mendukung exam_attempts.duration_minutes = NULL.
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
        'remaining_seconds', CASE
          WHEN a.duration_minutes IS NULL THEN NULL
          ELSE GREATEST(0, CEIL(EXTRACT(EPOCH FROM (
            a.started_at + (a.duration_minutes * interval '1 minute') - clock_timestamp()
          )))::integer)
        END
      ) AS row_data
    FROM public.exam_attempts a
    WHERE a.user_id = v_user_id
      AND a.attempt_status = 'IN_PROGRESS'
      AND (a.duration_minutes IS NULL OR a.started_at + (a.duration_minutes * interval '1 minute') > clock_timestamp())
    ORDER BY a.created_at DESC
  ) active_attempts;

  RETURN v_rows;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_student_active_attempts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_active_attempts() TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
