CREATE SEQUENCE IF NOT EXISTS public.school_onboarding_audit_id_seq INCREMENT 1 MINVALUE 1 MAXVALUE 9223372036854775807 START 1 CACHE 1 NO CYCLE;

CREATE SEQUENCE IF NOT EXISTS private.exam_app_events_id_seq INCREMENT 1 MINVALUE 1 MAXVALUE 9223372036854775807 START 1 CACHE 1 NO CYCLE;

CREATE SEQUENCE IF NOT EXISTS public.seq_questions INCREMENT 1 MINVALUE 1 MAXVALUE 9223372036854775807 START 10001 CACHE 1 NO CYCLE;

CREATE SEQUENCE IF NOT EXISTS public.seq_question_stimuli INCREMENT 1 MINVALUE 1 MAXVALUE 9223372036854775807 START 10001 CACHE 1 NO CYCLE;

CREATE SEQUENCE IF NOT EXISTS public.seq_tka_configurations INCREMENT 1 MINVALUE 1 MAXVALUE 9223372036854775807 START 1001 CACHE 1 NO CYCLE;

CREATE SEQUENCE IF NOT EXISTS public.seq_tryouts INCREMENT 1 MINVALUE 1 MAXVALUE 9223372036854775807 START 1001 CACHE 1 NO CYCLE;

CREATE TABLE IF NOT EXISTS public.profiles (
  id uuid NOT NULL,
  full_name character varying(255) NOT NULL,
  avatar_url text,
  account_status text DEFAULT 'active'::text NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  education_level text,
  education_level_locked_at timestamp with time zone,
  profile_completed_at timestamp with time zone,
  nickname character varying(50),
  is_subscribed boolean DEFAULT false NOT NULL,
  is_verified boolean DEFAULT false NOT NULL,
  account_type character varying(10) DEFAULT 'STUDENT'::character varying,
  nisn character(10),
  school_id uuid,
  is_managed boolean DEFAULT false NOT NULL,
  wa_number character varying(20),
  profile_completed boolean DEFAULT false NOT NULL,
  has_tried_tryout boolean DEFAULT false NOT NULL,
  has_tried_exercise boolean DEFAULT false NOT NULL,
  xp_score integer DEFAULT 0 NOT NULL,
  tryout_counter integer DEFAULT 0 NOT NULL,
  gamification_counter integer DEFAULT 0 NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT profiles_pkey PRIMARY KEY (id),
  CONSTRAINT profiles_account_status_check CHECK ((account_status = ANY (ARRAY['active'::text, 'suspended'::text]))),
  CONSTRAINT profiles_account_type_length CHECK ((char_length((account_type)::text) <= 10))
);

CREATE TABLE IF NOT EXISTS public.user_global_roles (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  user_id uuid NOT NULL,
  role text NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT user_global_roles_pkey PRIMARY KEY (id),
  CONSTRAINT user_global_roles_user_id_role_key UNIQUE (user_id, role),
  CONSTRAINT user_global_roles_role_check CHECK ((role = 'super_admin'::text))
);

