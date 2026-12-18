-- Apply after migration-student-history-app.sql.
-- Restricts get_student_history to completed/expired exam_attempts (SUBMITTED, EXPIRED)
-- and includes attempt_status in the returned payload; CREATE OR REPLACE preserves OID, owner and ACL.
BEGIN;
DO $$
BEGIN
  IF to_regprocedure('public.get_student_history(integer,text)') IS NULL THEN
    RAISE EXCEPTION 'Expected get_student_history(integer,text); apply previous student history migrations first';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'exam_attempts' AND column_name = 'gamification_app') THEN
    RAISE EXCEPTION 'Apply gamification foundation first';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.get_student_history("p_limit" integer DEFAULT 10, "p_type" text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_types text[];
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF "p_limit" IS NULL OR "p_limit" < 0 THEN
    RAISE EXCEPTION 'p_limit harus berupa bilangan bulat non-negatif.' USING ERRCODE = '22023';
  END IF;

  SELECT array_agg(upper(token)) INTO v_types
  FROM (
    SELECT regexp_replace(value, '^[[:space:]]+|[[:space:]]+$', '', 'g') AS token
    FROM unnest(string_to_array("p_type", ',')) AS parts(value)
  ) AS tokens
  WHERE token <> '';

  RETURN (
    SELECT COALESCE(jsonb_agg(to_jsonb(h) ORDER BY h.started_at DESC, h.attempt_id DESC), '[]'::jsonb)
    FROM (
      SELECT a.id AS attempt_id, a.started_at, a.attempt_type, a.attempt_status, a.subject_name, a.score, a.gamification_app AS app
      FROM public.exam_attempts AS a
      WHERE a.user_id = v_user_id
        AND a.attempt_status IN ('SUBMITTED', 'EXPIRED')
        AND (v_types IS NULL OR upper(a.attempt_type::text) = ANY(v_types))
      ORDER BY a.started_at DESC, a.id DESC
      LIMIT NULLIF("p_limit", 0)
    ) AS h
  );
END;
$function$;

NOTIFY pgrst, 'reload schema';
COMMIT;
