-- ============================================================
-- 03. Triggers
-- Consolidated fresh-database script
-- ============================================================

CREATE TRIGGER question_archive_status_guard BEFORE UPDATE OF question_status ON public.questions
 FOR EACH ROW EXECUTE FUNCTION private.guard_question_archive_status();

CREATE TRIGGER a02_freeze_shared BEFORE UPDATE OR DELETE ON public.questions FOR EACH ROW EXECUTE FUNCTION private.a02_freeze_shared();

CREATE TRIGGER a02_freeze_shared BEFORE UPDATE OR DELETE ON public.question_stimuli FOR EACH ROW EXECUTE FUNCTION private.a02_freeze_shared();

CREATE TRIGGER bossfight_guard BEFORE UPDATE OR DELETE ON public.exam_attempts FOR EACH ROW EXECUTE FUNCTION private.bossfight_guard_exam();

CREATE TRIGGER bossfight_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempt_questions FOR EACH ROW EXECUTE FUNCTION private.bossfight_guard_exam();

CREATE TRIGGER bossfight_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempt_answers FOR EACH ROW EXECUTE FUNCTION private.bossfight_guard_exam();

CREATE TRIGGER virtualpet_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempts FOR EACH ROW EXECUTE FUNCTION private.virtualpet_guard_exam();

CREATE TRIGGER virtualpet_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempt_questions FOR EACH ROW EXECUTE FUNCTION private.virtualpet_guard_exam();

CREATE TRIGGER virtualpet_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempt_answers FOR EACH ROW EXECUTE FUNCTION private.virtualpet_guard_exam();

CREATE TRIGGER mapadventure_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempts FOR EACH ROW EXECUTE FUNCTION private.mapadventure_guard_exam();

CREATE TRIGGER mapadventure_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempt_questions FOR EACH ROW EXECUTE FUNCTION private.mapadventure_guard_exam();

CREATE TRIGGER mapadventure_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempt_answers FOR EACH ROW EXECUTE FUNCTION private.mapadventure_guard_exam();

CREATE TRIGGER master_topic_material_guard BEFORE INSERT OR UPDATE ON public.subject_topics
FOR EACH ROW EXECUTE FUNCTION private.master_topic_material_guard();

CREATE TRIGGER master_setting_guard BEFORE INSERT OR UPDATE ON public.settings
FOR EACH ROW EXECUTE FUNCTION private.master_setting_guard();

CREATE TRIGGER validate_admin_profile_school
BEFORE INSERT OR UPDATE OF school_id, education_level ON public.profiles
FOR EACH ROW EXECUTE FUNCTION private.validate_admin_profile_school();

CREATE TRIGGER initialize_student_competency
AFTER INSERT ON public.profiles
FOR EACH ROW EXECUTE FUNCTION private.initialize_student_competency();

CREATE TRIGGER questions_auto_code
BEFORE INSERT ON public.questions
FOR EACH ROW EXECUTE FUNCTION private.trg_questions_auto_code();

CREATE TRIGGER question_stimuli_auto_code
BEFORE INSERT ON public.question_stimuli
FOR EACH ROW EXECUTE FUNCTION private.trg_question_stimuli_auto_code();

CREATE TRIGGER tka_configurations_auto_code
BEFORE INSERT ON public.tka_configurations
FOR EACH ROW EXECUTE FUNCTION private.trg_tka_configurations_auto_code();

CREATE TRIGGER tryouts_auto_code
BEFORE INSERT ON public.tryouts
FOR EACH ROW EXECUTE FUNCTION private.trg_tryouts_auto_code();
