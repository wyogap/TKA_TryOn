CREATE SCHEMA IF NOT EXISTS private;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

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
  syllabus varchar(255)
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
  map_topic_id uuid NOT NULL,
  node_type text NOT NULL,
  exam_attempt_id uuid NOT NULL,
  stars integer NOT NULL DEFAULT 0,
  CONSTRAINT map_adventure_logs_node_type_check
    CHECK (node_type IN ('PRACTICE', 'SIDEQUEST', 'GATEKEEPER'))
);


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
  gatekeeper_attempt_id uuid
);


CREATE TABLE IF NOT EXISTS public.map_adventure_themes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  subject varchar(255) NOT NULL,
  theme varchar(255) NOT NULL,
  status varchar(50) NOT NULL DEFAULT 'LOCKED', -- LOCKED | UNLOCKED | COMPLETED
  completed_at timestamp,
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
);

-- Trusted operator configuration, never supplied by the client.

CREATE TABLE IF NOT EXISTS private.bossfight_config (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 death_initial integer NOT NULL DEFAULT 10 CHECK(death_initial BETWEEN 1 AND 100),
 death_additional integer NOT NULL DEFAULT 10 CHECK(death_additional BETWEEN 1 AND 100)
);


CREATE TABLE IF NOT EXISTS private.virtualpet_config (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
  hunger_per_hour numeric NOT NULL DEFAULT 4 CHECK(hunger_per_hour BETWEEN 0 AND 100),
  hydration_per_hour numeric NOT NULL DEFAULT 6 CHECK(hydration_per_hour BETWEEN 0 AND 100)
);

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
  result jsonb,writing_results boolean NOT NULL DEFAULT false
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

-- Email is unique when supplied; multiple NULL values remain allowed.
CREATE UNIQUE INDEX IF NOT EXISTS profiles_email_unique
  ON public.profiles (email)
  WHERE email IS NOT NULL;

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

CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_theme_identity ON public.map_adventure_themes(user_id,education_level,subject_code,theme);

CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_topic_identity ON public.map_adventure_topics(user_id,education_level,subject_topic_id);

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
