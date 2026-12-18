-- Optimasi indeks untuk RPC public.admin_question_bank (search / stats / save).
--
-- Context: template SQL PostgREST di atas (pgrst_payload -> lateral CALL
-- admin_question_bank) adalah envelope tetap — tidak bisa dioptimasi dari
-- aplikasi. Biaya sebenarnya ada di dalam fungsi:
--   * action 'search': JOIN LATERAL "versi terbaru per soal"
--     (ORDER BY version_number DESC LIMIT 1) untuk SETIAP kandidat,
--     plus ORDER BY question_code,id -> tanpa indeks, planner melakukan
--     seq-scan questions + sort + N index-miss di question_versions.
--   * action 'stats': 4x count(*) atas questions.
--   * guard 'save': EXISTS di exam_attempt_questions / school_assignment_questions
--     per question_id.
-- Semua kolom di bawah adalah milik public.* (peran postgres = owner) sehingga
-- CREATE INDEX aman dijalankan di SQL Editor.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '300s';

-- 1. Lateral "latest published version" + review lookups.
CREATE INDEX IF NOT EXISTS question_versions_question_id_version_number_desc_idx
  ON public.question_versions (question_id, version_number DESC);

-- 2. Filter/pagination search: ORDER BY question_code,id dan status<>'ARCHIVED'.
--    Indeks btree pada question_code menutupi urutan; status dipisah via partial.
CREATE INDEX IF NOT EXISTS questions_question_code_id_idx
  ON public.questions (question_code, id);
CREATE INDEX IF NOT EXISTS questions_status_non_archived_idx
  ON public.questions (question_status)
  WHERE question_status <> 'ARCHIVED';

-- 3. Hydrasi child rows per versi (options & category items) — FK sering tanpa indeks.
CREATE INDEX IF NOT EXISTS question_options_version_id_order_idx
  ON public.question_options (question_version_id, option_order);
CREATE INDEX IF NOT EXISTS question_category_items_version_id_idx
  ON public.question_category_items (question_version_id, item_number);

-- 4. Guard riwayat pada 'save' (question_type historis) + audit.
CREATE INDEX IF NOT EXISTS exam_attempt_questions_question_id_idx
  ON public.exam_attempt_questions (question_id);
CREATE INDEX IF NOT EXISTS school_assignment_questions_question_id_idx
  ON public.school_assignment_questions (question_id);
CREATE INDEX IF NOT EXISTS admin_question_bank_audit_question_id_idx
  ON public.admin_question_bank_audit (question_id);

-- 5. Lookup versi PUBLISHED/SUPERSEDED per soal pada guard save.
CREATE INDEX IF NOT EXISTS question_versions_question_id_status_idx
  ON public.question_versions (question_id, version_status);

ANALYZE public.question_versions;
ANALYZE public.questions;
ANALYZE public.question_options;
ANALYZE public.question_category_items;

COMMIT;

-- Catatan: envelope PostgREST ($5 total_result_set = 0, LIMIT $2/OFFSET $3 di
-- ujung) tidak menambah biaya berarti untuk RPC scalar. Bila ingin memangkas
-- biaya auth per panggilan 'stats' dari dashboard, aksi stats dipanggil
-- ringan; tidak ada perubahan fungsi yang diperlukan.