CREATE TABLE IF NOT EXISTS public.education_levels (
  id text NOT NULL,
  name text NOT NULL,
  grade integer NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT education_levels_pkey PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS public.school_types (
  id text NOT NULL,
  name text NOT NULL,
  education_level_id text NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT school_types_pkey PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS public.schools (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  name text NOT NULL,
  npsn text,
  school_type_id text,
  address text,
  city text,
  province text,
  created_by uuid NOT NULL,
  status text DEFAULT 'active'::text NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT schools_pkey PRIMARY KEY (id),
  CONSTRAINT schools_npsn_key UNIQUE (npsn),
  CONSTRAINT schools_status_check CHECK ((status = ANY (ARRAY['active'::text, 'inactive'::text, 'suspended'::text])))
);

CREATE TABLE IF NOT EXISTS public.school_memberships (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  school_id uuid NOT NULL,
  user_id uuid NOT NULL,
  role text NOT NULL,
  status text DEFAULT 'active'::text NOT NULL,
  joined_at timestamp with time zone DEFAULT now() NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT school_memberships_pkey PRIMARY KEY (id),
  CONSTRAINT school_memberships_school_id_user_id_key UNIQUE (school_id, user_id),
  CONSTRAINT school_memberships_role_check CHECK ((role = ANY (ARRAY['school_admin'::text, 'teacher'::text, 'student'::text]))),
  CONSTRAINT school_memberships_status_check CHECK ((status = ANY (ARRAY['active'::text, 'pending'::text, 'inactive'::text])))
);

CREATE TABLE IF NOT EXISTS public.classes (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  school_id uuid NOT NULL,
  name text NOT NULL,
  education_level_id text NOT NULL,
  grade integer NOT NULL,
  academic_year text,
  homeroom_teacher_id uuid,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  onboarding_archived boolean DEFAULT false NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT classes_pkey PRIMARY KEY (id),
  CONSTRAINT classes_school_id_name_academic_year_key UNIQUE (school_id, name, academic_year)
);

CREATE TABLE IF NOT EXISTS public.subjects (
  subject_code text NOT NULL,
  name text NOT NULL,
  education_level_id text NOT NULL,
  is_active boolean DEFAULT true NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  is_mandatory boolean DEFAULT true NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  CONSTRAINT subjects_uuid_pkey PRIMARY KEY (id),
  CONSTRAINT subject_code_key UNIQUE (subject_code)
);

CREATE TABLE IF NOT EXISTS public.school_invites (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  school_id uuid NOT NULL,
  invite_code text NOT NULL,
  role text NOT NULL,
  expires_at timestamp with time zone,
  max_uses integer,
  used_count integer DEFAULT 0 NOT NULL,
  status text DEFAULT 'active'::text NOT NULL,
  created_by uuid NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  onboarding_class_id uuid,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT school_invites_pkey PRIMARY KEY (id),
  CONSTRAINT school_invites_invite_code_key UNIQUE (invite_code),
  CONSTRAINT school_invites_role_check CHECK ((role = ANY (ARRAY['teacher'::text, 'student'::text]))),
  CONSTRAINT school_invites_status_check CHECK ((status = ANY (ARRAY['active'::text, 'inactive'::text, 'expired'::text])))
);

CREATE TABLE IF NOT EXISTS public.question_import_batches (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  batch_code text NOT NULL,
  file_name text,
  source_type text DEFAULT 'IMPORT'::text NOT NULL,
  total_rows integer DEFAULT 0 NOT NULL,
  valid_rows integer DEFAULT 0 NOT NULL,
  error_rows integer DEFAULT 0 NOT NULL,
  imported_rows integer DEFAULT 0 NOT NULL,
  batch_status text DEFAULT 'UPLOADED'::text NOT NULL,
  notes text,
  created_by uuid,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  completed_at timestamp with time zone,
  template_version text DEFAULT 'TQBS-2.0'::text,
  file_path text,
  started_at timestamp with time zone,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  update_existing boolean DEFAULT false NOT NULL,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT question_import_batches_pkey PRIMARY KEY (id),
  CONSTRAINT question_import_batches_batch_code_key UNIQUE (batch_code),
  CONSTRAINT question_import_batches_batch_status_check CHECK ((batch_status = ANY (ARRAY['UPLOADED'::text, 'PROCESSING'::text, 'VALIDATED'::text, 'PARTIAL'::text, 'COMPLETED'::text, 'FAILED'::text]))),
  CONSTRAINT question_import_batches_source_type_check CHECK ((source_type = ANY (ARRAY['IMPORT'::text, 'AI'::text, 'GURU'::text, 'MITRA'::text])))
);

CREATE TABLE IF NOT EXISTS public.question_stimuli (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  stimulus_code text NOT NULL,
  stimulus_type text NOT NULL,
  title text,
  content_text text,
  file_url text,
  media_description text,
  source_reference text,
  usage_rights text DEFAULT 'ORISINAL'::text,
  stimulus_status text DEFAULT 'DRAFT'::text NOT NULL,
  created_by uuid,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_id uuid,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT question_stimuli_pkey PRIMARY KEY (id),
  CONSTRAINT question_stimuli_stimulus_code_key UNIQUE (stimulus_code),
  CONSTRAINT question_stimuli_stimulus_status_check CHECK ((stimulus_status = ANY (ARRAY['DRAFT'::text, 'REVIEW'::text, 'APPROVED'::text, 'ARCHIVED'::text]))),
  CONSTRAINT question_stimuli_stimulus_type_check CHECK ((stimulus_type = ANY (ARRAY['TEKS'::text, 'GAMBAR'::text, 'TABEL'::text, 'GRAFIK'::text, 'AUDIO'::text, 'VIDEO'::text, 'LAINNYA'::text]))),
  CONSTRAINT question_stimuli_usage_rights_check CHECK ((usage_rights = ANY (ARRAY['ORISINAL'::text, 'BERLISENSI'::text, 'IZIN_TERTULIS'::text, 'DOMAIN_PUBLIK'::text])))
);

CREATE TABLE IF NOT EXISTS public.questions (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  question_code text NOT NULL,
  education_level_id text NOT NULL,
  grade smallint,
  school_type text,
  subject_code text NOT NULL,
  subject_name text NOT NULL,
  subject_category text DEFAULT 'WAJIB'::text NOT NULL,
  curriculum_reference text,
  element text,
  material text,
  sub_material text,
  competency text,
  indicator text,
  cognitive_level text,
  difficulty text,
  question_structure text DEFAULT 'SOAL_TUNGGAL'::text NOT NULL,
  group_order integer,
  question_type text NOT NULL,
  question_status text DEFAULT 'DRAFT'::text NOT NULL,
  import_batch_id uuid,
  source_type text DEFAULT 'IMPORT'::text NOT NULL,
  source_reference text,
  usage_rights text DEFAULT 'ORISINAL'::text,
  created_by uuid,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  theme character varying(255),
  topic character varying(255),
  batch_code text,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT questions_pkey PRIMARY KEY (id),
  CONSTRAINT questions_question_code_key UNIQUE (question_code),
  CONSTRAINT questions_cognitive_level_check CHECK ((cognitive_level = ANY (ARRAY['PEMAHAMAN'::text, 'APLIKASI'::text, 'PENALARAN'::text]))),
  CONSTRAINT questions_difficulty_check CHECK ((difficulty = ANY (ARRAY['MUDAH'::text, 'SEDANG'::text, 'SULIT'::text]))),
  CONSTRAINT questions_grade_check CHECK (((grade >= 1) AND (grade <= 12))),
  CONSTRAINT questions_question_status_check CHECK ((question_status = ANY (ARRAY['DRAFT'::text, 'PENDING_REVIEW'::text, 'REVISION_NEEDED'::text, 'APPROVED'::text, 'PUBLISHED'::text, 'ARCHIVED'::text]))),
  CONSTRAINT questions_question_structure_check CHECK ((question_structure = ANY (ARRAY['SOAL_TUNGGAL'::text, 'SOAL_GRUP'::text]))),
  CONSTRAINT questions_question_type_check CHECK ((question_type = ANY (ARRAY['PG_TUNGGAL'::text, 'PGK_MA'::text, 'PGK_KATEGORI'::text]))),
  CONSTRAINT questions_source_type_check CHECK ((source_type = ANY (ARRAY['AI'::text, 'GURU'::text, 'MITRA'::text, 'IMPORT'::text]))),
  CONSTRAINT questions_subject_category_check CHECK ((subject_category = ANY (ARRAY['WAJIB'::text, 'PILIHAN'::text])))
);

CREATE TABLE IF NOT EXISTS public.question_versions (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  question_id uuid NOT NULL,
  version_number integer NOT NULL,
  stimulus_id uuid,
  instruction text,
  question_text text NOT NULL,
  explanation text NOT NULL,
  scoring_rule jsonb DEFAULT '{}'::jsonb NOT NULL,
  content_hash text,
  version_status text DEFAULT 'DRAFT'::text NOT NULL,
  is_current boolean DEFAULT true NOT NULL,
  created_by uuid,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  estimate_minutes numeric DEFAULT 2 NOT NULL,
  clue text,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT question_versions_pkey PRIMARY KEY (id),
  CONSTRAINT question_versions_id_question_id_key UNIQUE (id, question_id),
  CONSTRAINT question_versions_question_id_version_number_key UNIQUE (question_id, version_number),
  CONSTRAINT question_versions_version_number_check CHECK ((version_number > 0)),
  CONSTRAINT question_versions_version_status_check CHECK ((version_status = ANY (ARRAY['DRAFT'::text, 'PENDING_REVIEW'::text, 'REVISION_NEEDED'::text, 'APPROVED'::text, 'PUBLISHED'::text, 'SUPERSEDED'::text])))
);

CREATE TABLE IF NOT EXISTS public.question_options (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  question_version_id uuid NOT NULL,
  option_code text NOT NULL,
  option_text text NOT NULL,
  option_order integer DEFAULT 1 NOT NULL,
  is_correct boolean DEFAULT false NOT NULL,
  explanation text,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT question_options_pkey PRIMARY KEY (id),
  CONSTRAINT question_options_question_version_id_option_code_key UNIQUE (question_version_id, option_code),
  CONSTRAINT question_options_question_version_id_option_order_key UNIQUE (question_version_id, option_order)
);

CREATE TABLE IF NOT EXISTS public.question_category_items (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  question_version_id uuid NOT NULL,
  item_number integer NOT NULL,
  item_text text NOT NULL,
  category_label text NOT NULL,
  correct_category text NOT NULL,
  explanation text,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT question_category_items_pkey PRIMARY KEY (id),
  CONSTRAINT question_category_items_question_version_id_item_number_key UNIQUE (question_version_id, item_number)
);

CREATE TABLE IF NOT EXISTS public.question_reviews (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  question_id uuid NOT NULL,
  question_version_id uuid NOT NULL,
  reviewer_id uuid NOT NULL,
  review_action text NOT NULL,
  review_notes text,
  reviewed_at timestamp with time zone DEFAULT now() NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT question_reviews_pkey PRIMARY KEY (id),
  CONSTRAINT question_reviews_review_action_check CHECK ((review_action = ANY (ARRAY['SUBMIT'::text, 'APPROVE'::text, 'REQUEST_REVISION'::text, 'REJECT'::text, 'COMMENT'::text])))
);

CREATE TABLE IF NOT EXISTS public.question_import_rows (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  batch_id uuid NOT NULL,
  sheet_name text NOT NULL,
  source_row_number integer NOT NULL,
  source_key text,
  raw_data jsonb DEFAULT '{}'::jsonb NOT NULL,
  normalized_data jsonb DEFAULT '{}'::jsonb NOT NULL,
  validation_status text DEFAULT 'PENDING'::text NOT NULL,
  validation_errors jsonb DEFAULT '[]'::jsonb NOT NULL,
  validation_warnings jsonb DEFAULT '[]'::jsonb NOT NULL,
  imported_record_id uuid,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT question_import_rows_pkey PRIMARY KEY (id),
  CONSTRAINT question_import_rows_batch_id_sheet_name_source_row_number_key UNIQUE (batch_id, sheet_name, source_row_number),
  CONSTRAINT question_import_rows_sheet_name_check CHECK ((sheet_name = ANY (ARRAY['MATA_PELAJARAN'::text, 'STIMULUS'::text, 'SOAL'::text, 'RESPON_KUNCI'::text]))),
  CONSTRAINT question_import_rows_source_row_number_check CHECK ((source_row_number >= 1)),
  CONSTRAINT question_import_rows_validation_status_check CHECK ((validation_status = ANY (ARRAY['PENDING'::text, 'VALID'::text, 'WARNING'::text, 'ERROR'::text, 'IMPORTED'::text, 'SKIPPED'::text])))
);

CREATE TABLE IF NOT EXISTS public.exam_attempts (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  user_id uuid NOT NULL,
  education_level text NOT NULL,
  grade integer NOT NULL,
  subject_name text NOT NULL,
  attempt_status text DEFAULT 'IN_PROGRESS'::text NOT NULL,
  duration_minutes integer DEFAULT 60 NOT NULL,
  total_questions integer DEFAULT 0 NOT NULL,
  correct_answers integer,
  score numeric(6,2),
  started_at timestamp with time zone DEFAULT now() NOT NULL,
  submitted_at timestamp with time zone,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  attempt_type character varying(20) NOT NULL,
  tka_code character varying,
  deadline_at timestamp with time zone,
  gamification_app text,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT exam_attempts_pkey PRIMARY KEY (id),
  CONSTRAINT exam_attempts_attempt_status_check CHECK ((attempt_status = ANY (ARRAY['IN_PROGRESS'::text, 'SUBMITTED'::text, 'CANCELLED'::text, 'EXPIRED'::text])))
);

CREATE TABLE IF NOT EXISTS public.exam_attempt_questions (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  attempt_id uuid NOT NULL,
  question_id uuid NOT NULL,
  question_version_id uuid NOT NULL,
  question_order integer NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT exam_attempt_questions_pkey PRIMARY KEY (id),
  CONSTRAINT exam_attempt_questions_attempt_id_question_id_key UNIQUE (attempt_id, question_id),
  CONSTRAINT exam_attempt_questions_attempt_id_question_order_key UNIQUE (attempt_id, question_order)
);

CREATE TABLE IF NOT EXISTS public.exam_attempt_answers (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  attempt_id uuid NOT NULL,
  question_id uuid NOT NULL,
  answer_payload jsonb DEFAULT '{}'::jsonb NOT NULL,
  answered_at timestamp with time zone DEFAULT now() NOT NULL,
  is_timeout boolean DEFAULT false NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT exam_attempt_answers_pkey PRIMARY KEY (id),
  CONSTRAINT exam_attempt_answers_attempt_id_question_id_key UNIQUE (attempt_id, question_id)
);

CREATE TABLE IF NOT EXISTS public.admin_operator_accounts (
  user_id uuid NOT NULL,
  is_active boolean DEFAULT false NOT NULL,
  created_by uuid,
  updated_by uuid,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT admin_operator_accounts_pkey PRIMARY KEY (user_id)
);

CREATE TABLE IF NOT EXISTS public.admin_operator_permissions (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  user_id uuid NOT NULL,
  permission_code text NOT NULL,
  granted_by uuid,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  created_by uuid DEFAULT COALESCE(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid) NOT NULL,
  updated_at timestamp with time zone,
  updated_by uuid,
  is_active boolean DEFAULT true NOT NULL,
  CONSTRAINT admin_operator_permissions_pkey PRIMARY KEY (id),
  CONSTRAINT admin_operator_permissions_user_id_permission_code_key UNIQUE (user_id, permission_code)
);

ALTER TABLE profiles ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE user_global_roles ADD CONSTRAINT user_global_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE school_types ADD CONSTRAINT school_types_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id);

ALTER TABLE schools ADD CONSTRAINT schools_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);
ALTER TABLE schools ADD CONSTRAINT schools_school_type_id_fkey FOREIGN KEY (school_type_id) REFERENCES school_types(id);

