-- Maintenance script (jalankan manual di Supabase SQL Editor setelah migration-add-question-stimuli-updated-id.sql):
-- 1. Semua question_versions selain versi terbaru (version_number tertinggi per question_id)
--    diubah statusnya menjadi 'SUPERSEDED'.
-- 2. Untuk semua stimulus yang dipakai oleh question_versions berstatus 'SUPERSEDED',
--    set question_stimuli.updated_id ke stimulus_id pada versi terbaru question tersebut.
-- 3. Semua stimulus_id pada question_versions untuk question yang sama diset ke
--    stimulus_id pada versi terbaru.
-- 4. Untuk setiap baris di exam_attempt_questions, update question_version_id ke
--    versi terbaru question tersebut.
BEGIN;

-- 1. Set status = 'SUPERSEDED' untuk semua versi < terbaru
WITH latest AS (
  SELECT DISTINCT ON (qv.question_id)
    qv.id AS latest_version_id,
    qv.question_id
  FROM public.question_versions qv
  ORDER BY qv.question_id, qv.version_number DESC, qv.id DESC
)
UPDATE public.question_versions qv
SET version_status = 'SUPERSEDED'
FROM latest
WHERE qv.question_id = latest.question_id
  AND qv.id <> latest.latest_version_id
  AND qv.version_status IS DISTINCT FROM 'SUPERSEDED';

-- 2. Set question_stimuli.updated_id ke stimulus_id terbaru untuk stimulus di versi SUPERSEDED
WITH latest AS (
  SELECT DISTINCT ON (qv.question_id)
    qv.question_id,
    qv.stimulus_id AS latest_stimulus_id
  FROM public.question_versions qv
  ORDER BY qv.question_id, qv.version_number DESC, qv.id DESC
)
UPDATE public.question_stimuli qs
SET updated_id = latest.latest_stimulus_id
FROM public.question_versions qv
JOIN latest ON latest.question_id = qv.question_id
WHERE qv.version_status = 'SUPERSEDED'
  AND qv.stimulus_id = qs.id
  AND latest.latest_stimulus_id IS NOT NULL
  AND qs.id IS DISTINCT FROM latest.latest_stimulus_id
  AND qs.updated_id IS DISTINCT FROM latest.latest_stimulus_id;

-- 3. Set semua stimulus_id untuk question yang sama ke stimulus_id versi terbaru
WITH latest AS (
  SELECT DISTINCT ON (qv.question_id)
    qv.question_id,
    qv.stimulus_id AS latest_stimulus_id
  FROM public.question_versions qv
  ORDER BY qv.question_id, qv.version_number DESC, qv.id DESC
)
UPDATE public.question_versions qv
SET stimulus_id = latest.latest_stimulus_id
FROM latest
WHERE qv.question_id = latest.question_id
  AND qv.stimulus_id IS DISTINCT FROM latest.latest_stimulus_id;

-- 4. Update question_version_id di exam_attempt_questions ke versi terbaru
ALTER TABLE public.exam_attempt_questions DISABLE TRIGGER USER;

WITH latest AS (
  SELECT DISTINCT ON (qv.question_id)
    qv.id AS latest_version_id,
    qv.question_id
  FROM public.question_versions qv
  ORDER BY qv.question_id, qv.version_number DESC, qv.id DESC
)
UPDATE public.exam_attempt_questions eaq
SET question_version_id = latest.latest_version_id
FROM latest
WHERE eaq.question_id = latest.question_id
  AND eaq.question_version_id IS DISTINCT FROM latest.latest_version_id;

ALTER TABLE public.exam_attempt_questions ENABLE TRIGGER USER;

NOTIFY pgrst, 'reload schema';

COMMIT;
