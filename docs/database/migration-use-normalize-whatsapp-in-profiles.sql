BEGIN;

CREATE OR REPLACE FUNCTION public.create_school_student(
  p_nisn text,
  p_email text,
  p_full_name text,
  p_wa_number text DEFAULT NULL,
  p_password text DEFAULT NULL,
  p_school_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
  v_level text;
  v_nisn text := btrim(coalesce(p_nisn, ''));
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_name text := btrim(coalesce(p_full_name, ''));
  v_wa text := private.normalize_whatsapp(p_wa_number);
  v_id uuid := gen_random_uuid();
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat menambah siswa.' USING ERRCODE = '42501';
  END IF;

  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;
  IF v_target IS NULL OR NOT EXISTS (SELECT 1 FROM public.schools s WHERE s.id = v_target) THEN
    RAISE EXCEPTION 'Sekolah tujuan tidak valid.' USING ERRCODE = '42501';
  END IF;

  SELECT lower(btrim(coalesce(el.education_level_id, ''))) INTO v_level
  FROM public.schools s
  LEFT JOIN public.school_types el ON el.id = s.school_type_id
  WHERE s.id = v_target;

  -- Validasi field wajib dan format.
  IF v_nisn = '' OR v_nisn !~ '^[0-9]{10}$' THEN
    RAISE EXCEPTION 'NISN wajib diisi dan tepat 10 digit angka.' USING ERRCODE = '22023';
  END IF;
  IF v_email = '' OR char_length(v_email) > 50
     OR v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Email wajib diisi dengan format yang valid.' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_name) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Nama lengkap wajib diisi, 2-160 karakter.' USING ERRCODE = '22023';
  END IF;
  IF p_password IS NULL OR char_length(p_password) < 8 THEN
    RAISE EXCEPTION 'Password minimal 8 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_wa IS NOT NULL THEN
    IF v_wa !~ '^\+[1-9][0-9]{6,15}$' OR char_length(v_wa) > 20 THEN
      RAISE EXCEPTION 'Nomor WhatsApp tidak valid. Contoh: 081234567890 atau +6281234567890.' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF EXISTS (SELECT 1 FROM auth.users u WHERE lower(u.email) = v_email) THEN
    RAISE EXCEPTION 'Email sudah digunakan.' USING ERRCODE = '23505';
  END IF;
  IF EXISTS (SELECT 1 FROM public.profiles p WHERE p.nisn = v_nisn) THEN
    RAISE EXCEPTION 'NISN sudah digunakan akun lain.' USING ERRCODE = '23505';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, is_sso_user
  )
  VALUES (
    v_id, 'authenticated', 'authenticated', v_email,
    crypt(p_password, gen_salt('bf')), now(),
    jsonb_build_object('provider', 'email', 'providers', ARRAY['email']),
    jsonb_build_object('full_name', v_name, 'registration_method', 'school'),
    now(), now(), '', '', false
  );

  -- Trigger handle_new_user mungkin sudah membuat baris profil; pastikan nilainya.
  -- Email tidak disimpan di profiles; cukup email login pada auth.users.
  INSERT INTO public.profiles (
    id, full_name, nisn, wa_number, account_type, is_managed,
    school_id, education_level, education_level_locked_at, profile_completed, updated_at
  )
  VALUES (
    v_id, v_name, v_nisn, v_wa, 'STUDENT', true,
    v_target, NULLIF(v_level, ''), CASE WHEN NULLIF(v_level, '') IS NULL THEN NULL ELSE now() END,
    false, now()
  )
  ON CONFLICT (id) DO UPDATE
  SET full_name = EXCLUDED.full_name,
      nisn = EXCLUDED.nisn,
      wa_number = EXCLUDED.wa_number,
      account_type = 'STUDENT',
      is_managed = true,
      school_id = EXCLUDED.school_id,
      education_level = COALESCE(public.profiles.education_level, EXCLUDED.education_level),
      updated_at = now();

  RETURN jsonb_build_object(
    'user_id', v_id,
    'nisn', v_nisn,
    'full_name', v_name,
    'email', v_email,
    'wa_number', v_wa,
    'school_id', v_target,
    'education_level', NULLIF(v_level, '')
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.update_school_student(
  p_user_id uuid,
  p_full_name text,
  p_wa_number text DEFAULT NULL,
  p_school_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_role text;
  v_own_school uuid;
  v_target uuid;
  v_name text := btrim(coalesce(p_full_name, ''));
  v_wa text := private.normalize_whatsapp(p_wa_number);
  v_email text;
  v_student public.profiles%ROWTYPE;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Siswa wajib dipilih.' USING ERRCODE = '22023';
  END IF;

  SELECT upper(btrim(coalesce(p.account_type, ''))), p.school_id
    INTO v_role, v_own_school
  FROM public.profiles p
  WHERE p.id = v_actor;

  IF v_role IS DISTINCT FROM 'SCHOOL' AND v_role IS DISTINCT FROM 'ADMIN' THEN
    RAISE EXCEPTION 'Hanya akun sekolah atau admin yang dapat mengubah data siswa.' USING ERRCODE = '42501';
  END IF;

  v_target := CASE WHEN v_role = 'ADMIN' THEN COALESCE(p_school_id, v_own_school) ELSE v_own_school END;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'Sekolah tujuan tidak valid.' USING ERRCODE = '42501';
  END IF;

  IF char_length(v_name) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Nama lengkap wajib diisi, 2-160 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_wa IS NOT NULL THEN
    IF v_wa !~ '^\+[1-9][0-9]{6,15}$' OR char_length(v_wa) > 20 THEN
      RAISE EXCEPTION 'Nomor WhatsApp tidak valid. Contoh: 081234567890 atau +6281234567890.' USING ERRCODE = '22023';
    END IF;
  END IF;

  SELECT * INTO v_student
  FROM public.profiles
  WHERE id = p_user_id
    AND school_id = v_target
    AND upper(btrim(coalesce(account_type, ''))) = 'STUDENT'
    AND is_managed IS TRUE
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Siswa tidak ditemukan pada sekolah ini.' USING ERRCODE = '42501';
  END IF;

  UPDATE public.profiles
  SET full_name = v_name,
      wa_number = v_wa,
      updated_at = now()
  WHERE id = p_user_id;

  SELECT * INTO v_student FROM public.profiles WHERE id = p_user_id;

  -- Email dikembalikan dari akun login, bukan dari profiles.
  SELECT nullif(btrim(coalesce(u.email, '')), '') INTO v_email
  FROM auth.users u
  WHERE u.id = p_user_id;

  RETURN jsonb_build_object(
    'user_id', v_student.id,
    'nisn', nullif(btrim(coalesce(v_student.nisn, '')), ''),
    'full_name', v_student.full_name,
    'email', v_email,
    'wa_number', v_student.wa_number,
    'education_level', lower(btrim(coalesce(v_student.education_level, '')))
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.update_student_profile(
  p_full_name text DEFAULT NULL,
  p_nickname text DEFAULT NULL,
  p_avatar_url text DEFAULT NULL,
  p_education_level text DEFAULT NULL,
  p_nisn text DEFAULT NULL,
  p_wa_number text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_full_name text := btrim(coalesce(p_full_name, ''));
  v_nickname text := nullif(btrim(coalesce(p_nickname, '')), '');
  v_avatar_url text := nullif(btrim(coalesce(p_avatar_url, '')), '');
  v_level text := lower(nullif(btrim(coalesce(p_education_level, '')), ''));
  v_nisn text := nullif(btrim(coalesce(p_nisn, '')), '');
  v_email text;
  v_wa text := private.normalize_whatsapp(p_wa_number);
  v_completed boolean;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profil akun tidak ditemukan.' USING ERRCODE = '42501';
  END IF;

  -- Hanya siswa mandiri (bukan siswa kelolaan sekolah) yang dapat membuka halaman ini.
  IF lower(btrim(coalesce(v_profile.account_type, ''))) <> 'student'
     OR COALESCE(v_profile.is_managed, false) IS TRUE THEN
    RAISE EXCEPTION 'Hanya akun siswa mandiri yang dapat memperbarui profil ini.' USING ERRCODE = '42501';
  END IF;

  IF char_length(v_full_name) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Nama lengkap harus 2-160 karakter.' USING ERRCODE = '22023';
  END IF;

  IF v_nickname IS NOT NULL AND char_length(v_nickname) > 50 THEN
    RAISE EXCEPTION 'Nama panggilan maksimal 50 karakter.' USING ERRCODE = '22023';
  END IF;

  IF v_avatar_url IS NOT NULL
     AND (char_length(v_avatar_url) > 2048
          OR (v_avatar_url !~* '^https://' AND v_avatar_url !~* '^http://')) THEN
    RAISE EXCEPTION 'URL avatar tidak valid.' USING ERRCODE = '22023';
  END IF;

  IF v_level IS NOT NULL AND v_level NOT IN ('sd', 'smp', 'sma') THEN
    RAISE EXCEPTION 'Jenjang pendidikan harus sd, smp, atau sma.' USING ERRCODE = '22023';
  END IF;

  IF v_nisn IS NOT NULL AND v_nisn !~ '^[0-9]{10}$' THEN
    RAISE EXCEPTION 'NISN harus tepat 10 digit angka.' USING ERRCODE = '22023';
  END IF;

  IF v_wa IS NOT NULL THEN
    IF v_wa !~ '^\+[1-9][0-9]{6,15}$' OR char_length(v_wa) > 20 THEN
      RAISE EXCEPTION 'Nomor WhatsApp tidak valid. Contoh: 081234567890 atau +6281234567890.' USING ERRCODE = '22023';
    END IF;
  END IF;

  UPDATE public.profiles
  SET full_name = v_full_name,
      nickname = v_nickname,
      avatar_url = v_avatar_url,
      education_level = v_level,
      nisn = v_nisn,
      wa_number = v_wa,
      updated_at = now()
  WHERE id = v_user;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user;

  -- Email diambil dari akun login; tidak lagi disimpan di profiles.
  SELECT nullif(btrim(coalesce(u.email, '')), '') INTO v_email
  FROM auth.users u
  WHERE u.id = v_user;

  -- Kelengkapan profil: nama, email login, nomor WhatsApp, dan jenjang pendidikan.
  v_completed := char_length(btrim(coalesce(v_profile.full_name, ''))) > 0
    AND v_email IS NOT NULL
    AND nullif(btrim(coalesce(v_profile.wa_number, '')), '') IS NOT NULL
    AND lower(btrim(coalesce(v_profile.education_level, ''))) IN ('sd', 'smp', 'sma');

  IF v_profile.profile_completed IS DISTINCT FROM v_completed THEN
    UPDATE public.profiles
    SET profile_completed = v_completed,
        profile_completed_at = CASE WHEN v_completed THEN now() ELSE profile_completed_at END
    WHERE id = v_user;
  END IF;

  RETURN jsonb_build_object(
    'user_id', v_user,
    'full_name', v_profile.full_name,
    'nickname', v_profile.nickname,
    'avatar_url', v_profile.avatar_url,
    'education_level', v_profile.education_level,
    'nisn', nullif(btrim(coalesce(v_profile.nisn, '')), ''),
    'email', v_email,
    'wa_number', v_profile.wa_number,
    'profile_completed', v_completed
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.update_operator_profile(
  p_full_name text DEFAULT NULL,
  p_nickname text DEFAULT NULL,
  p_avatar_url text DEFAULT NULL,
  p_wa_number text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_profile public.profiles%ROWTYPE;
  v_full_name text := btrim(coalesce(p_full_name, ''));
  v_nickname text := nullif(btrim(coalesce(p_nickname, '')), '');
  v_avatar_url text := nullif(btrim(coalesce(p_avatar_url, '')), '');
  v_email text;
  v_wa text := private.normalize_whatsapp(p_wa_number);
  v_completed boolean;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Silakan login terlebih dahulu.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profil akun tidak ditemukan.' USING ERRCODE = '42501';
  END IF;
  IF upper(btrim(coalesce(v_profile.account_type, ''))) NOT IN ('SCHOOL', 'ADMIN') THEN
    RAISE EXCEPTION 'Halaman ini hanya untuk akun sekolah atau admin.' USING ERRCODE = '42501';
  END IF;

  IF char_length(v_full_name) NOT BETWEEN 2 AND 160 THEN
    RAISE EXCEPTION 'Nama lengkap harus 2-160 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_nickname IS NOT NULL AND char_length(v_nickname) > 50 THEN
    RAISE EXCEPTION 'Nama panggilan maksimal 50 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_avatar_url IS NOT NULL
     AND (char_length(v_avatar_url) > 2048
          OR (v_avatar_url !~* '^https://' AND v_avatar_url !~* '^http://')) THEN
    RAISE EXCEPTION 'URL avatar tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF v_wa IS NOT NULL THEN
    IF v_wa !~ '^\+[1-9][0-9]{6,15}$' OR char_length(v_wa) > 20 THEN
      RAISE EXCEPTION 'Nomor WhatsApp tidak valid. Contoh: 081234567890 atau +6281234567890.' USING ERRCODE = '22023';
    END IF;
  END IF;

  -- Email tidak disimpan di profiles; perubahan email login tidak dilakukan dari sini.
  UPDATE public.profiles
  SET full_name = v_full_name,
      nickname = v_nickname,
      avatar_url = v_avatar_url,
      wa_number = v_wa,
      updated_at = now()
  WHERE id = v_user;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user;

  -- Kelengkapan: nama, email login, WhatsApp, dan jenjang (diisi saat sekolah ditautkan).
  SELECT nullif(btrim(coalesce(u.email, '')), '') INTO v_email
  FROM auth.users u
  WHERE u.id = v_user;

  v_completed := char_length(btrim(coalesce(v_profile.full_name, ''))) > 0
    AND v_email IS NOT NULL
    AND nullif(btrim(coalesce(v_profile.wa_number, '')), '') IS NOT NULL
    AND lower(btrim(coalesce(v_profile.education_level, ''))) IN ('sd', 'smp', 'sma');

  IF v_profile.profile_completed IS DISTINCT FROM v_completed THEN
    UPDATE public.profiles
    SET profile_completed = v_completed
    WHERE id = v_user;
  END IF;

  RETURN jsonb_build_object(
    'user_id', v_user,
    'full_name', v_profile.full_name,
    'nickname', v_profile.nickname,
    'avatar_url', v_profile.avatar_url,
    'email', v_email,
    'wa_number', v_profile.wa_number,
    'education_level', v_profile.education_level,
    'account_type', v_profile.account_type,
    'school_id', v_profile.school_id,
    'profile_completed', v_completed
  );
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;
