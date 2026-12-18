-- Terapkan terakhir setelah seluruh migrasi historis A02 dan unrestricted-learning.
-- Cadangkan definisi, owner, dan ACL sebelum apply; lihat DISABLE_A02.md.
BEGIN;

CREATE OR REPLACE FUNCTION public.a02_start(p_blueprint_id uuid,p_adaptive boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

CREATE OR REPLACE FUNCTION public.a02_evaluation(p_school_id uuid,p_grade integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

CREATE OR REPLACE FUNCTION public.a02_subscription_context() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'A02_FEATURE_DISABLED' USING ERRCODE='0A000';
END $$;

-- No-op sengaja mempertahankan pemanggil internal sekolah; bukan blokir sekolah.
CREATE OR REPLACE FUNCTION private.a02_entitle(p_attempt_id uuid,p_mode text,p_school_id uuid DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  RETURN;
END $$;

REVOKE EXECUTE ON FUNCTION public.a02_start(uuid,boolean),
  public.a02_evaluation(uuid,integer), public.a02_subscription_context(),
  private.a02_entitle(uuid,text,uuid) FROM PUBLIC,anon,authenticated;

NOTIFY pgrst,'reload schema';
COMMIT;
