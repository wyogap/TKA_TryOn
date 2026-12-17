-- Menambahkan kolom audit standar pada seluruh tabel di schema public jika belum ada:
-- - created_at (timestamptz, NOT NULL, DEFAULT now())
-- - created_by (uuid, NOT NULL, DEFAULT auth.uid())
-- - updated_at (timestamptz, nullable)
-- - updated_by (uuid, nullable)
-- - is_active  (boolean, NOT NULL, DEFAULT true)
BEGIN;

DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT table_schema, table_name
    FROM information_schema.tables
    WHERE table_schema = 'public'
      AND table_type = 'BASE TABLE'
    ORDER BY table_name
  LOOP
    EXECUTE format(
      'ALTER TABLE %I.%I ADD COLUMN IF NOT EXISTS created_at timestamptz NOT NULL DEFAULT now()',
      r.table_schema, r.table_name
    );

    EXECUTE format(
      'ALTER TABLE %I.%I ADD COLUMN IF NOT EXISTS created_by uuid NOT NULL DEFAULT COALESCE(auth.uid(), %L::uuid)',
      r.table_schema, r.table_name, '00000000-0000-0000-0000-000000000000'
    );

    EXECUTE format(
      'ALTER TABLE %I.%I ADD COLUMN IF NOT EXISTS updated_at timestamptz',
      r.table_schema, r.table_name
    );

    EXECUTE format(
      'ALTER TABLE %I.%I ADD COLUMN IF NOT EXISTS updated_by uuid',
      r.table_schema, r.table_name
    );

    EXECUTE format(
      'ALTER TABLE %I.%I ADD COLUMN IF NOT EXISTS is_active boolean NOT NULL DEFAULT true',
      r.table_schema, r.table_name
    );
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';

COMMIT;
