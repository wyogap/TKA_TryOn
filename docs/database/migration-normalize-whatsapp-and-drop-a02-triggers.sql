BEGIN;

-- 1. Buat function baru private.normalize_whatsapp(text)
CREATE OR REPLACE FUNCTION private.normalize_whatsapp(p_raw text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog
AS $$
DECLARE
  v_trimmed text;
  v_digits text;
BEGIN
  IF p_raw IS NULL THEN
    RETURN NULL;
  END IF;
  v_trimmed := btrim(p_raw);
  IF v_trimmed = '' THEN
    RETURN NULL;
  END IF;
  IF left(v_trimmed, 1) = '+' THEN
    RETURN v_trimmed;
  END IF;
  v_digits := regexp_replace(v_trimmed, '[^0-9]', '', 'g');
  v_digits := regexp_replace(v_digits, '^0+', '');
  IF v_digits = '' THEN
    RETURN NULL;
  END IF;
  RETURN '+62' || v_digits;
END;
$$;
REVOKE ALL ON FUNCTION private.normalize_whatsapp(text) FROM PUBLIC, anon, authenticated;

-- 2. Perbarui private.handle_new_user() agar memanggil private.normalize_whatsapp()
CREATE OR REPLACE FUNCTION private.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  lvl text;
  wa text;
BEGIN
  wa := private.normalize_whatsapp(NEW.raw_user_meta_data->>'whatsapp_number');
  IF NEW.raw_user_meta_data->>'registration_method' IN ('independent', 'school')
     AND NEW.raw_user_meta_data->>'education_level' IN ('sd', 'smp', 'sma') THEN
    lvl := NEW.raw_user_meta_data->>'education_level';
  END IF;
  INSERT INTO public.profiles (id, full_name, education_level, education_level_locked_at, whatsapp_number, created_by)
  VALUES (
    NEW.id,
    coalesce(NEW.raw_user_meta_data->>'full_name', ''),
    lvl,
    CASE WHEN lvl IS NOT NULL THEN now() END,
    wa,
    NEW.id
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;

-- 3. Drop trigger a02_freeze pada seluruh tabel di schema public
DO $$
DECLARE
  t record;
BEGIN
  FOR t IN
    SELECT tablename
    FROM pg_tables
    WHERE schemaname = 'public'
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS a02_freeze ON public.%I;', t.tablename);
  END LOOP;
END;
$$;

-- 4. Drop trigger a02_freeze_shared pada public.questions dan public.question_stimuli
DROP TRIGGER IF EXISTS a02_freeze_shared ON public.questions;
DROP TRIGGER IF EXISTS a02_freeze_shared ON public.question_stimuli;

NOTIFY pgrst, 'reload schema';

COMMIT;
