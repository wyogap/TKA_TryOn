BEGIN;

CREATE INDEX IF NOT EXISTS virtual_pets_user_idx
  ON public.virtual_pets (user_id);

CREATE INDEX IF NOT EXISTS virtual_pet_items_user_idx
  ON public.virtual_pet_items (user_id);

CREATE INDEX IF NOT EXISTS virtualpet_sessions_user_terminal_idx
  ON private.virtualpet_sessions (user_id, terminal);

NOTIFY pgrst, 'reload schema';

COMMIT;
