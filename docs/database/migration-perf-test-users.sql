-- RPC helper untuk performance test (hanya dapat dipanggil oleh SUPER ADMIN).
-- Jalankan secara manual melalui Supabase SQL Editor.

BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

-- Indeks opsional untuk scan akun test (predicate LIKE prefix di fungsi ini).
-- auth.users dimiliki supabase_auth_admin; bila peran Anda bukan pemilik/anggota,
-- CREATE INDEX gagal 42501 — itu TIDAK fatal: fungsi tetap benar, hanya lebih
-- lambat (seq scan). Solusi: jalankan baris CREATE INDEX di bawah sebagai
-- supabase_auth_admin, atau abaikan (skala 10k baris tetap cepat).
DO $$
BEGIN
  EXECUTE 'CREATE INDEX IF NOT EXISTS test_users_email_prefix_idx
             ON auth.users ((lower(btrim(email)) COLLATE "C") text_pattern_ops)';
  RAISE NOTICE 'Indeks test_users_email_prefix_idx siap.';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'Lewati indeks auth.users: peran berjalan bukan pemilik tabel (42501). Fungsi tetap berfungsi normal.';
END;
$$;

CREATE OR REPLACE FUNCTION public.test_create_users(p_total_users integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions
SET statement_timeout = '10min'
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_pw_hash text;
  v_created integer := 0;
  v_skipped integer := 0;
  v_new_ids uuid[];
  v_start integer;
  v_end integer;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat menjalankan fungsi performance test.' USING ERRCODE = '42501';
  END IF;
  IF p_total_users IS NULL OR p_total_users < 1 OR p_total_users > 10000 THEN
    RAISE EXCEPTION 'p_total_users harus antara 1 dan 10000.' USING ERRCODE = '22023';
  END IF;

  -- Cegah dua pemanggilan bersamaan saling menyisipkan email yang sama.
  PERFORM pg_advisory_xact_lock(hashtext('perf-test-create-users'), 0);

  -- Lanjutkan dari running number tertinggi yang sudah ada (test-user-xxxx@jejakku.id),
  -- bukan mulai ulang dari 1.
  SELECT coalesce(max((substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@'))::int), 0) + 1
    INTO v_start
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL;

  IF v_start > 10000 THEN
    RAISE EXCEPTION 'Kuota 10000 test user sudah tercapai (seq terakhir 10000).' USING ERRCODE = '22023';
  END IF;
  v_end := least(v_start + p_total_users - 1, 10000);

  -- Hitung bcrypt hash sekali agar pembuatan ribuan user cepat.
  -- Cost 10 eksplisit: GoTrue/Supabase Auth menolak hash bcrypt ber-cost rendah
  -- (gen_salt('bf') default = cost 6 -> login "Invalid login credentials").
  v_pw_hash := crypt('2wsxZAQ!', gen_salt('bf', 10));

  -- lpad() PostgreSQL MEMOTONG string yang lebih panjang dari width:
  -- lpad('10000',4,'0') = '1000' sehingga bentrok dengan gs=1000
  -- (duplicate "users_email_partial_key"). Untuk gs > 9999 pakai angka apa adanya.
  WITH desired AS (
    SELECT
      gen_random_uuid() AS id,
      s.seq,
      'test-user-' || s.seq || '@jejakku.id' AS email,
      'Test User ' || s.seq AS full_name,
      'sd' AS edu_level
    FROM (
      SELECT
        gs,
        CASE WHEN gs <= 9999 THEN lpad(gs::text, 4, '0') ELSE gs::text END AS seq
      FROM generate_series(v_start, v_end) AS gs
    ) s
  ),
  to_insert AS (
    SELECT d.*
    FROM desired d
    WHERE NOT EXISTS (
      SELECT 1 FROM auth.users u WHERE lower(u.email) = lower(d.email)
    )
  ),
  inserted_auth AS (
    INSERT INTO auth.users (
      id, aud, role, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
      confirmation_token, recovery_token, is_sso_user
    )
    -- Token harus NULL, bukan '' (GoTrue memperlakukan string kosong sebagai token valid).
    SELECT
      t.id,
      'authenticated',
      'authenticated',
      t.email,
      v_pw_hash,
      now(),
      jsonb_build_object('provider', 'email', 'providers', ARRAY['email']),
      jsonb_build_object('full_name', t.full_name, 'registration_method', 'independent'),
      now(),
      now(),
      NULL,
      NULL,
      false
    FROM to_insert t
    RETURNING id
  ),
  upserted_profiles AS (
    INSERT INTO public.profiles (
      id, full_name, account_type, is_managed, is_subscribed,
      education_level, education_level_locked_at, profile_completed, updated_at
    )
    SELECT
      t.id,
      t.full_name,
      'STUDENT',
      false,
      true,
      t.edu_level,
      now(),
      true,
      now()
    FROM to_insert t
    ON CONFLICT (id) DO UPDATE
    SET full_name = EXCLUDED.full_name,
        account_type = 'STUDENT',
        is_managed = false,
        is_subscribed = true,
        education_level = EXCLUDED.education_level,
        education_level_locked_at = COALESCE(public.profiles.education_level_locked_at, now()),
        profile_completed = true,
        updated_at = now()
    RETURNING id
  )
  SELECT array_agg(id) INTO v_new_ids FROM upserted_profiles;

  -- Standarkan password SEMUA test user ke hash bcrypt cost-10 terbaru,
  -- termasuk akun buatan versi lama (hash cost-6 pernah ditolak GoTrue).
  UPDATE auth.users u
  SET encrypted_password = v_pw_hash, updated_at = now()
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
    AND u.encrypted_password IS DISTINCT FROM v_pw_hash;

  -- GoTrue modern menyimpan email kanonis di auth.emails; tanpa baris ini,
  -- lookup login "email not found" -> "Invalid login credentials" (terlihat seperti
  -- salah password). Backfill untuk SEMUA test user, termasuk buatan versi lama.
  IF to_regclass('auth.emails') IS NOT NULL AND EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'auth' AND table_name = 'emails' AND column_name = 'user_id'
  ) THEN
    INSERT INTO auth.emails (id, email, user_id, email_confirmed_at, created_at, updated_at)
    SELECT
      gen_random_uuid(),
      lower(btrim(u.email)),
      u.id,
      coalesce(u.email_confirmed_at, now()),
      now(),
      now()
    FROM auth.users u
    WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
      AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM auth.emails e WHERE lower(e.email) = lower(btrim(u.email))
      );
  END IF;

  -- Pastikan auth.identities ada untuk SEMUA test user (termasuk yang dibuat versi
  -- lama tanpa identity); ON CONFLICT menjaga agar tidak duplikat.
  IF to_regclass('auth.identities') IS NOT NULL AND EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'auth' AND table_name = 'identities' AND column_name = 'provider_id'
  ) THEN
    INSERT INTO auth.identities (
      id, provider_id, user_id, identity_data, provider,
      last_sign_in_at, created_at, updated_at
    )
    SELECT
      gen_random_uuid(),
      u.id::text,
      u.id,
      jsonb_build_object('sub', u.id::text, 'email', u.email, 'email_verified', true),
      'email',
      NULL,
      now(),
      now()
    FROM auth.users u
    WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
      AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM auth.identities i WHERE i.user_id = u.id AND i.provider = 'email'
      );
  END IF;

  v_created := COALESCE(array_length(v_new_ids, 1), 0);
  v_skipped := p_total_users - v_created;

  RETURN jsonb_build_object(
    'success', true,
    'requested', p_total_users,
    'created', v_created,
    'skipped', v_skipped,
    'from_seq', v_start,
    'to_seq', v_end
  );
