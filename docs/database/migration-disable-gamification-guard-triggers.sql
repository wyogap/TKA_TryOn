-- Menonaktifkan trigger guard gamifikasi (bossfight_guard, virtualpet_guard, mapadventure_guard)
-- pada public.exam_attempts, public.exam_attempt_questions, dan public.exam_attempt_answers.
BEGIN;

DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT n.nspname AS schema_name, c.relname AS table_name, t.tgname AS trigger_name
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE NOT t.tgisinternal
      AND n.nspname = 'public'
      AND c.relname IN ('exam_attempts', 'exam_attempt_questions', 'exam_attempt_answers')
      AND t.tgname IN ('bossfight_guard', 'virtualpet_guard', 'mapadventure_guard')
  LOOP
    EXECUTE format('ALTER TABLE %I.%I DISABLE TRIGGER %I', r.schema_name, r.table_name, r.trigger_name);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';

COMMIT;
