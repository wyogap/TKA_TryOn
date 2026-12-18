-- Bootstrap auth (no-op pada Supabase produksi: skema/tabel sudah dimiliki supabase_auth_admin,
-- seluruh pernyataan di bawah memakai IF NOT EXISTS agar aman di-rerun di mana pun).
-- Diperlukan supaya skrip fresh-database ini dapat dieksekusi utuh pada lingkungan uji PGlite.
CREATE SCHEMA IF NOT EXISTS auth;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon') THEN
    CREATE ROLE anon NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'service_role') THEN
    CREATE ROLE service_role NOLOGIN;
  END IF;
END;
$$;
CREATE TABLE IF NOT EXISTS auth.users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  aud varchar(255),
  role varchar(255),
  email varchar(255) UNIQUE,
  encrypted_password varchar(255),
  email_confirmed_at timestamptz,
  raw_app_meta_data jsonb,
  raw_user_meta_data jsonb,
  confirmation_token varchar(255),
  recovery_token varchar(255),
  is_sso_user boolean DEFAULT false,
  deleted_at timestamptz,
  banned_until timestamptz,
  last_sign_in_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
-- Tambahan kolom untuk database uji yang tabel auth.users-nya dibuat versi sebelumnya.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'auth' AND c.relname = 'users'
      AND pg_catalog.pg_get_userbyid(c.relowner) = CURRENT_USER::text
  ) THEN
    ALTER TABLE auth.users ADD COLUMN IF NOT EXISTS deleted_at timestamptz;
    ALTER TABLE auth.users ADD COLUMN IF NOT EXISTS banned_until timestamptz;
    ALTER TABLE auth.users ADD COLUMN IF NOT EXISTS last_sign_in_at timestamptz;
  END IF;
END
$$;
CREATE TABLE IF NOT EXISTS auth.emails (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email varchar(255),
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
CREATE TABLE IF NOT EXISTS auth.identities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  provider_id text,
  provider text,
  identity_data jsonb,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);


CREATE SCHEMA IF NOT EXISTS private;
CREATE SCHEMA IF NOT EXISTS storage;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Kerangka storage.buckets/objects untuk database uji in-memory. Pada Supabase
-- produksi keduanya sudah ada sehingga IF NOT EXISTS hanya memberi NOTICE.
-- storage.foldername() adalah helper bawaan Supabase Storage; dibuat bersyarat
-- agar policy avatar dapat dibentuk pada database uji.
DO $$
BEGIN
  IF to_regprocedure('storage.foldername(text)') IS NULL THEN
    EXECUTE 'CREATE FUNCTION storage.foldername(name text) RETURNS text[] LANGUAGE sql IMMUTABLE AS $fn$ SELECT string_to_array(name, ''/'') $fn$';
  END IF;
END
$$;
CREATE TABLE IF NOT EXISTS storage.buckets (
  id text PRIMARY KEY,
  name text NOT NULL,
  owner uuid,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  public boolean DEFAULT false,
  avif_autodetection boolean DEFAULT false,
  file_size_limit bigint,
  allowed_mime_types text[]
);

CREATE TABLE IF NOT EXISTS storage.objects (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bucket_id text REFERENCES storage.buckets(id),
  owner uuid,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  last_accessed_at timestamptz DEFAULT now(),
  metadata jsonb,
  name text,
  version text,
  user_metadata jsonb
);

-- Stub fungsi auth bila belum disediakan (pada Supabase produksi fungsi ini sudah
-- ada, sehingga blok ini tidak melakukan apa-apa). Diperlukan agar DEFAULT
-- COALESCE(auth.uid(), ...) dapat dibuat pada database uji in-memory.
DO $$
BEGIN
  IF to_regprocedure('auth.uid()') IS NULL THEN
    EXECUTE 'CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $q$ SELECT NULLIF(current_setting(''request.jwt.claim.sub'', true), '''')::uuid $q$';
  END IF;
  IF to_regprocedure('auth.role()') IS NULL THEN
    EXECUTE 'CREATE FUNCTION auth.role() RETURNS text LANGUAGE sql STABLE AS $q$ SELECT COALESCE(NULLIF(current_setting(''request.jwt.claim.role'', true), ''''), ''anon'') $q$';
  END IF;
  IF to_regprocedure('auth.email()') IS NULL THEN
    EXECUTE 'CREATE FUNCTION auth.email() RETURNS text LANGUAGE sql STABLE AS $q$ SELECT NULLIF(current_setting(''request.jwt.claim.email'', true), '''') $q$';
  END IF;
  IF to_regprocedure('auth.jwt()') IS NULL THEN
    EXECUTE 'CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $q$ SELECT COALESCE(NULLIF(current_setting(''request.jwt.claims'', true), ''''), ''{}'')::jsonb $q$';
  END IF;
END
$$;

-- ---------------------------------------------------------------------------
-- 00. TABEL INTI (DDL resmi, diekspor dari database produksi Supabase
--     memakai docs/database/90-dump-core-tables.sql, 2026-12-17).
--     Constraint dibuat bersyarat agar file ini aman dijalankan ulang.
-- ---------------------------------------------------------------------------

