-- Perbaikan "duplicate key value violates unique constraint uq_exam_attempts_active_user_grade_subject"
-- saat memulai latihan soal (start_student_exercise) sementara ada SESI GAME (GAMIFICATION, mis.
-- Boss Fight) aktif pada user/grade/mapel yang sama.
--
-- STATUS: DITERAPKAN MANUAL di produksi pada 2026-12-10 lewat SQL Editor (lihat "HASIL" di bawah).
-- Berkas ini adalah versi kanonik dari perubahan tersebut: idempoten, memverifikasi dirinya sendiri,
-- dan tetap aman dijalankan ulang atau dijalankan pada database lain (staging/instalasi baru).
--
-- Akar masalah:
--   private.subject_session_conflict() dengan sengaja TIDAK menganggap attempt_type='GAMIFICATION'
--   sebagai konflik (baris game di-CONTINUE), sehingga start_student_exercise lanjut ke INSERT
--   attempt EXERCISE. Indeks lama hanya mengecualikan MAPADVENTURE dan VIRTUALPET berdasarkan
--   gamification_app, sehingga sesi BOSSFIGHT (dan app game lain) tetap dihitung indeks
--   -> unique violation (23505).
--
-- Target state (kanonik): satu-satunya pengecualian berbasis attempt_type, karena SEMUA sesi game
--   ditulis dengan attempt_type='GAMIFICATION' (migration-bossfight.sql, migration-virtualpet.sql,
--   migration-mapadventure.sql). Klausa gamification_app lama menjadi redundan dan dihapus.
--     CREATE UNIQUE INDEX uq_exam_attempts_active_user_grade_subject ON public.exam_attempts
--       USING btree (user_id, grade, subject_name)
--       WHERE ((attempt_status = 'IN_PROGRESS'::text)
--          AND (attempt_type IS DISTINCT FROM 'GAMIFICATION'::text));
--
-- HASIL yang berlaku di produksi:
--   DROP INDEX public.uq_exam_attempts_active_user_grade_subject;
--   CREATE UNIQUE INDEX uq_exam_attempts_active_user_grade_subject ON public.exam_attempts
--     USING btree (user_id, grade, subject_name)
--     WHERE ((attempt_status = 'IN_PROGRESS'::text)
--        AND (attempt_type IS DISTINCT FROM 'GAMIFICATION'::text));
--   NOTIFY pgrst, 'reload schema';
--
-- Sifat perubahan: hanya MEMPERLONGGAR predikat (mengecualikan lebih banyak baris), sehingga rebuild
--   tidak mungkin gagal karena duplikat baru. attempt_type NOT NULL sejak
--   migration-add-exam-attempt-fields.sql, jadi predikat deterministik.
--
-- CATATAN: bila indeks lama di-backup UNIQUE CONSTRAINT, hasilnya menjadi UNIQUE INDEX biasa dengan
--   nama sama. Repo ini tidak memakai ON CONFLICT (uq_exam_attempts_active_user_grade_subject)
--   (sudah diverifikasi), jadi tidak ada dependensi yang rusak.
--
-- LOCK: DROP + CREATE memegang ACCESS EXCLUSIVE pada public.exam_attempts sampai commit.
--   Jalankan di jam sepi. Perpanjang lock_timeout bila diperlukan.
BEGIN;
SET LOCAL lock_timeout = '30s';

DO $$
DECLARE
  idx_name text := 'uq_exam_attempts_active_user_grade_subject';
  legacy record;
  after text;
