-- MANUAL DEPLOY ONLY; see ../mapadventure-deployment.md. No live DB automation.
-- Requires foundation + VirtualPet (snapshot grader) + existing exam schema.
-- First manually install migration-create-map-adventure-logs.sql, then
-- migration-add-map-adventure-logs-stars.sql. Missing dependencies fail closed.
BEGIN;
SET LOCAL lock_timeout='10s';
SET LOCAL statement_timeout='120s';
CREATE SCHEMA IF NOT EXISTS private;
ALTER TABLE public.exam_attempts ALTER COLUMN attempt_type TYPE varchar(20);
-- Preserve the deployed legacy index keys/predicate for every other exam app.
-- MapAdventure has its own per-node/stage uniqueness below, not per subject.
DO $$
DECLARE legacy record; definition text;
BEGIN
 SELECT i.indexrelid, i.indisunique, i.indisvalid,
  pg_get_indexdef(i.indexrelid) AS ddl,
  pg_get_expr(i.indpred,i.indrelid) AS predicate,
  EXISTS(SELECT 1 FROM pg_constraint c WHERE c.conindid=i.indexrelid) AS constrained
 INTO legacy FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid
 WHERE i.indrelid='public.exam_attempts'::regclass
  AND c.relname='uq_exam_attempts_active_user_grade_subject';
 IF FOUND THEN
  IF NOT legacy.indisunique OR NOT legacy.indisvalid OR legacy.predicate IS NULL OR legacy.constrained THEN
   RAISE EXCEPTION 'Unexpected legacy active exam index; operator review required';
  END IF;
  IF position('MAPADVENTURE' IN legacy.predicate)=0 THEN
   definition:=left(legacy.ddl,strpos(legacy.ddl,' WHERE ')-1);
   IF strpos(legacy.ddl,' WHERE ')=0 THEN RAISE EXCEPTION 'Unexpected legacy active exam index definition'; END IF;
   EXECUTE 'DROP INDEX public.uq_exam_attempts_active_user_grade_subject';
   EXECUTE definition||' WHERE ('||legacy.predicate||') AND gamification_app IS DISTINCT FROM ''MAPADVENTURE''';
  END IF;
 END IF;
END $$;
ALTER TABLE public.map_adventure_themes
  ADD COLUMN IF NOT EXISTS education_level text,
  ADD COLUMN IF NOT EXISTS subject_code text,
  ADD COLUMN IF NOT EXISTS stars integer NOT NULL DEFAULT 0;
ALTER TABLE public.map_adventure_topics
  ADD COLUMN IF NOT EXISTS education_level text,
  ADD COLUMN IF NOT EXISTS subject_code text,
  ADD COLUMN IF NOT EXISTS theme_id uuid REFERENCES public.map_adventure_themes(id),
  ADD COLUMN IF NOT EXISTS subject_topic_id uuid REFERENCES public.subject_topics(id),
  ADD COLUMN IF NOT EXISTS order_number integer,
  ADD COLUMN IF NOT EXISTS material_stars integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS practice_stars integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS sidequest_stars integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS gatekeeper_stars integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS chest_reward jsonb;
-- Resolve old textual progress only with authoritative profile/subject/catalog data.
UPDATE public.map_adventure_themes t SET education_level=lower(btrim(p.education_level)),subject_code=s.subject_code
FROM public.profiles p,public.subjects s
WHERE t.user_id=p.id AND s.name=t.subject AND lower(s.education_level_id)=lower(btrim(p.education_level))
  AND (t.education_level IS NULL OR t.subject_code IS NULL);
UPDATE public.map_adventure_topics t SET education_level=lower(btrim(p.education_level)),subject_code=s.subject_code
FROM public.profiles p,public.subjects s
WHERE t.user_id=p.id AND s.name=t.subject AND lower(s.education_level_id)=lower(btrim(p.education_level))
  AND (t.education_level IS NULL OR t.subject_code IS NULL);
UPDATE public.map_adventure_topics t SET theme_id=h.id,subject_topic_id=c.id
FROM public.map_adventure_themes h,public.subject_topics c
WHERE h.user_id=t.user_id AND h.education_level=t.education_level AND h.subject_code=t.subject_code AND h.theme=t.theme
  AND c.subject_code=t.subject_code AND c.theme=t.theme AND c.topic=t.topic
  AND (t.theme_id IS NULL OR t.subject_topic_id IS NULL);
DO $$ BEGIN
  IF EXISTS(SELECT 1 FROM public.map_adventure_themes WHERE education_level IS NULL OR subject_code IS NULL)
    OR EXISTS(SELECT 1 FROM public.map_adventure_topics WHERE education_level IS NULL OR subject_code IS NULL OR theme_id IS NULL OR subject_topic_id IS NULL)
    OR EXISTS(SELECT 1 FROM public.subject_topics GROUP BY subject_code,theme,topic HAVING count(*)>1)
    OR EXISTS(SELECT 1 FROM public.subjects GROUP BY name,lower(education_level_id) HAVING count(*)>1) THEN
    RAISE EXCEPTION 'Ambiguous/unresolved MapAdventure legacy progress/catalog; operator reconciliation required';
  END IF;
END $$;
ALTER TABLE public.map_adventure_themes ALTER COLUMN education_level SET NOT NULL,ALTER COLUMN subject_code SET NOT NULL;
ALTER TABLE public.map_adventure_topics ALTER COLUMN education_level SET NOT NULL,ALTER COLUMN subject_code SET NOT NULL,
  ALTER COLUMN theme_id SET NOT NULL,ALTER COLUMN subject_topic_id SET NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_theme_identity ON public.map_adventure_themes(user_id,education_level,subject_code,theme);
CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_topic_identity ON public.map_adventure_topics(user_id,education_level,subject_topic_id);
CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_status_identity ON public.map_adventure_status(user_id);
CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_tools_identity ON public.map_adventure_tools(user_id);
CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_settings_identity ON public.user_settings(user_id,"group",name) WHERE "group"='MAPADVENTURE';
-- Repair the previous MapAdventure-only typo without resetting a saved preference.
-- If both keys exist, the canonical key wins. Other feature groups are untouched.
INSERT INTO public.user_settings(user_id,"group",name,value)
 SELECT user_id,'MAPADVENTURE','SHOW_TIPS',value FROM public.user_settings
 WHERE "group"='MAPADVENTURE' AND name='SHOW_TIPS1'
 ON CONFLICT DO NOTHING;
DELETE FROM public.user_settings WHERE "group"='MAPADVENTURE' AND name='SHOW_TIPS1';
-- Existing incompatible wallets must fail explicitly, never silently reinterpret balances.
CREATE TABLE IF NOT EXISTS public.user_wallet(user_id uuid PRIMARY KEY,points integer NOT NULL DEFAULT 0 CHECK(points>=0));
DO $$ BEGIN
  IF (SELECT count(*) FROM information_schema.columns WHERE table_schema='public' AND table_name='user_wallet')<>2
    OR NOT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='user_wallet' AND column_name='user_id' AND data_type='uuid' AND is_nullable='NO')
    OR NOT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='user_wallet' AND column_name='points' AND data_type='integer' AND is_nullable='NO')
    OR NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='public.user_wallet'::regclass AND contype='p' AND pg_get_constraintdef(oid)='PRIMARY KEY (user_id)') THEN
    RAISE EXCEPTION 'Incompatible user_wallet; explicit operator migration required'; END IF;
  IF EXISTS(SELECT 1 FROM public.user_wallet w JOIN public.map_adventure_status s USING(user_id) WHERE w.points<>s.points)
    OR EXISTS(SELECT 1 FROM public.map_adventure_status WHERE points<0) THEN
    RAISE EXCEPTION 'Wallet/status balance conflict; explicit reconciliation required'; END IF;
