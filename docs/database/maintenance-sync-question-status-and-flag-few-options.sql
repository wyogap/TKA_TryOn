BEGIN;

-- 1. Sinkronkan questions.question_status dengan version_status dari versi terbaru question_versions.
WITH latest_versions AS (
  SELECT DISTINCT ON (qv.question_id)
    qv.id AS version_id,
    qv.question_id,
    qv.version_status
  FROM public.question_versions qv
  ORDER BY qv.question_id, qv.version_number DESC
)
UPDATE public.questions q
SET question_status = lv.version_status
FROM latest_versions lv
WHERE q.id = lv.question_id
  AND q.question_status IS DISTINCT FROM lv.version_status
  AND q.question_status IS DISTINCT FROM 'ARCHIVED';

-- 2. Cari pertanyaan yang versi terbarunya memiliki < 4 pilihan jawaban (question_options)
--    atau < 4 pernyataan kategori (question_category_items),
--    set status = 'REVISION_NEEDED' di questions & question_versions,
--    dan set questions.source_reference = 'Pilihan jawaban < 4'.
WITH latest_versions AS (
  SELECT DISTINCT ON (qv.question_id)
    qv.id AS version_id,
    qv.question_id
  FROM public.question_versions qv
  ORDER BY qv.question_id, qv.version_number DESC
),
few_options AS (
  SELECT
    lv.question_id,
    lv.version_id
  FROM latest_versions lv
  JOIN public.questions q ON q.id = lv.question_id
  WHERE q.question_status IS DISTINCT FROM 'ARCHIVED'
    AND GREATEST(
      (SELECT count(*) FROM public.question_options qo WHERE qo.question_version_id = lv.version_id),
      (SELECT count(*) FROM public.question_category_items qci WHERE qci.question_version_id = lv.version_id)
    ) < 4
),
upd_versions AS (
  UPDATE public.question_versions qv
  SET version_status = 'REVISION_NEEDED'
  FROM few_options fo
  WHERE qv.id = fo.version_id
    AND qv.version_status IS DISTINCT FROM 'REVISION_NEEDED'
  RETURNING qv.question_id
)
UPDATE public.questions q
SET question_status = 'REVISION_NEEDED',
    source_reference = 'Pilihan jawaban < 4'
FROM few_options fo
WHERE q.id = fo.question_id;

COMMIT;
