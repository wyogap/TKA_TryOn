-- Diagnostik READ-ONLY untuk indeks unik sesi aktif exam_attempts.
-- Jalankan di Supabase SQL Editor dan salin seluruh hasilnya. Tidak mengubah apa pun.
--
-- 1) Definisi indeks + flag penting (constraint-backed? valid? partial?).
SELECT
  c.relname AS index_name,
  i.indisunique AS is_unique,
  i.indisvalid AS is_valid,
  i.indpred IS NOT NULL AS is_partial,
  EXISTS(SELECT 1 FROM pg_constraint k WHERE k.conindid = i.indexrelid) AS constraint_backed,
  n.nspname AS index_schema,
  pg_get_indexdef(i.indexrelid) AS definition,
  pg_get_expr(i.indpred, i.indrelid) AS predicate
FROM pg_index i
JOIN pg_class c ON c.oid = i.indexrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE i.indrelid = 'public.exam_attempts'::regclass;

-- 2) Adakah indeks/constraint UNIQUE LAIN pada exam_attempts yang juga memuat (user_id, grade, subject_name)?
--    (Nama bisa berbeda dari uq_exam_attempts_active_user_grade_subject.)
SELECT conname, contype, pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'public.exam_attempts'::regclass AND contype IN ('u', 'x');

-- 3) Apakah kolom attempt_type ada dan terisi?
SELECT
  EXISTS(SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='exam_attempts' AND column_name='attempt_type') AS has_attempt_type,
  (SELECT count(*) FROM public.exam_attempts WHERE attempt_type IS NULL) AS null_attempt_type_rows,
  (SELECT count(*) FROM public.exam_attempts WHERE attempt_type = 'GAMIFICATION') AS gamification_rows;

-- 4) Sesi IN_PROGRESS yang tabrakan (user, grade, subject) — termasuk sesi game.
SELECT user_id, grade, subject_name,
       count(*) FILTER (WHERE attempt_type = 'GAMIFICATION') AS game_sessions,
       count(*) FILTER (WHERE attempt_type IS DISTINCT FROM 'GAMIFICATION') AS exam_sessions,
       array_agg(attempt_type) AS types
FROM public.exam_attempts
WHERE attempt_status = 'IN_PROGRESS'
GROUP BY user_id, grade, subject_name
HAVING count(*) > 1
ORDER BY game_sessions DESC, exam_sessions DESC;
