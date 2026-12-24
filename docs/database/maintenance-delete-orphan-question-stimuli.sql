-- Hapus semua public.question_stimuli yang sudah tidak direferensikan oleh question_versions manapun.
-- Jalankan di Supabase SQL Editor.
BEGIN;

WITH deleted AS (
  DELETE FROM public.question_stimuli s
  WHERE NOT EXISTS (
    SELECT 1
    FROM public.question_versions qv
    WHERE qv.stimulus_id = s.id
  )
  RETURNING s.id
)
SELECT count(*)::integer AS deleted_stimuli_count FROM deleted;

COMMIT;