-- Kolom email profiles sudah dihapus (email hanya dari auth.users); pastikan index lama ikut dihapus.
DROP INDEX IF EXISTS public.profiles_email_unique;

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

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'profiles_id_fkey' AND conrelid = 'public.profiles'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.profiles ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.profiles ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'user_global_roles_user_id_fkey' AND conrelid = 'public.user_global_roles'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.user_global_roles ADD CONSTRAINT user_global_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.user_global_roles ADD CONSTRAINT user_global_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'school_types_education_level_id_fkey' AND conrelid = 'public.school_types'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.school_types ADD CONSTRAINT school_types_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.school_types ADD CONSTRAINT school_types_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'schools_created_by_fkey' AND conrelid = 'public.schools'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.schools ADD CONSTRAINT schools_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.schools ADD CONSTRAINT schools_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'schools_school_type_id_fkey' AND conrelid = 'public.schools'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.schools ADD CONSTRAINT schools_school_type_id_fkey FOREIGN KEY (school_type_id) REFERENCES school_types(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.schools ADD CONSTRAINT schools_school_type_id_fkey FOREIGN KEY (school_type_id) REFERENCES school_types(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'school_memberships_school_id_fkey' AND conrelid = 'public.school_memberships'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.school_memberships ADD CONSTRAINT school_memberships_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.school_memberships ADD CONSTRAINT school_memberships_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'school_memberships_user_id_fkey' AND conrelid = 'public.school_memberships'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.school_memberships ADD CONSTRAINT school_memberships_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.school_memberships ADD CONSTRAINT school_memberships_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'classes_education_level_id_fkey' AND conrelid = 'public.classes'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.classes ADD CONSTRAINT classes_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.classes ADD CONSTRAINT classes_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'classes_homeroom_teacher_id_fkey' AND conrelid = 'public.classes'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.classes ADD CONSTRAINT classes_homeroom_teacher_id_fkey FOREIGN KEY (homeroom_teacher_id) REFERENCES auth.users(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.classes ADD CONSTRAINT classes_homeroom_teacher_id_fkey FOREIGN KEY (homeroom_teacher_id) REFERENCES auth.users(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'classes_school_id_fkey' AND conrelid = 'public.classes'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.classes ADD CONSTRAINT classes_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.classes ADD CONSTRAINT classes_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'subjects_education_level_id_fkey' AND conrelid = 'public.subjects'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.subjects ADD CONSTRAINT subjects_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.subjects ADD CONSTRAINT subjects_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'school_invites_created_by_fkey' AND conrelid = 'public.school_invites'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.school_invites ADD CONSTRAINT school_invites_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.school_invites ADD CONSTRAINT school_invites_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'school_invites_onboarding_class_id_fkey' AND conrelid = 'public.school_invites'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.school_invites ADD CONSTRAINT school_invites_onboarding_class_id_fkey FOREIGN KEY (onboarding_class_id) REFERENCES classes(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.school_invites ADD CONSTRAINT school_invites_onboarding_class_id_fkey FOREIGN KEY (onboarding_class_id) REFERENCES classes(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'school_invites_school_id_fkey' AND conrelid = 'public.school_invites'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.school_invites ADD CONSTRAINT school_invites_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.school_invites ADD CONSTRAINT school_invites_school_id_fkey FOREIGN KEY (school_id) REFERENCES schools(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_import_batches_created_by_fkey' AND conrelid = 'public.question_import_batches'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_import_batches ADD CONSTRAINT question_import_batches_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_import_batches ADD CONSTRAINT question_import_batches_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_stimuli_created_by_fkey' AND conrelid = 'public.question_stimuli'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_stimuli ADD CONSTRAINT question_stimuli_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_stimuli ADD CONSTRAINT question_stimuli_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'questions_created_by_fkey' AND conrelid = 'public.questions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.questions ADD CONSTRAINT questions_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.questions ADD CONSTRAINT questions_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'questions_education_level_id_fkey' AND conrelid = 'public.questions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.questions ADD CONSTRAINT questions_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.questions ADD CONSTRAINT questions_education_level_id_fkey FOREIGN KEY (education_level_id) REFERENCES education_levels(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'questions_import_batch_id_fkey' AND conrelid = 'public.questions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.questions ADD CONSTRAINT questions_import_batch_id_fkey FOREIGN KEY (import_batch_id) REFERENCES question_import_batches(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.questions ADD CONSTRAINT questions_import_batch_id_fkey FOREIGN KEY (import_batch_id) REFERENCES question_import_batches(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_versions_created_by_fkey' AND conrelid = 'public.question_versions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_versions ADD CONSTRAINT question_versions_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_versions ADD CONSTRAINT question_versions_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_versions_question_id_fkey' AND conrelid = 'public.question_versions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_versions ADD CONSTRAINT question_versions_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id) ON DELETE RESTRICT';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_versions ADD CONSTRAINT question_versions_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id) ON DELETE RESTRICT NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_versions_stimulus_id_fkey' AND conrelid = 'public.question_versions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_versions ADD CONSTRAINT question_versions_stimulus_id_fkey FOREIGN KEY (stimulus_id) REFERENCES question_stimuli(id) ON DELETE RESTRICT';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_versions ADD CONSTRAINT question_versions_stimulus_id_fkey FOREIGN KEY (stimulus_id) REFERENCES question_stimuli(id) ON DELETE RESTRICT NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_options_question_version_id_fkey' AND conrelid = 'public.question_options'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_options ADD CONSTRAINT question_options_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id) ON DELETE RESTRICT';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_options ADD CONSTRAINT question_options_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id) ON DELETE RESTRICT NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_category_items_question_version_id_fkey' AND conrelid = 'public.question_category_items'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_category_items ADD CONSTRAINT question_category_items_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id) ON DELETE RESTRICT';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_category_items ADD CONSTRAINT question_category_items_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id) ON DELETE RESTRICT NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_reviews_question_id_fkey' AND conrelid = 'public.question_reviews'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_reviews ADD CONSTRAINT question_reviews_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id) ON DELETE RESTRICT';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_reviews ADD CONSTRAINT question_reviews_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id) ON DELETE RESTRICT NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_reviews_question_version_id_question_id_fkey' AND conrelid = 'public.question_reviews'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_reviews ADD CONSTRAINT question_reviews_question_version_id_question_id_fkey FOREIGN KEY (question_version_id, question_id) REFERENCES question_versions(id, question_id) ON DELETE RESTRICT';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_reviews ADD CONSTRAINT question_reviews_question_version_id_question_id_fkey FOREIGN KEY (question_version_id, question_id) REFERENCES question_versions(id, question_id) ON DELETE RESTRICT NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_reviews_reviewer_id_fkey' AND conrelid = 'public.question_reviews'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_reviews ADD CONSTRAINT question_reviews_reviewer_id_fkey FOREIGN KEY (reviewer_id) REFERENCES profiles(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_reviews ADD CONSTRAINT question_reviews_reviewer_id_fkey FOREIGN KEY (reviewer_id) REFERENCES profiles(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'question_import_rows_batch_id_fkey' AND conrelid = 'public.question_import_rows'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.question_import_rows ADD CONSTRAINT question_import_rows_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES question_import_batches(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.question_import_rows ADD CONSTRAINT question_import_rows_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES question_import_batches(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'exam_attempts_user_id_fkey' AND conrelid = 'public.exam_attempts'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.exam_attempts ADD CONSTRAINT exam_attempts_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.exam_attempts ADD CONSTRAINT exam_attempts_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'exam_attempt_questions_attempt_id_fkey' AND conrelid = 'public.exam_attempt_questions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_attempt_id_fkey FOREIGN KEY (attempt_id) REFERENCES exam_attempts(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_attempt_id_fkey FOREIGN KEY (attempt_id) REFERENCES exam_attempts(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'exam_attempt_questions_question_id_fkey' AND conrelid = 'public.exam_attempt_questions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'exam_attempt_questions_question_version_id_fkey' AND conrelid = 'public.exam_attempt_questions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.exam_attempt_questions ADD CONSTRAINT exam_attempt_questions_question_version_id_fkey FOREIGN KEY (question_version_id) REFERENCES question_versions(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'exam_attempt_answers_attempt_id_fkey' AND conrelid = 'public.exam_attempt_answers'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.exam_attempt_answers ADD CONSTRAINT exam_attempt_answers_attempt_id_fkey FOREIGN KEY (attempt_id) REFERENCES exam_attempts(id) ON DELETE CASCADE';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.exam_attempt_answers ADD CONSTRAINT exam_attempt_answers_attempt_id_fkey FOREIGN KEY (attempt_id) REFERENCES exam_attempts(id) ON DELETE CASCADE NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'exam_attempt_answers_question_id_fkey' AND conrelid = 'public.exam_attempt_answers'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.exam_attempt_answers ADD CONSTRAINT exam_attempt_answers_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.exam_attempt_answers ADD CONSTRAINT exam_attempt_answers_question_id_fkey FOREIGN KEY (question_id) REFERENCES questions(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'admin_operator_accounts_created_by_fkey' AND conrelid = 'public.admin_operator_accounts'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'admin_operator_accounts_updated_by_fkey' AND conrelid = 'public.admin_operator_accounts'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'admin_operator_accounts_user_id_fkey' AND conrelid = 'public.admin_operator_accounts'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE RESTRICT';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.admin_operator_accounts ADD CONSTRAINT admin_operator_accounts_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE RESTRICT NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'admin_operator_permissions_granted_by_fkey' AND conrelid = 'public.admin_operator_permissions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.admin_operator_permissions ADD CONSTRAINT admin_operator_permissions_granted_by_fkey FOREIGN KEY (granted_by) REFERENCES profiles(id)';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.admin_operator_permissions ADD CONSTRAINT admin_operator_permissions_granted_by_fkey FOREIGN KEY (granted_by) REFERENCES profiles(id) NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint WHERE conname = 'admin_operator_permissions_user_id_fkey' AND conrelid = 'public.admin_operator_permissions'::regclass) THEN
    BEGIN
      EXECUTE 'ALTER TABLE public.admin_operator_permissions ADD CONSTRAINT admin_operator_permissions_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE RESTRICT';
    EXCEPTION WHEN others THEN
      BEGIN EXECUTE 'ALTER TABLE public.admin_operator_permissions ADD CONSTRAINT admin_operator_permissions_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE RESTRICT NOT VALID'; EXCEPTION WHEN others THEN NULL; END;
    END;
  END IF;
END
$fk$;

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

-- Indeks sesi-aktif kanonik (sesuai migration-active-index-exclude-gamification.sql):
-- hanya satu attempt IN_PROGRESS per user/grade/mapel di luar sesi game.
-- Indeks sesi-aktif kanonik (sesuai migration-active-index-exclude-gamification.sql):
-- hanya satu attempt IN_PROGRESS per user/grade/mapel di luar sesi game.
CREATE UNIQUE INDEX IF NOT EXISTS uq_exam_attempts_active_user_grade_subject ON public.exam_attempts USING btree (user_id, grade, subject_name) WHERE ((attempt_status = 'IN_PROGRESS'::text) AND ((attempt_type)::text IS DISTINCT FROM 'GAMIFICATION'::text));

-- Konvergen otomatis untuk database yang masih memakai bentuk indeks lama
-- (constraint-backed atau dengan klausa gamification_app). Disalin verbatim dari
-- docs/database/migration-active-index-exclude-gamification.sql (versi kanonik).
DO $$
DECLARE
  idx_name text := 'uq_exam_attempts_active_user_grade_subject';
  legacy record;
  after text;
BEGIN
  SELECT c.oid AS indexoid, c.relname AS indexname, i.indisunique, i.indisvalid,
         pg_get_indexdef(i.indexrelid) AS ddl,
         pg_get_expr(i.indpred, i.indrelid) AS predicate,
         EXISTS(SELECT 1 FROM pg_constraint k WHERE k.conindid = i.indexrelid) AS constrained
    INTO legacy
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
   WHERE i.indrelid = 'public.exam_attempts'::regclass AND c.relname = idx_name;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Indeks public.% tidak ditemukan pada public.exam_attempts', idx_name
      USING ERRCODE = 'P0001';
  END IF;

  RAISE NOTICE 'SEBELUM : %', legacy.ddl;
  RAISE NOTICE 'BENTUK  : unique=% valid=% partial=% constraint_backed=%',
    legacy.indisunique, legacy.indisvalid, legacy.predicate IS NOT NULL, legacy.constrained;

  IF NOT legacy.indisunique OR NOT legacy.indisvalid THEN
    RAISE EXCEPTION 'Bentuk indeks tak terduga (non-unique/invalid); perlu tinjauan operator, tidak diubah'
      USING ERRCODE = 'P0001';
  END IF;

  -- Sudah dalam target state: tidak ada yang diubah, cukup diulang dengan aman.
  IF legacy.predicate IS NOT NULL
     AND position('GAMIFICATION' IN upper(legacy.predicate)) > 0
     AND position('GAMIFICATION_APP' IN upper(legacy.predicate)) = 0 THEN
    RAISE NOTICE 'Indeks sudah pada target state (exclude attempt_type GAMIFICATION); tidak ada perubahan.';
    RETURN;
  END IF;

  IF legacy.constrained THEN
    EXECUTE format('ALTER TABLE public.exam_attempts DROP CONSTRAINT %I', legacy.indexname);
    RAISE NOTICE 'CONSTRAINT % dihapus (pengganti: unique index partial).', legacy.indexname;
  ELSE
    EXECUTE format('DROP INDEX public.%I', legacy.indexname);
    RAISE NOTICE 'INDEX % dihapus.', legacy.indexname;
  END IF;

  EXECUTE 'CREATE UNIQUE INDEX ' || quote_ident(idx_name) || ' ON public.exam_attempts'
    || ' USING btree (user_id, grade, subject_name)'
    || ' WHERE ((attempt_status = ''IN_PROGRESS''::text)'
    || ' AND (attempt_type IS DISTINCT FROM ''GAMIFICATION''::text))';

  SELECT pg_get_indexdef(i.indexrelid) INTO after
    FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
   WHERE i.indrelid = 'public.exam_attempts'::regclass AND c.relname = idx_name;

  IF after IS NULL
     OR position('GAMIFICATION' IN upper(after)) = 0
     OR position('attempt_status' IN lower(after)) = 0 THEN
    RAISE EXCEPTION 'Rebuild gagal: target state tidak terbentuk. Transaksi dibatalkan.'
      USING ERRCODE = 'P0001';
  END IF;

  RAISE NOTICE 'SESUDAH : %', after;
END $$;

NOTIFY pgrst, 'reload schema';

CREATE INDEX IF NOT EXISTS exam_attempt_questions_question_id_idx ON public.exam_attempt_questions USING btree (question_id);

CREATE INDEX IF NOT EXISTS idx_exam_attempt_questions_attempt ON public.exam_attempt_questions USING btree (attempt_id, question_order);

CREATE INDEX IF NOT EXISTS idx_exam_attempt_answers_attempt ON public.exam_attempt_answers USING btree (attempt_id);

CREATE INDEX IF NOT EXISTS idx_admin_operator_permissions_user ON public.admin_operator_permissions USING btree (user_id);

COMMENT ON TABLE profiles IS 'Profil aplikasi per akun. Email tidak disimpan di sini; gunakan auth.users.email.';


-- ============================================================
-- 01. Schema: Tables, Sequences, Indexes
-- Consolidated fresh-database script
-- ============================================================

-- 1. QUESTIONS: SOAL-<6 digit>
CREATE SEQUENCE IF NOT EXISTS public.seq_questions START WITH 10001 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

-- 2. QUESTION_STIMULI: STIM-<6 digit>
CREATE SEQUENCE IF NOT EXISTS public.seq_question_stimuli START WITH 10001 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

-- 3. TKA_CONFIGURATIONS: TKA-<4 digit>
CREATE SEQUENCE IF NOT EXISTS public.seq_tka_configurations START WITH 1001 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

-- 4. TRYOUTS: TRYOUT-<4 digit>
CREATE SEQUENCE IF NOT EXISTS public.seq_tryouts START WITH 1001 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS public.question_archive_audit (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 question_id uuid NOT NULL UNIQUE REFERENCES public.questions(id) ON DELETE RESTRICT,
 actor_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 5 AND 2000),
 previous_status text NOT NULL CHECK(previous_status<>'ARCHIVED'),
 latest_version_id uuid REFERENCES public.question_versions(id) ON DELETE RESTRICT,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);


CREATE TABLE IF NOT EXISTS public.question_workflow_audit (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 question_id uuid NOT NULL REFERENCES public.questions(id),
 question_version_id uuid NOT NULL REFERENCES public.question_versions(id),
 actor_id uuid NOT NULL REFERENCES auth.users(id),
 action text NOT NULL CHECK(action IN ('REVIEW','APPROVE','REQUEST_REVISION','PUBLISH')),
 notes text NOT NULL CHECK(length(btrim(notes)) BETWEEN 5 AND 4000),
 created_at timestamptz NOT NULL DEFAULT now()
);

-- Create the requested motivational quotes table.
-- Safe to run repeatedly in Supabase SQL Editor.
-- The primary key also guarantees uniqueness of id.


CREATE TABLE IF NOT EXISTS public.motivational_quotes (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  quote varchar(255) NOT NULL,
  source varchar(255),
  reference varchar(255),
  CONSTRAINT motivational_quotes_pkey PRIMARY KEY (id)
);


CREATE TABLE IF NOT EXISTS public.subject_topics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subject_code varchar(20) NOT NULL,
  theme varchar(255) NOT NULL,
  topic varchar(255) NOT NULL,
  syllabus varchar(255),
  icon text,
  learning_material text,
  learning_material_url text
);


CREATE TABLE IF NOT EXISTS public.tka_configurations (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  tka_code varchar(50) NOT NULL,
  education_level varchar(10) NOT NULL,
  subject_code varchar(20) NOT NULL,
  total_questions integer NOT NULL,
  duration_minutes integer NOT NULL,
  type varchar(10) NOT NULL DEFAULT 'RANDOM',
  syllabus varchar(50),
  is_default smallint NOT NULL DEFAULT 0,
  CONSTRAINT tka_configurations_pkey PRIMARY KEY (id),
  CONSTRAINT tka_configurations_tka_code_key UNIQUE (tka_code)
);


CREATE TABLE IF NOT EXISTS public.tka_question_set (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  tka_code varchar(50) NOT NULL,
  question_code varchar(50) NOT NULL,
  CONSTRAINT tka_question_set_pkey PRIMARY KEY (id)
);


CREATE TABLE IF NOT EXISTS public.tka_question_config (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  tka_code varchar(50) NOT NULL,
  theme varchar(255) NOT NULL,
  topic varchar(255) NOT NULL,
  no_of_questions integer NOT NULL DEFAULT 1,
  CONSTRAINT tka_question_config_pkey PRIMARY KEY (id)
);


CREATE TABLE IF NOT EXISTS public.school_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  school_id uuid NOT NULL REFERENCES public.schools(id),
  class_id uuid NOT NULL REFERENCES public.classes(id),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 3 AND 160),
  subject_name text NOT NULL CHECK (length(btrim(subject_name)) BETWEEN 1 AND 100),
  grade integer NOT NULL CHECK (grade IN (6,9)),
  question_count integer NOT NULL CHECK (question_count BETWEEN 1 AND 100),
  duration_minutes integer NOT NULL CHECK (duration_minutes BETWEEN 1 AND 240),
  opens_at timestamptz NOT NULL,
  due_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','published','cancelled')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (due_at >= opens_at + duration_minutes * interval '1 minute')
);


CREATE TABLE IF NOT EXISTS public.school_assignment_questions (
  assignment_id uuid NOT NULL REFERENCES public.school_assignments(id),
  question_id uuid NOT NULL REFERENCES public.questions(id),
  question_version_id uuid NOT NULL REFERENCES public.question_versions(id),
  question_order integer NOT NULL CHECK (question_order > 0),
  PRIMARY KEY (assignment_id, question_id),
  UNIQUE (assignment_id, question_order)
);


CREATE TABLE IF NOT EXISTS public.school_assignment_recipients (
  assignment_id uuid NOT NULL REFERENCES public.school_assignments(id),
  user_id uuid NOT NULL REFERENCES auth.users(id),
  attempt_id uuid UNIQUE REFERENCES public.exam_attempts(id),
  PRIMARY KEY (assignment_id, user_id)
);


CREATE TABLE IF NOT EXISTS public.school_applications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  applicant_id uuid NOT NULL REFERENCES auth.users(id),
  school_name text NOT NULL CHECK(length(school_name) BETWEEN 3 AND 160),
  npsn text NOT NULL CHECK(npsn ~ '^[0-9]{8}$'),
  school_type_id text NOT NULL REFERENCES public.school_types(id),
  address text NOT NULL CHECK(length(address) BETWEEN 3 AND 500),
  city text NOT NULL CHECK(length(city) BETWEEN 2 AND 100),
  province text NOT NULL CHECK(length(province) BETWEEN 2 AND 100),
  teacher_name text NOT NULL CHECK(length(teacher_name) BETWEEN 2 AND 160),
  teacher_position text NOT NULL CHECK(length(teacher_position) BETWEEN 2 AND 100),
  contact_phone text NOT NULL CHECK(length(contact_phone) BETWEEN 6 AND 30),
  authorization_confirmed boolean NOT NULL CHECK(authorization_confirmed),
  status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','rejected')),
  school_id uuid REFERENCES public.schools(id),
  reviewed_by uuid REFERENCES auth.users(id), review_note text CHECK(length(review_note)<=2000),
  created_at timestamptz NOT NULL DEFAULT now(), reviewed_at timestamptz,
  CHECK((status='approved')=(school_id IS NOT NULL))
);


CREATE TABLE IF NOT EXISTS public.school_onboarding_settings (
  school_id uuid PRIMARY KEY REFERENCES public.schools(id),
  primary_user_id uuid REFERENCES auth.users(id),
  application_id uuid UNIQUE REFERENCES public.school_applications(id),
  contact_phone text CHECK(length(contact_phone)<=30)
);


CREATE TABLE IF NOT EXISTS public.school_invite_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  invite_id uuid NOT NULL REFERENCES public.school_invites(id),
  school_id uuid NOT NULL REFERENCES public.schools(id),
  class_id uuid NOT NULL REFERENCES public.classes(id),
  user_id uuid NOT NULL REFERENCES auth.users(id),
  status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','rejected','deactivated')),
  created_at timestamptz NOT NULL DEFAULT now(), reviewed_at timestamptz,
  UNIQUE(invite_id,user_id)
);


CREATE TABLE IF NOT EXISTS public.school_coordinator_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), school_id uuid NOT NULL REFERENCES public.schools(id),
  from_user_id uuid REFERENCES auth.users(id), target_email text NOT NULL CHECK(length(target_email) BETWEEN 3 AND 254),
  proposed_by uuid NOT NULL REFERENCES auth.users(id),
  recovery boolean NOT NULL DEFAULT false, reason text CHECK(length(reason)<=2000),
  status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','accepted','cancelled')),
  expires_at timestamptz NOT NULL DEFAULT now()+interval '7 days',
  accepted_by uuid REFERENCES auth.users(id), created_at timestamptz NOT NULL DEFAULT now(), resolved_at timestamptz
);


CREATE TABLE IF NOT EXISTS public.school_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), school_id uuid NOT NULL REFERENCES public.schools(id),
  sender_id uuid NOT NULL REFERENCES auth.users(id), recipient_id uuid REFERENCES auth.users(id),
  body text NOT NULL CHECK(length(body) BETWEEN 1 AND 5000),
  platform_origin boolean NOT NULL DEFAULT false, created_at timestamptz NOT NULL DEFAULT now()
);


