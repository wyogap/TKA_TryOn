-- Daftar user performance test untuk halaman /admin/stresstest.
-- (lihat juga test_next_seq di bawah)
-- Mengembalikan user auth.users dengan email test-user-xxxx@jejakku.id (xxxx running number).
-- Prasyarat: migration-perf-test-users.sql (test_create_users / test_destroy_users).
-- Otorisasi: private.is_super_admin() — sama seperti modul master data.
-- Jalankan di Supabase SQL Editor.
BEGIN;
SET LOCAL lock_timeout = '10s';

CREATE OR REPLACE FUNCTION public.test_list_users(
  p_limit integer DEFAULT 100,
  p_offset integer DEFAULT 0,
  p_search text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_limit integer := LEAST(GREATEST(coalesce(p_limit, 100), 1), 500);
  v_offset integer := GREATEST(coalesce(p_offset, 0), 0);
  v_pattern text := nullif(btrim(coalesce(p_search, '')), '');
  v_like text;
  v_rows jsonb;
  v_total bigint;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat membuka daftar test user.' USING ERRCODE = '42501';
  END IF;

  v_like := CASE WHEN v_pattern IS NULL THEN NULL ELSE '%' || v_pattern || '%' END;

  SELECT count(*) INTO v_total
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
    AND (v_like IS NULL OR lower(btrim(u.email)) ILIKE v_like);

  SELECT coalesce(jsonb_agg(row_to_json(q)::jsonb), '[]'::jsonb) INTO v_rows
  FROM (
    SELECT
      u.id,
      (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@'))::int AS seq,
      lower(btrim(u.email)) AS email,
      coalesce(nullif(btrim(p.full_name), ''), '-') AS full_name,
      coalesce(nullif(btrim(p.education_level), ''), '-') AS education_level,
      coalesce(nullif(btrim(p.account_status), ''), '-') AS account_status,
      (SELECT count(*)::int FROM public.exam_attempts e WHERE e.user_id = u.id) AS attempts,
      u.created_at
    FROM auth.users u
    LEFT JOIN public.profiles p ON p.id = u.id
    WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
      AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
      AND (v_like IS NULL OR lower(btrim(u.email)) ILIKE v_like)
    ORDER BY seq
    LIMIT v_limit OFFSET v_offset
  ) q;

  RETURN jsonb_build_object('rows', v_rows, 'total', v_total, 'limit', v_limit, 'offset', v_offset);
END;
$$;

REVOKE ALL ON FUNCTION public.test_list_users(integer, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.test_list_users(integer, integer, text) TO authenticated;

-- Running number berikutnya (max seq + 1) untuk pembuatan user via Admin API.
CREATE OR REPLACE FUNCTION public.test_next_seq()
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
  SELECT coalesce(max((substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@'))::int), 0) + 1
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL;
$$;

REVOKE ALL ON FUNCTION public.test_next_seq() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.test_next_seq() TO authenticated;

-- Samakan kolom profil SEMUA test user (dibuat via SQL lama maupun Admin API):
-- STUDENT, subscribed, profile_completed, jenjang dari metadata.
CREATE OR REPLACE FUNCTION public.test_sync_profiles()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_rows integer := 0;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat menjalankan fungsi performance test.' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.profiles (
    id, full_name, account_type, is_managed, is_subscribed,
    education_level, education_level_locked_at, profile_completed, updated_at
  )
  SELECT
    u.id,
    coalesce(nullif(btrim(u.raw_user_meta_data ->> 'full_name'), ''), 'Test User'),
    'STUDENT',
    false,
    true,
    'sd',
    now(),
    true,
    now()
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
  ON CONFLICT (id) DO UPDATE
  SET full_name = EXCLUDED.full_name,
      account_type = 'STUDENT',
      is_managed = false,
      is_subscribed = true,
      education_level = EXCLUDED.education_level,
      education_level_locked_at = COALESCE(public.profiles.education_level_locked_at, now()),
      profile_completed = true,
      updated_at = now();
  GET DIAGNOSTICS v_rows = ROW_COUNT;

  RETURN jsonb_build_object('success', true, 'synced', v_rows);
END;
$$;

REVOKE ALL ON FUNCTION public.test_sync_profiles() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.test_sync_profiles() TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
