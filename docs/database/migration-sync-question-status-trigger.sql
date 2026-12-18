BEGIN;

CREATE OR REPLACE FUNCTION private.trg_sync_question_status_from_latest_version()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_latest_status text;
BEGIN
  SELECT qv.version_status
    INTO v_latest_status
  FROM public.question_versions qv
  WHERE qv.question_id = NEW.question_id
  ORDER BY qv.version_number DESC
  LIMIT 1;

  IF v_latest_status IS NOT NULL THEN
    UPDATE public.questions q
    SET question_status = v_latest_status
    WHERE q.id = NEW.question_id
      AND q.question_status IS DISTINCT FROM v_latest_status
      AND q.question_status IS DISTINCT FROM 'ARCHIVED';
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.trg_sync_question_status_from_latest_version() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS question_versions_sync_question_status ON public.question_versions;
CREATE TRIGGER question_versions_sync_question_status
AFTER INSERT OR UPDATE OF version_status, version_number ON public.question_versions
FOR EACH ROW
EXECUTE FUNCTION private.trg_sync_question_status_from_latest_version();

NOTIFY pgrst, 'reload schema';

COMMIT;