CREATE TABLE IF NOT EXISTS public.school_message_reads (
  message_id uuid NOT NULL REFERENCES public.school_messages(id), user_id uuid NOT NULL REFERENCES auth.users(id),
  read_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(message_id,user_id)
);


CREATE TABLE IF NOT EXISTS public.school_support_tickets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), school_id uuid NOT NULL REFERENCES public.schools(id),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  subject text NOT NULL CHECK(length(subject) BETWEEN 3 AND 160),
  body text NOT NULL CHECK(length(body) BETWEEN 1 AND 5000),
  forwarded_message_id uuid REFERENCES public.school_messages(id),
  status text NOT NULL DEFAULT 'open' CHECK(status IN ('open','closed')), created_at timestamptz NOT NULL DEFAULT now()
);


CREATE TABLE IF NOT EXISTS public.school_ticket_replies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), ticket_id uuid NOT NULL REFERENCES public.school_support_tickets(id),
  sender_id uuid NOT NULL REFERENCES auth.users(id), body text NOT NULL CHECK(length(body) BETWEEN 1 AND 5000),
  platform_origin boolean NOT NULL DEFAULT false, created_at timestamptz NOT NULL DEFAULT now()
);


CREATE TABLE IF NOT EXISTS public.school_onboarding_audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  actor_id uuid, table_name text NOT NULL, row_id text NOT NULL, operation text NOT NULL,
  old_data jsonb, new_data jsonb, created_at timestamptz NOT NULL DEFAULT now()
);