BEGIN
  SELECT c.oid AS indexoid, c.relname AS indexname, i.indisunique, i.indisvalid,
         pg_get_indexdef(i.indexrelid) AS ddl,
         pg_get_expr(i.indpred, i.indrelid) AS predicate,
         EXISTS(SELECT 1 FROM pg_constraint k WHERE k.conindid = i.indexrelid) AS constrained
    INTO legacy
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
   WHERE i.indrelid = 'public.exam_attempts'::regclass AND c.relname = idx_name;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Indeks public.% tidak ditemukan pada public.exam_attempts', idx_name
      USING ERRCODE = 'P0001';
  END IF;

  RAISE NOTICE 'SEBELUM : %', legacy.ddl;
  RAISE NOTICE 'BENTUK  : unique=% valid=% partial=% constraint_backed=%',
    legacy.indisunique, legacy.indisvalid, legacy.predicate IS NOT NULL, legacy.constrained;

  IF NOT legacy.indisunique OR NOT legacy.indisvalid THEN
    RAISE EXCEPTION 'Bentuk indeks tak terduga (non-unique/invalid); perlu tinjauan operator, tidak diubah'
      USING ERRCODE = 'P0001';
  END IF;

  -- Sudah dalam target state: tidak ada yang diubah, cukup diulang dengan aman.
  IF legacy.predicate IS NOT NULL
     AND position('GAMIFICATION' IN upper(legacy.predicate)) > 0
     AND position('GAMIFICATION_APP' IN upper(legacy.predicate)) = 0 THEN
    RAISE NOTICE 'Indeks sudah pada target state (exclude attempt_type GAMIFICATION); tidak ada perubahan.';
    RETURN;
  END IF;

  IF legacy.constrained THEN
    EXECUTE format('ALTER TABLE public.exam_attempts DROP CONSTRAINT %I', legacy.indexname);
    RAISE NOTICE 'CONSTRAINT % dihapus (pengganti: unique index partial).', legacy.indexname;
  ELSE
    EXECUTE format('DROP INDEX public.%I', legacy.indexname);
    RAISE NOTICE 'INDEX % dihapus.', legacy.indexname;
  END IF;

  EXECUTE 'CREATE UNIQUE INDEX ' || quote_ident(idx_name) || ' ON public.exam_attempts'
    || ' USING btree (user_id, grade, subject_name)'
    || ' WHERE ((attempt_status = ''IN_PROGRESS''::text)'
    || ' AND (attempt_type IS DISTINCT FROM ''GAMIFICATION''::text))';

  SELECT pg_get_indexdef(i.indexrelid) INTO after
    FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
   WHERE i.indrelid = 'public.exam_attempts'::regclass AND c.relname = idx_name;

  IF after IS NULL
     OR position('GAMIFICATION' IN upper(after)) = 0
     OR position('attempt_status' IN lower(after)) = 0 THEN
    RAISE EXCEPTION 'Rebuild gagal: target state tidak terbentuk. Transaksi dibatalkan.'
      USING ERRCODE = 'P0001';
  END IF;

  RAISE NOTICE 'SESUDAH : %', after;
END $$;

-- Konvensi repo: beri tahu PostgREST agar schema cache dimuat ulang saat commit.
NOTIFY pgrst, 'reload schema';

COMMIT;

-- ============================================================
-- Verifikasi independent (jalankan setelah COMMIT sukses):
--   SELECT pg_get_indexdef(i.indexrelid)
--   FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
--   WHERE i.indrelid = 'public.exam_attempts'::regclass
--     AND c.relname = 'uq_exam_attempts_active_user_grade_subject';
-- Harus tepat berakhir dengan:
--   ... WHERE ((attempt_status = 'IN_PROGRESS'::text)
--          AND (attempt_type IS DISTINCT FROM 'GAMIFICATION'::text));
--
-- Uji fungsional: dengan satu attempt BOSSFIGHT IN_PROGRESS pada mapel X, panggil
--   SELECT public.start_student_exercise('<kode-mapel>', 10, NULL, NULL);
-- Harus mengembalikan sesi latihan baru (atau konflik TRYOUT/EXERCISE sungguhan), bukan 23505.
--
-- Diagnostik read-only tambahan: docs/database/inspect-active-attempt-index.sql
-- ============================================================
