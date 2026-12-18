-- MANUAL DEPLOY ONLY; see ../BOSSFIGHT_LOCAL_ANSWERS.md. Never apply automatically.
-- Kontrak "jawaban lokal + submit batch di akhir" untuk BossFight
-- (analog pola MapAdventure/VirtualPet 2026-12-05).
--
-- Prasyarat: migration-gamification-common.sql dan migration-bossfight.sql (kanonis)
-- sudah terpasang. Berkas ini ADDITIVE dan REPEATABLE: hanya mengganti dua fungsi
-- (private.bossfight_view(uuid) dan public.bossfight(text,jsonb)) tanpa mengubah skema
-- tabel, tanpa menyentuh baris sesi/attempt/historis, tanpa mengubah trigger gate
-- private.bossfight_guard_exam(), dan tanpa menghapus action lama
-- (bootstrap/settings/start/batch/finish tetap dengan kontrak payload yang sama).
--
-- Perubahan perilaku:
--  1. Action BARU 'refill' — { action:'refill', attempt_id }: menambah batch soal unik
--     (private.bossfight_config.death_additional) ke pool beku sesi TANPA menyentuh
--     records/hp/combo/correct/terminal. HANYA untuk mode Fight to Death; pada mode
--     "Maksimal jumlah soal" selalu no-op agar batas MAX_QUESTIONS tidak pernah
--     dilanggar dari jalur mana pun. Dipakai klien ketika seluruh batch tersaji
--     sudah terjawab lokal tetapi pertarungan belum KO. Bila bank soal habis, sesi
--     ditandai terminal. Idempoten: sesi terminal → mengembalikan view tanpa perubahan.
--  2. private.bossfight_view menambah proyeksi 'answered' (ringkasan records yang sudah
--     diakui server: question_id/correct/is_timeout/heal/order) supaya klien dapat
--     merekonsiliasi ledger draft lokal setelah refresh. answer_keys tetap ikut terproyeksi
--     pada setiap slot pool (keputusan eksplisit user — lihat catatan keamanan di docs).
--  3. 'finish' tetap menerima 'records' (batch penuh seluruh jawaban lokal). Server
--     OTORITATIF: setiap record divalidasi terhadap pool beku (gamification_payload_is_valid_frozen),
--     dinilai ulang dengan gamification_grade_frozen dari kunci SERVER (bukan dari klaim
--     klien), lalu hp/combo/correct/terminal dihitung ulang dan submit_gamification_attempt
--     + XP/log ditulis sekali. Replay finish mengembalikan result beku (idempoten).
--  4. Batas payload dinaikkan dari 64 KiB menjadi 256 KiB agar satu batch berisi seluruh
--     jawaban (maksimal 100 records) muat; jumlah records tetap dibatasi 100 per panggilan.
BEGIN;
SET LOCAL lock_timeout='10s';
SET LOCAL statement_timeout='120s';