CREATE TABLE IF NOT EXISTS public.a02_sources (
  code text PRIMARY KEY CHECK(length(btrim(code)) BETWEEN 1 AND 100), title text NOT NULL,
  url text NOT NULL CHECK(url ~ '^https://'), sha256 text NOT NULL CHECK(sha256 ~ '^[a-f0-9]{64}$'),
  issued_on date, verified_at timestamptz NOT NULL, evidence text NOT NULL, active boolean NOT NULL DEFAULT true
);


CREATE TABLE IF NOT EXISTS public.a02_taxonomy_versions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), code text NOT NULL UNIQUE, grade integer NOT NULL CHECK(grade IN(6,9)),
 subject_name text NOT NULL CHECK(subject_name IN('Bahasa Indonesia','Matematika')), source_code text NOT NULL REFERENCES public.a02_sources(code),
 pdf_pages text NOT NULL CHECK(length(btrim(pdf_pages))>0), status text NOT NULL DEFAULT 'draft' CHECK(status IN('draft','active','inactive')),
 revision integer NOT NULL DEFAULT 1 CHECK(revision>0), created_by uuid REFERENCES public.profiles(id), created_at timestamptz NOT NULL DEFAULT now()
);


CREATE TABLE IF NOT EXISTS public.a02_taxonomy_nodes (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), taxonomy_id uuid NOT NULL REFERENCES public.a02_taxonomy_versions(id),
 code text NOT NULL, dimension text NOT NULL CHECK(dimension IN('math_domain','math_subdomain','reading_competency','reading_subcompetency','text_type','competency','indicator','cognitive_level','topic')),
 label text NOT NULL CHECK(length(btrim(label)) BETWEEN 1 AND 1000), parent_id uuid REFERENCES public.a02_taxonomy_nodes(id),
 pdf_pages text NOT NULL CHECK(length(btrim(pdf_pages))>0), active boolean NOT NULL DEFAULT true, revision integer NOT NULL DEFAULT 1,
 UNIQUE(taxonomy_id,code)
);


