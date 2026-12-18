BEGIN;

CREATE OR REPLACE FUNCTION public.get_most_played_gamification(p_days integer DEFAULT 7)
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
  IF p_days IS NULL OR p_days < 1 THEN
    RAISE EXCEPTION 'Parameter p_days harus >= 1.' USING ERRCODE = '22023';
  END IF;

  SELECT jsonb_build_object(
    'gamification_app', t.gamification_app,
    'play_count', t.play_count,
    'last_played_at', t.last_played_at
  )
  INTO v_result
  FROM (
    SELECT
      a.gamification_app,
      count(*)::integer AS play_count,
      max(a.created_at) AS last_played_at
    FROM public.exam_attempts a
    WHERE a.user_id = v_user_id
      AND a.attempt_type = 'GAMIFICATION'
      AND a.gamification_app IS NOT NULL
      AND a.created_at >= now() - make_interval(days => p_days)
    GROUP BY a.gamification_app
    ORDER BY play_count DESC, last_played_at DESC
    LIMIT 1
  ) t;

  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_most_played_gamification(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_most_played_gamification(integer) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
