-- ============================================================
-- 04. Row Level Security & Policies
-- Consolidated fresh-database script
-- ============================================================

ALTER TABLE private.bossfight_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.bossfight_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.mapadventure_reads ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.mapadventure_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.virtualpet_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.virtualpet_decay ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.virtualpet_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admin_question_bank_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.assignment_question_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.assignment_question_set ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.assignment_recipients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gamification_league_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gamification_leagues ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gamification_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gamification_tips ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_themes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_tools ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_topics ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.question_archive_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.question_workflow_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.school_assignment_questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.school_assignment_recipients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.school_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.school_competency ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.student_competency ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subject_themes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_participants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_question_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_question_set ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_wallet ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.virtual_pet_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.virtual_pets ENABLE ROW LEVEL SECURITY;
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;

CREATE POLICY question_archive_audit_select ON public.question_archive_audit FOR SELECT TO authenticated
 USING(private.has_admin_permission('bank_soal.view') AND private.has_admin_permission('bank_soal.archive'));

CREATE POLICY question_options_select_admin ON public.question_options FOR SELECT TO authenticated USING (
 private.has_admin_permission('bank_soal.review') OR private.has_admin_permission('bank_soal.edit') OR private.has_admin_permission('bank_soal.moderate') OR private.has_admin_permission('bank_soal.publish'));

CREATE POLICY question_category_items_select_admin ON public.question_category_items FOR SELECT TO authenticated USING (
 private.has_admin_permission('bank_soal.review') OR private.has_admin_permission('bank_soal.edit') OR private.has_admin_permission('bank_soal.moderate') OR private.has_admin_permission('bank_soal.publish'));

CREATE POLICY avatars_owner_insert ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (
  bucket_id = 'avatars'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

CREATE POLICY avatars_owner_update ON storage.objects
FOR UPDATE TO authenticated
USING (
  bucket_id = 'avatars'
  AND (storage.foldername(name))[1] = auth.uid()::text
)
WITH CHECK (
  bucket_id = 'avatars'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

CREATE POLICY avatars_owner_delete ON storage.objects
FOR DELETE TO authenticated
USING (
  bucket_id = 'avatars'
  AND (storage.foldername(name))[1] = auth.uid()::text
);

CREATE POLICY avatars_public_read ON storage.objects
FOR SELECT TO anon, authenticated
USING (bucket_id = 'avatars');

CREATE POLICY student_competency_select_own
  ON public.student_competency
  FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

NOTIFY pgrst, 'reload schema';