END $$;
INSERT INTO public.user_wallet(user_id,points) SELECT user_id,points FROM public.map_adventure_status ON CONFLICT DO NOTHING;
INSERT INTO public.map_adventure_status(user_id,points) SELECT user_id,points FROM public.user_wallet ON CONFLICT DO NOTHING;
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
-- Slot clock is authoritative and stays: pool plus question_ledger drive the per-question timer.
ALTER TABLE private.mapadventure_sessions ADD COLUMN IF NOT EXISTS question_deadline_at timestamptz;
ALTER TABLE private.mapadventure_sessions ADD COLUMN IF NOT EXISTS question_index integer;
ALTER TABLE private.mapadventure_sessions ADD COLUMN IF NOT EXISTS question_ledger jsonb NOT NULL DEFAULT '{}';
ALTER TABLE private.mapadventure_sessions ADD COLUMN IF NOT EXISTS feedback jsonb;
-- Original active-session timing evidence retained when adopting untimed stages.
ALTER TABLE private.mapadventure_sessions ADD COLUMN IF NOT EXISTS timing_before_untimed jsonb;
-- SecondChance/Ganti soal removed on a fresh-install contract: retired storage is dropped, not preserved.
ALTER TABLE private.mapadventure_sessions DROP COLUMN IF EXISTS seen_ids;
ALTER TABLE public.map_adventure_tools DROP COLUMN IF EXISTS skipreplace;
ALTER TABLE public.map_adventure_tools DROP COLUMN IF EXISTS secondchance;
-- Forward-only repair of the old linear graph, without rewards or status downgrades.
UPDATE public.map_adventure_topics SET gatekeeper_status='UNLOCKED'
 WHERE practice_status='COMPLETED' AND gatekeeper_status='LOCKED';
-- Replace only the known historical global index, never delete unfinished attempts.
-- Unexpected same-name definitions fail closed for operator review.
DO $$ DECLARE d text; BEGIN
 SELECT pg_get_indexdef(indexrelid) INTO d FROM pg_index
 WHERE indexrelid=to_regclass('private.mapadventure_active_session');
 IF d IS NOT NULL THEN
  IF d <> 'CREATE UNIQUE INDEX mapadventure_active_session ON private.mapadventure_sessions USING btree (user_id) WHERE (result IS NULL)' THEN
   RAISE EXCEPTION 'Unexpected mapadventure_active_session definition; operator reconciliation required';
  END IF;
  DROP INDEX private.mapadventure_active_session;
 END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_active_node_stage ON private.mapadventure_sessions(user_id,node_id,stage) WHERE result IS NULL;