CREATE TABLE IF NOT EXISTS public.a02_classifications (
 version_id uuid PRIMARY KEY REFERENCES public.question_versions(id), taxonomy_id uuid NOT NULL REFERENCES public.a02_taxonomy_versions(id),
 topic_id uuid NOT NULL REFERENCES public.a02_taxonomy_nodes(id), node_ids uuid[] NOT NULL,
 snapshot jsonb NOT NULL, revision integer NOT NULL DEFAULT 1, updated_by uuid NOT NULL REFERENCES public.profiles(id), updated_at timestamptz NOT NULL DEFAULT now()
);


CREATE TABLE IF NOT EXISTS public.a02_editorial_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), question_id uuid NOT NULL REFERENCES public.questions(id),
 version_id uuid NOT NULL REFERENCES public.question_versions(id), action text NOT NULL CHECK(action IN('submit','approve','request_revision','publish','archive')),
 actor_id uuid NOT NULL REFERENCES public.profiles(id), note text NOT NULL, created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);


CREATE TABLE IF NOT EXISTS public.a02_blueprints (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), code text NOT NULL, version integer NOT NULL CHECK(version>0),
 taxonomy_id uuid NOT NULL REFERENCES public.a02_taxonomy_versions(id), mode text NOT NULL CHECK(mode IN('simulation','mission')),
 total_questions integer CHECK(total_questions BETWEEN 1 AND 100), duration_minutes integer CHECK(duration_minutes BETWEEN 1 AND 240),
 topic_counts jsonb NOT NULL DEFAULT '[]', status text NOT NULL DEFAULT 'pending_validation' CHECK(status IN('pending_validation','active','inactive')),
 policy_kind text NOT NULL CHECK(policy_kind IN('product','official')), official_evidence text, revision integer NOT NULL DEFAULT 1,
 created_by uuid REFERENCES public.profiles(id), created_at timestamptz NOT NULL DEFAULT now(), UNIQUE(code,version),
 CHECK(policy_kind<>'official' OR status<>'active' OR length(btrim(official_evidence))>20),
 CHECK(status<>'active' OR (total_questions IS NOT NULL AND duration_minutes IS NOT NULL))
);


CREATE TABLE IF NOT EXISTS public.a02_business_settings (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), manager_whatsapp text CHECK(manager_whatsapp ~ '^\+628[1-9][0-9]{7,10}$'),
 individual_price_label text NOT NULL DEFAULT 'Hubungi pengelola', school_price_label text NOT NULL DEFAULT 'Hubungi pengelola',
 individual_template text NOT NULL DEFAULT 'Saya ingin informasi langganan individu.', school_template text NOT NULL DEFAULT 'Saya ingin informasi langganan sekolah.',
 legacy_start_enforcement boolean NOT NULL DEFAULT false, revision integer NOT NULL DEFAULT 1
);


CREATE TABLE IF NOT EXISTS public.a02_subscriptions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid UNIQUE REFERENCES public.profiles(id), school_id uuid UNIQUE REFERENCES public.schools(id),
 status text NOT NULL CHECK(status IN('none','pending','active','inactive')), expires_at timestamptz, revision integer NOT NULL DEFAULT 1,
 updated_by uuid NOT NULL REFERENCES public.profiles(id), updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 CHECK((user_id IS NULL)<>(school_id IS NULL))
);


CREATE TABLE IF NOT EXISTS public.a02_subscription_audit (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subscription_id uuid NOT NULL REFERENCES public.a02_subscriptions(id),
 actor_id uuid NOT NULL REFERENCES public.profiles(id), old_data jsonb, new_data jsonb NOT NULL, reason text NOT NULL, created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);


CREATE TABLE IF NOT EXISTS public.a02_subscription_requests (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL REFERENCES public.profiles(id), school_id uuid REFERENCES public.schools(id),
 status text NOT NULL DEFAULT 'pending' CHECK(status IN('pending','closed')), created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);


CREATE TABLE IF NOT EXISTS public.learning_subscriptions (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid UNIQUE REFERENCES public.profiles(id),
 school_id uuid UNIQUE REFERENCES public.schools(id), active boolean NOT NULL DEFAULT false,
 expires_at timestamptz, revision integer NOT NULL DEFAULT 1, updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 updated_by uuid NOT NULL REFERENCES public.profiles(id), CHECK ((user_id IS NULL) <> (school_id IS NULL))
);


CREATE TABLE IF NOT EXISTS public.learning_subscription_audit (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subscription_id uuid NOT NULL REFERENCES public.learning_subscriptions(id),
 actor_id uuid NOT NULL REFERENCES public.profiles(id), reason text NOT NULL, old_data jsonb, new_data jsonb NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);


CREATE TABLE IF NOT EXISTS public.learning_packages (
 id uuid PRIMARY KEY, user_id uuid NOT NULL REFERENCES public.profiles(id), mode text NOT NULL CHECK(mode IN ('simulation','mission')),
 grade integer NOT NULL, subjects text[] NOT NULL, question_count integer NOT NULL, duration_minutes integer NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(), expires_at timestamptz NOT NULL DEFAULT clock_timestamp()+interval '24 hours'
);


CREATE TABLE IF NOT EXISTS public.learning_package_attempts (
 package_id uuid NOT NULL REFERENCES public.learning_packages(id), subject_name text NOT NULL,
 attempt_id uuid NOT NULL UNIQUE REFERENCES public.exam_attempts(id), PRIMARY KEY(package_id,subject_name)
);


CREATE TABLE IF NOT EXISTS public.learning_trial_uses (
 user_id uuid NOT NULL REFERENCES public.profiles(id), mode text NOT NULL CHECK(mode IN ('simulation','mission')),
 package_id uuid REFERENCES public.learning_packages(id), assignment_id uuid REFERENCES public.school_assignments(id),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(), PRIMARY KEY(user_id,mode),
 CHECK ((package_id IS NULL) <> (assignment_id IS NULL))
);


CREATE TABLE IF NOT EXISTS public.settings (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  "group" varchar(50) NOT NULL DEFAULT 'SYSTEM',
  name varchar(50) NOT NULL,
  value varchar(255) NOT NULL,
  type varchar(50) NOT NULL,
  options varchar(255) NOT NULL,
  description text NOT NULL,
  CONSTRAINT settings_pkey PRIMARY KEY (id)
);


