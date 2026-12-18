BEGIN;

CREATE INDEX IF NOT EXISTS exam_attempts_user_type_status_idx
  ON public.exam_attempts (user_id, attempt_type, attempt_status);

CREATE INDEX IF NOT EXISTS exam_attempts_user_type_status_subject_idx
  ON public.exam_attempts (user_id, attempt_type, attempt_status, subject_name);

CREATE INDEX IF NOT EXISTS school_assignment_recipients_user_idx
  ON public.school_assignment_recipients (user_id);

CREATE INDEX IF NOT EXISTS tryout_participants_user_idx
  ON public.tryout_participants (user_id);

NOTIFY pgrst, 'reload schema';

COMMIT;
