-- MANUAL DEPLOY ONLY. DESTRUCTIVE: wipe seluruh data MapAdventure agar fitur berjalan sebagai fresh install.
-- Jalankan SEKALI sebagai schema owner, SEBELUM migration-mapadventure.sql versi terbaru.
-- Menghapus: sesi privat (pool, question_ledger, result, efek first_answer), progres topic/theme beserta
-- pointer attempt, inventori tool, saldo wallet/status, log percobaan, log aktivitas MapAdventure,
-- readToken materi, preferensi settings group MAPADVENTURE, serta exam_attempts bertag MAPADVENTURE
-- lengkap dengan membership dan jawabannya.
-- TIDAK menyentuh data BossFight, VirtualPet, tryout, exercise, assignment, profil/XP siswa,
-- katalog soal/materi, maupun katalog gamification_tips aplikasi MAPADVENTURE (master data operator).
-- Kolom seen_ids, skipreplace dan secondchance di-drop oleh migration-mapadventure.sql setelah wipe ini.
-- WAJIB diikuti menjalankan migration-mapadventure.sql: berkas itu memasang kembali guard exam.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '600s';

-- Guard exam menolak DELETE baris MapAdventure. Guard di-drop SEBELUM penghapusan (mengubah status
-- trigger setelah DELETE ditolak PostgreSQL karena pending trigger events) dan dipasang kembali oleh
-- migration-mapadventure.sql. Pada fresh install trigger boleh memang belum ada.
DROP TRIGGER IF EXISTS mapadventure_guard ON public.exam_attempts;
DROP TRIGGER IF EXISTS mapadventure_guard ON public.exam_attempt_questions;
DROP TRIGGER IF EXISTS mapadventure_guard ON public.exam_attempt_answers;

-- Kumpulkan identitas data sebelum barisnya dihapus.
-- Attempt: milik sesi privat ATAU bertag MAPADVENTURE (termasuk baris yatim hasil deployment lama).
CREATE TEMP TABLE mapadventure_reset_attempts ON COMMIT DROP AS
SELECT id FROM public.exam_attempts WHERE gamification_app='MAPADVENTURE'
UNION SELECT attempt_id FROM private.mapadventure_sessions WHERE attempt_id IS NOT NULL;

-- Pemilik data MapAdventure: hanya saldo wallet siswa yang benar-benar pernah memakai fitur ini.
CREATE TEMP TABLE mapadventure_reset_users ON COMMIT DROP AS
SELECT user_id FROM public.map_adventure_topics
UNION SELECT user_id FROM public.map_adventure_themes
UNION SELECT user_id FROM public.map_adventure_status
UNION SELECT user_id FROM public.map_adventure_tools
UNION SELECT user_id FROM public.map_adventure_logs
UNION SELECT user_id FROM private.mapadventure_sessions
UNION SELECT user_id FROM private.mapadventure_reads
UNION SELECT user_id FROM public.user_settings WHERE "group"='MAPADVENTURE';

DELETE FROM public.exam_attempt_answers a
 WHERE a.attempt_id IN(SELECT id FROM mapadventure_reset_attempts);

DELETE FROM public.exam_attempt_questions q
 WHERE q.attempt_id IN(SELECT id FROM mapadventure_reset_attempts);

DELETE FROM public.exam_attempts e
 WHERE e.id IN(SELECT id FROM mapadventure_reset_attempts);

DELETE FROM public.map_adventure_logs;
DELETE FROM private.mapadventure_sessions;
DELETE FROM private.mapadventure_reads;
DELETE FROM public.map_adventure_topics;
DELETE FROM public.map_adventure_themes;
DELETE FROM public.map_adventure_tools;
DELETE FROM public.map_adventure_status;
DELETE FROM public.user_settings WHERE "group"='MAPADVENTURE';

-- gamification_log dipakai bersama tiga aplikasi dan tidak punya kolom application, jadi hanya
-- kalimat aktivitas MapAdventure yang dihapus; log BossFight/VirtualPet siswa yang sama tetap utuh.
DELETE FROM public.gamification_log
 WHERE activity LIKE '%melewati %di pulau %'
    OR activity LIKE '%menemukan kotak misteri di pulau %'
    OR activity LIKE '%selesai menjelajahi pulau %';

DELETE FROM public.user_wallet w
 WHERE w.user_id IN(SELECT user_id FROM mapadventure_reset_users);

NOTIFY pgrst, 'reload schema';
COMMIT;
