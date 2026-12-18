-- Mode ujian Ringan (aplikasi mobile /m): log keluar-aplikasi + penguncian sesi di server.
-- STATUS: DRAFT, belum diterapkan. Tinjau lalu jalankan lewat Supabase SQL Editor.
--
-- Kontrak:
--   public.log_exam_event(p_attempt_id uuid, p_event_type text, p_details jsonb) RETURNS jsonb
--       Mencatat APP_EXIT / EXAM_LOCKED. Keluar-aplikasi ke-3 (dihitung server) otomatis mengunci sesi.
--   public.lock_exam_attempt(p_attempt_id uuid) RETURNS jsonb
--       Penguncian eksplisit dari klien (idempotent). Menilai jawaban tersimpan lewat public.submit_tka_attempt,
--       lalu menandai exam_attempts.status = 'EXPIRED'. Setelah itu save/submit tidak lagi menerima jawaban
--       karena attempt tidak lagi IN_PROGRESS.
--
-- Asumsi yang HARUS diverifikasi sebelum dipakai (lihat blok verifikasi di bawah):
--   * public.exam_attempts memiliki kolom id, user_id, attempt_type, status; status aktif = 'IN_PROGRESS'.
--   * 'EXPIRED' adalah status akhir yang valid (riwayat siswa sudah memperlakukan SUBMITTED/EXPIRED sebagai selesai).
--   * save_tka_answer / submit_tka_attempt menolak attempt yang bukan IN_PROGRESS.
BEGIN;

CREATE TABLE IF NOT EXISTS private.exam_app_events (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  attempt_id  uuid        NOT NULL REFERENCES public.exam_attempts(id) ON DELETE CASCADE,
  user_id     uuid        NOT NULL,
  event_type  text        NOT NULL CHECK (event_type IN ('APP_EXIT', 'EXAM_LOCKED')),
  details     jsonb       NOT NULL DEFAULT '{}'::jsonb CHECK (pg_catalog.octet_length(details::text) <= 2048),
  created_at  timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE INDEX IF NOT EXISTS exam_app_events_attempt_idx ON private.exam_app_events (attempt_id, created_at);
REVOKE ALL ON private.exam_app_events FROM PUBLIC, anon, authenticated;

-- Inti penguncian. Dipanggil hanya oleh dua RPC publik di bawah (keduanya memeriksa kepemilikan lebih dulu).
CREATE OR REPLACE FUNCTION private.lock_tryout_attempt(p_attempt_id uuid, p_user uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  kind text;
  st text;
  graded jsonb;
BEGIN
  SELECT attempt_type, status INTO kind, st
  FROM public.exam_attempts WHERE id = p_attempt_id AND user_id = p_user FOR UPDATE;
  IF NOT FOUND OR kind <> 'TRYOUT' THEN
    RAISE EXCEPTION 'Attempt unavailable' USING ERRCODE = '42501';
  END IF;
  -- Sudah final (SUBMITTED/EXPIRED): tidak ada perubahan; idempotent.
  IF st <> 'IN_PROGRESS' THEN
    RETURN jsonb_build_object('locked', st = 'EXPIRED', 'already_final', true, 'status', st);
  END IF;
  -- Nilai jawaban yang sudah tersimpan memakai RPC resmi (auth.uid() pemanggil tetap berlaku).
  graded := public.submit_tka_attempt(p_attempt_id);
  UPDATE public.exam_attempts SET status = 'EXPIRED' WHERE id = p_attempt_id AND user_id = p_user;
  RETURN COALESCE(graded, '{}'::jsonb) || jsonb_build_object('locked', true, 'already_final', false, 'status', 'EXPIRED');
END $$;
REVOKE ALL ON FUNCTION private.lock_tryout_attempt(uuid, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.log_exam_event(p_attempt_id uuid, p_event_type text, p_details jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  u uuid := auth.uid();
  kind text;
  v_total integer;
  v_exits integer;
  v_lock jsonb := NULL;
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501'; END IF;
  IF p_event_type NOT IN ('APP_EXIT', 'EXAM_LOCKED') THEN
    RAISE EXCEPTION 'Unsupported event type' USING ERRCODE = '22023';
  END IF;
  SELECT attempt_type INTO kind FROM public.exam_attempts WHERE id = p_attempt_id AND user_id = u;
  IF NOT FOUND OR kind <> 'TRYOUT' THEN RAISE EXCEPTION 'Attempt unavailable' USING ERRCODE = '42501'; END IF;

  SELECT count(*) INTO v_total FROM private.exam_app_events WHERE attempt_id = p_attempt_id;
  IF v_total < 50 THEN
    INSERT INTO private.exam_app_events (attempt_id, user_id, event_type, details)
    VALUES (p_attempt_id, u, p_event_type, COALESCE(p_details, '{}'::jsonb));
  END IF;

  -- Hitungan resmi ada di server: keluar-aplikasi ke-3 mengunci sesi walau klien dimatikan.
  SELECT count(*) INTO v_exits FROM private.exam_app_events WHERE attempt_id = p_attempt_id AND event_type = 'APP_EXIT';
  IF p_event_type = 'EXAM_LOCKED' OR v_exits >= 3 THEN
    v_lock := private.lock_tryout_attempt(p_attempt_id, u);
  END IF;

  RETURN jsonb_build_object('logged', v_total < 50, 'exits', v_exits, 'locked', COALESCE((v_lock ->> 'locked')::boolean, false), 'lock', v_lock);
END $$;
REVOKE ALL ON FUNCTION public.log_exam_event(uuid, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.log_exam_event(uuid, text, jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.lock_exam_attempt(p_attempt_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  u uuid := auth.uid();
BEGIN
  IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501'; END IF;
  RETURN private.lock_tryout_attempt(p_attempt_id, u);
END $$;
REVOKE ALL ON FUNCTION public.lock_exam_attempt(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.lock_exam_attempt(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;

-- Verifikasi setelah diterapkan (ganti <attempt> dengan attempt TRYOUT IN_PROGRESS milik akun uji):
--   select public.lock_exam_attempt('<attempt>');                       -- locked=true, status=EXPIRED
--   select public.save_tka_answer('<attempt>', '<question>', '{"option_codes":["A"],"category_answers":{}}'); -- harus ERROR
--   select public.submit_tka_attempt('<attempt>');                      -- harus ERROR / tidak mengubah skor
--   select public.lock_exam_attempt('<attempt>');                       -- idempotent: already_final=true
--
-- Rollback:
--   DROP FUNCTION IF EXISTS public.lock_exam_attempt(uuid);
--   DROP FUNCTION IF EXISTS public.log_exam_event(uuid, text, jsonb);
--   DROP FUNCTION IF EXISTS private.lock_tryout_attempt(uuid, uuid);
--   DROP TABLE IF EXISTS private.exam_app_events;
