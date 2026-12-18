-- Menambahkan kolom nullable updated_id (uuid) pada public.question_stimuli.
BEGIN;

ALTER TABLE public.question_stimuli
  ADD COLUMN IF NOT EXISTS updated_id uuid;

NOTIFY pgrst, 'reload schema';

COMMIT;
