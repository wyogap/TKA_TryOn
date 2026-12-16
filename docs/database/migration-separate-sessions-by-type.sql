-- Pisahkan sesi aktif berdasarkan attempt_type (TRYOUT | ASSESSMENT | EXERCISE | ASSIGNMENT | GAMIFICATION)
-- sehingga sesi aktif pada satu tipe (mis. EXERCISE) tidak memblokir tipe lain (mis. TRYOUT).
-- Jalankan di Supabase SQL Editor.
BEGIN;

DO $$
DECLARE
  idx_name text := 'uq_exam_attempts_active_user_grade_subject';
  legacy record;
  after text;
BEGIN
  SELECT c.oid AS indexoid, c.relname AS indexname, i.indisunique, i.indisvalid,
         pg_get_indexdef(i.indexrelid) AS ddl,
         EXISTS(SELECT 1 FROM pg_constraint k WHERE k.conindid = i.indexrelid) AS constrained
    INTO legacy
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
   WHERE i.indrelid = 'public.exam_attempts'::regclass AND c.relname = idx_name;

  IF FOUND THEN
    IF NOT legacy.indisunique OR NOT legacy.indisvalid THEN
      RAISE EXCEPTION 'Bentuk indeks % tak terduga; perlu tinjauan operator.', idx_name
        USING ERRCODE = 'P0001';
    END IF;

    IF legacy.constrained THEN
      EXECUTE format('ALTER TABLE public.exam_attempts DROP CONSTRAINT %I', legacy.indexname);
    ELSE
      EXECUTE format('DROP INDEX public.%I', legacy.indexname);
    END IF;
  END IF;

  EXECUTE 'CREATE UNIQUE INDEX ' || quote_ident(idx_name) || ' ON public.exam_attempts'
    || ' USING btree (user_id, grade, subject_name, attempt_type)'
    || ' WHERE ((attempt_status = ''IN_PROGRESS''::text)'
    || ' AND (attempt_type IS DISTINCT FROM ''GAMIFICATION''::text))';

  SELECT pg_get_indexdef(i.indexrelid) INTO after
    FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
   WHERE i.indrelid = 'public.exam_attempts'::regclass AND c.relname = idx_name;

  IF after IS NULL
     OR position('attempt_type' IN lower(after)) = 0
     OR position('GAMIFICATION' IN upper(after)) = 0 THEN
    RAISE EXCEPTION 'Rebuild indeks % gagal.', idx_name USING ERRCODE = 'P0001';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION private.subject_session_conflict(p_user_id uuid, p_grade integer, p_subject text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  a public.exam_attempts%ROWTYPE;
BEGIN
  -- Sesi dipisahkan per attempt_type; tiap RPC start_* hanya me-resume tipe miliknya sendiri.
  -- Tetap kunci per pengguna & tandai TRYOUT yang sudah melewati batas waktu sebagai EXPIRED.
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:' || p_user_id::text, 0));

  FOR a IN
    SELECT * FROM public.exam_attempts
    WHERE user_id = p_user_id
      AND grade = p_grade
      AND subject_name = p_subject
      AND attempt_status = 'IN_PROGRESS'
      AND attempt_type = 'TRYOUT'
      AND started_at IS NOT NULL
      AND duration_minutes > 0
      AND started_at + duration_minutes * interval '1 minute' <= clock_timestamp()
    ORDER BY started_at DESC, id
    FOR UPDATE
  LOOP
    UPDATE public.exam_attempts SET attempt_status = 'EXPIRED' WHERE id = a.id;
  END LOOP;

  RETURN NULL;
END $$;

REVOKE ALL ON FUNCTION private.subject_session_conflict(uuid, integer, text) FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
