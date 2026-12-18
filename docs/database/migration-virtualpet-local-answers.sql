-- MANUAL DEPLOY ONLY; see ../VIRTUALPET_LOCAL_ANSWERS.md. No live DB automation.
-- Kontrak "jawaban lokal, submit batch di akhir" untuk mode KUIZ, HOTS, dan
-- PENYELAMATAN pada VirtualPet (analog pola MapAdventure 2026-12-05).
--
-- Prasyarat: migration-gamification-foundation.sql, migration-gamification-common.sql,
-- dan migration-virtualpet.sql (kanonis) sudah terpasang. Berkas ini ADDITIVE dan
-- REPEATABLE: hanya mengganti dua fungsi (private.virtualpet_state(uuid), helper
-- no-arg, dan public.virtualpet(text,jsonb)) tanpa mengubah skema tabel, tanpa
-- menyentuh baris pet/inventory/sesi/attempt/progres historis, tanpa mengubah
-- trigger guard, dan tanpa menghapus action lama (bootstrap/settings/adopt/feed/
-- start/finish tetap dengan kontrak payload yang sama — finish sudah menerima
-- batch seluruh jawaban sejak migrasi kanonis).
--
-- Perubahan perilaku:
--  1. private.virtualpet_state(uuid) tidak lagi memproyeksikan pool mentah.
--     session.questions kini whitelist tanpa bocor kunci: kolom answer_keys,
--     clue, dan explanation dihapus dari setiap slot beku selama sesi aktif.
--     (Sebelumnya pool dikirim apa adanya sebagai "tradeoff disengaja" untuk
--     game low-stakes; kontrak baru menutupnya dan memindahkan review ke server.)
--  2. public.virtualpet action 'finish' menambahkan 'review' pada result beku:
--     daftar {question (dengan answer_keys+explanation, tanpa clue mentah),
--     answer_payload, correct, is_timeout} yang dinilai otoritatif dari pool
--     beku memakai private.virtualpet_grade. Kunci hanya terbuka SETELAH
--     finalisasi; replay finish mengembalikan result beku yang sama (idempoten).
--  3. Aturan server authority tetap dan tidak dilonggarkan: jawaban harus
--     milik pool beku ("Answer does not belong to frozen question pool"),
--     tepat satu per soal, tanpa duplikat; PGK_MA kosong dan kategori tidak
--     lengkap ditolak sebelum submit_gamification_attempt dipanggil.
--     VirtualPet tidak punya timer/lock per soal (sesi "tanpa batas waktu"),
--     sehingga tidak ada kolom records/timeout baru — jawaban server baru
--     terbentuk sekali, saat finish batch.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

