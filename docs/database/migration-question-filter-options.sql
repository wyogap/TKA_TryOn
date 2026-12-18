-- Opsi filter Bank Soal: satu query DISTINCT sebagai pengganti paginasi
-- offset seluruh tabel questions (pola PostgREST ORDER BY id LIMIT/OFFSET).
--
-- Masalah lama: halaman admin memuat katalog filter dengan mengulang
--   SELECT id, education_level_id, grade, subject_name FROM questions
--   ORDER BY id LIMIT 500 OFFSET n
-- sampai habis. Biaya total O(N^2/500) baris dibaca + payload N baris ke klien.
--
-- Solusi: fungsi SECURITY INVOKER (RLS tetap berlaku) yang mengembalikan
-- nilai unik ketiga kolom dalam SATU round-trip dengan payload kecil.
-- Jalankan di Supabase SQL Editor.
BEGIN;
SET LOCAL lock_timeout = '10s';

CREATE OR REPLACE FUNCTION public.get_question_filter_options()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog
AS $$
  SELECT jsonb_build_object(
    'levels',   coalesce((SELECT jsonb_agg(DISTINCT q.education_level_id ORDER BY q.education_level_id)
                          FROM public.questions q
                          WHERE q.education_level_id IS NOT NULL), '[]'::jsonb),
    'grades',   coalesce((SELECT jsonb_agg(DISTINCT q.grade ORDER BY q.grade)
                          FROM public.questions q
                          WHERE q.grade IS NOT NULL), '[]'::jsonb),
    'subjects', coalesce((SELECT jsonb_agg(DISTINCT q.subject_name ORDER BY q.subject_name)
                          FROM public.questions q
                          WHERE nullif(btrim(q.subject_name), '') IS NOT NULL), '[]'::jsonb)
  );
$$;

REVOKE ALL ON FUNCTION public.get_question_filter_options() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_question_filter_options() TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