END;
$$;

-- Hapus per batch (default 1.000 user/panggilan) agar tiap statement cepat dan
-- tidak menabrak statement_timeout. Panggil berulang sampai remaining = 0.
CREATE OR REPLACE FUNCTION public.test_destroy_users(p_limit integer DEFAULT 1000)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
SET statement_timeout = '10min'
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_user_ids uuid[];
  v_attempt_ids uuid[];
  v_pet_ids uuid[];
  v_deleted_users integer := 0;
  v_deleted_attempts integer := 0;
  v_rows integer := 0;
  v_remaining bigint := 0;
  v_limit integer := LEAST(GREATEST(coalesce(p_limit, 1000), 1), 5000);
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat menjalankan fungsi performance test.' USING ERRCODE = '42501';
  END IF;

  -- Cegah dua pemanggilan bersamaan.
  PERFORM pg_advisory_xact_lock(hashtext('perf-test-destroy-users'), 0);

  -- Sisa dihitung sekali di awal (index-assisted); setelah hapus dihitung
  -- aritmetis sehingga hemat satu scan penuh auth.users per panggilan.
  SELECT count(*) INTO v_remaining
  FROM auth.users u
  WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
    AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL;

  -- Ambil hanya p_limit user terkecil per batch (urut running number).
  SELECT array_agg(s.id)
  INTO v_user_ids
  FROM (
    SELECT u.id
    FROM auth.users u
    WHERE lower(btrim(u.email)) COLLATE "C" LIKE 'test-user-%@jejakku.id'
      AND (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@')) IS NOT NULL
    ORDER BY (substring(lower(btrim(u.email)) from '^test-user-([0-9]+)@'))::int
    LIMIT v_limit
  ) s;

  IF v_user_ids IS NULL OR array_length(v_user_ids, 1) IS NULL THEN
    RETURN jsonb_build_object(
      'success', true,
      'deleted_users', 0,
      'deleted_attempts', 0,
      'remaining', v_remaining
    );
  END IF;

  SELECT COALESCE(array_agg(ea.id), ARRAY[]::uuid[])
  INTO v_attempt_ids
  FROM public.exam_attempts ea
  WHERE ea.user_id = ANY(v_user_ids);

  SELECT COALESCE(array_agg(vp.id), ARRAY[]::uuid[])
  INTO v_pet_ids
  FROM public.virtual_pets vp
  WHERE vp.user_id = ANY(v_user_ids);

  -- 1. Hapus data gamifikasi (private sessions & public tables) sebelum exam_attempts.
  --    Hindari "OR ANY()" pada dua kolom berbeda: pecah dua DELETE agar tetap indeks-friendly.
  IF to_regclass('private.bossfight_sessions') IS NOT NULL THEN
    DELETE FROM private.bossfight_sessions WHERE user_id = ANY(v_user_ids);
    DELETE FROM private.bossfight_sessions WHERE attempt_id = ANY(v_attempt_ids);
  END IF;
  IF to_regclass('private.mapadventure_sessions') IS NOT NULL THEN
    DELETE FROM private.mapadventure_sessions WHERE user_id = ANY(v_user_ids);
    DELETE FROM private.mapadventure_sessions WHERE attempt_id = ANY(v_attempt_ids);
  END IF;
  IF to_regclass('private.mapadventure_reads') IS NOT NULL THEN
    DELETE FROM private.mapadventure_reads
    WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('private.virtualpet_sessions') IS NOT NULL THEN
    DELETE FROM private.virtualpet_sessions WHERE user_id = ANY(v_user_ids);
    DELETE FROM private.virtualpet_sessions WHERE attempt_id = ANY(v_attempt_ids);
  END IF;
  IF to_regclass('private.virtualpet_decay') IS NOT NULL AND array_length(v_pet_ids, 1) > 0 THEN
    DELETE FROM private.virtualpet_decay
    WHERE pet_id = ANY(v_pet_ids);
  END IF;
  IF to_regclass('public.virtual_pet_items') IS NOT NULL AND array_length(v_pet_ids, 1) > 0 THEN
    DELETE FROM public.virtual_pet_items
    WHERE virtual_pet_id = ANY(v_pet_ids);
  END IF;
  IF to_regclass('public.virtual_pets') IS NOT NULL THEN
    DELETE FROM public.virtual_pets WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_topics') IS NOT NULL THEN
    DELETE FROM public.map_adventure_topics WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_themes') IS NOT NULL THEN
    DELETE FROM public.map_adventure_themes WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_status') IS NOT NULL THEN
    DELETE FROM public.map_adventure_status WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_tools') IS NOT NULL THEN
    DELETE FROM public.map_adventure_tools WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.map_adventure_logs') IS NOT NULL THEN
    DELETE FROM public.map_adventure_logs WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.user_wallet') IS NOT NULL THEN
    DELETE FROM public.user_wallet WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.gamification_log') IS NOT NULL THEN
    DELETE FROM public.gamification_log WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.gamification_league_members') IS NOT NULL THEN
    DELETE FROM public.gamification_league_members WHERE user_id = ANY(v_user_ids);
  END IF;

  -- 2. Hapus exam_attempts beserta turunannya
  IF array_length(v_attempt_ids, 1) > 0 THEN
    IF to_regclass('public.exam_attempt_answers') IS NOT NULL THEN
      DELETE FROM public.exam_attempt_answers WHERE attempt_id = ANY(v_attempt_ids);
    END IF;
    IF to_regclass('public.exam_attempt_questions') IS NOT NULL THEN
      DELETE FROM public.exam_attempt_questions WHERE attempt_id = ANY(v_attempt_ids);
    END IF;
    IF to_regclass('public.exam_attempt_subjects') IS NOT NULL THEN
      DELETE FROM public.exam_attempt_subjects WHERE attempt_id = ANY(v_attempt_ids);
    END IF;
  END IF;
  DELETE FROM public.exam_attempts WHERE id = ANY(v_attempt_ids);
  GET DIAGNOSTICS v_deleted_attempts = ROW_COUNT;
  DELETE FROM public.exam_attempts WHERE user_id = ANY(v_user_ids);
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  v_deleted_attempts := v_deleted_attempts + v_rows;

  -- 3. Hapus user_settings & competency
  IF to_regclass('public.user_settings') IS NOT NULL THEN
    DELETE FROM public.user_settings WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.student_competency') IS NOT NULL THEN
    DELETE FROM public.student_competency WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('public.user_competency') IS NOT NULL THEN
    DELETE FROM public.user_competency WHERE user_id = ANY(v_user_ids);
  END IF;

  -- 4. Hapus profil & akun auth.users (identities/emails dibersihkan eksplisit
  --    agar aman meski cascade FK tidak tersedia di beberapa versi GoTrue)
  IF to_regclass('auth.identities') IS NOT NULL THEN
    DELETE FROM auth.identities WHERE user_id = ANY(v_user_ids);
  END IF;
  IF to_regclass('auth.emails') IS NOT NULL AND EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'auth' AND table_name = 'emails' AND column_name = 'user_id'
  ) THEN
    DELETE FROM auth.emails WHERE user_id = ANY(v_user_ids);
  END IF;
  DELETE FROM public.profiles WHERE id = ANY(v_user_ids);
  DELETE FROM auth.users WHERE id = ANY(v_user_ids);
  GET DIAGNOSTICS v_deleted_users = ROW_COUNT;

  v_remaining := greatest(0, v_remaining - v_deleted_users);

  RETURN jsonb_build_object(
    'success', true,
    'deleted_users', v_deleted_users,
    'deleted_attempts', v_deleted_attempts,
    'remaining', v_remaining
  );
END;
$$;

REVOKE ALL ON FUNCTION public.test_create_users(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.test_create_users(integer) TO authenticated;
DROP FUNCTION IF EXISTS public.test_destroy_users();
REVOKE ALL ON FUNCTION public.test_destroy_users(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.test_destroy_users(integer) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