ALTER TABLE school_memberships ADD CONSTRAINT school_memberships_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE;
ALTER TABLE school_memberships ADD CONSTRAINT school_memberships_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE classes ADD CONSTRAINT classes_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id);
ALTER TABLE classes ADD CONSTRAINT classes_homeroom_teacher_id_fkey FOREIGN KEY (homeroom_teacher_id) REFERENCES auth.users(id);
ALTER TABLE classes ADD CONSTRAINT classes_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE;

ALTER TABLE subjects ADD CONSTRAINT subjects_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id);

ALTER TABLE school_invites ADD CONSTRAINT school_invites_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);
ALTER TABLE school_invites ADD CONSTRAINT school_invites_onboarding_class_id_fkey FOREIGN KEY (onboarding_class_id) REFERENCES classes(id);
ALTER TABLE school_invites ADD CONSTRAINT school_invites_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE;

ALTER TABLE question_import_batches ADD CONSTRAINT question_import_batches_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id);

ALTER TABLE question_stimuli ADD CONSTRAINT question_stimuli_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id);

ALTER TABLE questions ADD CONSTRAINT questions_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id);
ALTER TABLE questions ADD CONSTRAINT questions_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id);
ALTER TABLE questions ADD CONSTRAINT questions_import_batch_id_fkey FOREIGN KEY (import_batch_id) REFERENCES question_import_batches(id);

