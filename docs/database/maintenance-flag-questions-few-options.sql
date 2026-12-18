-- Maintenance manual, BUKAN migration. Jalankan di Supabase SQL Editor sebagai postgres.
--
-- Tujuan: menemukan soal yang jumlah pilihan jawaban (PG_TUNGGAL/PGK_MA) ATAU jumlah
-- category item (PGK_KATEGORI) < 4 — dihitung pada VERSI TERBARU soal (version_number
-- terbesar; soal tanpa versi ikut ditemukan karena keduanya bernilai 0) — lalu untuk
-- semua soal tsb:
--   question_status  = 'REVISION_NEEDED'
--   source_reference = 'Pilihan jawaban < 4'
--
-- CATATAN PENTING:
-- 1) WAJIB menjalankan migration-rename-needs-revision.sql TERLEBIH DAHULU: ejaan baku status
--    "perlu revisi" adalah 'REVISION_NEEDED' (constraint questions_question_status_check dan
--    question_versions_version_status_check sudah diperbarui ke ejaan itu oleh migration tsb).
--    Memakai ejaan lama 'NEEDS_REVISION' akan ditolak CHECK setelah migration berjalan.
-- 2) Soal berstatus ARCHIVED DILEWATI: guard arsip menolak perubahan status keluar dari
--    ARCHIVED dan soal arsip sudah tidak melayani ujian.
-- 3) Trigger private.a02_freeze_shared membekukan metadata shared (termasuk
--    source_reference) pada soal yang versinya sudah PUBLISHED/APPROVED/dipakai attempt.
--    Karena itu trigger tersebut DI-DISABLE sementara (state aslinya disimpan, dipulihkan,
--    dan diverifikasi sebelum COMMIT). Trigger UPDATE tak dikenal pada questions
--    membuat skrip berhenti (fail closed).
-- 4) Aman dijalankan ulang: soal yang sudah REVISION_NEEDED + sumber tepat tidak diubah lagi.
-- 5) DRY-RUN: jalankan seluruh file dengan COMMIT terakhir diganti ROLLBACK,
--    periksa hasil SELECT preview, lalu jalankan ulang dengan COMMIT.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';
SET LOCAL search_path = pg_catalog, public;
SELECT current_database() AS database_name, current_user AS maintenance_role;

-- ============================================================
-- 1. Temukan kandidat + preview
-- ============================================================
CREATE TEMP TABLE fo_targets ON COMMIT DROP AS
WITH latest AS (
  SELECT DISTINCT ON (v.question_id) v.question_id, v.id AS version_id
  FROM public.question_versions v
  ORDER BY v.question_id, v.version_number DESC, v.id DESC
), scored AS (
  SELECT q.id, q.question_code, q.question_type, q.question_status, q.source_reference,
         (SELECT count(*) FROM public.question_options o
           WHERE o.question_version_id = l.version_id)::integer AS option_count,
         (SELECT count(*) FROM public.question_category_items c
           WHERE c.question_version_id = l.version_id)::integer AS category_count
  FROM public.questions q
  LEFT JOIN latest l ON l.question_id = q.id
  WHERE q.question_status IS DISTINCT FROM 'ARCHIVED'
)
SELECT * FROM scored
WHERE (question_type IN ('PG_TUNGGAL', 'PGK_MA') AND option_count < 4)
   OR (question_type = 'PGK_KATEGORI' AND category_count < 4);

SELECT count(*) AS soal_ditemukan FROM fo_targets;
SELECT question_code, question_type, question_status, option_count, category_count, source_reference
FROM fo_targets ORDER BY question_code LIMIT 50;

