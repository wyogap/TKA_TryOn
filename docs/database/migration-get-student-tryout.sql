BEGIN;

CREATE OR REPLACE FUNCTION public.get_student_tryouts(p_page integer DEFAULT 1)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_result jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_page IS NULL OR p_page < 1 THEN
    RAISE EXCEPTION 'Halaman tidak valid.' USING ERRCODE = '22023';
  END IF;

  WITH filtered AS (
    SELECT s.tryout_id AS id,
      COALESCE((
        SELECT string_agg(subjects.subject_name, ', ' ORDER BY subjects.position)
        FROM (
          SELECT d.name AS subject_name, min(codes.position) AS position
          FROM unnest(ARRAY[s.tka_code, s.tka_code1, s.tka_code2, s.tka_code3, s.tka_code4])
            WITH ORDINALITY AS codes(code, position)
          JOIN public.tka_configurations c ON c.tka_code = codes.code
          JOIN public.subjects d ON d.subject_code = c.subject_code
          GROUP BY d.name
        ) subjects
      ), '-') AS subject_name,
      s.start_at AT TIME ZONE 'Asia/Jakarta' AS event_at
    FROM public.tryouts s
    WHERE s.status = 'ACTIVE'
      AND s.deadline_at > (now() AT TIME ZONE 'Asia/Jakarta')
      AND EXISTS (
        SELECT 1 FROM public.tryout_participants u
        WHERE u.tryout_id = s.tryout_id AND u.user_id = v_user_id
      )
  ), paged AS (
    SELECT * FROM filtered ORDER BY event_at, id
    LIMIT 5 OFFSET ((p_page::bigint - 1) * 5)
  )
  SELECT jsonb_build_object(
    'total', (SELECT count(*) FROM filtered),
    'rows', COALESCE((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.event_at, p.id) FROM paged p), '[]'::jsonb)
  ) INTO v_result;

  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_student_tryouts(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_student_tryouts(integer) TO authenticated;

DROP FUNCTION IF EXISTS public.get_mstudent_actions(text, integer);

NOTIFY pgrst, 'reload schema';

COMMIT;
