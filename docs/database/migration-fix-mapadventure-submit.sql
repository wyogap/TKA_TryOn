-- Perbaikan RPC public.mapadventure & private.mapadventure_state untuk mendukung action 'submit'
-- (menghindari error: "Unknown payload field; client scores/user/tools/tier overrides forbidden").
-- Jalankan di Supabase SQL Editor.
BEGIN;

CREATE OR REPLACE FUNCTION private.mapadventure_state(p_attempt uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE cfg jsonb; lvl text; sc text; active jsonb; s private.mapadventure_sessions%ROWTYPE; q jsonb; idx integer; qs jsonb;
BEGIN
 cfg:=private.mapadventure_settings();
 SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=auth.uid();
 SELECT subject_code INTO STRICT sc FROM public.subjects WHERE name=cfg->>'SUBJECT' AND lower(education_level_id)=lvl AND is_active;
 PERFORM private.mapadventure_timer(p_attempt);
 SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=p_attempt AND user_id=auth.uid() AND result IS NULL;
 IF FOUND THEN
  idx:=s.question_index; q:=s.pool->idx;
  SELECT coalesce(jsonb_agg(
   qdoc || jsonb_build_object(
    'has_clue', nullif(btrim(qdoc->>'clue'),'') IS NOT NULL,
    'answer_payload', coalesce(rec->'answer_payload', '{}'::jsonb),
    'is_timeout', coalesce((rec->>'is_timeout')::boolean, false),
    'locked', rec IS NOT NULL AND (coalesce((rec->>'is_timeout')::boolean, false) OR s.stage = 'sidequest'),
    'effects', coalesce(s.question_ledger->(ord - 1)::text->'effects', '{}'::jsonb)
   ) ORDER BY ord
  ), '[]'::jsonb) INTO qs
  FROM jsonb_array_elements(s.pool) WITH ORDINALITY AS p(qdoc, ord)
  LEFT JOIN LATERAL (
   SELECT value AS rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id' = qdoc->>'id' LIMIT 1
  ) r ON true;

  active:=jsonb_build_object('attempt_id',s.attempt_id,'nodeId',s.node_id,'stage',s.stage,'index',idx,'total',jsonb_array_length(s.pool),
   'question',(q-'answer_keys'-'clue'-'explanation')||jsonb_build_object('has_clue',nullif(btrim(q->>'clue'),'') IS NOT NULL),
   'questions',qs,
   'tools',s.tools,'effects',s.effects,'answered',jsonb_array_length(s.records),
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

CREATE OR REPLACE FUNCTION public.mapadventure(p_action text,p_payload jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=auth.uid(); lvl text; sc text; cfg jsonb; n public.map_adventure_topics%ROWTYPE; s private.mapadventure_sessions%ROWTYPE;
 aid uuid; pointer uuid; v_pool jsonb; q jsonb; a jsonb; r jsonb; v_answers jsonb; v_submit jsonb; effect jsonb; tool text; stage text; idx integer; total integer; correct integer; stars integer; pts integer; xp integer;
 ok boolean; passed boolean; token uuid; tier text; draw double precision; amount integer; rewards jsonb; eliminated jsonb; price integer; nickname text;
 v_item jsonb; v_qid text; v_elim jsonb; v_records jsonb; v_tools jsonb; v_used_clue integer:=0; v_used_freeze integer:=0; v_used_fifty integer:=0;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.profiles p JOIN auth.users au ON au.id=p.id WHERE p.id=u AND upper(btrim(p.account_type))='STUDENT' AND p.account_status='active'
 AND au.email_confirmed_at IS NOT NULL AND au.deleted_at IS NULL AND (au.banned_until IS NULL OR au.banned_until<=now())) THEN
  RAISE EXCEPTION 'Active authenticated STUDENT account required' USING ERRCODE='42501'; END IF;
 IF p_action IS NULL OR p_action NOT IN('bootstrap','settings','material','read_complete','start','answer','timeout','next','previous','use_tool','complete_node','submit','complete_island','gacha','buy') THEN RAISE EXCEPTION 'Invalid action' USING ERRCODE='22023'; END IF;
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>65536 THEN RAISE EXCEPTION 'Invalid payload' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE NOT(k=ANY(CASE p_action
 WHEN 'bootstrap' THEN ARRAY['attempt_id'] WHEN 'settings' THEN ARRAY['settings'] WHEN 'material' THEN ARRAY['nodeId'] WHEN 'read_complete' THEN ARRAY['nodeId','readToken']
 WHEN 'start' THEN ARRAY['nodeId','stage','replay'] WHEN 'answer' THEN ARRAY['attempt_id','question_id','answer_payload'] WHEN 'timeout' THEN ARRAY['attempt_id','question_id'] WHEN 'use_tool' THEN ARRAY['attempt_id','question_id','tool']
 WHEN 'next' THEN ARRAY['attempt_id','question_id'] WHEN 'previous' THEN ARRAY['attempt_id','question_id'] WHEN 'complete_node' THEN ARRAY['attempt_id']
 WHEN 'submit' THEN ARRAY['attempt_id','nodeId','answers','timeouts','tools']
 WHEN 'complete_island' THEN ARRAY['islandId'] WHEN 'gacha' THEN ARRAY['nodeId','chestTier'] ELSE ARRAY['tool'] END))) THEN
  RAISE EXCEPTION 'Unknown payload field; client scores/user/tools/tier overrides forbidden' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('mapadventure:user:'||u::text,0));
 SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
 IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') THEN RAISE EXCEPTION 'Persisted education level unavailable'; END IF;
 IF p_action='settings' THEN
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
 ELSIF p_action IN('answer','timeout','next','previous','use_tool','complete_node','submit') THEN
  aid:=(p_payload->>'attempt_id')::uuid;
  IF aid IS NULL OR (p_action IN('answer','timeout','next','previous','use_tool') AND (p_payload->>'question_id') IS NULL) THEN RAISE EXCEPTION 'Missing session/question keys' USING ERRCODE='22023'; END IF;
  PERFORM private.mapadventure_timer(aid);
  SELECT * INTO s FROM private.mapadventure_sessions WHERE attempt_id=aid AND user_id=u FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Session unavailable' USING ERRCODE='42501'; END IF;
  IF p_action IN('complete_node','submit') AND s.result IS NOT NULL THEN RETURN private.mapadventure_state(aid)||jsonb_build_object('result',s.result); END IF;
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
   IF p_action='use_tool' AND (p_payload->>'tool' IS NULL OR p_payload->>'tool' NOT IN('clue','freezetime','fiftyfifty')) THEN RAISE EXCEPTION 'Invalid tool' USING ERRCODE='22023'; END IF;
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
   tool:=p_payload->>'tool';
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
   -- complete_node atau submit (batch lokal)
   v_records:=coalesce(s.records,'[]'::jsonb);
   v_tools:=coalesce(s.tools,'[]'::jsonb);

   IF p_action='submit' THEN
    -- Validasi & debit pemakaian tool lokal
    IF p_payload ? 'tools' THEN
     IF jsonb_typeof(p_payload->'tools')<>'array' OR jsonb_array_length(p_payload->'tools')>10 THEN
      RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023';
     END IF;
     FOR v_item IN SELECT value FROM jsonb_array_elements(p_payload->'tools') LOOP
      v_qid:=v_item->>'question_id';
      tool:=v_item->>'tool';
      IF v_qid IS NULL OR tool IS NULL OR tool NOT IN('clue','freezetime','fiftyfifty') THEN
       RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023';
      END IF;
      SELECT x, (ord-1)::integer INTO q, idx FROM jsonb_array_elements(s.pool) WITH ORDINALITY AS p(x,ord) WHERE x->>'id'=v_qid LIMIT 1;
      IF q IS NULL THEN RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023'; END IF;
      IF EXISTS(SELECT 1 FROM jsonb_array_elements(v_tools) t WHERE (t->>'question_id'=v_qid OR (t->>'question_index')::integer=idx) AND t->>'tool'=tool) THEN
       RAISE EXCEPTION 'Tool already used on question' USING ERRCODE='22023';
      END IF;
      IF tool='freezetime' THEN
       IF s.stage<>'sidequest' THEN RAISE EXCEPTION 'Only sidequest is timed; freezetime unavailable' USING ERRCODE='22023'; END IF;
       v_used_freeze:=v_used_freeze+1;
      ELSIF tool='clue' THEN
       IF nullif(btrim(q->>'clue'),'') IS NULL THEN RAISE EXCEPTION 'No clue available' USING ERRCODE='22023'; END IF;
       v_used_clue:=v_used_clue+1;
      ELSIF tool='fiftyfifty' THEN
       v_elim:=private.mapadventure_eliminated(aid, v_qid);
       IF jsonb_array_length(coalesce(v_elim->'eliminated','[]'::jsonb))=0 THEN
        RAISE EXCEPTION 'No option to eliminate' USING ERRCODE='22023';
       END IF;
       v_used_fifty:=v_used_fifty+1;
      END IF;
      v_tools:=v_tools||jsonb_build_array(jsonb_build_object('tool',tool,'question_id',v_qid,'question_index',idx));
     END LOOP;

     IF v_used_clue>0 OR v_used_freeze>0 OR v_used_fifty>0 THEN
      PERFORM 1 FROM public.map_adventure_tools WHERE user_id=u FOR UPDATE;
      IF EXISTS(
       SELECT 1 FROM public.map_adventure_tools t
       WHERE t.user_id=u AND (t.clue < v_used_clue OR t.freezetime < v_used_freeze OR t.fiftyfifty < v_used_fifty)
      ) THEN
       RAISE EXCEPTION 'Tool inventory empty' USING ERRCODE='22023';
      END IF;
      UPDATE public.map_adventure_tools
      SET clue=clue-v_used_clue, freezetime=freezetime-v_used_freeze, fiftyfifty=fiftyfifty-v_used_fifty
      WHERE user_id=u;
     END IF;
     s.tools:=v_tools;
     UPDATE private.mapadventure_sessions SET tools=v_tools WHERE attempt_id=aid;
    END IF;

    -- Terapkan timeouts lokal (hanya untuk sidequest)
    IF p_payload ? 'timeouts' THEN
     IF jsonb_typeof(p_payload->'timeouts')<>'array' OR jsonb_array_length(p_payload->'timeouts')>10 THEN
      RAISE EXCEPTION 'Invalid payload' USING ERRCODE='22023';
     END IF;
     IF jsonb_array_length(p_payload->'timeouts')>0 AND s.stage<>'sidequest' THEN
      RAISE EXCEPTION 'Only sidequest questions can time out' USING ERRCODE='22023';
     END IF;
     FOR v_qid IN SELECT value FROM jsonb_array_elements_text(p_payload->'timeouts') LOOP
      IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(s.pool) x WHERE x->>'id'=v_qid) THEN
       RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023';
      END IF;
      IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(v_records) r0 WHERE r0->>'question_id'=v_qid) THEN
       v_records:=(SELECT coalesce(jsonb_agg(value),'[]'::jsonb) FROM jsonb_array_elements(v_records) WHERE value->>'question_id'<>v_qid)
        || jsonb_build_array(jsonb_build_object('question_id',v_qid,'answer_payload','{}'::jsonb,'is_timeout',true));
      END IF;
     END LOOP;
    END IF;

    -- Terapkan batch answers lokal
    IF p_payload ? 'answers' THEN
     IF jsonb_typeof(p_payload->'answers')<>'array' OR jsonb_array_length(p_payload->'answers')>10 THEN
      RAISE EXCEPTION 'Invalid payload' USING ERRCODE='22023';
     END IF;
     FOR v_item IN SELECT value FROM jsonb_array_elements(p_payload->'answers') LOOP
      v_qid:=v_item->>'question_id';
      a:=v_item->'answer_payload';
      SELECT x INTO q FROM jsonb_array_elements(s.pool) x WHERE x->>'id'=v_qid LIMIT 1;
      IF q IS NULL THEN RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023'; END IF;
      IF EXISTS(SELECT 1 FROM jsonb_array_elements(v_records) r0 WHERE r0->>'question_id'=v_qid AND coalesce((r0->>'is_timeout')::boolean,false)) THEN
       CONTINUE;
      END IF;
      IF NOT private.mapadventure_draft_valid(q,a) THEN RAISE EXCEPTION 'Invalid draft' USING ERRCODE='22023'; END IF;
      IF EXISTS(SELECT 1 FROM jsonb_array_elements(v_tools) t WHERE t->>'question_id'=v_qid AND t->>'tool'='fiftyfifty') THEN
       v_elim:=coalesce(private.mapadventure_eliminated(aid,v_qid)->'eliminated','[]'::jsonb);
       IF q->>'type'<>'PGK_KATEGORI' AND EXISTS(
        SELECT 1 FROM jsonb_array_elements_text(v_elim) e
        JOIN jsonb_array_elements_text(coalesce(a->'option_codes','[]'::jsonb)) c ON c=e
       ) THEN
        RAISE EXCEPTION 'Eliminated option cannot be selected' USING ERRCODE='22023';
       END IF;
      END IF;
      v_records:=(SELECT coalesce(jsonb_agg(value),'[]'::jsonb) FROM jsonb_array_elements(v_records) WHERE value->>'question_id'<>v_qid)
       || jsonb_build_array(jsonb_build_object('question_id',v_qid,'answer_payload',a,'is_timeout',false));
     END LOOP;
    END IF;

    s.records:=v_records;
    UPDATE private.mapadventure_sessions SET records=v_records WHERE attempt_id=aid;
   END IF;

   FOR idx IN 0..total-1 LOOP
    q:=s.pool->idx;
    SELECT value INTO r FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=q->>'id';
    v_elim:=CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) t WHERE t->>'question_id'=q->>'id' AND t->>'tool'='fiftyfifty')
     THEN coalesce(private.mapadventure_eliminated(aid,q->>'id')->'eliminated','[]'::jsonb)
     ELSE '[]'::jsonb END;
    IF NOT coalesce((r->>'is_timeout')::boolean,false) AND NOT private.mapadventure_slot_complete(q,r->'answer_payload',v_elim) THEN
     UPDATE private.mapadventure_sessions SET question_index=idx WHERE attempt_id=aid;
     RETURN private.mapadventure_state(aid)||jsonb_build_object('notice','Lengkapi jawaban soal '||(idx+1)||' sebelum menyelesaikan sesi.');
    END IF;
   END LOOP;

   SELECT jsonb_agg(
    rec.value || jsonb_build_object(
     'correct',
     CASE WHEN coalesce((rec.value->>'is_timeout')::boolean,false) THEN false
      ELSE private.mapadventure_slot_grade(
       (SELECT x FROM jsonb_array_elements(s.pool) x WHERE x->>'id'=rec.value->>'question_id'),
       rec.value->'answer_payload',
       CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) t WHERE t->>'question_id'=rec.value->>'question_id' AND t->>'tool'='fiftyfifty')
        THEN coalesce(private.mapadventure_eliminated(aid,rec.value->>'question_id')->'eliminated','[]'::jsonb)
        ELSE '[]'::jsonb END
      )
     END
    )
   ) INTO s.records FROM jsonb_array_elements(s.records) rec;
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
  IF price IS NULL THEN RAISE EXCEPTION 'Tool not for sale'; END IF;
  PERFORM private.mapadventure_credit(-price,0,NULL);
  UPDATE public.map_adventure_tools SET freezetime=freezetime+CASE WHEN tool='freezetime' THEN 1 ELSE 0 END,clue=clue+CASE WHEN tool='clue' THEN 1 ELSE 0 END,fiftyfifty=fiftyfifty+CASE WHEN tool='fiftyfifty' THEN 1 ELSE 0 END WHERE user_id=u;
 ELSIF p_action='complete_island' THEN
  IF NOT EXISTS(SELECT 1 FROM public.map_adventure_themes WHERE id=(p_payload->>'islandId')::uuid AND user_id=u AND education_level=lvl AND subject_code=sc AND status='COMPLETED') THEN RAISE EXCEPTION 'Island not complete or unavailable'; END IF;
 END IF;
 RETURN private.mapadventure_state(aid);
END $$;

NOTIFY pgrst, 'reload schema';
COMMIT;