-- Never silently discard existing duplicate audit rows: operator reconciliation required.
CREATE UNIQUE INDEX IF NOT EXISTS mapadventure_log_attempt ON public.map_adventure_logs(exam_attempt_id);
ALTER TABLE public.map_adventure_logs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.map_adventure_logs FROM PUBLIC,anon,authenticated;
ALTER TABLE private.mapadventure_reads ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.mapadventure_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_wallet ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_topics ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_themes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_tools ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.map_adventure_status ENABLE ROW LEVEL SECURITY;
-- Recreated by name for rerunnable validation, preserving every existing row.
ALTER TABLE public.user_wallet DROP CONSTRAINT IF EXISTS mapadventure_wallet_nonnegative;
ALTER TABLE public.user_wallet ADD CONSTRAINT mapadventure_wallet_nonnegative CHECK(points>=0);
ALTER TABLE public.map_adventure_status DROP CONSTRAINT IF EXISTS mapadventure_status_nonnegative;
ALTER TABLE public.map_adventure_status ADD CONSTRAINT mapadventure_status_nonnegative CHECK(points>=0 AND stars>=0);
ALTER TABLE public.map_adventure_tools DROP CONSTRAINT IF EXISTS mapadventure_tools_nonnegative;
ALTER TABLE public.map_adventure_tools ADD CONSTRAINT mapadventure_tools_nonnegative CHECK(least(clue,freezetime,fiftyfifty)>=0);
REVOKE ALL ON private.mapadventure_reads,private.mapadventure_sessions,public.user_wallet,
 public.map_adventure_themes,public.map_adventure_topics,public.map_adventure_tools,public.map_adventure_status FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.mapadventure_settings(p_patch jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE cfg jsonb;
BEGIN
 IF jsonb_typeof(p_patch) IS DISTINCT FROM 'object' OR EXISTS(SELECT 1 FROM jsonb_object_keys(p_patch) k WHERE k NOT IN('SHOW_TIPS','SUBJECT')) THEN
  RAISE EXCEPTION 'Invalid settings' USING ERRCODE='22023'; END IF;
 IF p_patch ? 'SHOW_TIPS' AND (jsonb_typeof(p_patch->'SHOW_TIPS')<>'string' OR p_patch->>'SHOW_TIPS' NOT IN('0','1')) THEN
  RAISE EXCEPTION 'SHOW_TIPS must be string 0 or 1' USING ERRCODE='22023'; END IF;
 IF p_patch ? 'SUBJECT' AND (jsonb_typeof(p_patch->'SUBJECT')<>'string' OR NOT EXISTS(
  SELECT 1 FROM public.subjects s JOIN public.profiles p ON p.id=auth.uid()
  WHERE s.name=p_patch->>'SUBJECT' AND lower(s.education_level_id)=lower(btrim(p.education_level)) AND s.is_active)) THEN
  RAISE EXCEPTION 'Subject unavailable for profile level' USING ERRCODE='22023'; END IF;
 INSERT INTO public.user_settings(user_id,"group",name,value) VALUES(auth.uid(),'MAPADVENTURE','SHOW_TIPS','1'),(auth.uid(),'MAPADVENTURE','SUBJECT','Matematika') ON CONFLICT DO NOTHING;
 UPDATE public.user_settings s SET value=p.value FROM jsonb_each_text(p_patch) p WHERE s.user_id=auth.uid() AND s."group"='MAPADVENTURE' AND s.name=p.key;
 SELECT jsonb_object_agg(name,value) INTO cfg FROM public.user_settings WHERE user_id=auth.uid() AND "group"='MAPADVENTURE' AND name IN('SHOW_TIPS','SUBJECT');
 IF cfg->>'SHOW_TIPS' IS NULL OR cfg->>'SHOW_TIPS' NOT IN('0','1') THEN RAISE EXCEPTION 'Invalid persisted settings'; END IF;
 RETURN cfg;
END $$;

-- Retire legacy per-game pool helper replaced by public.get_gamification_questions.
DROP FUNCTION IF EXISTS private.mapadventure_pool(uuid,text,integer,jsonb);

CREATE OR REPLACE FUNCTION private.mapadventure_seed(p_level text,p_code text,p_subject text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE h record; c record; pos integer; tid uuid; prev boolean:=true;
BEGIN
 IF EXISTS(SELECT 1 FROM public.subject_topics WHERE subject_code=p_code GROUP BY theme,topic HAVING count(*)>1) THEN
  RAISE EXCEPTION 'Ambiguous duplicate subject topic catalog; operator reconciliation required'; END IF;
 -- Preserve existing orders; new catalog rows append deterministically, never reset progress.
 SELECT coalesce(max(order_number),0) INTO pos FROM public.map_adventure_themes WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code;
 FOR h IN SELECT theme FROM (SELECT theme FROM public.subject_themes WHERE subject=p_code UNION SELECT theme FROM public.subject_topics WHERE subject_code=p_code) x ORDER BY theme LOOP
  IF NOT EXISTS(SELECT 1 FROM public.subject_topics WHERE subject_code=p_code AND theme=h.theme) THEN CONTINUE; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.map_adventure_themes WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code AND theme=h.theme) THEN
   pos:=pos+1;
   INSERT INTO public.map_adventure_themes(user_id,education_level,subject_code,subject,theme,order_number) VALUES(auth.uid(),p_level,p_code,p_subject,h.theme,pos);
  END IF;
 END LOOP;
 -- Assign missing legacy orders, not completed state.
 WITH ranked AS (SELECT id,row_number() OVER(ORDER BY theme,id)::integer r FROM public.map_adventure_themes WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code AND order_number IS NULL)
 UPDATE public.map_adventure_themes t SET order_number=pos+r.r FROM ranked r WHERE t.id=r.id;
 FOR h IN SELECT * FROM public.map_adventure_themes WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code ORDER BY order_number,id LOOP
  SELECT coalesce(max(order_number),0) INTO pos FROM public.map_adventure_topics WHERE theme_id=h.id;
  FOR c IN SELECT * FROM public.subject_topics WHERE subject_code=p_code AND theme=h.theme ORDER BY topic,id LOOP
   IF NOT EXISTS(SELECT 1 FROM public.map_adventure_topics WHERE user_id=auth.uid() AND education_level=p_level AND subject_topic_id=c.id) THEN
    pos:=pos+1;
    INSERT INTO public.map_adventure_topics(user_id,education_level,subject_code,subject,theme,topic,theme_id,subject_topic_id,order_number)
     VALUES(auth.uid(),p_level,p_code,p_subject,h.theme,c.topic,h.id,c.id,pos);
   END IF;
  END LOOP;
  WITH ranked AS (SELECT id,row_number() OVER(ORDER BY topic,id)::integer r FROM public.map_adventure_topics WHERE theme_id=h.id AND order_number IS NULL)
  UPDATE public.map_adventure_topics t SET order_number=pos+r.r FROM ranked r WHERE t.id=r.id;
  IF prev THEN
   UPDATE public.map_adventure_themes SET status='UNLOCKED' WHERE id=h.id AND status='LOCKED';
   UPDATE public.map_adventure_topics t SET material_status='UNLOCKED' WHERE t.theme_id=h.id AND t.material_status='LOCKED'
    AND NOT EXISTS(SELECT 1 FROM public.map_adventure_topics b WHERE b.theme_id=h.id AND (b.order_number,b.id)<(t.order_number,t.id) AND b.gatekeeper_status<>'COMPLETED');
  END IF;
  prev:=h.status='COMPLETED';
 END LOOP;
 UPDATE public.map_adventure_topics SET gatekeeper_status='UNLOCKED'
  WHERE user_id=auth.uid() AND education_level=p_level AND subject_code=p_code
  AND practice_status='COMPLETED' AND gatekeeper_status='LOCKED';
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_credit(p_points integer,p_xp integer,p_activity text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
 PERFORM 1 FROM public.user_wallet WHERE user_id=auth.uid() FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.user_wallet w JOIN public.map_adventure_status s USING(user_id) WHERE w.user_id=auth.uid() AND w.points<>s.points) THEN RAISE EXCEPTION 'Wallet/status balance conflict'; END IF;
 UPDATE public.user_wallet SET points=points+p_points WHERE user_id=auth.uid() AND points+p_points>=0;
 IF NOT FOUND THEN RAISE EXCEPTION 'Insufficient points'; END IF;
 UPDATE public.map_adventure_status SET points=points+p_points WHERE user_id=auth.uid();
 IF p_xp>0 THEN
  UPDATE public.profiles SET xp_score=xp_score+p_xp WHERE id=auth.uid();
 END IF;
 -- NULL activity is used for financial movements, not activity events.
 IF p_activity IS NOT NULL THEN
  INSERT INTO public.gamification_log(user_id,activity,xp_score) VALUES(auth.uid(),p_activity,p_xp);
 END IF;
END $$;
CREATE OR REPLACE FUNCTION private.mapadventure_progress(p_node uuid,p_stage text,p_stars integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE n public.map_adventure_topics%ROWTYPE; nickname text; best integer; delta integer;
BEGIN
 SELECT coalesce(nullif(btrim(p.nickname),''),nullif(btrim(p.full_name),''),'Siswa') INTO nickname FROM public.profiles p WHERE p.id=auth.uid();
 SELECT * INTO STRICT n FROM public.map_adventure_topics WHERE id=p_node AND user_id=auth.uid() FOR UPDATE;
 IF to_jsonb(n)->>(p_stage||'_status')='COMPLETED' THEN
  best:=coalesce((to_jsonb(n)->>(p_stage||'_stars'))::integer,0);
  delta:=greatest(best,p_stars)-best;
  IF delta>0 THEN
   EXECUTE format('UPDATE public.map_adventure_topics SET %I=$1 WHERE id=$2',p_stage||'_stars') USING best+delta,n.id;
   UPDATE public.map_adventure_status SET stars=stars+delta WHERE user_id=auth.uid();
   IF p_stage='gatekeeper' THEN
    UPDATE public.map_adventure_themes h SET stars=(SELECT coalesce(sum(gatekeeper_stars),0) FROM public.map_adventure_topics WHERE theme_id=h.id) WHERE h.id=n.theme_id;
   END IF;
  END IF;
  RETURN;
 END IF;
 IF to_jsonb(n)->>(p_stage||'_status') IS DISTINCT FROM 'UNLOCKED' THEN RAISE EXCEPTION 'Node locked'; END IF;
 best:=coalesce((to_jsonb(n)->>(p_stage||'_stars'))::integer,0);
 p_stars:=greatest(best,p_stars);
 delta:=p_stars-best;
 IF p_stage='material' THEN UPDATE public.map_adventure_topics SET material_status='COMPLETED',material_stars=3,material_completed_at=clock_timestamp(),practice_status='UNLOCKED' WHERE id=n.id;
 ELSIF p_stage='practice' THEN UPDATE public.map_adventure_topics SET practice_status='COMPLETED',practice_stars=p_stars,
  sidequest_status=CASE WHEN sidequest_status='LOCKED' THEN 'UNLOCKED' ELSE sidequest_status END,
  gatekeeper_status=CASE WHEN gatekeeper_status='LOCKED' THEN 'UNLOCKED' ELSE gatekeeper_status END WHERE id=n.id;
 ELSIF p_stage='sidequest' THEN UPDATE public.map_adventure_topics SET sidequest_status='COMPLETED',sidequest_stars=p_stars,mysterychest_status='UNLOCKED' WHERE id=n.id;
 ELSIF p_stage='gatekeeper' THEN
  UPDATE public.map_adventure_topics SET gatekeeper_status='COMPLETED',gatekeeper_stars=p_stars WHERE id=n.id;
  UPDATE public.map_adventure_themes h SET stars=(SELECT coalesce(sum(gatekeeper_stars),0) FROM public.map_adventure_topics WHERE theme_id=h.id) WHERE h.id=n.theme_id;
  UPDATE public.map_adventure_themes h SET status='COMPLETED',completed_at=clock_timestamp() WHERE h.id=n.theme_id
   AND h.status<>'COMPLETED'
   AND NOT EXISTS(SELECT 1 FROM public.map_adventure_topics WHERE theme_id=h.id AND gatekeeper_status<>'COMPLETED');
  IF FOUND THEN PERFORM private.mapadventure_credit(0,0,nickname||' selesai menjelajahi pulau '||n.theme); END IF;
 END IF;
 UPDATE public.map_adventure_status SET stars=stars+delta WHERE user_id=auth.uid();
 PERFORM private.mapadventure_credit(CASE WHEN p_stage IN('sidequest','gatekeeper') THEN 50 ELSE 25 END,CASE WHEN p_stage='sidequest' THEN 5 ELSE 1 END,
  nickname||' melewati '||CASE p_stage WHEN 'material' THEN 'Kemah Ilmu' WHEN 'practice' THEN 'Latihan' WHEN 'sidequest' THEN 'Misi Sampingan' ELSE 'Pos Penjaga' END||' di pulau '||n.theme);
 PERFORM private.mapadventure_seed(n.education_level,n.subject_code,n.subject);
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_guard_exam() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE ids uuid[]:='{}'; aid uuid; tagged boolean:=false; s private.mapadventure_sessions%ROWTYPE;
BEGIN
 IF TG_TABLE_NAME='exam_attempts' THEN
  IF TG_OP<>'INSERT' THEN ids:=array_append(ids,OLD.id); tagged:=OLD.gamification_app='MAPADVENTURE'; END IF;
  IF TG_OP<>'DELETE' THEN ids:=array_append(ids,NEW.id); tagged:=coalesce(tagged,false) OR NEW.gamification_app='MAPADVENTURE'; END IF;
 ELSE
  IF TG_OP<>'INSERT' THEN ids:=array_append(ids,OLD.attempt_id); END IF;
  IF TG_OP<>'DELETE' THEN ids:=array_append(ids,NEW.attempt_id); END IF;
 END IF;
 FOREACH aid IN ARRAY ids LOOP
  SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=aid;
  IF FOUND OR coalesce(tagged,false) OR EXISTS(SELECT 1 FROM public.exam_attempts WHERE id=aid AND gamification_app='MAPADVENTURE') THEN
   -- SecondChance/Ganti soal removed: stored answer rows are final, so DELETE stays forbidden.
   IF s.attempt_id IS NULL OR NOT s.writing_results OR s.result IS NOT NULL OR s.user_id IS DISTINCT FROM auth.uid()
    OR TG_OP='DELETE' THEN
    RAISE EXCEPTION 'Use MapAdventure RPC; immutable exam session' USING ERRCODE='42501'; END IF;
   IF TG_TABLE_NAME='exam_attempts' THEN
    IF NEW.id<>s.attempt_id OR NEW.user_id<>s.user_id OR NEW.attempt_type<>'GAMIFICATION' OR NEW.gamification_app IS DISTINCT FROM 'MAPADVENTURE' OR NEW.deadline_at IS NOT NULL THEN
     RAISE EXCEPTION 'Invalid MapAdventure exam identity' USING ERRCODE='42501'; END IF;
   END IF;
  END IF;
 END LOOP;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS mapadventure_guard ON public.exam_attempts;
CREATE TRIGGER mapadventure_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempts FOR EACH ROW EXECUTE FUNCTION private.mapadventure_guard_exam();
DROP TRIGGER IF EXISTS mapadventure_guard ON public.exam_attempt_questions;
CREATE TRIGGER mapadventure_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempt_questions FOR EACH ROW EXECUTE FUNCTION private.mapadventure_guard_exam();
DROP TRIGGER IF EXISTS mapadventure_guard ON public.exam_attempt_answers;
CREATE TRIGGER mapadventure_guard BEFORE INSERT OR UPDATE OR DELETE ON public.exam_attempt_answers FOR EACH ROW EXECUTE FUNCTION private.mapadventure_guard_exam();
REVOKE TRUNCATE ON public.exam_attempts,public.exam_attempt_questions,public.exam_attempt_answers FROM PUBLIC,anon,authenticated;

-- Persistent first-visit deadlines; every visited slot expires even while away.
CREATE OR REPLACE FUNCTION private.mapadventure_complete(q jsonb,a jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF a IS NULL OR a='{}'::jsonb THEN RETURN false; END IF;
 IF q->>'type' IN('PG_TUNGGAL','PGK_MA') THEN
  RETURN jsonb_array_length(coalesce(a->'option_codes','[]'))>0 AND (q->>'type'<>'PG_TUNGGAL' OR jsonb_array_length(a->'option_codes')=1);
 END IF;
 RETURN q->>'type'='PGK_KATEGORI' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(q->'category_items') c WHERE NOT coalesce(a->'category_answers','{}') ? (c->>'item_number'));
END $$;
CREATE OR REPLACE FUNCTION private.mapadventure_draft_valid(q jsonb,a jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF jsonb_typeof(a) IS DISTINCT FROM 'object' OR EXISTS(SELECT 1 FROM jsonb_object_keys(a) k WHERE k NOT IN('option_codes','category_answers')) THEN RETURN false; END IF;
 IF q->>'type' IN('PG_TUNGGAL','PGK_MA') THEN
  IF a ? 'category_answers' OR jsonb_typeof(a->'option_codes') IS DISTINCT FROM 'array' THEN RETURN false; END IF;
  RETURN (q->>'type'<>'PG_TUNGGAL' OR jsonb_array_length(a->'option_codes')<=1)
   AND (SELECT count(*)=count(DISTINCT x) FROM jsonb_array_elements(a->'option_codes') x)
   AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(a->'option_codes') x WHERE jsonb_typeof(x)<>'string' OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(q->'options') o WHERE o->'option_code'=x));
 END IF;
 IF q->>'type'<>'PGK_KATEGORI' OR a ? 'option_codes' OR jsonb_typeof(a->'category_answers') IS DISTINCT FROM 'object' THEN RETURN false; END IF;
 RETURN NOT EXISTS(SELECT 1 FROM jsonb_each(a->'category_answers') e WHERE jsonb_typeof(e.value)<>'string' OR NOT EXISTS(
  SELECT 1 FROM jsonb_array_elements(q->'category_items') c, regexp_split_to_table(c->>'category_label','\s*/\s*') label
  WHERE c->>'item_number'=e.key AND upper(btrim(label))=upper(btrim(e.value#>>'{}'))));
END $$;
CREATE OR REPLACE FUNCTION private.mapadventure_timer(p_attempt uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s private.mapadventure_sessions%ROWTYPE; i integer; entry jsonb; rec jsonb; slot record; deadline timestamptz;
BEGIN
 SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=p_attempt AND user_id=auth.uid() FOR UPDATE;
 IF NOT FOUND OR s.result IS NOT NULL THEN RETURN; END IF;
 i:=greatest(0,coalesce(s.question_index,0));
 IF s.stage<>'sidequest' THEN
  UPDATE private.mapadventure_sessions SET
   timing_before_untimed=coalesce(timing_before_untimed,jsonb_build_object('records',s.records,'ledger',s.question_ledger,'feedback',s.feedback,'deadline_at',s.question_deadline_at)),
   records=(SELECT coalesce(jsonb_agg((value-'locked'-'is_timeout')||jsonb_build_object('is_timeout',false)),'[]') FROM jsonb_array_elements(s.records)),
   question_index=i,question_deadline_at=NULL,feedback=NULL,
   question_ledger=jsonb_set(s.question_ledger,ARRAY[i::text],coalesce(s.question_ledger->i::text,'{}')),
   effects=coalesce(s.question_ledger->i::text->'effects','{}')
  WHERE attempt_id=p_attempt;
  RETURN;
 END IF;
 SELECT coalesce(jsonb_agg(CASE WHEN x ? 'estimate_minutes' THEN x ELSE x||jsonb_build_object('estimate_minutes',coalesce((SELECT v.estimate_minutes FROM public.question_versions v WHERE v.id=(x->>'version')::uuid),2)) END ORDER BY ord),'[]') INTO s.pool FROM jsonb_array_elements(s.pool) WITH ORDINALITY e(x,ord);
 entry:=coalesce(s.question_ledger->i::text,'{}');
 IF NOT entry ? 'deadline_at' THEN
  entry:=entry||jsonb_build_object('started_at',clock_timestamp(),'total_seconds',greatest(1,coalesce((s.pool->i->>'estimate_minutes')::numeric,2)*60),'deadline_at',clock_timestamp()+make_interval(secs=>greatest(1,coalesce((s.pool->i->>'estimate_minutes')::numeric,2)*60)::double precision));
  s.question_ledger:=jsonb_set(s.question_ledger,ARRAY[i::text],entry);
 END IF;
 FOR slot IN SELECT key,value FROM jsonb_each(s.question_ledger) LOOP
  IF (slot.value->>'deadline_at')::timestamptz<=clock_timestamp() THEN
   SELECT value INTO rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=s.pool->slot.key::integer->>'id';
   rec:=coalesce(rec,jsonb_build_object('question_id',s.pool->slot.key::integer->>'id','answer_payload','{}'::jsonb));
   rec:=rec||jsonb_build_object('locked',true,'is_timeout',NOT private.mapadventure_complete(s.pool->slot.key::integer,rec->'answer_payload'));
   SELECT coalesce(jsonb_agg(value),'[]') INTO s.records FROM jsonb_array_elements(s.records) WHERE value->>'question_id'<>rec->>'question_id';
   s.records:=s.records||jsonb_build_array(rec);
  END IF;
 END LOOP;
 deadline:=(entry->>'deadline_at')::timestamptz;
 UPDATE private.mapadventure_sessions SET pool=s.pool,records=s.records,question_index=i,question_ledger=s.question_ledger,
 question_deadline_at=deadline,effects=coalesce(entry->'effects','{}'),feedback=CASE WHEN deadline<=clock_timestamp() OR EXISTS(SELECT 1 FROM jsonb_array_elements(s.records) r WHERE r->>'question_id'=s.pool->i->>'id' AND (coalesce((r->>'locked')::boolean,false) OR coalesce((r->>'is_timeout')::boolean,false))) THEN jsonb_build_object('question_id',s.pool->i->>'id','accepted',true,'is_timeout',true) ELSE NULL END WHERE attempt_id=p_attempt;
END $$;

CREATE OR REPLACE FUNCTION private.mapadventure_state(p_attempt uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE cfg jsonb; lvl text; sc text; active jsonb; s private.mapadventure_sessions%ROWTYPE; q jsonb; idx integer;
BEGIN
 cfg:=private.mapadventure_settings();
 SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=auth.uid();
 SELECT subject_code INTO STRICT sc FROM public.subjects WHERE name=cfg->>'SUBJECT' AND lower(education_level_id)=lvl AND is_active;
 PERFORM private.mapadventure_timer(p_attempt);
 SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=p_attempt AND user_id=auth.uid() AND result IS NULL;
 IF FOUND THEN
  idx:=s.question_index; q:=s.pool->idx;
  active:=jsonb_build_object('attempt_id',s.attempt_id,'nodeId',s.node_id,'stage',s.stage,'index',idx,'total',jsonb_array_length(s.pool),
   'question',(q-'answer_keys'-'clue'-'explanation')||jsonb_build_object('has_clue',nullif(btrim(q->>'clue'),'') IS NOT NULL),'tools',s.tools,'effects',s.effects,'answered',jsonb_array_length(s.records),
   'answer_payload',(SELECT value->'answer_payload' FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=q->>'id'),
   'feedback',s.feedback,'deadline_at',s.question_deadline_at,'server_now',clock_timestamp(),
   'remaining_seconds',CASE WHEN s.stage='sidequest' THEN greatest(0,extract(epoch FROM s.question_deadline_at-clock_timestamp())) ELSE NULL END,
   'total_seconds',CASE WHEN s.stage='sidequest' THEN coalesce((s.question_ledger->idx::text->>'total_seconds')::numeric,greatest(1,coalesce((q->>'estimate_minutes')::numeric,2)*60)+CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=q->>'id') THEN 30 ELSE 0 END) ELSE NULL END);
 END IF;
 RETURN jsonb_build_object('settings',cfg,'education_level',lvl,'subject_code',sc,
  'subjects',(SELECT coalesce(jsonb_agg(jsonb_build_object('name',name,'subject_code',subject_code) ORDER BY name),'[]') FROM public.subjects WHERE lower(education_level_id)=lvl AND is_active),
  'islands',(SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.order_number,h.id),'[]') FROM public.map_adventure_themes h WHERE user_id=auth.uid() AND education_level=lvl AND subject_code=sc),
  'nodes',(SELECT coalesce(jsonb_agg(to_jsonb(n) ORDER BY h.order_number,n.order_number,n.id),'[]') FROM public.map_adventure_topics n JOIN public.map_adventure_themes h ON h.id=n.theme_id WHERE n.user_id=auth.uid() AND n.education_level=lvl AND n.subject_code=sc),
  'status',(SELECT jsonb_build_object('points',points,'stars',stars) FROM public.map_adventure_status WHERE user_id=auth.uid()),
  'wallet',(SELECT jsonb_build_object('points',points) FROM public.user_wallet WHERE user_id=auth.uid()),
  'inventory',(SELECT to_jsonb(t)-'id'-'user_id' FROM public.map_adventure_tools t WHERE user_id=auth.uid()),
  'profile_xp',(SELECT xp_score FROM public.profiles WHERE id=auth.uid()),'session',active,
  'sessions',(SELECT coalesce(jsonb_agg(jsonb_build_object('attempt_id',ms.attempt_id,'nodeId',ms.node_id,'stage',ms.stage,
   'subject_code',n.subject_code,'theme_id',n.theme_id,'index',coalesce(ms.question_index,0),'total',jsonb_array_length(ms.pool),'answered',jsonb_array_length(ms.records)) ORDER BY ms.attempt_id),'[]')
   FROM private.mapadventure_sessions ms JOIN public.map_adventure_topics n ON n.id=ms.node_id WHERE ms.user_id=auth.uid() AND ms.result IS NULL),
  'tip',CASE WHEN cfg->>'SHOW_TIPS'='1' THEN (SELECT jsonb_build_object('id',id,'message',message) FROM public.gamification_tips WHERE application='MAPADVENTURE' AND is_active ORDER BY random() LIMIT 1) ELSE NULL END);
END $$;

-- Retain/redefine the historical no-argument helper for safe upgrade; no global selection.
CREATE OR REPLACE FUNCTION private.mapadventure_state() RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$ SELECT private.mapadventure_state(NULL::uuid) $$;

CREATE OR REPLACE FUNCTION public.mapadventure(p_action text,p_payload jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=auth.uid(); lvl text; sc text; cfg jsonb; n public.map_adventure_topics%ROWTYPE; s private.mapadventure_sessions%ROWTYPE;
 aid uuid; pointer uuid; v_pool jsonb; q jsonb; a jsonb; r jsonb; v_answers jsonb; v_submit jsonb; effect jsonb; tool text; stage text; idx integer; total integer; correct integer; stars integer; pts integer; xp integer;
 ok boolean; passed boolean; token uuid; tier text; draw double precision; amount integer; rewards jsonb; eliminated jsonb; price integer; nickname text;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.profiles p JOIN auth.users au ON au.id=p.id WHERE p.id=u AND upper(btrim(p.account_type))='STUDENT' AND p.account_status='active'
 AND au.email_confirmed_at IS NOT NULL AND au.deleted_at IS NULL AND (au.banned_until IS NULL OR au.banned_until<=now())) THEN
  RAISE EXCEPTION 'Active authenticated STUDENT account required' USING ERRCODE='42501'; END IF;
 IF p_action IS NULL OR p_action NOT IN('bootstrap','settings','material','read_complete','start','answer','timeout','next','previous','use_tool','complete_node','complete_island','gacha','buy') THEN RAISE EXCEPTION 'Invalid action' USING ERRCODE='22023'; END IF;
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>65536 THEN RAISE EXCEPTION 'Invalid payload' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE NOT(k=ANY(CASE p_action
 WHEN 'bootstrap' THEN ARRAY['attempt_id'] WHEN 'settings' THEN ARRAY['settings'] WHEN 'material' THEN ARRAY['nodeId'] WHEN 'read_complete' THEN ARRAY['nodeId','readToken']
 WHEN 'start' THEN ARRAY['nodeId','stage','replay'] WHEN 'answer' THEN ARRAY['attempt_id','question_id','answer_payload'] WHEN 'timeout' THEN ARRAY['attempt_id','question_id'] WHEN 'use_tool' THEN ARRAY['attempt_id','question_id','tool']
 WHEN 'next' THEN ARRAY['attempt_id','question_id'] WHEN 'previous' THEN ARRAY['attempt_id','question_id'] WHEN 'complete_node' THEN ARRAY['attempt_id'] WHEN 'complete_island' THEN ARRAY['islandId'] WHEN 'gacha' THEN ARRAY['nodeId','chestTier'] ELSE ARRAY['tool'] END))) THEN
  RAISE EXCEPTION 'Unknown payload field; client scores/user/tools/tier overrides forbidden' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('mapadventure:user:'||u::text,0));
 SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
 IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') THEN RAISE EXCEPTION 'Persisted education level unavailable'; END IF;
 IF p_action='settings' THEN
  -- Subject changes do not abandon or expire any unfinished stage.
  cfg:=private.mapadventure_settings(coalesce(p_payload->'settings','{}'));
 ELSE cfg:=private.mapadventure_settings(); END IF;
 SELECT subject_code INTO sc FROM public.subjects WHERE name=cfg->>'SUBJECT' AND lower(education_level_id)=lvl AND is_active;
 IF sc IS NULL THEN RAISE EXCEPTION 'Selected subject unavailable for profile level'; END IF;
 INSERT INTO public.map_adventure_status(user_id) VALUES(u) ON CONFLICT DO NOTHING;
 INSERT INTO public.map_adventure_tools(user_id) VALUES(u) ON CONFLICT DO NOTHING;
 INSERT INTO public.user_wallet(user_id,points) SELECT u,points FROM public.map_adventure_status WHERE user_id=u ON CONFLICT DO NOTHING;
 PERFORM private.mapadventure_seed(lvl,sc,cfg->>'SUBJECT');
 IF p_action IN('material','read_complete','start','gacha') THEN
  SELECT * INTO n FROM public.map_adventure_topics WHERE id=(p_payload->>'nodeId')::uuid AND user_id=u AND education_level=lvl AND subject_code=sc FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Node unavailable' USING ERRCODE='42501'; END IF;
 END IF;
 IF p_action='material' THEN
  IF n.material_status='LOCKED' THEN RAISE EXCEPTION 'Node locked'; END IF;
  INSERT INTO private.mapadventure_reads(node_id,user_id) VALUES(n.id,u) ON CONFLICT DO NOTHING;
  SELECT r1.token INTO token FROM private.mapadventure_reads r1 WHERE node_id=n.id AND user_id=u;
  RETURN private.mapadventure_state(aid)||jsonb_build_object('material',(SELECT jsonb_build_object('nodeId',n.id,'text',learning_material,'url',learning_material_url,'readToken',token) FROM public.subject_topics WHERE id=n.subject_topic_id));
 ELSIF p_action='read_complete' THEN
  IF NOT EXISTS(SELECT 1 FROM private.mapadventure_reads rd WHERE rd.node_id=n.id AND rd.user_id=u AND rd.token=(p_payload->>'readToken')::uuid) THEN RAISE EXCEPTION 'Open material first; valid readToken required' USING ERRCODE='42501'; END IF;
  PERFORM private.mapadventure_progress(n.id,'material',3);
 ELSIF p_action='start' THEN
  stage:=p_payload->>'stage';
  IF p_payload ? 'replay' AND jsonb_typeof(p_payload->'replay') IS DISTINCT FROM 'boolean' THEN
   RAISE EXCEPTION 'Invalid replay choice' USING ERRCODE='22023';
  END IF;
  IF stage IS NULL OR stage NOT IN('practice','sidequest','gatekeeper') THEN RAISE EXCEPTION 'Invalid stage' USING ERRCODE='22023'; END IF;
  IF coalesce(to_jsonb(n)->>(stage||'_status'),'LOCKED') NOT IN('UNLOCKED','COMPLETED') THEN RAISE EXCEPTION 'Node locked'; END IF;
  pointer:=(to_jsonb(n)->>(stage||'_attempt_id'))::uuid;
  IF pointer IS NOT NULL THEN
   SELECT ms.* INTO s FROM private.mapadventure_sessions ms JOIN public.exam_attempts e ON e.id=ms.attempt_id
    WHERE ms.attempt_id=pointer AND ms.user_id=u AND ms.node_id=n.id AND ms.stage=p_payload->>'stage'
    AND e.user_id=u AND e.attempt_type='GAMIFICATION' AND e.gamification_app='MAPADVENTURE' FOR UPDATE OF ms;
   IF NOT FOUND THEN RAISE EXCEPTION 'Attempt pointer unavailable' USING ERRCODE='42501'; END IF;
   IF p_payload->'replay'='false'::jsonb THEN
    IF s.result IS NULL OR to_jsonb(n)->>(stage||'_status') IS DISTINCT FROM 'COMPLETED'
      OR NOT EXISTS(SELECT 1 FROM public.exam_attempts e WHERE e.id=pointer AND e.user_id=u AND e.attempt_status='SUBMITTED') THEN
     RAISE EXCEPTION 'Submitted result unavailable' USING ERRCODE='22023';
    END IF;
    RETURN private.mapadventure_state(NULL::uuid)||jsonb_build_object('result',s.result);
   END IF;
   IF s.result IS NOT NULL AND to_jsonb(n)->>(stage||'_status')='UNLOCKED'
     AND coalesce((s.result->>'passed')::boolean,false) THEN
    -- Recover a stale successful status without paying first-completion rewards twice.
    -- Failed UNLOCKED attempts must retry, never fabricate a pass/unlock downstream.
    EXECUTE format('UPDATE public.map_adventure_topics SET %I=''COMPLETED'' WHERE id=$1',stage||'_status') USING n.id;
    PERFORM private.mapadventure_progress(n.id,stage,coalesce((s.result->>'stars')::integer,0));
    IF stage='practice' THEN
     UPDATE public.map_adventure_topics SET sidequest_status=CASE WHEN sidequest_status='LOCKED' THEN 'UNLOCKED' ELSE sidequest_status END,
      gatekeeper_status=CASE WHEN gatekeeper_status='LOCKED' THEN 'UNLOCKED' ELSE gatekeeper_status END WHERE id=n.id;
    ELSIF stage='sidequest' THEN
     UPDATE public.map_adventure_topics SET mysterychest_status='UNLOCKED' WHERE id=n.id AND mysterychest_status='LOCKED';
    ELSE
     UPDATE public.map_adventure_themes h SET status='COMPLETED',completed_at=coalesce(completed_at,clock_timestamp()) WHERE h.id=n.theme_id
      AND NOT EXISTS(SELECT 1 FROM public.map_adventure_topics WHERE theme_id=h.id AND gatekeeper_status<>'COMPLETED');
    END IF;
    PERFORM private.mapadventure_seed(lvl,sc,cfg->>'SUBJECT');
    RETURN private.mapadventure_state(aid)||jsonb_build_object('resumed',false);
   END IF;
  END IF;
  IF p_payload->'replay'='false'::jsonb THEN
   RAISE EXCEPTION 'Submitted result unavailable' USING ERRCODE='22023';
  END IF;
  SELECT * INTO s FROM private.mapadventure_sessions ms WHERE ms.user_id=u AND ms.node_id=n.id AND ms.stage=p_payload->>'stage' AND ms.result IS NULL FOR UPDATE;
  IF FOUND THEN
   aid:=s.attempt_id;
   IF pointer IS NOT NULL AND pointer<>s.attempt_id THEN RAISE EXCEPTION 'Attempt pointer conflicts with active session' USING ERRCODE='42501'; END IF;
   -- Adopt an owned pre-pointer legacy session rather than reroll its frozen questions.
   EXECUTE format('UPDATE public.map_adventure_topics SET %I=$1 WHERE id=$2',stage||'_attempt_id') USING s.attempt_id,n.id;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('resumed',true);
  END IF;
  total:=CASE WHEN stage='practice' THEN 3 ELSE 5 END;
  aid:=gen_random_uuid();
  INSERT INTO private.mapadventure_sessions(attempt_id,user_id,node_id,stage,pool,writing_results)
   VALUES(aid,u,n.id,stage,'[]'::jsonb,true);
  INSERT INTO public.exam_attempts(id,user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,gamification_app,started_at,deadline_at)
   VALUES(aid,u,upper(lvl),CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END,cfg->>'SUBJECT',60,0,'GAMIFICATION','MAPADVENTURE',clock_timestamp(),NULL);
  v_pool:=(public.get_gamification_questions(
   aid,
   total,
   n.theme,
   n.topic,
   CASE stage WHEN 'practice' THEN 'MUDAH' WHEN 'sidequest' THEN 'SULIT' ELSE 'SEDANG' END,
   false
  ))->'questions';
  UPDATE private.mapadventure_sessions SET pool=v_pool,writing_results=false WHERE attempt_id=aid;
  EXECUTE format('UPDATE public.map_adventure_topics SET %I=$1 WHERE id=$2',stage||'_attempt_id') USING aid,n.id;
  RETURN private.mapadventure_state(aid)||jsonb_build_object('resumed',false);
 ELSIF p_action='bootstrap' AND p_payload ? 'attempt_id' THEN
  aid:=(p_payload->>'attempt_id')::uuid;
  IF NOT EXISTS(SELECT 1 FROM private.mapadventure_sessions ms JOIN public.map_adventure_topics nd ON nd.id=ms.node_id
   WHERE ms.attempt_id=aid AND ms.user_id=u AND nd.user_id=u AND nd.education_level=lvl AND nd.subject_code=sc) THEN
   RAISE EXCEPTION 'Session unavailable' USING ERRCODE='42501'; END IF;
  SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=aid AND user_id=u;
  IF s.result IS NOT NULL THEN RETURN private.mapadventure_state(aid)||jsonb_build_object('result',s.result); END IF;
 ELSIF p_action IN('answer','timeout','next','previous','use_tool','complete_node') THEN
  aid:=(p_payload->>'attempt_id')::uuid;
  IF aid IS NULL OR (p_action IN('answer','timeout','next','previous','use_tool') AND (p_payload->>'question_id') IS NULL) THEN RAISE EXCEPTION 'Missing session/question keys' USING ERRCODE='22023'; END IF;
  PERFORM private.mapadventure_timer(aid);
  SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=aid AND user_id=u FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Session unavailable' USING ERRCODE='42501'; END IF;
  IF p_action='complete_node' AND s.result IS NOT NULL THEN RETURN private.mapadventure_state(aid)||jsonb_build_object('result',s.result); END IF;
  IF s.result IS NOT NULL THEN RAISE EXCEPTION 'Session already finished'; END IF;
  SELECT * INTO STRICT n FROM public.map_adventure_topics WHERE id=s.node_id AND user_id=u;
  IF n.education_level<>lvl OR n.subject_code<>sc THEN RAISE EXCEPTION 'Session profile/subject changed'; END IF;
  idx:=s.question_index; total:=jsonb_array_length(s.pool); q:=s.pool->idx;
  IF p_action IN('next','previous') THEN
   IF q->>'id' IS DISTINCT FROM p_payload->>'question_id' THEN RAISE EXCEPTION 'Only current frozen question may be used' USING ERRCODE='22023'; END IF;
   UPDATE private.mapadventure_sessions SET question_index=greatest(0,least(total-1,idx+CASE WHEN p_action='next' THEN 1 ELSE -1 END)) WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid);
  END IF;
  IF p_action IN('answer','timeout','use_tool') THEN
   IF q IS NULL OR q->>'id' IS DISTINCT FROM p_payload->>'question_id' THEN RAISE EXCEPTION 'Only current frozen question may be used' USING ERRCODE='22023'; END IF;
   -- Retired tools fail closed before any replay/debit, even on already answered slots.
   IF p_action='use_tool' AND (p_payload->>'tool' IS NULL OR p_payload->>'tool' NOT IN('clue','freezetime','fiftyfifty')) THEN RAISE EXCEPTION 'Invalid tool' USING ERRCODE='22023'; END IF;
   -- SecondChance removed: every locked answer (correct, wrong, or timeout) is final and replays.
   IF s.feedback IS NOT NULL THEN
    RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',s.feedback);
   END IF;
  END IF;
  IF p_action='timeout' THEN RAISE EXCEPTION 'Current question has not expired' USING ERRCODE='22023'; END IF;
  IF p_action='answer' THEN
   a:=p_payload->'answer_payload'; IF NOT private.mapadventure_draft_valid(q,a) THEN RAISE EXCEPTION 'Invalid draft' USING ERRCODE='22023'; END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(s.effects->'eliminated','[]')) e JOIN jsonb_array_elements_text(coalesce(a->'option_codes','[]')) c ON c=e) THEN RAISE EXCEPTION 'Eliminated option cannot be selected'; END IF;
   effect:=jsonb_build_object('question_id',q->>'id','accepted',true);
   UPDATE private.mapadventure_sessions SET records=(SELECT coalesce(jsonb_agg(value),'[]') FROM jsonb_array_elements(records) WHERE value->>'question_id'<>q->>'id')||jsonb_build_array(jsonb_build_object('question_id',q->>'id','answer_payload',a,'is_timeout',false)) WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',effect);
  ELSIF p_action='use_tool' THEN
   tool:=p_payload->>'tool'; -- whitelist already enforced above; inventory rows stay preserved.

   IF EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) x WHERE (x->>'question_id'=q->>'id' OR (x->>'question_index')::integer=idx) AND x->>'tool'=tool) THEN RAISE EXCEPTION 'Tool already used on question'; END IF;
   effect:='{}';
   IF tool='freezetime' THEN
    IF s.stage<>'sidequest' THEN RAISE EXCEPTION 'Only sidequest is timed; freezetime unavailable' USING ERRCODE='22023'; END IF;
    UPDATE private.mapadventure_sessions SET question_ledger=jsonb_set(jsonb_set(question_ledger,ARRAY[idx::text,'deadline_at'],to_jsonb(question_deadline_at+interval '30 seconds')),ARRAY[idx::text,'total_seconds'],to_jsonb(coalesce((question_ledger->idx::text->>'total_seconds')::numeric,greatest(1,coalesce((q->>'estimate_minutes')::numeric,2)*60))+30)) WHERE attempt_id=aid;
   ELSIF tool='clue' THEN
    IF nullif(btrim(q->>'clue'),'') IS NULL THEN RAISE EXCEPTION 'No clue available'; END IF;
    effect:=jsonb_build_object('clue',q->>'clue');
   ELSIF tool='fiftyfifty' THEN
    IF q->>'type'<>'PG_TUNGGAL' THEN RAISE EXCEPTION 'fiftyfifty only supports PG_TUNGGAL'; END IF;
    SELECT coalesce(jsonb_agg(code),'[]') INTO eliminated FROM (SELECT o->>'option_code' code FROM jsonb_array_elements(q->'options') o
     WHERE NOT (q->'answer_keys'->'option_codes' ? (o->>'option_code')) ORDER BY random() LIMIT greatest(1,(jsonb_array_length(q->'options')-1)/2)) x;
    effect:=jsonb_build_object('eliminated',eliminated);
   END IF;
   PERFORM 1 FROM public.map_adventure_tools WHERE user_id=u FOR UPDATE;
   IF (SELECT (to_jsonb(t)->>tool)::integer FROM public.map_adventure_tools t WHERE user_id=u)<=0 THEN RAISE EXCEPTION 'Tool inventory empty'; END IF;
   UPDATE public.map_adventure_tools SET freezetime=freezetime-CASE WHEN tool='freezetime' THEN 1 ELSE 0 END,clue=clue-CASE WHEN tool='clue' THEN 1 ELSE 0 END,fiftyfifty=fiftyfifty-CASE WHEN tool='fiftyfifty' THEN 1 ELSE 0 END WHERE user_id=u;
   UPDATE private.mapadventure_sessions SET question_ledger=jsonb_set(question_ledger,ARRAY[idx::text,'effects'],effects||effect),tools=tools||jsonb_build_array(jsonb_build_object('tool',tool,'question_id',q->>'id','question_index',idx)),effects=effects||effect WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid);
  ELSE
   -- Return a normal state (not an exception) so expired locks and cursor persist.
   FOR idx IN 0..total-1 LOOP
    q:=s.pool->idx;
    SELECT value INTO r FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=q->>'id';
    IF NOT coalesce((r->>'is_timeout')::boolean,false) AND NOT private.mapadventure_complete(q,r->'answer_payload') THEN
     UPDATE private.mapadventure_sessions SET question_index=idx WHERE attempt_id=aid;
     RETURN private.mapadventure_state(aid)||jsonb_build_object('notice','Lengkapi jawaban soal '||(idx+1)||' sebelum menyelesaikan sesi.');
    END IF;
   END LOOP;
   SELECT jsonb_agg(rec.value||jsonb_build_object('correct',CASE WHEN coalesce((rec.value->>'is_timeout')::boolean,false) THEN false ELSE private.virtualpet_grade((SELECT x FROM jsonb_array_elements(s.pool) x WHERE x->>'id'=rec.value->>'question_id'),rec.value->'answer_payload') END)) INTO s.records FROM jsonb_array_elements(s.records) rec;
   UPDATE private.mapadventure_sessions SET records=s.records WHERE attempt_id=aid;
   SELECT coalesce(jsonb_agg(jsonb_build_object(
    'question_id', rec->>'question_id',
    'answer_payload', coalesce(rec->'answer_payload','{}'::jsonb),
    'is_timeout', coalesce((rec->>'is_timeout')::boolean,false)
   ) ORDER BY ord),'[]'::jsonb)
   INTO v_answers
   FROM jsonb_array_elements(s.pool) WITH ORDINALITY AS p(qdoc,ord)
   JOIN LATERAL(SELECT value rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=qdoc->>'id' LIMIT 1) a0 ON true;
   UPDATE private.mapadventure_sessions SET writing_results=true WHERE attempt_id=aid;
   v_submit:=public.submit_gamification_attempt(aid,v_answers);
   correct:=(v_submit->>'correct_answers')::integer;
   total:=(v_submit->>'total_questions')::integer;
   -- Practice and sidequest require every answer correct; gatekeeper allows 80%.
   passed:=CASE WHEN s.stage='gatekeeper' THEN correct*100>=total*80 ELSE correct=total END;
   stars:=CASE WHEN NOT passed THEN 0 WHEN jsonb_array_length(s.tools)>0 THEN 2 ELSE 3 END;
   IF passed THEN
    PERFORM private.mapadventure_progress(n.id,s.stage,stars);
   END IF;
   pts:=CASE WHEN NOT passed OR to_jsonb(n)->>(s.stage||'_status')='COMPLETED' THEN 0 WHEN s.stage='practice' THEN 25 ELSE 50 END;
   xp:=CASE WHEN NOT passed OR to_jsonb(n)->>(s.stage||'_status')='COMPLETED' THEN 0 WHEN s.stage='sidequest' THEN 5 ELSE 1 END;
   r:=jsonb_build_object('attempt_id',aid,'nodeId',n.id,'stage',s.stage,'passed',passed,'correct',correct,'total',total,'score',(v_submit->>'score')::numeric,'stars',stars,
    'best_stars',greatest(stars,coalesce((to_jsonb(n)->>(s.stage||'_stars'))::integer,0)),
    'review',(SELECT jsonb_agg(jsonb_build_object('question',x-'clue','answer_payload',rec->'answer_payload','correct',rec->'correct','is_timeout',coalesce(rec->'is_timeout','false'::jsonb)) ORDER BY ord)
     FROM jsonb_array_elements(s.pool) WITH ORDINALITY e(x,ord)
     JOIN LATERAL(SELECT value rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=x->>'id') a1 ON true),
    'tools',s.tools,'points',pts,'xp',xp);
   INSERT INTO public.map_adventure_logs(user_id,topic_attempt_id,node_type,exam_attempt_id,stars)
    VALUES(u,n.id,upper(s.stage),aid,stars);
   UPDATE private.mapadventure_sessions SET result=r,writing_results=false WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('result',r);
  END IF;
 ELSIF p_action='gacha' THEN
  IF n.mysterychest_status='COMPLETED' THEN RETURN private.mapadventure_state(aid)||jsonb_build_object('reward',n.chest_reward); END IF;
  IF n.mysterychest_status<>'UNLOCKED' THEN RAISE EXCEPTION 'Chest locked'; END IF;
  SELECT CASE WHEN order_number=1 THEN 'wooden' WHEN order_number=2 THEN 'silver' ELSE 'golden' END INTO tier FROM public.map_adventure_themes WHERE id=n.theme_id;
  draw:=random(); rewards:=jsonb_build_object('tier',tier,'points',0,'tools','{}'::jsonb);
  IF (tier='wooden' AND draw<0.7) OR (tier='silver' AND draw<0.6) OR (tier='golden' AND draw<0.5) THEN
   amount:=CASE tier WHEN 'wooden' THEN 20+floor(random()*41)::integer WHEN 'silver' THEN 75+floor(random()*76)::integer ELSE 200+floor(random()*301)::integer END;
   PERFORM private.mapadventure_credit(amount,0,NULL); rewards:=jsonb_set(rewards,'{points}',to_jsonb(amount));
  ELSE
   IF tier='wooden' THEN tool:=CASE WHEN random()<0.5 THEN 'clue' ELSE 'freezetime' END; effect:=jsonb_build_object(tool,1);
   ELSIF tier='silver' THEN tool:=CASE WHEN random()<0.5 THEN 'fiftyfifty' ELSE 'clue' END; effect:=jsonb_build_object(tool,1);
   ELSE effect:=CASE WHEN random()<0.5 THEN '{"freezetime":1}'::jsonb ELSE '{"fiftyfifty":1,"clue":1}'::jsonb END; END IF;
   UPDATE public.map_adventure_tools SET clue=clue+coalesce((effect->>'clue')::integer,0),freezetime=freezetime+coalesce((effect->>'freezetime')::integer,0),
    fiftyfifty=fiftyfifty+coalesce((effect->>'fiftyfifty')::integer,0) WHERE user_id=u;
   rewards:=jsonb_set(rewards,'{tools}',effect);
  END IF;
  SELECT coalesce(nullif(btrim(p.nickname),''),nullif(btrim(p.full_name),''),'Siswa') INTO nickname FROM public.profiles p WHERE p.id=u;
  PERFORM private.mapadventure_credit(0,0,nickname||' menemukan kotak misteri di pulau '||n.theme);
  UPDATE public.map_adventure_topics SET mysterychest_status='COMPLETED',mysterychest_completed_at=clock_timestamp(),chest_reward=rewards WHERE id=n.id;
  RETURN private.mapadventure_state(aid)||jsonb_build_object('reward',rewards);
 ELSIF p_action='buy' THEN
  tool:=p_payload->>'tool'; price:=CASE tool WHEN 'clue' THEN 30 WHEN 'freezetime' THEN 40 WHEN 'fiftyfifty' THEN 50 ELSE NULL END;
  -- skipreplace/secondchance are retired entirely: their inventory columns are dropped by this migration.
  IF price IS NULL THEN RAISE EXCEPTION 'Tool not for sale'; END IF;
  PERFORM private.mapadventure_credit(-price,0,NULL);
  UPDATE public.map_adventure_tools SET freezetime=freezetime+CASE WHEN tool='freezetime' THEN 1 ELSE 0 END,clue=clue+CASE WHEN tool='clue' THEN 1 ELSE 0 END,fiftyfifty=fiftyfifty+CASE WHEN tool='fiftyfifty' THEN 1 ELSE 0 END WHERE user_id=u;
 ELSIF p_action='complete_island' THEN
  IF NOT EXISTS(SELECT 1 FROM public.map_adventure_themes WHERE id=(p_payload->>'islandId')::uuid AND user_id=u AND education_level=lvl AND subject_code=sc AND status='COMPLETED') THEN RAISE EXCEPTION 'Island not complete or unavailable'; END IF;
  -- Gatekeepers already finalized island and unlocked next theme; no extra reward.
 END IF;
 RETURN private.mapadventure_state(aid);
END $$;

REVOKE ALL ON FUNCTION private.mapadventure_complete(jsonb,jsonb),private.mapadventure_draft_valid(jsonb,jsonb) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.mapadventure_settings(jsonb),private.mapadventure_seed(text,text,text),
 private.mapadventure_credit(integer,integer,text),private.mapadventure_progress(uuid,text,integer),private.mapadventure_guard_exam(),private.mapadventure_timer(uuid),private.mapadventure_state(),private.mapadventure_state(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.mapadventure(text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.mapadventure(text,jsonb) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