ALTER TABLE question_versions ADD CONSTRAINT question_versions_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id);
ALTER TABLE question_versions ADD CONSTRAINT question_versions_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id) ON DELETE RESTRICT;
ALTER TABLE question_versions ADD CONSTRAINT question_versions_stimulus_id_fkey FOREIGN KEY (stimulus_id) REFERENCES question_stimuli(id) ON DELETE RESTRICT;

ALTER TABLE question_options ADD CONSTRAINT question_options_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id) ON DELETE RESTRICT;

ALTER TABLE question_category_items ADD CONSTRAINT question_category_items_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id) ON DELETE RESTRICT;

ALTER TABLE question_reviews ADD CONSTRAINT question_reviews_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id) ON DELETE RESTRICT;
ALTER TABLE question_reviews ADD CONSTRAINT question_reviews_question_version_id_question_id_fkey FOREIGN KEY (question_version_id, question_id) REFERENCES question_versions(id, question_id) ON DELETE RESTRICT;
ALTER TABLE question_reviews ADD CONSTRAINT question_reviews_reviewer_id_fkey FOREIGN KEY (reviewer_id) REFERENCES profiles(id);

ALTER TABLE question_import_rows ADD CONSTRAINT question_import_rows_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES question_import_batches(id) ON DELETE CASCADE;

