-- Apply this migration to update the classifier without recreating competency tables.
-- Existing stored competency labels are not recalculated by this migration.
BEGIN;

CREATE OR REPLACE FUNCTION public.get_competency_level(p_score numeric)
RETURNS text
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = pg_catalog
AS $$
  SELECT CASE
    WHEN p_score >= 80 THEN 'KUAT'
    WHEN p_score >= 60 THEN 'CUKUP'
    WHEN p_score >= 0 THEN 'KURANG'
    ELSE 'NA'
  END;
$$;

NOTIFY pgrst, 'reload schema';
COMMIT;
