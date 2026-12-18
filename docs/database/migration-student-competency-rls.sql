-- Izinkan siswa (authenticated) membaca baris miliknya sendiri di public.student_competency.
-- Jalankan di Supabase SQL Editor.

BEGIN;

GRANT SELECT ON public.student_competency TO authenticated;

DROP POLICY IF EXISTS student_competency_select_own ON public.student_competency;
CREATE POLICY student_competency_select_own
  ON public.student_competency
  FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

NOTIFY pgrst, 'reload schema';
COMMIT;