ALTER TABLE exam_attempts ADD CONSTRAINT exam_attempts_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id);

ALTER TABLE exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_attempt_id_fkey FOREIGN KEY (attempt_id) REFERENCES exam_attempts(id) ON DELETE CASCADE;
ALTER TABLE exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id);
ALTER TABLE exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id);

ALTER TABLE exam_attempt_answers ADD CONSTRAINT exam_attempt_answers_attempt_id_fkey FOREIGN KEY (attempt_id) REFERENCES exam_attempts(id) ON DELETE CASCADE;
ALTER TABLE exam_attempt_answers ADD CONSTRAINT exam_attempt_answers_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id);

ALTER TABLE admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id);
ALTER TABLE admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id);
ALTER TABLE admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE RESTRICT;

ALTER TABLE admin_operator_permissions ADD CONSTRAINT admin_operator_permissions_granted_by_fkey FOREIGN KEY (granted_by) REFERENCES profiles(id);
ALTER TABLE admin_operator_permissions ADD CONSTRAINT admin_operator_permissions_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_memberships_school ON public.school_memberships USING btree (school_id);
CREATE INDEX IF NOT EXISTS idx_memberships_user ON public.school_memberships USING btree (user_id);

CREATE UNIQUE INDEX IF NOT EXISTS idx_classes_id_school_id_unique ON public.classes USING btree (id, school_id);
CREATE INDEX IF NOT EXISTS idx_classes_school ON public.classes USING btree (school_id);