CREATE TABLE IF NOT EXISTS public.map_adventure_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  topic_attempt_id uuid NOT NULL,
  node_type text NOT NULL,
  exam_attempt_id uuid NOT NULL,
  stars integer NOT NULL DEFAULT 0,
  CONSTRAINT map_adventure_logs_node_type_check
    CHECK (node_type IN ('PRACTICE', 'SIDEQUEST', 'GATEKEEPER'))
);

-- Preserve rows if the earlier manual draft was installed with its old column name.
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='map_adventure_logs' AND column_name='map_topic_id')
    AND NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='map_adventure_logs' AND column_name='topic_attempt_id') THEN
    ALTER TABLE public.map_adventure_logs RENAME COLUMN map_topic_id TO topic_attempt_id;
  END IF;
END $$;


CREATE TABLE IF NOT EXISTS public.user_settings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  "group" varchar(50) NOT NULL DEFAULT 'SYSTEM',
  name varchar(50) NOT NULL,
  value varchar(255) NOT NULL
);


CREATE TABLE IF NOT EXISTS public.subject_themes (
  topic_uid uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subject varchar(20) NOT NULL UNIQUE,
  theme varchar(255) NOT NULL,
  icon text
);


CREATE TABLE IF NOT EXISTS public.virtual_pets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  type text NOT NULL,
  name varchar(50) NOT NULL,
  level int NOT NULL DEFAULT 0,
  status varchar(255),
  xp_score int NOT NULL DEFAULT 0,
  hydration int NOT NULL DEFAULT 100,
  hunger int NOT NULL DEFAULT 100,
  happiness int NOT NULL DEFAULT 100,
  quiz_attempt_id uuid,
  hots_attempt_id uuid,
  saving_attempt_id uuid,
  last_updated_at timestamp,
  is_active bool NOT NULL DEFAULT true
);


CREATE TABLE IF NOT EXISTS public.virtual_pet_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  virtual_pet_id uuid NOT NULL,
  water int NOT NULL DEFAULT 0,
  rice int NOT NULL DEFAULT 0,
  apple int NOT NULL DEFAULT 0,
  donut int NOT NULL DEFAULT 0,
  cake int NOT NULL DEFAULT 0,
  vitamin int NOT NULL DEFAULT 0
);


CREATE TABLE IF NOT EXISTS public.gamification_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  activity text NOT NULL,
  xp_score int NOT NULL DEFAULT 0,
  timestamp timestamp NOT NULL DEFAULT now()
);


CREATE TABLE IF NOT EXISTS public.gamification_leagues (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name varchar(50) NOT NULL,
  icon text,
  created_at timestamp NOT NULL DEFAULT now(),
  created_by uuid NOT NULL
);

-- Tidak ada league_id pada spesifikasi; tidak ditambahkan secara implisit.

CREATE TABLE IF NOT EXISTS public.gamification_league_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  member_since timestamp NOT NULL DEFAULT now(),
  xp_base_score int NOT NULL DEFAULT 0
);

-- Tips gamifikasi. Spesifikasi: id uuid PK DEFAULT gen_random_uuid(),
-- application text NOT NULL, message text NOT NULL, is_active bool NOT NULL DEFAULT true.

CREATE TABLE IF NOT EXISTS public.gamification_tips (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  application text NOT NULL,
  message text NOT NULL,
  is_active bool NOT NULL DEFAULT true
);


CREATE TABLE IF NOT EXISTS public.map_adventure_topics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  subject varchar(255) NOT NULL,
  theme varchar(255) NOT NULL,
  topic varchar(255) NOT NULL,
  material_status varchar(50) NOT NULL DEFAULT 'LOCKED', -- LOCKED | UNLOCKED | COMPLETED
  material_completed_at timestamp,
  practice_status varchar(50) NOT NULL DEFAULT 'LOCKED', -- LOCKED | UNLOCKED | COMPLETED
  practice_attempt_id uuid,
  sidequest_status varchar(50) NOT NULL DEFAULT 'LOCKED', -- LOCKED | UNLOCKED | COMPLETED
  sidequest_attempt_id uuid,
  mysterychest_status varchar(50) NOT NULL DEFAULT 'LOCKED', -- LOCKED | UNLOCKED | COMPLETED
  mysterychest_completed_at timestamp,
  gatekeeper_status varchar(50) NOT NULL DEFAULT 'LOCKED', -- LOCKED | UNLOCKED | COMPLETED
  gatekeeper_attempt_id uuid,
  education_level text,
  subject_code text,
  theme_id uuid REFERENCES public.map_adventure_themes(id),
  subject_topic_id uuid REFERENCES public.subject_topics(id),
  order_number integer,
  material_stars integer NOT NULL DEFAULT 0,
  practice_stars integer NOT NULL DEFAULT 0,
  sidequest_stars integer NOT NULL DEFAULT 0,
  gatekeeper_stars integer NOT NULL DEFAULT 0,
  chest_reward jsonb
);


CREATE TABLE IF NOT EXISTS public.map_adventure_themes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  education_level text,
  subject_code text,
  subject varchar(255) NOT NULL,
  theme varchar(255) NOT NULL,
  status varchar(50) NOT NULL DEFAULT 'LOCKED', -- LOCKED | UNLOCKED | COMPLETED
  completed_at timestamp,
  stars integer NOT NULL DEFAULT 0,
  order_number int
);


CREATE TABLE IF NOT EXISTS public.map_adventure_status (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  points int NOT NULL DEFAULT 0,
  stars int NOT NULL DEFAULT 0
);


CREATE TABLE IF NOT EXISTS public.map_adventure_tools (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  clue int NOT NULL DEFAULT 0,
  freezetime int NOT NULL DEFAULT 0,
  fiftyfifty int NOT NULL DEFAULT 0
);


CREATE TABLE IF NOT EXISTS private.bossfight_sessions (
 attempt_id uuid PRIMARY KEY REFERENCES public.exam_attempts(id), user_id uuid NOT NULL,
 settings jsonb NOT NULL, pool jsonb NOT NULL, records jsonb NOT NULL DEFAULT '[]',
 hp integer[] NOT NULL DEFAULT ARRAY[100,100], combo integer[] NOT NULL DEFAULT ARRAY[0,0],
 healed boolean[] NOT NULL DEFAULT ARRAY[false,false], correct integer NOT NULL DEFAULT 0,
 terminal boolean NOT NULL DEFAULT false, result jsonb
,
 writing_results boolean NOT NULL DEFAULT false);

-- Trusted operator configuration, never supplied by the client.

CREATE TABLE IF NOT EXISTS private.bossfight_config (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 death_initial integer NOT NULL DEFAULT 10 CHECK(death_initial BETWEEN 1 AND 100),
 death_additional integer NOT NULL DEFAULT 10 CHECK(death_additional BETWEEN 1 AND 100)
);

-- Baris konfigurasi singleton default (dulu dibuat manual lewat migration-bossfight.sql).
INSERT INTO private.bossfight_config(singleton) VALUES(true) ON CONFLICT DO NOTHING;


CREATE TABLE IF NOT EXISTS private.virtualpet_config (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
  hunger_per_hour numeric NOT NULL DEFAULT 4 CHECK(hunger_per_hour BETWEEN 0 AND 100),
  hydration_per_hour numeric NOT NULL DEFAULT 6 CHECK(hydration_per_hour BETWEEN 0 AND 100)
);

-- Baris konfigurasi singleton default (dulu dibuat manual lewat migration-virtualpet.sql).
INSERT INTO private.virtualpet_config(singleton) VALUES(true) ON CONFLICT DO NOTHING;

-- Fractional point carry plus whole elapsed minutes prevents frequent bootstrap
-- requests from erasing decay. Foundation last_updated_at is timestamp, assumed UTC.