-- View sesi: seluruh pool outstanding (termasuk answer_keys untuk umpan balik instan di
-- klien) + ringkasan records yang sudah diakui server untuk rekonsiliasi draft lokal.
CREATE OR REPLACE FUNCTION private.bossfight_view(p_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE s private.bossfight_sessions%ROWTYPE; n integer; q jsonb; done jsonb;
BEGIN
 SELECT * INTO STRICT s FROM private.bossfight_sessions WHERE attempt_id=p_id AND user_id=auth.uid();
 n:=jsonb_array_length(s.records);
 SELECT coalesce(jsonb_agg(value||jsonb_build_object('order',ordinality,'player',CASE WHEN s.settings->>'IS_PVP'='1' THEN (ordinality-1)%2+1 ELSE 1 END) ORDER BY ordinality),'[]'::jsonb) INTO q
 FROM jsonb_array_elements(s.pool) WITH ORDINALITY WHERE NOT s.terminal AND ordinality>n;
 SELECT coalesce(jsonb_agg(jsonb_build_object(
     'question_id', r->'input'->>'question_id',
     'correct', r->'correct',
     'is_timeout', coalesce((r->'input'->>'is_timeout')::boolean, false),
     'heal', coalesce((r->'input'->>'heal')::boolean, false),
     'order', ord) ORDER BY ord), '[]'::jsonb) INTO done
 FROM jsonb_array_elements(s.records) WITH ORDINALITY x(r, ord);
 RETURN jsonb_build_object('attempt_id',p_id,'settings',s.settings,'hp',s.hp,'combo',s.combo,'healed',s.healed,'used',n,'correct',s.correct,'terminal',s.terminal,'questions',q,'answered',done,'result',s.result,
   'player_name',(SELECT coalesce(nullif(btrim(nickname),''),nullif(btrim(full_name),''),'Player 1') FROM public.profiles WHERE id=auth.uid()));
END $$;

CREATE OR REPLACE FUNCTION private.bossfight_settings(p_patch jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE u uuid:=auth.uid(); k text; val text; d jsonb:='{"SHOW_TIPS":"1","SUBJECT":"Matematika","DIFFICULTY":"MUDAH","IS_PVP":"0","FIGHT_MODE":"Maksimal jumlah soal","MAX_QUESTIONS":"5","P1_NAME":"","P2_NAME":"Player2"}';
BEGIN
 IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_patch) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid settings' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('bossfight:settings:'||u::text,0));
 FOR k IN SELECT jsonb_object_keys(p_patch) LOOP
  IF NOT(d ? k) OR jsonb_typeof(p_patch->k)<>'string' THEN RAISE EXCEPTION 'Invalid setting' USING ERRCODE='22023'; END IF;
 END LOOP;
 FOR k,val IN SELECT key,value FROM jsonb_each_text(d) LOOP
  SELECT value INTO val FROM public.user_settings WHERE user_id=u AND "group"='BOSSFIGHT' AND name=k ORDER BY id LIMIT 1;
  val:=coalesce(p_patch->>k,val,d->>k);
  IF k='DIFFICULTY' THEN val:=upper(btrim(val)); END IF;
  IF length(val)>255 OR (btrim(val)='' AND k<>'P1_NAME') OR (k IN('SHOW_TIPS','IS_PVP') AND val NOT IN('0','1'))
   OR (k='DIFFICULTY' AND val NOT IN('MUDAH','SEDANG','SULIT'))
   OR (k='MAX_QUESTIONS' AND (val !~ '^[0-9]{1,3}$'))
   OR (k='FIGHT_MODE' AND val NOT IN('Maksimal jumlah soal','Fight to Death')) THEN
   RAISE EXCEPTION 'Invalid setting value' USING ERRCODE='22023'; END IF;
  IF k='MAX_QUESTIONS' AND val::integer NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid question limit' USING ERRCODE='22023'; END IF;
  UPDATE public.user_settings SET value=val WHERE user_id=u AND "group"='BOSSFIGHT' AND name=k;
  IF NOT FOUND THEN INSERT INTO public.user_settings(user_id,"group",name,value) VALUES(u,'BOSSFIGHT',k,val); END IF;
  d:=jsonb_set(d,ARRAY[k],to_jsonb(val));
 END LOOP;
 RETURN d;
END $$;

CREATE OR REPLACE FUNCTION public.bossfight(p_action text,p_payload jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE
 u uuid:=auth.uid(); cfg jsonb; lvl text; subj text; sc text; aid uuid; pool jsonb;
 s private.bossfight_sessions%ROWTYPE; r jsonb; q jsonb; n integer; pos integer; actor integer; opponent integer;
 ok boolean; timeout boolean; heal boolean; payload jsonb; victory boolean; winner integer; xp integer; nick text;
 batch_limit integer; extra jsonb; v_answers jsonb; v_submit jsonb; previous_pos integer:=-1;
BEGIN
 IF u IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>262144 THEN RAISE EXCEPTION 'Invalid payload' USING ERRCODE='22023'; END IF;
 IF p_action IN('bootstrap','settings') THEN
  cfg:=private.bossfight_settings(CASE WHEN p_action='settings' THEN coalesce(p_payload->'settings','{}') ELSE '{}' END);
  RETURN jsonb_build_object('settings',cfg,'player_name',(SELECT coalesce(nullif(btrim(nickname),''),nullif(btrim(full_name),''),'Player 1') FROM public.profiles WHERE id=u),
   'subjects',coalesce((
    SELECT jsonb_agg(jsonb_build_object('name',sub.name,'subject_code',sub.subject_code) ORDER BY sub.name,sub.subject_code)
    FROM public.subjects sub
    WHERE (lower(btrim(coalesce(to_jsonb(sub)->>'education_level_id','')))=(SELECT lower(btrim(p.education_level)) FROM public.profiles p WHERE p.id=u)
           OR sub.subject_code ILIKE '%-'||(SELECT lower(btrim(p.education_level)) FROM public.profiles p WHERE p.id=u))
      AND coalesce((to_jsonb(sub)->>'is_active')::boolean,true)
   ),'[]'::jsonb),
   'tip',CASE WHEN cfg->>'SHOW_TIPS'='1' THEN
   (SELECT jsonb_build_object('id',id,'message',message) FROM public.gamification_tips WHERE application='BOSSFIGHT' AND is_active ORDER BY random() LIMIT 1) ELSE NULL END);
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('bossfight:session:'||u::text,0));
 IF p_action='start' THEN
  SELECT bs.attempt_id INTO aid FROM private.bossfight_sessions bs WHERE bs.user_id=u AND bs.result IS NULL;
  IF FOUND THEN
   IF EXISTS (SELECT 1 FROM public.exam_attempts ea WHERE ea.id=aid AND ea.user_id=u AND ea.attempt_status='IN_PROGRESS') THEN
    RETURN private.bossfight_view(aid);
   END IF;
   UPDATE private.bossfight_sessions
   SET terminal=true,
       result=jsonb_build_object('victory',false,'winner',2,'xp',0,'correct',correct,'used',jsonb_array_length(records),'hp',hp,'stale',true)
   WHERE attempt_id=aid AND user_id=u AND result IS NULL;
  END IF;
  cfg:=private.bossfight_settings();
  SELECT lower(btrim(education_level)) INTO lvl FROM public.profiles WHERE id=u;
  IF lvl IS NULL OR lvl NOT IN('sd','smp','sma') THEN RAISE EXCEPTION 'Education unavailable' USING ERRCODE='42501'; END IF;
  SELECT sub.subject_code,sub.name INTO sc,subj FROM public.subjects sub WHERE sub.name=cfg->>'SUBJECT' AND (lower(btrim(coalesce(to_jsonb(sub)->>'education_level_id','')))=lvl OR right(lower(sub.subject_code),length(lvl)+1)='-'||lvl) AND coalesce((to_jsonb(sub)->>'is_active')::boolean,true) ORDER BY sub.subject_code LIMIT 1;
  IF sc IS NULL THEN RAISE EXCEPTION 'Subject unavailable' USING ERRCODE='22023'; END IF;
  SELECT death_initial INTO batch_limit FROM private.bossfight_config WHERE singleton;
  IF cfg->>'FIGHT_MODE'='Maksimal jumlah soal' THEN
    batch_limit:=(cfg->>'MAX_QUESTIONS')::integer * CASE WHEN cfg->>'IS_PVP'='1' THEN 2 ELSE 1 END;
  END IF;
  INSERT INTO public.exam_attempts(user_id,education_level,grade,subject_name,duration_minutes,total_questions,attempt_type,gamification_app,started_at,deadline_at)
   VALUES(u,upper(lvl),CASE lvl WHEN 'sd' THEN 6 WHEN 'smp' THEN 9 ELSE 12 END,subj,60,0,'GAMIFICATION','BOSSFIGHT',clock_timestamp(),NULL) RETURNING id INTO aid;
  pool:=private.bossfight_format_pool((public.get_gamification_questions(aid,batch_limit,NULL,NULL,cfg->>'DIFFICULTY',false))->'questions');
  -- PvP terbatas wajib mendapat kuota penuh agar kedua pemain punya giliran sama.
  IF cfg->>'FIGHT_MODE'='Maksimal jumlah soal' AND cfg->>'IS_PVP'='1' AND jsonb_array_length(pool)<batch_limit THEN
    RAISE EXCEPTION 'Not enough published questions for PvP' USING ERRCODE='P0001'; END IF;
  INSERT INTO private.bossfight_sessions(attempt_id,user_id,settings,pool) VALUES(aid,u,cfg,pool);
  RETURN private.bossfight_view(aid);
 END IF;
 IF p_action NOT IN('batch','finish','refill') THEN RAISE EXCEPTION 'Invalid action' USING ERRCODE='22023'; END IF;
 aid:=(p_payload->>'attempt_id')::uuid;
 SELECT * INTO s FROM private.bossfight_sessions WHERE attempt_id=aid AND user_id=u FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Session unavailable' USING ERRCODE='42501'; END IF;
 IF s.result IS NOT NULL THEN RETURN private.bossfight_view(aid); END IF;
 -- REFILL (kontrak jawaban lokal): tambah batch soal unik TANPA menyentuh progres.
 -- Tidak ada penilaian, tidak ada damage, tidak ada penulisan tabel hasil. Karena
 -- klien mode lokal tidak pernah mengirim records per jawaban, server tidak dapat
 -- mengetahui posisi klien; refill diizinkan selama sesi belum terminal, dengan cap
 -- pool 200 soal agar spam tidak dapat menyedot seluruh bank soal.
 IF p_action='refill' THEN
  IF s.terminal OR s.settings->>'FIGHT_MODE' <> 'Fight to Death' THEN RETURN private.bossfight_view(aid); END IF;
  IF jsonb_array_length(s.pool) >= 200 THEN RAISE EXCEPTION 'Question pool limit reached' USING ERRCODE='22023'; END IF;
  SELECT death_additional INTO batch_limit FROM private.bossfight_config WHERE singleton;
  BEGIN
   extra:=private.bossfight_format_pool((public.get_gamification_questions(aid,batch_limit,NULL,NULL,s.settings->>'DIFFICULTY',true))->'questions');
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
   extra:='[]'::jsonb;
  END;
  s.pool:=s.pool||extra;
  s.terminal:=jsonb_array_length(extra)=0;
  UPDATE private.bossfight_sessions SET pool=s.pool,terminal=s.terminal WHERE attempt_id=aid;
  RETURN private.bossfight_view(aid);
 END IF;
 IF jsonb_typeof(coalesce(p_payload->'records','[]'))<>'array' OR jsonb_array_length(coalesce(p_payload->'records','[]'))>100 THEN RAISE EXCEPTION 'At most 100 ordered records required' USING ERRCODE='22023'; END IF;
 FOR r IN SELECT value FROM jsonb_array_elements(coalesce(p_payload->'records','[]')) LOOP
  n:=jsonb_array_length(s.records);
  SELECT ordinality::integer-1 INTO pos FROM jsonb_array_elements(s.pool) WITH ORDINALITY x(value,ordinality) WHERE value->>'id'=r->>'question_id';
  IF pos IS NULL OR pos>n THEN RAISE EXCEPTION 'Question order conflict'; END IF;
  IF pos<=previous_pos THEN RAISE EXCEPTION 'Question order conflict'; END IF;
  previous_pos:=pos;
  IF pos<n THEN
   IF s.records->pos->'input' IS DISTINCT FROM r THEN RAISE EXCEPTION 'Answer already locked'; END IF;
   CONTINUE;
  END IF;
  IF s.terminal THEN RAISE EXCEPTION 'Session terminal'; END IF;
  q:=s.pool->n; payload:=r->'answer_payload';
  IF jsonb_typeof(r->'is_timeout') IS DISTINCT FROM 'boolean' OR jsonb_typeof(r->'heal') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'Boolean flags required' USING ERRCODE='22023'; END IF;
  timeout:=(r->>'is_timeout')::boolean; heal:=(r->>'heal')::boolean;
  IF timeout THEN
   IF payload IS DISTINCT FROM '{}'::jsonb THEN RAISE EXCEPTION 'Timeout payload must be empty' USING ERRCODE='22023'; END IF;
  ELSIF NOT private.gamification_payload_is_valid_frozen(q,payload) THEN RAISE EXCEPTION 'Invalid answer' USING ERRCODE='22023'; END IF;
  -- Otoritas server: kebenaran dihitung ulang dari kunci beku, BUKAN dari klaim klien.
  ok:=NOT timeout AND private.gamification_grade_frozen(q,payload);
  actor:=CASE WHEN s.settings->>'IS_PVP'='1' THEN n%2+1 ELSE 1 END; opponent:=3-actor;
  IF heal THEN
   IF s.healed[actor] THEN RAISE EXCEPTION 'Heal already used'; END IF;
   s.healed[actor]:=true; s.hp[actor]:=least(100,s.hp[actor]+20);
  END IF;
  IF ok THEN
   s.correct:=s.correct+1; s.combo[actor]:=s.combo[actor]+1;
   s.hp[opponent]:=greatest(0,s.hp[opponent]-CASE WHEN s.combo[actor]>=3 THEN 30 ELSE 20 END);
  ELSE s.combo[actor]:=0; s.hp[actor]:=greatest(0,s.hp[actor]-20); END IF;
  s.records:=s.records||jsonb_build_array(jsonb_build_object('input',r,'correct',ok,'answered_at',clock_timestamp()));
  s.terminal:=s.hp[1]=0 OR s.hp[2]=0 OR (s.settings->>'FIGHT_MODE'='Maksimal jumlah soal' AND n+1=jsonb_array_length(s.pool));
 END LOOP;
 IF NOT s.terminal AND jsonb_array_length(s.records)=jsonb_array_length(s.pool) THEN
  SELECT death_additional INTO batch_limit FROM private.bossfight_config WHERE singleton;
  BEGIN
   extra:=private.bossfight_format_pool((public.get_gamification_questions(aid,batch_limit,NULL,NULL,s.settings->>'DIFFICULTY',true))->'questions');
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
   extra:='[]'::jsonb;
  END;
  s.pool:=s.pool||extra;
  s.terminal:=jsonb_array_length(extra)=0;
 END IF;
 UPDATE private.bossfight_sessions SET pool=s.pool,records=s.records,hp=s.hp,combo=s.combo,healed=s.healed,correct=s.correct,terminal=s.terminal WHERE attempt_id=aid;
 IF p_action='finish' THEN
  IF NOT s.terminal THEN RAISE EXCEPTION 'Session not terminal'; END IF;
  n:=jsonb_array_length(s.records);
  IF s.settings->>'IS_PVP'='1' THEN winner:=CASE WHEN s.hp[1]>s.hp[2] THEN 1 WHEN s.hp[2]>s.hp[1] THEN 2 ELSE 0 END;
  ELSE winner:=CASE WHEN s.hp[1]>0 AND (s.hp[2]=0 OR (s.settings->>'FIGHT_MODE'='Maksimal jumlah soal' AND s.correct*2>n)) THEN 1 ELSE 2 END; END IF;
  victory:=winner=1; xp:=CASE WHEN victory THEN 1 ELSE 0 END;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'question_id', rec->'input'->>'question_id',
    'answer_payload', rec->'input'->'answer_payload',
    'is_timeout', coalesce((rec->'input'->>'is_timeout')::boolean, false)
  ) ORDER BY ord), '[]'::jsonb)
  INTO v_answers
  FROM jsonb_array_elements(s.records) WITH ORDINALITY AS x(rec, ord);
  UPDATE private.bossfight_sessions SET writing_results=true WHERE attempt_id=aid;
  v_submit:=public.submit_gamification_attempt(aid,v_answers);
  IF victory THEN
   UPDATE public.profiles SET xp_score=xp_score+xp WHERE id=u RETURNING coalesce(to_jsonb(profiles)->>'nickname',to_jsonb(profiles)->>'full_name','Player 1') INTO nick;
   INSERT INTO public.gamification_log(user_id,activity,xp_score) VALUES(u,nick||' bertarung melawan Boss '||CASE WHEN s.settings->>'IS_PVP'='1' THEN s.settings->>'P2_NAME' ELSE s.settings->>'SUBJECT' END||' dan menang',xp);
  END IF;
  UPDATE private.bossfight_sessions SET writing_results=false,result=jsonb_build_object('victory',victory,'winner',winner,'xp',xp,'correct',(v_submit->>'correct_answers')::integer,'used',(v_submit->>'total_questions')::integer,'hp',s.hp) WHERE attempt_id=aid;
 END IF;
 RETURN private.bossfight_view(aid);
END $$;

REVOKE ALL ON FUNCTION private.bossfight_view(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.bossfight(text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.bossfight(text,jsonb) TO authenticated;

NOTIFY pgrst,'reload schema';
COMMIT;