CREATE INDEX IF NOT EXISTS idx_question_stimuli_status ON public.question_stimuli USING btree (stimulus_status);

CREATE INDEX IF NOT EXISTS idx_questions_batch ON public.questions USING btree (import_batch_id);
CREATE INDEX IF NOT EXISTS idx_questions_batch_code ON public.questions USING btree (batch_code) WHERE (batch_code IS NOT NULL);
CREATE INDEX IF NOT EXISTS idx_questions_level_subject ON public.questions USING btree (education_level_id, subject_name);
CREATE INDEX IF NOT EXISTS idx_questions_status ON public.questions USING btree (question_status);
CREATE INDEX IF NOT EXISTS idx_questions_type ON public.questions USING btree (question_type);
CREATE INDEX IF NOT EXISTS questions_created_at_idx ON public.questions USING btree (created_at);
CREATE INDEX IF NOT EXISTS questions_grade_idx ON public.questions USING btree (grade);
CREATE INDEX IF NOT EXISTS questions_question_code_id_idx ON public.questions USING btree (question_code, id);
CREATE INDEX IF NOT EXISTS questions_status_non_archived_idx ON public.questions USING btree (question_status) WHERE (question_status <> 'ARCHIVED'::text);

CREATE UNIQUE INDEX IF NOT EXISTS idx_question_versions_one_current ON public.question_versions USING btree (question_id) WHERE (is_current = true);
CREATE INDEX IF NOT EXISTS idx_question_versions_question ON public.question_versions USING btree (question_id, version_number);
CREATE INDEX IF NOT EXISTS question_versions_question_id_idx ON public.question_versions USING btree (question_id);
CREATE INDEX IF NOT EXISTS question_versions_question_id_status_idx ON public.question_versions USING btree (question_id, version_status);
CREATE INDEX IF NOT EXISTS question_versions_question_id_version_number_desc_idx ON public.question_versions USING btree (question_id, version_number DESC);

