-- Ubah semua soal berstatus REVISION_NEEDED menjadi PUBLISHED (beserta versi terbarunya).
-- Jalankan di Supabase SQL Editor.
BEGIN;

UPDATE public.question_versions qv
SET is_current = false
FROM public.questions q
WHERE q.id = qv.question_id
  AND q.question_status = 'REVISION_NEEDED'
  AND qv.is_current = true;

UPDATE public.question_versions qv
SET version_status = 'PUBLISHED',
    is_current = (
      qv.id = (
        SELECT qv2.id
        FROM public.question_versions qv2
        WHERE qv2.question_id = qv.question_id
        ORDER BY qv2.version_number DESC, qv2.id DESC
        LIMIT 1
      )
    )
FROM public.questions q
WHERE q.id = qv.question_id
  AND q.question_status = 'REVISION_NEEDED'
  AND (
    qv.version_status = 'REVISION_NEEDED'
    OR qv.id = (
      SELECT qv2.id
      FROM public.question_versions qv2
      WHERE qv2.question_id = qv.question_id
      ORDER BY qv2.version_number DESC, qv2.id DESC
      LIMIT 1
    )
  );

UPDATE public.questions
SET question_status = 'PUBLISHED'
WHERE question_status = 'REVISION_NEEDED';

COMMIT;