-- ============================================================
-- 2. Audit trigger UPDATE pada questions (whitelist) lalu blokir guard beku
-- ============================================================
-- Whitelist trigger UPDATE pada questions:
--   a02_freeze_shared             -> guard beku metadata (perlu diblokir sementara)
--   question_archive_status_guard -> guard arsip (tidak tersentuh karena ARCHIVED dilewati)
--   *_updated_at / set_updated_at -> pemelihara timestamp (diinginkan, mis. trg_questions_updated_at)
-- Trigger lain membuat skrip berhenti (fail closed).
CREATE TEMP TABLE fo_guards (name text, state "char") ON COMMIT DROP;
CREATE TEMP TABLE fo_triggers (name text, func text, state "char") ON COMMIT DROP;
DO $$
DECLARE t record; f text;
BEGIN
  FOR t IN
    SELECT tgname, tgenabled, tgfoid FROM pg_trigger
    WHERE NOT tgisinternal AND tgrelid = 'public.questions'::regclass AND (tgtype & 16) <> 0
  LOOP
    f := t.tgfoid::regprocedure::text;
    INSERT INTO fo_triggers VALUES (t.tgname, f, t.tgenabled);
    IF t.tgname = 'a02_freeze_shared' OR t.tgname = 'question_archive_status_guard'
       OR t.tgname = 'set_updated_at' OR t.tgname LIKE '%updated_at%'
       OR f ILIKE '%set_updated_at%' OR f ILIKE '%touch%updated_at%' THEN
      NULL; -- dikenal
    ELSE
      RAISE EXCEPTION 'Trigger UPDATE tidak dikenal pada public.questions: % (%)', t.tgname, f
        USING ERRCODE = 'P0001';
    END IF;
    -- Hanya guard beku yang perlu diblokir; guard arsip tidak tersentuh (ARCHIVED dilewati),
    -- trigger timestamp justru diinginkan.
    IF t.tgname = 'a02_freeze_shared' THEN
      INSERT INTO fo_guards VALUES (t.tgname, t.tgenabled);
    END IF;
  END LOOP;
END;
$$;
SELECT name AS trigger_update_questions, func AS fungsi, state AS state_asli FROM fo_triggers ORDER BY name;

DO $$
DECLARE g record;
BEGIN
  FOR g IN SELECT * FROM fo_guards LOOP
    EXECUTE format('ALTER TABLE public.questions DISABLE TRIGGER %I', g.name);
  END LOOP;
END;
$$;

-- ============================================================
-- 3. Terapkan status + sumber (skip yang sudah tepat agar idempoten)
-- ============================================================
CREATE TEMP TABLE fo_updated (id uuid) ON COMMIT DROP;
WITH changed AS (
  UPDATE public.questions q
  SET question_status  = 'REVISION_NEEDED',
      source_reference = 'Pilihan jawaban < 4',
      updated_at       = now()
  FROM fo_targets t
  WHERE q.id = t.id
    AND (q.question_status IS DISTINCT FROM 'REVISION_NEEDED'
         OR q.source_reference IS DISTINCT FROM 'Pilihan jawaban < 4')
  RETURNING q.id
)
INSERT INTO fo_updated SELECT id FROM changed;

SELECT count(*) AS soal_diubah FROM fo_updated;

-- ============================================================
-- 4. Pulihkan trigger ke state persis semula + verifikasi
-- ============================================================
DO $$
DECLARE g record; mode text;
BEGIN
  FOR g IN SELECT * FROM fo_guards LOOP
    mode := CASE g.state
      WHEN 'O' THEN 'ENABLE TRIGGER'
      WHEN 'A' THEN 'ENABLE ALWAYS TRIGGER'
      WHEN 'R' THEN 'ENABLE REPLICA TRIGGER'
      ELSE 'DISABLE TRIGGER'
    END;
    EXECUTE format('ALTER TABLE public.questions %s %I', mode, g.name);
  END LOOP;
  IF EXISTS (
    SELECT 1 FROM fo_guards saved
    JOIN pg_trigger t ON t.tgrelid = 'public.questions'::regclass AND t.tgname = saved.name
    WHERE t.tgenabled <> saved.state
  ) THEN
    RAISE EXCEPTION 'Restorasi trigger a02_freeze_shared gagal' USING ERRCODE = 'P0001';
  END IF;
END;
$$;

-- Fail closed: setiap soal temuan kini wajib REVISION_NEEDED dengan sumber yang diminta.
DO $$
DECLARE bad bigint;
BEGIN
  SELECT count(*) INTO bad
  FROM public.questions q
  JOIN fo_targets t ON t.id = q.id
  WHERE q.question_status IS DISTINCT FROM 'REVISION_NEEDED'
     OR q.source_reference IS DISTINCT FROM 'Pilihan jawaban < 4';
  IF bad <> 0 THEN
    RAISE EXCEPTION '% soal temuan tidak ter-update dengan benar', bad USING ERRCODE = 'P0001';
  END IF;
END;
$$;

-- Ringkasan akhir (state pascaperubahan).
SELECT question_status, source_reference, count(*) AS jumlah
FROM public.questions WHERE id IN (SELECT id FROM fo_targets)
GROUP BY question_status, source_reference ORDER BY 1, 2;

-- Ganti menjadi ROLLBACK untuk dry-run penuh.
COMMIT;
