-- Menambahkan kolom update_existing pada public.question_import_batches.
-- Jalankan di Supabase SQL Editor.

BEGIN;

ALTER TABLE public.question_import_batches
  ADD COLUMN IF NOT EXISTS update_existing boolean NOT NULL DEFAULT false;

NOTIFY pgrst, 'reload schema';
COMMIT;
