-- Fresh database bootstrap; run after core tables, before dashboard and school RPCs.
-- Manual whole transaction. On error ROLLBACK. Not a rerunnable upgrade.
BEGIN;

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

-- No policies: backend/admin only until application access is explicitly designed.
-- All foreign keys intentionally retain PostgreSQL NO ACTION delete/update defaults.
ALTER TABLE public.assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.assignment_question_set ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.assignment_question_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.assignment_recipients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_question_set ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_question_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tryout_participants ENABLE ROW LEVEL SECURITY;

REVOKE ALL PRIVILEGES ON TABLE
  public.assignments, public.assignment_question_set, public.assignment_question_config,
  public.assignment_recipients, public.tryouts, public.tryout_question_set,
  public.tryout_question_config, public.tryout_participants
FROM PUBLIC, anon, authenticated;

COMMIT;
