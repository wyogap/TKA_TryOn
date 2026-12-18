-- Kunci akses LANGSUNG tabel public.student_competency dari klien (PostgREST/anon/authenticated).
-- STATUS: DRAFT, belum diterapkan. Jalankan lewat Supabase SQL Editor sebagai postgres,
-- SETELAH seluruh layar memakai RPC public.get_student_competency() / public.get_student_results_v2()
-- (beranda, aktivitas, /student "Perlu Pendalaman Materi", review) — tidak ada lagi query tabel ini
-- dari browser.
--
-- Isi:
--   1) RLS tetap AKTIF + policy SELECT milik sendiri sebagai pertahanan berlapis (mis. bila grant
--      diberikan lagi suatu hari). TIDAK memakai FORCE ROW LEVEL SECURITY karena fungsi generator
--      (SECURITY DEFINER milik postgres) menulis tabel ini sebagai owner.
--   2) REVOKE ALL dari PUBLIC, anon, authenticated -> klien tidak bisa lagi select/insert/update/delete
--      langsung; satu-satunya jalur baca/tulis adalah fungsi SECURITY DEFINER.
--   3) Verifikasi fail-closed di akhir transaksi (RLS aktif + tidak ada grant tersisa untuk peran klien).
--
-- Tidak mengubah data, tidak menyentuh tabel/objek lain. Aman dijalankan ulang.
BEGIN;
SET LOCAL lock_timeout = '10s';

ALTER TABLE public.student_competency ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS student_competency_select_own ON public.student_competency;
CREATE POLICY student_competency_select_own
  ON public.student_competency
  FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

-- Cabut seluruh hak klien atas tabel. service_role (server/admin) dan owner tidak diubah.
REVOKE ALL ON public.student_competency FROM PUBLIC, anon, authenticated;

-- Fail closed: RLS harus aktif dan tidak boleh ada grant untuk peran klien.
DO $$
DECLARE
  v_rls boolean;
  v_grants text;
BEGIN
  SELECT relrowsecurity INTO v_rls
  FROM pg_class
  WHERE oid = 'public.student_competency'::regclass;
  IF NOT COALESCE(v_rls, false) THEN
    RAISE EXCEPTION 'RLS gagal aktif pada public.student_competency.' USING ERRCODE = 'P0001';
  END IF;

  SELECT string_agg(DISTINCT grantee || ':' || privilege_type, ', ' ORDER BY grantee || ':' || privilege_type)
    INTO v_grants
  FROM information_schema.role_table_grants
  WHERE table_schema = 'public'
    AND table_name = 'student_competency'
    AND grantee IN ('anon', 'authenticated', 'PUBLIC');
  IF v_grants IS NOT NULL THEN
    RAISE EXCEPTION 'Masih ada grant klien pada public.student_competency: %', v_grants USING ERRCODE = 'P0001';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';
COMMIT;

-- ============================================================
-- Verifikasi setelah commit (Supabase SQL Editor):
--   SELECT relrowsecurity FROM pg_class WHERE oid = 'public.student_competency'::regclass; -- true
--   SELECT grantee, privilege_type FROM information_schema.role_table_grants
--     WHERE table_name = 'student_competency' AND grantee IN ('anon','authenticated','PUBLIC'); -- 0 baris
--   -- Sebagai siswa (REST): SELECT langsung harus 42501 permission denied,
--   -- sedangkan SELECT public.get_student_competency(NULL, NULL) tetap berhasil.
-- ============================================================
