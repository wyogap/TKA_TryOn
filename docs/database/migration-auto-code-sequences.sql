-- Sequence dan trigger auto-generate kode saat INSERT (jika kolom kode kosong/NULL).
BEGIN;

-- 1. QUESTIONS: SOAL-<6 digit>
CREATE SEQUENCE IF NOT EXISTS public.seq_questions START WITH 10001 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE OR REPLACE FUNCTION private.trg_questions_auto_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  IF NEW.question_code IS NULL OR btrim(NEW.question_code) = '' THEN
    NEW.question_code := 'SOAL-' || lpad(nextval('public.seq_questions')::text, 6, '0');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS questions_auto_code ON public.questions;
CREATE TRIGGER questions_auto_code
BEFORE INSERT ON public.questions
FOR EACH ROW EXECUTE FUNCTION private.trg_questions_auto_code();

-- 2. QUESTION_STIMULI: STIM-<6 digit>
CREATE SEQUENCE IF NOT EXISTS public.seq_question_stimuli START WITH 10001 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE OR REPLACE FUNCTION private.trg_question_stimuli_auto_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  IF NEW.stimulus_code IS NULL OR btrim(NEW.stimulus_code) = '' THEN
    NEW.stimulus_code := 'STIM-' || lpad(nextval('public.seq_question_stimuli')::text, 6, '0');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS question_stimuli_auto_code ON public.question_stimuli;
CREATE TRIGGER question_stimuli_auto_code
BEFORE INSERT ON public.question_stimuli
FOR EACH ROW EXECUTE FUNCTION private.trg_question_stimuli_auto_code();

-- 3. TKA_CONFIGURATIONS: TKA-<4 digit>
CREATE SEQUENCE IF NOT EXISTS public.seq_tka_configurations START WITH 1001 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE OR REPLACE FUNCTION private.trg_tka_configurations_auto_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  IF NEW.tka_code IS NULL OR btrim(NEW.tka_code) = '' THEN
    NEW.tka_code := 'TKA-' || lpad(nextval('public.seq_tka_configurations')::text, 4, '0');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tka_configurations_auto_code ON public.tka_configurations;
CREATE TRIGGER tka_configurations_auto_code
BEFORE INSERT ON public.tka_configurations
FOR EACH ROW EXECUTE FUNCTION private.trg_tka_configurations_auto_code();

-- 4. TRYOUTS: TRYOUT-<4 digit>
CREATE SEQUENCE IF NOT EXISTS public.seq_tryouts START WITH 1001 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE OR REPLACE FUNCTION private.trg_tryouts_auto_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  IF NEW.tryout_code IS NULL OR btrim(NEW.tryout_code) = '' THEN
    NEW.tryout_code := 'TRYOUT-' || lpad(nextval('public.seq_tryouts')::text, 4, '0');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tryouts_auto_code ON public.tryouts;
CREATE TRIGGER tryouts_auto_code
BEFORE INSERT ON public.tryouts
FOR EACH ROW EXECUTE FUNCTION private.trg_tryouts_auto_code();

REVOKE ALL ON FUNCTION
  private.trg_questions_auto_code(),
  private.trg_question_stimuli_auto_code(),
  private.trg_tka_configurations_auto_code(),
  private.trg_tryouts_auto_code()
FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