CREATE OR REPLACE FUNCTION private.virtualpet_state(p_attempt uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE p public.virtual_pets%ROWTYPE; cfg jsonb; pet jsonb; inv jsonb; active jsonb;
BEGIN
  cfg:=private.virtualpet_settings();
  SELECT * INTO p FROM public.virtual_pets WHERE user_id=auth.uid() AND is_active;
  IF FOUND THEN
    pet:=(to_jsonb(p)-'type'-'name'-'xp_score')||jsonb_build_object('pet_type',p.type,'pet_name',p.name,'xp',p.xp_score);
    SELECT to_jsonb(i)-'id'-'virtual_pet_id' INTO inv FROM public.virtual_pet_items i WHERE virtual_pet_id=p.id;
  END IF;
  IF p_attempt IS NOT NULL THEN
    -- Kontrak jawaban lokal: proyeksi slot beku tanpa answer_keys/clue/explanation.
    SELECT jsonb_build_object('attempt_id',s.attempt_id,'pet_id',s.pet_id,'scenario',s.scenario,
      'subject',ea.subject_name,
      'questions',(SELECT coalesce(jsonb_agg(x.value-'answer_keys'-'clue'-'explanation' ORDER BY x.ord),'[]'::jsonb)
        FROM jsonb_array_elements(s.pool) WITH ORDINALITY x(value,ord)),
      'total',jsonb_array_length(s.pool),'deadline_at',NULL,'remaining_seconds',NULL)
      INTO active
    FROM private.virtualpet_sessions s
    JOIN public.exam_attempts ea ON ea.id=s.attempt_id
    WHERE s.attempt_id=p_attempt AND s.user_id=auth.uid() AND s.result IS NULL AND ea.attempt_status='IN_PROGRESS';
  END IF;
  RETURN jsonb_build_object('pet',pet,'inventory',inv,'settings',cfg,'session',active,
    'profile_xp',(SELECT xp_score FROM public.profiles WHERE id=auth.uid()),
    'tip',CASE WHEN cfg->>'SHOW_TIPS'='1' THEN (SELECT jsonb_build_object('id',id,'message',message)
      FROM public.gamification_tips WHERE application='VIRTUALPET' AND is_active ORDER BY random() LIMIT 1) ELSE NULL END);
END $$;

CREATE OR REPLACE FUNCTION private.virtualpet_state() RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog AS $$
  SELECT private.virtualpet_state(NULL::uuid);
$$;

CREATE OR REPLACE FUNCTION public.virtualpet(p_action text,p_payload jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE u uuid:=auth.uid(); lvl text; sc text; subj text; pid uuid; aid uuid; pointer uuid; p public.virtual_pets%ROWTYPE;
  s private.virtualpet_sessions%ROWTYPE; inv public.virtual_pet_items%ROWTYPE;
  v_pool jsonb; v_scenario text; n integer; correct integer:=0; passed boolean; xp integer:=0;
  q jsonb; a jsonb; r jsonb; v_submit jsonb; rewards jsonb; snack text; snacks jsonb:='[]'; i integer; item text;
  nick text; log_text text;
BEGIN
  IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.profiles pr JOIN auth.users au ON au.id=pr.id
    WHERE pr.id=u AND upper(btrim(pr.account_type))='STUDENT' AND pr.account_status='active'
      AND au.email_confirmed_at IS NOT NULL AND au.deleted_at IS NULL AND (au.banned_until IS NULL OR au.banned_until<=now())) THEN
    RAISE EXCEPTION 'Active authenticated STUDENT account required' USING ERRCODE='42501'; END IF;
  IF p_action IS NULL OR p_action NOT IN('bootstrap','settings','adopt','feed','start','finish') THEN
    RAISE EXCEPTION 'Invalid VirtualPet action' USING ERRCODE='22023'; END IF;
  IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>131072 THEN
    RAISE EXCEPTION 'Invalid VirtualPet payload' USING ERRCODE='22023'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE NOT(k=ANY(CASE p_action
    WHEN 'bootstrap' THEN ARRAY[]::text[] WHEN 'settings' THEN ARRAY['settings']
    WHEN 'adopt' THEN ARRAY['pet_type','pet_name'] WHEN 'feed' THEN ARRAY['item']
    WHEN 'start' THEN ARRAY['scenario'] ELSE ARRAY['attempt_id','answers'] END))) THEN
    RAISE EXCEPTION 'Unknown payload field; client scores/rewards are not accepted' USING ERRCODE='22023'; END IF;
  -- Universal lock ordering for every action: user advisory -> pet -> session -> exam.
  PERFORM pg_advisory_xact_lock(hashtextextended('virtualpet:user:'||u::text,0));
  SELECT id INTO pid FROM public.virtual_pets WHERE user_id=u AND is_active FOR UPDATE;
  IF pid IS NOT NULL THEN
    PERFORM private.virtualpet_apply_decay(pid);
    INSERT INTO public.virtual_pet_items(virtual_pet_id) VALUES(pid) ON CONFLICT DO NOTHING;
    SELECT * INTO STRICT p FROM public.virtual_pets WHERE id=pid;
  END IF;
  IF p_action='settings' THEN
    PERFORM private.virtualpet_settings(coalesce(p_payload->'settings','{}'));
  ELSIF p_action='adopt' THEN
    IF jsonb_typeof(p_payload->'pet_type') IS DISTINCT FROM 'string' OR jsonb_typeof(p_payload->'pet_name') IS DISTINCT FROM 'string'
      OR length(btrim(p_payload->>'pet_type')) NOT BETWEEN 1 AND 50 OR length(btrim(p_payload->>'pet_name')) NOT BETWEEN 1 AND 50 THEN
      RAISE EXCEPTION 'pet_type and pet_name must contain 1..50 characters' USING ERRCODE='22023'; END IF;
    IF pid IS NULL THEN
      IF EXISTS(SELECT 1 FROM public.virtual_pets WHERE user_id=u)
        OR EXISTS(SELECT 1 FROM private.virtualpet_sessions WHERE user_id=u AND result IS NULL) THEN
        RAISE EXCEPTION 'Existing pet requires operator recovery; adoption cannot reset it' USING ERRCODE='P0001'; END IF;
      INSERT INTO public.virtual_pets(user_id,type,name,level,xp_score,hunger,hydration,happiness,status,last_updated_at)
        VALUES(u,btrim(p_payload->>'pet_type'),btrim(p_payload->>'pet_name'),0,0,100,100,100,'happy',clock_timestamp() AT TIME ZONE 'UTC') RETURNING id INTO pid;
      INSERT INTO public.virtual_pet_items(virtual_pet_id) VALUES(pid); -- All six counts zero by foundation default.
    ELSE
      UPDATE public.virtual_pets SET type=btrim(p_payload->>'pet_type'),name=btrim(p_payload->>'pet_name') WHERE id=pid;
    END IF;
  ELSIF p_action='feed' THEN
    IF pid IS NULL THEN RAISE EXCEPTION 'Adopt a pet first' USING ERRCODE='P0001'; END IF;
    item:=p_payload->>'item';
    IF jsonb_typeof(p_payload->'item') IS DISTINCT FROM 'string' OR item NOT IN('water','rice','apple','donut','cake','vitamin') THEN
      RAISE EXCEPTION 'Invalid inventory item' USING ERRCODE='22023'; END IF;
    SELECT * INTO STRICT inv FROM public.virtual_pet_items WHERE virtual_pet_id=pid FOR UPDATE;
    IF (to_jsonb(inv)->>item)::integer<=0 THEN RAISE EXCEPTION 'Item inventory is empty' USING ERRCODE='P0001'; END IF;
    UPDATE public.virtual_pet_items SET water=water-CASE WHEN item='water' THEN 1 ELSE 0 END,
      rice=rice-CASE WHEN item='rice' THEN 1 ELSE 0 END,apple=apple-CASE WHEN item='apple' THEN 1 ELSE 0 END,
      donut=donut-CASE WHEN item='donut' THEN 1 ELSE 0 END,cake=cake-CASE WHEN item='cake' THEN 1 ELSE 0 END,
      vitamin=vitamin-CASE WHEN item='vitamin' THEN 1 ELSE 0 END WHERE virtual_pet_id=pid;
    UPDATE public.virtual_pets SET
      hunger=least(100,hunger+CASE item WHEN 'rice' THEN 30 WHEN 'apple' THEN 10 WHEN 'donut' THEN 15 WHEN 'cake' THEN 20 WHEN 'vitamin' THEN 5 ELSE 0 END),
      hydration=least(100,hydration+CASE item WHEN 'water' THEN 30 WHEN 'apple' THEN 10 WHEN 'vitamin' THEN 5 ELSE 0 END),
      happiness=least(100,happiness+CASE item WHEN 'apple' THEN 10 WHEN 'donut' THEN 15 WHEN 'cake' THEN 20 WHEN 'vitamin' THEN 5 ELSE 0 END)
      WHERE id=pid;
    PERFORM private.virtualpet_apply_decay(pid); -- Recompute canonical status; does not reset time/carry.
  ELSIF p_action='start' THEN
    IF pid IS NULL THEN RAISE EXCEPTION 'Adopt a pet first' USING ERRCODE='P0001'; END IF;
    v_scenario:=p_payload->>'scenario';
    IF jsonb_typeof(p_payload->'scenario') IS DISTINCT FROM 'string' OR v_scenario NOT IN('KUIZ','HOTS','PENYELAMATAN') THEN
      RAISE EXCEPTION 'Scenario must be KUIZ, HOTS or PENYELAMATAN' USING ERRCODE='22023'; END IF;
    pointer:=CASE v_scenario WHEN 'KUIZ' THEN p.quiz_attempt_id WHEN 'HOTS' THEN p.hots_attempt_id ELSE p.saving_attempt_id END;
    IF pointer IS NOT NULL THEN
      SELECT vs.* INTO s
      FROM private.virtualpet_sessions vs
      JOIN public.exam_attempts ea ON ea.id=vs.attempt_id
      WHERE vs.attempt_id=pointer AND vs.user_id=u AND vs.pet_id=pid AND vs.scenario=v_scenario AND vs.result IS NULL
        AND ea.user_id=u AND ea.attempt_type='GAMIFICATION'
        AND upper(btrim(coalesce(ea.gamification_app,'')))='VIRTUALPET'
        AND ea.attempt_status='IN_PROGRESS'
      FOR UPDATE OF vs;
      IF FOUND THEN
        RETURN private.virtualpet_state(s.attempt_id)||jsonb_build_object('resumed',true);
      END IF;
    END IF;
    -- Adopt any pre-pointer active session for the same scenario rather than rerolling its frozen pool.
    SELECT vs.* INTO s
    FROM private.virtualpet_sessions vs
    JOIN public.exam_attempts ea ON ea.id=vs.attempt_id
    WHERE vs.user_id=u AND vs.pet_id=pid AND vs.scenario=v_scenario AND vs.result IS NULL
      AND ea.user_id=u AND ea.attempt_type='GAMIFICATION'
      AND upper(btrim(coalesce(ea.gamification_app,'')))='VIRTUALPET'
      AND ea.attempt_status='IN_PROGRESS'
    FOR UPDATE OF vs;
    IF FOUND THEN
      UPDATE public.virtual_pets SET
        quiz_attempt_id=CASE WHEN v_scenario='KUIZ' THEN s.attempt_id ELSE quiz_attempt_id END,
        hots_attempt_id=CASE WHEN v_scenario='HOTS' THEN s.attempt_id ELSE hots_attempt_id END,
        saving_attempt_id=CASE WHEN v_scenario='PENYELAMATAN' THEN s.attempt_id ELSE saving_attempt_id END
      WHERE id=pid;
      RETURN private.virtualpet_state(s.attempt_id)||jsonb_build_object('resumed',true);
    END IF;
    -- Close any stale private session row whose exam_attempt is no longer IN_PROGRESS.
    UPDATE private.virtualpet_sessions vs
      SET result=jsonb_build_object('attempt_id',vs.attempt_id,'scenario',vs.scenario,'closed',true)
      WHERE vs.user_id=u AND vs.scenario=v_scenario AND vs.result IS NULL;
    SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
    IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') THEN RAISE EXCEPTION 'Persisted education level unavailable' USING ERRCODE='P0001'; END IF;
    IF v_scenario='PENYELAMATAN' AND p.status<>'fainted' THEN
      RAISE EXCEPTION 'Rescue requires a fainted pet' USING ERRCODE='P0001'; END IF;
    SELECT sub.subject_code,sub.name INTO sc,subj
    FROM public.subjects sub
    WHERE coalesce((to_jsonb(sub)->>'is_active')::boolean,true)
      AND (
        lower(btrim(coalesce(to_jsonb(sub)->>'education_level_id','')))=lvl
        OR (
          nullif(btrim(coalesce(to_jsonb(sub)->>'education_level_id','')),'') IS NULL
          AND right(lower(btrim(sub.subject_code)),length(lvl)+1)='-'||lvl
        )
      )
    ORDER BY random()
    LIMIT 1;
    IF sc IS NULL OR subj IS NULL THEN
      RAISE EXCEPTION 'Subject unavailable for education level %',lvl USING ERRCODE='P0001'; END IF;
    n:=CASE WHEN v_scenario='PENYELAMATAN' THEN 10 ELSE 5 END;
    aid:=gen_random_uuid();
    -- Deferred FK allows the private authorization row to precede guarded exam INSERT.
    INSERT INTO private.virtualpet_sessions(attempt_id,user_id,pet_id,scenario,pool,writing_results)
      VALUES(aid,u,pid,v_scenario,'[]'::jsonb,true);
    INSERT INTO public.exam_attempts(id,user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,gamification_app,started_at,deadline_at)
      VALUES(aid,u,upper(lvl),CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END,subj,60,0,'GAMIFICATION','VirtualPet',clock_timestamp(),NULL);
    -- Delegate question selection to common get_gamification_questions (total_questions stays 0; no exam_attempt_questions write yet).
    v_pool:=(public.get_gamification_questions(
      aid,
      n,
      NULL,
      NULL,
      CASE v_scenario WHEN 'KUIZ' THEN 'SEDANG' WHEN 'HOTS' THEN 'SULIT' ELSE 'MUDAH' END,
      false
    ))->'questions';
    UPDATE private.virtualpet_sessions SET pool=v_pool,writing_results=false WHERE attempt_id=aid;
    UPDATE public.virtual_pets SET
      quiz_attempt_id=CASE WHEN v_scenario='KUIZ' THEN aid ELSE quiz_attempt_id END,
      hots_attempt_id=CASE WHEN v_scenario='HOTS' THEN aid ELSE hots_attempt_id END,
      saving_attempt_id=CASE WHEN v_scenario='PENYELAMATAN' THEN aid ELSE saving_attempt_id END
      WHERE id=pid;
    RETURN private.virtualpet_state(aid)||jsonb_build_object('resumed',false);
  ELSIF p_action='finish' THEN
    IF jsonb_typeof(p_payload->'attempt_id') IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'attempt_id required' USING ERRCODE='22023'; END IF;
    aid:=(p_payload->>'attempt_id')::uuid;
    SELECT * INTO s FROM private.virtualpet_sessions WHERE attempt_id=aid AND user_id=u FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'VirtualPet session unavailable' USING ERRCODE='42501'; END IF;
    IF s.result IS NOT NULL THEN RETURN s.result||private.virtualpet_state(); END IF;
    IF pid IS DISTINCT FROM s.pet_id THEN RAISE EXCEPTION 'Session pet unavailable; operator recovery required' USING ERRCODE='P0001'; END IF;
    n:=jsonb_array_length(s.pool);
    IF jsonb_typeof(p_payload->'answers') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'answers array required' USING ERRCODE='22023'; END IF;
    IF jsonb_array_length(p_payload->'answers')<>n THEN RAISE EXCEPTION 'Exactly one answer per question required' USING ERRCODE='22023'; END IF;
    FOR a IN SELECT value FROM jsonb_array_elements(p_payload->'answers') LOOP
      IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid answer record' USING ERRCODE='22023'; END IF;
      IF EXISTS(SELECT 1 FROM jsonb_object_keys(a) k WHERE k NOT IN('question_id','answer_payload')) OR jsonb_typeof(a->'question_id') IS DISTINCT FROM 'string'
        OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(s.pool) x WHERE x->>'id'=a->>'question_id') THEN
        RAISE EXCEPTION 'Answer does not belong to frozen question pool' USING ERRCODE='22023'; END IF;
    END LOOP;
    IF (SELECT count(DISTINCT value->>'question_id') FROM jsonb_array_elements(p_payload->'answers'))<>n THEN
      RAISE EXCEPTION 'Duplicate question answers are forbidden' USING ERRCODE='22023'; END IF;
    -- Enforce full category completeness against the frozen pool before delegating persistence/scoring.
    FOR q IN SELECT value FROM jsonb_array_elements(s.pool) LOOP
      SELECT value->'answer_payload' INTO a FROM jsonb_array_elements(p_payload->'answers') WHERE value->>'question_id'=q->>'id';
      -- Finish requires a non-empty MA selection; keep the shared grader unchanged.
      IF q->>'type'='PGK_MA' AND (a->'option_codes' IS NULL OR a->'option_codes'='[]'::jsonb) THEN
        RAISE EXCEPTION 'Every question must be answered' USING ERRCODE='22023';
      END IF;
      PERFORM private.virtualpet_grade(q,a);
    END LOOP;
    UPDATE private.virtualpet_sessions SET writing_results=true WHERE attempt_id=aid;
    v_submit:=public.submit_gamification_attempt(aid,p_payload->'answers');
    correct:=(v_submit->>'correct_answers')::integer;
    n:=(v_submit->>'total_questions')::integer;
    passed:=correct*100>=n*80;
    rewards:='{"water":0,"rice":0,"apple":0,"donut":0,"cake":0,"vitamin":0,"hunger":0,"hydration":0,"profile_xp":0,"pet_xp":0}';
    IF passed THEN
      xp:=CASE s.scenario WHEN 'KUIZ' THEN 1 WHEN 'HOTS' THEN 5 ELSE 2 END;
      rewards:=rewards||jsonb_build_object('profile_xp',xp,'pet_xp',xp);
      IF s.scenario='KUIZ' THEN
        UPDATE public.virtual_pet_items SET water=water+1,rice=rice+1 WHERE virtual_pet_id=pid;
        rewards:=rewards||'{"water":1,"rice":1}';
      ELSIF s.scenario='HOTS' THEN
        FOR i IN 1..2 LOOP
          snack:=(ARRAY['apple','donut','cake','vitamin'])[1+floor(random()*4)::integer];
          snacks:=snacks||jsonb_build_array(snack);
          rewards:=jsonb_set(rewards,ARRAY[snack],to_jsonb((rewards->>snack)::integer+1));
        END LOOP;
        UPDATE public.virtual_pet_items SET apple=apple+(rewards->>'apple')::integer,donut=donut+(rewards->>'donut')::integer,
          cake=cake+(rewards->>'cake')::integer,vitamin=vitamin+(rewards->>'vitamin')::integer WHERE virtual_pet_id=pid;
      ELSE
        UPDATE public.virtual_pets SET hunger=least(100,hunger+50),hydration=least(100,hydration+50) WHERE id=pid;
        rewards:=rewards||jsonb_build_object('hunger',least(50,100-p.hunger),'hydration',least(50,100-p.hydration));
      END IF;
      UPDATE public.profiles SET xp_score=xp_score+xp WHERE id=u;
      UPDATE public.virtual_pets SET xp_score=xp_score+xp WHERE id=pid;
      SELECT coalesce(nullif(btrim(pr.nickname),''),nullif(btrim(pr.full_name),''),'Siswa') INTO nick
        FROM public.profiles pr WHERE pr.id=u;
      log_text:=CASE s.scenario
        WHEN 'KUIZ' THEN nick||' menyelesaikan quiz bersama '||p.name||'.'
        WHEN 'HOTS' THEN nick||' menyelesaikan soal-soal HOTS bersama '||p.name||'.'
        ELSE nick||' menyelamatkan '||p.name||' dari kepingsanan.' END;
      INSERT INTO public.gamification_log(user_id,activity,xp_score) VALUES(u,log_text,xp);
    END IF;
    -- Review otoritatif server: kunci + pembahasan hanya terbuka setelah finalisasi.
    r:=jsonb_build_object('attempt_id',aid,'scenario',s.scenario,'score',(v_submit->>'score')::numeric,'correct',correct,'total',n,'passed',passed,'rewards',rewards,'snacks',snacks,
      'review',(SELECT coalesce(jsonb_agg(jsonb_build_object(
          'question',(e.pdoc-'clue'),
          'answer_payload',coalesce(ans.value->'answer_payload','{}'::jsonb),
          'correct',private.virtualpet_grade(e.pdoc,coalesce(ans.value->'answer_payload','{}'::jsonb)),
          'is_timeout',coalesce((ans.value->>'is_timeout')::boolean,false)
        ) ORDER BY e.ord),'[]'::jsonb)
        FROM jsonb_array_elements(s.pool) WITH ORDINALITY e(pdoc,ord)
        LEFT JOIN LATERAL (SELECT value FROM jsonb_array_elements(p_payload->'answers') x0 WHERE x0.value->>'question_id'=e.pdoc->>'id' LIMIT 1) ans(value) ON true));
    UPDATE private.virtualpet_sessions SET result=r,writing_results=false WHERE attempt_id=aid;
    PERFORM private.virtualpet_apply_decay(pid);
    RETURN r||private.virtualpet_state();
  END IF;
  RETURN private.virtualpet_state();
END $$;

REVOKE ALL ON FUNCTION private.virtualpet_state(uuid),private.virtualpet_state() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.virtualpet(text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.virtualpet(text,jsonb) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
