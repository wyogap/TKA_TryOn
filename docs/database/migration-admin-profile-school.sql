-- Apply manually after migration-admin-master-data.sql. No RLS/ACL changes.
-- Guards the existing admin_master_save path, including partial updates.
BEGIN;

CREATE OR REPLACE FUNCTION private.validate_admin_profile_school()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  -- Preserve existing non-admin workflows and authorization.
  IF NOT coalesce(private.is_super_admin(), false) THEN
    RETURN NEW;
  END IF;
  -- Legacy inconsistencies do not prevent unrelated profile edits.
  IF TG_OP = 'UPDATE' THEN
    IF NEW.school_id IS NOT DISTINCT FROM OLD.school_id
       AND NEW.education_level IS NOT DISTINCT FROM OLD.education_level THEN
      RETURN NEW;
    END IF;
  END IF;
  -- Null remains an optional, unlinked school.
  IF NEW.school_id IS NULL THEN RETURN NEW; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.schools s
    JOIN public.school_types st ON st.id = s.school_type_id
    WHERE s.id = NEW.school_id
      AND nullif(lower(btrim(NEW.education_level)), '') IS NOT NULL
      AND lower(btrim(st.education_level_id)) = lower(btrim(NEW.education_level))
  ) THEN
    RAISE EXCEPTION 'Sekolah tidak tersedia atau tidak sesuai jenjang pendidikan.' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.validate_admin_profile_school() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS validate_admin_profile_school ON public.profiles;
CREATE TRIGGER validate_admin_profile_school
BEFORE INSERT OR UPDATE OF school_id, education_level ON public.profiles
FOR EACH ROW EXECUTE FUNCTION private.validate_admin_profile_school();
NOTIFY pgrst, 'reload schema';
COMMIT;