CREATE TABLE IF NOT EXISTS private.virtualpet_decay (
  pet_id uuid PRIMARY KEY REFERENCES public.virtual_pets(id),
  hunger_carry numeric NOT NULL DEFAULT 0 CHECK(hunger_carry>=0 AND hunger_carry<1),
  hydration_carry numeric NOT NULL DEFAULT 0 CHECK(hydration_carry>=0 AND hydration_carry<1)
);


CREATE TABLE IF NOT EXISTS private.virtualpet_sessions (
  attempt_id uuid PRIMARY KEY REFERENCES public.exam_attempts(id) DEFERRABLE INITIALLY DEFERRED,
  user_id uuid NOT NULL,
  pet_id uuid NOT NULL REFERENCES public.virtual_pets(id),
  scenario text NOT NULL CHECK(scenario IN('KUIZ','HOTS','PENYELAMATAN')),
  pool jsonb NOT NULL CHECK(jsonb_typeof(pool)='array'),
  result jsonb,
  writing_results boolean NOT NULL DEFAULT false
);

-- Existing incompatible wallets must fail explicitly, never silently reinterpret balances.

CREATE TABLE IF NOT EXISTS public.user_wallet(user_id uuid PRIMARY KEY,points integer NOT NULL DEFAULT 0 CHECK(points>=0));


CREATE TABLE IF NOT EXISTS private.mapadventure_reads(
  node_id uuid PRIMARY KEY REFERENCES public.map_adventure_topics(id),user_id uuid NOT NULL,
  token uuid NOT NULL DEFAULT gen_random_uuid(),opened_at timestamptz NOT NULL DEFAULT clock_timestamp()
);


CREATE TABLE IF NOT EXISTS private.mapadventure_sessions(
  attempt_id uuid PRIMARY KEY REFERENCES public.exam_attempts(id) DEFERRABLE INITIALLY DEFERRED,
  user_id uuid NOT NULL,node_id uuid NOT NULL REFERENCES public.map_adventure_topics(id),
  stage text NOT NULL CHECK(stage IN('practice','sidequest','gatekeeper')),
  pool jsonb NOT NULL,records jsonb NOT NULL DEFAULT '[]',
  tools jsonb NOT NULL DEFAULT '[]',effects jsonb NOT NULL DEFAULT '{}',
  result jsonb,writing_results boolean NOT NULL DEFAULT false,
  question_deadline_at timestamptz,
  question_index integer,
  question_ledger jsonb NOT NULL DEFAULT '{}',
  feedback jsonb,
  timing_before_untimed jsonb
);


CREATE TABLE IF NOT EXISTS public.school_competency (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  school_id uuid NOT NULL REFERENCES public.schools(id),
  subject_name varchar(20) NOT NULL,
  theme varchar(255) NOT NULL,
  topic varchar(255) NOT NULL,
  no_of_students integer NOT NULL DEFAULT 0,
  no_of_valid_scores integer NOT NULL DEFAULT 0,
  average_score numeric NULL,
  competency_level varchar(20) NULL DEFAULT 'NA',
  CONSTRAINT school_competency_scope_unique
    UNIQUE (school_id, subject_name, theme, topic),
  CONSTRAINT school_competency_counts_check
    CHECK (no_of_students >= 0 AND no_of_valid_scores >= 0),
  CONSTRAINT school_competency_valid_scores_check
    CHECK (no_of_valid_scores <= no_of_students),
  CONSTRAINT school_competency_level_check
    CHECK (competency_level IN ('NA', 'KURANG', 'CUKUP', 'KUAT'))
);


CREATE TABLE IF NOT EXISTS public.student_competency (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id),
  subject varchar(20) NOT NULL,
  theme varchar(255) NOT NULL,
  topic varchar(255) NOT NULL,
  no_of_questions integer NOT NULL DEFAULT 0,
  correct_anwers integer NOT NULL DEFAULT 0,
  score numeric NULL,
  competency_level varchar(20) NULL DEFAULT 'NA',
  CONSTRAINT student_competency_scope_unique
    UNIQUE (user_id, subject, theme, topic),
  CONSTRAINT student_competency_counts_check
    CHECK (no_of_questions >= 0 AND correct_anwers >= 0),
  CONSTRAINT student_competency_correct_answers_check
    CHECK (correct_anwers <= no_of_questions),
  CONSTRAINT student_competency_level_check
    CHECK (competency_level IN ('NA', 'KURANG', 'CUKUP', 'KUAT'))
);

CREATE TABLE public.assignments (
  assignment_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title varchar(255) NOT NULL UNIQUE,
  education_level varchar(10) NOT NULL,
  subject varchar(20) NOT NULL,
  grade integer NOT NULL,
  total_questions integer NOT NULL,
  due_at timestamp without time zone NOT NULL,
  type varchar(10) NOT NULL DEFAULT 'RANDOM' CHECK (type IN ('RANDOM', 'SET')),
  status varchar(50) NOT NULL DEFAULT 'DRAFT' CHECK (status IN ('DRAFT', 'ACTIVE', 'EXPIRED', 'ARCHIVED')),
  school_id uuid NOT NULL REFERENCES public.schools(id),
  created_by uuid REFERENCES public.profiles(id),
  created_at timestamp without time zone NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES public.profiles(id),
  updated_at timestamp without time zone
);

CREATE TABLE public.assignment_question_set (
  assignment_set_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  assignment_id uuid NOT NULL REFERENCES public.assignments(assignment_id),
  question_id uuid NOT NULL REFERENCES public.questions(id),
  question_version_id uuid NOT NULL REFERENCES public.question_versions(id),
  UNIQUE (assignment_id, question_id, question_version_id)
);

CREATE TABLE public.assignment_question_config (
  assignment_config_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  assignment_id uuid NOT NULL REFERENCES public.assignments(assignment_id),
  theme varchar(255) NOT NULL,
  topic varchar(255) NOT NULL,
  no_of_questions integer NOT NULL DEFAULT 1,
  UNIQUE (assignment_id, theme, topic)
);

CREATE TABLE public.assignment_recipients (
  assignment_recipient_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  assignment_id uuid NOT NULL REFERENCES public.assignments(assignment_id),
  user_id uuid NOT NULL REFERENCES public.profiles(id),
  attempt_id uuid REFERENCES public.exam_attempts(id),
  UNIQUE (assignment_id, user_id)
);

CREATE TABLE public.tryouts (
  tryout_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tryout_code varchar(20) NOT NULL,
  title varchar(255) NOT NULL UNIQUE,
  education_level varchar(10) NOT NULL,
  subject varchar(20) NOT NULL,
  grade integer NOT NULL,
  total_questions integer NOT NULL,
  start_at timestamp without time zone NOT NULL,
  deadline_at timestamp without time zone NOT NULL,
  type varchar(10) NOT NULL DEFAULT 'RANDOM' CHECK (type IN ('RANDOM', 'SET')),
  status varchar(50) NOT NULL DEFAULT 'DRAFT' CHECK (status IN ('DRAFT', 'ACTIVE', 'EXPIRED', 'ARCHIVED')),
  school_id uuid REFERENCES public.schools(id),
  tka_code varchar(50) REFERENCES public.tka_configurations(tka_code),
  tka_code1 varchar(50) REFERENCES public.tka_configurations(tka_code),
  tka_code2 varchar(50) REFERENCES public.tka_configurations(tka_code),
  tka_code3 varchar(50) REFERENCES public.tka_configurations(tka_code),
  tka_code4 varchar(50) REFERENCES public.tka_configurations(tka_code),
  created_by uuid REFERENCES public.profiles(id),
  created_at timestamp without time zone NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES public.profiles(id),
  updated_at timestamp without time zone
);

CREATE TABLE public.tryout_question_set (
  tryout_set_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tryout_id uuid NOT NULL REFERENCES public.tryouts(tryout_id),
  set_code varchar(50) NOT NULL DEFAULT 'DEFAULT',
  question_id uuid NOT NULL REFERENCES public.questions(id),
  question_version_id uuid NOT NULL REFERENCES public.question_versions(id),
  UNIQUE (tryout_id, set_code, question_id, question_version_id)
);

