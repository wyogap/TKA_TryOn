-- Membuat tabel public.user_states.
BEGIN;

CREATE TABLE IF NOT EXISTS public.user_states (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  "group" varchar(50) NOT NULL DEFAULT 'SYSTEM',
  name varchar(50) NOT NULL,
  value varchar(255) NOT NULL,
  CONSTRAINT user_states_pkey PRIMARY KEY (id)
);

NOTIFY pgrst, 'reload schema';

COMMIT;