CREATE INDEX IF NOT EXISTS question_options_question_version_id_idx ON public.question_options USING btree (question_version_id);
CREATE INDEX IF NOT EXISTS question_options_version_id_order_idx ON public.question_options USING btree (question_version_id, option_order);

CREATE INDEX IF NOT EXISTS question_category_items_question_version_id_idx ON public.question_category_items USING btree (question_version_id);
CREATE INDEX IF NOT EXISTS question_category_items_version_id_idx ON public.question_category_items USING btree (question_version_id, item_number);

CREATE INDEX IF NOT EXISTS idx_question_reviews_question ON public.question_reviews USING btree (question_id, reviewed_at DESC);

CREATE INDEX IF NOT EXISTS idx_import_rows_batch ON public.question_import_rows USING btree (batch_id);
CREATE INDEX IF NOT EXISTS idx_import_rows_sheet ON public.question_import_rows USING btree (batch_id, sheet_name);
CREATE INDEX IF NOT EXISTS idx_import_rows_status ON public.question_import_rows USING btree (batch_id, validation_status);

CREATE INDEX IF NOT EXISTS idx_exam_attempts_user ON public.exam_attempts USING btree (user_id, created_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS uq_exam_attempts_active_user_grade_subject ON public.exam_attempts USING btree (user_id, grade, subject_name, attempt_type) WHERE ((attempt_status = 'IN_PROGRESS'::text) AND ((attempt_type)::text IS DISTINCT FROM 'GAMIFICATION'::text));

CREATE INDEX IF NOT EXISTS exam_attempt_questions_question_id_idx ON public.exam_attempt_questions USING btree (question_id);
CREATE INDEX IF NOT EXISTS idx_exam_attempt_questions_attempt ON public.exam_attempt_questions USING btree (attempt_id, question_order);

CREATE INDEX IF NOT EXISTS idx_exam_attempt_answers_attempt ON public.exam_attempt_answers USING btree (attempt_id);

CREATE INDEX IF NOT EXISTS idx_admin_operator_permissions_user ON public.admin_operator_permissions USING btree (user_id);

COMMENT ON TABLE profiles IS 'Profil aplikasi per akun. Email tidak disimpan di sini; gunakan auth.users.email.';