CREATE TABLE public.tryout_question_config (
  tryout_config_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tryout_id uuid NOT NULL REFERENCES public.tryouts(tryout_id),
  theme varchar(255) NOT NULL,
  topic varchar(255) NOT NULL,
  no_of_questions integer NOT NULL DEFAULT 1,
  UNIQUE (tryout_id, theme, topic)
);

CREATE TABLE public.tryout_participants (
  tryout_participant_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tryout_id uuid NOT NULL REFERENCES public.tryouts(tryout_id),
  user_id uuid NOT NULL REFERENCES public.profiles(id),
  attempt_id uuid REFERENCES public.exam_attempts(id),
  UNIQUE (tryout_id, user_id)
);


CREATE TABLE IF NOT EXISTS private.exam_app_events (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  attempt_id  uuid        NOT NULL REFERENCES public.exam_attempts(id) ON DELETE CASCADE,
  user_id     uuid        NOT NULL,
  event_type  text        NOT NULL CHECK (event_type IN ('APP_EXIT', 'EXAM_LOCKED')),
  details     jsonb       NOT NULL DEFAULT '{}'::jsonb CHECK (pg_catalog.octet_length(details::text) <= 2048),
  created_at  timestamptz NOT NULL DEFAULT pg_catalog.now()
);


CREATE TABLE IF NOT EXISTS public.admin_question_bank_audit (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), question_id uuid NOT NULL REFERENCES public.questions(id),
 version_id uuid NOT NULL REFERENCES public.question_versions(id), actor_id uuid NOT NULL REFERENCES auth.users(id),
 before_metadata jsonb NOT NULL, after_metadata jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);


CREATE TABLE IF NOT EXISTS public.user_states (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  "group" varchar(50) NOT NULL DEFAULT 'SYSTEM',
  name varchar(50) NOT NULL,
  value varchar(255) NOT NULL,
  CONSTRAINT user_states_pkey PRIMARY KEY (id)
);

CREATE INDEX IF NOT EXISTS question_workflow_audit_version_idx ON public.question_workflow_audit(question_version_id,created_at);
-- (profiles.email sudah dihapus dari produksi; index lama tidak dibuat kembali.)

CREATE INDEX IF NOT EXISTS school_assignments_school_idx ON public.school_assignments(school_id, created_at DESC);

CREATE INDEX IF NOT EXISTS school_assignment_recipients_user_idx ON public.school_assignment_recipients(user_id);

CREATE UNIQUE INDEX IF NOT EXISTS school_application_pending_npsn ON public.school_applications(npsn) WHERE status='pending';

CREATE UNIQUE INDEX IF NOT EXISTS school_application_pending_user ON public.school_applications(applicant_id) WHERE status='pending';

CREATE UNIQUE INDEX IF NOT EXISTS school_request_pending_user ON public.school_invite_requests(user_id) WHERE status='pending';

CREATE UNIQUE INDEX IF NOT EXISTS school_transfer_pending ON public.school_coordinator_transfers(school_id) WHERE status='pending';

CREATE UNIQUE INDEX IF NOT EXISTS school_ticket_forward_once ON public.school_support_tickets(forwarded_message_id) WHERE forwarded_message_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS school_invite_requests_school ON public.school_invite_requests(school_id,created_at);

CREATE INDEX IF NOT EXISTS school_messages_school ON public.school_messages(school_id,created_at DESC);

CREATE INDEX IF NOT EXISTS school_tickets_school ON public.school_support_tickets(school_id,created_at DESC);

CREATE INDEX IF NOT EXISTS school_replies_ticket ON public.school_ticket_replies(ticket_id,created_at);

CREATE UNIQUE INDEX IF NOT EXISTS a02_pending_individual_request ON public.a02_subscription_requests(user_id) WHERE status='pending' AND school_id IS NULL;

CREATE UNIQUE INDEX IF NOT EXISTS a02_pending_school_request ON public.a02_subscription_requests(school_id) WHERE status='pending' AND school_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS settings_group_idx
  ON public.settings ("group", name);

CREATE UNIQUE INDEX IF NOT EXISTS bossfight_one_active ON private.bossfight_sessions(user_id) WHERE result IS NULL;

-- Fail closed on existing duplicates; never discard pets or inventory silently.
CREATE UNIQUE INDEX IF NOT EXISTS virtualpet_one_active_pet
  ON public.virtual_pets(user_id) WHERE is_active;

CREATE UNIQUE INDEX IF NOT EXISTS virtualpet_one_inventory
  ON public.virtual_pet_items(virtual_pet_id);

CREATE UNIQUE INDEX IF NOT EXISTS virtualpet_one_show_tips
  ON public.user_settings(user_id,"group",name)
  WHERE "group"='VIRTUALPET' AND name='SHOW_TIPS';

CREATE UNIQUE INDEX IF NOT EXISTS virtualpet_active_scenario_session
  ON private.virtualpet_sessions(user_id,scenario) WHERE result IS NULL;

-- Index identitas hanya dibuat bila kolom aditif sudah tersedia (dibuat oleh
-- migrasi tahap timing pada database lama; pada fresh DB kolom tersebut ikut dibuat).
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_attribute WHERE attrelid = 'public.map_adventure_themes'::regclass AND attname = 'education_level') THEN
    EXECUTE 'CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_theme_identity ON public.map_adventure_themes(user_id,education_level,subject_code,theme)';
  END IF;
END
$$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_attribute WHERE attrelid = 'public.map_adventure_topics'::regclass AND attname = 'education_level') THEN
    EXECUTE 'CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_topic_identity ON public.map_adventure_topics(user_id,education_level,subject_topic_id)';
  END IF;
END
$$;

CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_status_identity ON public.map_adventure_status(user_id);

CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_tools_identity ON public.map_adventure_tools(user_id);

CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_settings_identity ON public.user_settings(user_id,"group",name) WHERE "group"='MAPADVENTURE';

CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_active_node_stage ON private.mapadventure_sessions(user_id,node_id,stage) WHERE result IS NULL;

-- Never silently discard existing duplicate audit rows: operator reconciliation required.
CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_log_attempt ON public.map_adventure_logs(exam_attempt_id);

CREATE INDEX IF NOT EXISTS assignments_school_list_idx ON public.assignments(school_id,created_at DESC);

CREATE INDEX IF NOT EXISTS school_competency_school_idx
  ON public.school_competency (school_id, subject_name, theme, topic);

CREATE INDEX IF NOT EXISTS student_competency_user_idx
  ON public.student_competency (user_id, subject, theme, topic);

CREATE INDEX IF NOT EXISTS idx_questions_batch_code
  ON public.questions (batch_code)
  WHERE batch_code IS NOT NULL;

CREATE INDEX IF NOT EXISTS school_tryouts_list_idx ON public.tryouts(school_id,created_at DESC);

CREATE INDEX IF NOT EXISTS exam_app_events_attempt_idx ON private.exam_app_events (attempt_id, created_at);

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

CREATE UNIQUE INDEX IF NOT EXISTS user_states_user_group_name_uidx
  ON public.user_states (user_id, "group", name);

CREATE INDEX IF NOT EXISTS user_states_user_group_name_idx
  ON public.user_states (user_id, "group", name);

CREATE INDEX IF NOT EXISTS user_settings_user_group_name_idx
  ON public.user_settings (user_id, "group", name);

CREATE INDEX IF NOT EXISTS student_competency_user_subject_idx
  ON public.student_competency (user_id, subject);

CREATE INDEX IF NOT EXISTS student_competency_user_subject_theme_topic_idx
  ON public.student_competency (user_id, subject, theme, topic);
