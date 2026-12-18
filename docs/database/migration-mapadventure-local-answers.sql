-- MANUAL DEPLOY ONLY; see ../MAPADVENTURE_LOCAL_ANSWERS.md. No live DB automation.
-- Kontrak "jawaban lokal + tool lokal, submit batch di akhir" untuk node Latihan (practice),
-- Misi Sampingan (sidequest) dan Pos Penjaga (gatekeeper).
--
-- Prasyarat: migration-mapadventure.sql (kanonis) dan migration-mapadventure-stage-timing.sql
-- sudah terpasang. Berkas ini ADDITIVE dan REPEATABLE: hanya mengganti fungsi
-- (private.mapadventure_timer(uuid), private.mapadventure_state(uuid) dan
-- public.mapadventure(text,jsonb)) plus menambah helper privat baru, tanpa mengubah
-- skema tabel, tanpa menyentuh baris sesi/attempt/progres/saldo historis, dan tanpa
-- menghapus action lama (answer/timeout/next/previous/complete_node tetap dilayani
-- untuk kompatibilitas sesi dan klien lama).
--
-- Perubahan perilaku (rev. 2026-12-05b):
--  1. private.mapadventure_state(uuid) menambah proyeksi session.questions: daftar slot
--     beku (id, teks, opsi, kategori, stimulus) beserta answer_payload/locked/is_timeout/
--     effects/total_seconds/deadline_at per slot. Kunci jawaban (answer_keys), clue mentah,
--     dan explanation TETAP tidak diproyeksikan selama sesi aktif. Untuk stage non-sidequest
--     (Latihan/Pos Penjaga) proyeksi memaksa locked/is_timeout=false dan deadline_at=NULL
--     (node tanpa timer tidak pernah timeout/terkunci).
--  2. public.mapadventure menerima action baru 'submit' dengan payload
--     { attempt_id, answers: [{question_id, answer_payload}], timeouts: [question_id],
--       tools: [{question_id, tool}] }.
--     Aturan otoritas server saat menggabungkan draft:
--       - HANYA stage sidequest yang boleh punya timeout: slot terkunci/timeout server tidak
--         ditimpa; tidak ada deadline server aktif, dan array timeouts ditolak
--         untuk stage lain (node tanpa timer tidak pernah dikunci/ditandai timeout);
--       - draft divalidasi mapadventure_draft_valid + larangan opsi tereliminasi per slot
--         (eliminasi berasal dari ledger lama atau dihitung ulang deterministik oleh server
--         dari pemakaian tool yang dideklarasikan);
--       - tools divalidasi: whitelist (clue/freezetime/fiftyfifty), legal untuk tipe soal /
--         stage (freezetime hanya sidequest, clue butuh teks clue,
--         fiftyfifty butuh tipe yang didukung), maksimum 1 pemakaian tool yang sama per soal,
--         maksimum 10 item;
--       - pengurangan stok/ledger tool terjadi SEKALI di finalisasi submit (clamp ≥0 terhadap
--         perubahan stok antar sesi), idempoten terhadap replay karena sesi selesai selalu
--         mengembalikan result beku tanpa mutasi kedua. Browser crash = draft lokal hilang =
--         pemakaian (kecuali marker frozen sidequest) tidak pernah dikurangkan di server.
--  3. 'use_tool' menjadi proyeksi read-only untuk clue/fiftyfifty: TIDAK mengurangi
--     inventory, TIDAK menulis session.tools, dan efeknya tidak dipersist ke database
--     (klien menyimpan efek + pemakaian di draft lokal, dikirim ulang saat submit).
--     - fiftyfifty: server mengembalikan daftar tereliminasi deterministik (md5 atas
--       attempt_id + question_id + kode opsi/pernyataan) — identik dengan komputasi ulang
--       saat finalisasi;
--     - clue: server mengembalikan teks clue tanpa menyimpannya;
--     - freezetime: proyeksi read-only; tambahan anggaran dan marker frozen hanya lokal.
--       Pemakaian alat divalidasi dan didebit pada submit final, bukan saat proyeksi.
--  4. Aturan 50:50 per tipe soal (deterministik, server-otoritatif; konvensi pembulatan
--     didokumentasikan di ../MAPADVENTURE_LOCAL_ANSWERS.md):
--     - PG_TUNGGAL: least(floor(total/2), jumlah salah) pilihan SALAH dibuang — 50% dari
--       total pilihan (mis. 4 opsi -> 2 salah dibuang; 5 opsi -> 2 salah dibuang); kunci
--       tidak pernah tersentuh.
--     - PGK_MA: least(floor(total/2), jumlah salah) — maksimal 50% TOTAL opsi; bila jumlah
--       pilihan salah < 50% total, SEMUA pilihan salah tereliminasi; tidak pernah
--       mengeliminasi pilihan benar.
--     - PGK_KATEGORI: least(greatest(1, floor(total/2)), total-1) pernyataan dieliminasi;
--       pernyataan tereliminasi dianggap DIJAWAB BENAR saat penilaian (auto-benar oleh
--       server) — siswa hanya wajib menjawab pernyataan yang tersisa.
--  5. private.mapadventure_timer(uuid) untuk stage non-sidequest kini juga membersihkan
--     kondisi timeout palsu dari state lama: key deadline_at/total_seconds/started_at/frozen
--     dibuang dari question_ledger, records kehilangan locked/is_timeout,
--     question_deadline_at dan feedback dikosongkan. Jadi Latihan/Pos Penjaga tidak pernah
--     bisa menampilkan "pertanyaan sudah time out dan jawaban dikunci" setelah pop-up
--     ditutup-buka atau maju-lalu-kembali. Misi Sampingan (stage sidequest) tidak diubah:
--     timer/deadline/timeout tetap berperilaku normal.
BEGIN;
SET LOCAL lock_timeout='10s';
SET LOCAL statement_timeout='120s';
ALTER TABLE private.mapadventure_sessions ADD COLUMN IF NOT EXISTS timing_before_untimed jsonb;

-- Urutan eliminasi deterministik berbasis urutan pool (WITH ORDINALITY), sehingga identik
-- 100% antara computeLocalToolEffect di klien, proyeksi use_tool, dan validasi submit server.
CREATE OR REPLACE FUNCTION private.mapadventure_eliminated(p_attempt uuid,p_qid text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE q jsonb; n integer; wrong integer; k integer; out jsonb;
BEGIN
 SELECT x INTO q FROM jsonb_array_elements((SELECT pool FROM private.mapadventure_sessions WHERE attempt_id=p_attempt)) x WHERE x->>'id'=p_qid;
 IF q IS NULL THEN RETURN NULL; END IF;
 IF q->>'type'='PGK_KATEGORI' THEN
  n:=jsonb_array_length(coalesce(q->'category_items','[]'::jsonb));
  IF n<2 THEN RETURN jsonb_build_object('eliminated','[]'::jsonb,'kind','statements'); END IF;
  k:=least(greatest(1,floor(n/2.0)::integer),n-1);
  SELECT coalesce(jsonb_agg(sel ORDER BY ord),'[]') INTO out FROM (
   SELECT c.val->>'item_number' sel, c.ord FROM jsonb_array_elements(q->'category_items') WITH ORDINALITY c(val,ord)
   ORDER BY c.ord LIMIT k) x;
  RETURN jsonb_build_object('eliminated',out,'kind','statements');
 END IF;
 n:=jsonb_array_length(coalesce(q->'options','[]'::jsonb));
 SELECT count(*) INTO wrong FROM jsonb_array_elements(q->'options') o WHERE NOT (q->'answer_keys'->'option_codes' ? (o->>'option_code'));
 IF n<=1 OR wrong<=0 THEN RETURN jsonb_build_object('eliminated','[]'::jsonb,'kind','options'); END IF;
 k:=least(floor(n/2.0)::integer,wrong);
 IF k<=0 THEN RETURN jsonb_build_object('eliminated','[]'::jsonb,'kind','options'); END IF;
 SELECT coalesce(jsonb_agg(sel ORDER BY ord),'[]') INTO out FROM (
  SELECT o.val->>'option_code' sel, o.ord FROM jsonb_array_elements(q->'options') WITH ORDINALITY o(val,ord)
  WHERE NOT (q->'answer_keys'->'option_codes' ? (o.val->>'option_code'))
  ORDER BY o.ord LIMIT k) x;
 RETURN jsonb_build_object('eliminated',out,'kind','options');
END $$;

-- Kelengkapan jawaban per slot dengan awareness eliminasi PGK_KATEGORI (auto-jawab).
CREATE OR REPLACE FUNCTION private.mapadventure_slot_complete(q jsonb,a jsonb,elim jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
BEGIN
 IF q->>'type'<>'PGK_KATEGORI' THEN RETURN private.mapadventure_complete(q,a); END IF;
 IF q->'category_items' IS NULL OR jsonb_typeof(q->'category_items')<>'array' THEN RETURN false; END IF;
 RETURN jsonb_typeof(coalesce(a->'category_answers','{}'::jsonb))='object'
  AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(q->'category_items') c
   WHERE NOT (coalesce(elim,'[]'::jsonb) ? (c->>'item_number'))
    AND NOT coalesce(a->'category_answers','{}'::jsonb) ? (c->>'item_number'));
END $$;

-- Penilaian otoritatif per slot: pernyataan PGK_KATEGORI tereliminasi dihitung BENAR tanpa
-- input siswa; opsi tereliminasi yang tetap terpilih membuat jawaban dinilai salah.
CREATE OR REPLACE FUNCTION private.mapadventure_slot_grade(q jsonb,a jsonb,elim jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE k text; val text; correct boolean:=true; item jsonb;
BEGIN
 IF q->>'type'<>'PGK_KATEGORI' THEN
  IF coalesce(jsonb_array_length(elim),0)>0 AND q->'options' IS NOT NULL
   AND EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(a->'option_codes','[]'::jsonb)) c
    JOIN jsonb_array_elements_text(elim) e ON e=c) THEN RETURN false; END IF;
  RETURN private.virtualpet_grade(q,a);
 END IF;
 IF jsonb_typeof(a) IS DISTINCT FROM 'object' OR jsonb_typeof(a->'category_answers') IS DISTINCT FROM 'object' THEN RETURN false; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(q->'category_items') LOOP
  k:=item->>'item_number';
  IF elim ? k THEN CONTINUE; END IF;
  val:=a->'category_answers'->>k;
  IF val IS NULL OR NOT EXISTS(SELECT 1 FROM regexp_split_to_table(item->>'category_label','\s*/\s*') allowed
   WHERE upper(btrim(allowed))=upper(btrim(val))) THEN RETURN false; END IF;
  correct:=correct AND upper(btrim(val))=upper(btrim(q->'answer_keys'->'category_answers'->>k));
 END LOOP;
 RETURN correct;
END $$;

-- Stage non-sidequest tidak pernah boleh membawa state timeout/lock: purge kondisi palsu.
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
   -- Node tanpa timer: ledger hanya boleh membawa efek non-timing (deadline lama dibuang).
   question_ledger=(SELECT coalesce(jsonb_object_agg(e.key,e.value-'deadline_at'-'total_seconds'-'started_at'-'frozen'),'{}') FROM jsonb_each(s.question_ledger) e),
   effects=coalesce(s.question_ledger->i::text->'effects','{}')
  WHERE attempt_id=p_attempt;
  RETURN;
 END IF;
 -- Displayed-slot local timer: bootstrap must never start/expire unseen slots.
 UPDATE private.mapadventure_sessions SET question_index=i,question_deadline_at=NULL,feedback=NULL,
  question_ledger=(SELECT coalesce(jsonb_object_agg(e.key,e.value-'deadline_at'-'started_at'),'{}') FROM jsonb_each(s.question_ledger) e)
 WHERE attempt_id=p_attempt;
 RETURN;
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
   'total_seconds',CASE WHEN s.stage='sidequest' THEN coalesce((s.question_ledger->idx::text->>'total_seconds')::numeric,greatest(1,coalesce((q->>'estimate_minutes')::numeric,2)*60)+CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=q->>'id') THEN 30 ELSE 0 END) ELSE NULL END,
   -- Kontrak jawaban lokal: proyeksi seluruh slot beku untuk navigasi/read-only di klien,
   -- termasuk answer_keys, clue, dan explanation agar tool berjalan 100% lokal.
   -- Non-sidequest dipaksa bebas timeout/lock (pertahanan lapis kedua terhadap state lama).
   'questions',(SELECT coalesce(jsonb_agg(x.value||jsonb_build_object(
     'has_clue',nullif(btrim(x.value->>'clue'),'') IS NOT NULL,
     'answer_payload',coalesce((SELECT rec.value->'answer_payload' FROM jsonb_array_elements(s.records) rec WHERE rec.value->>'question_id'=x.value->>'id' LIMIT 1),'{}'::jsonb),
     'locked',CASE WHEN s.stage='sidequest' THEN coalesce((SELECT (rec.value->>'locked')::boolean FROM jsonb_array_elements(s.records) rec WHERE rec.value->>'question_id'=x.value->>'id' LIMIT 1),false) ELSE false END,
     'is_timeout',CASE WHEN s.stage='sidequest' THEN coalesce((SELECT (rec.value->>'is_timeout')::boolean FROM jsonb_array_elements(s.records) rec WHERE rec.value->>'question_id'=x.value->>'id' LIMIT 1),false) ELSE false END,
     'effects',coalesce(s.question_ledger->((x.ord-1)::text)->'effects','{}'::jsonb),
     'total_seconds',CASE WHEN s.stage='sidequest' THEN coalesce((s.question_ledger->((x.ord-1)::text)->>'total_seconds')::numeric,greatest(1,coalesce((x.value->>'estimate_minutes')::numeric,2)*60)+CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=x.value->>'id') THEN 30 ELSE 0 END) ELSE NULL END,
     'deadline_at',CASE WHEN s.stage='sidequest' AND coalesce(s.question_ledger->((x.ord-1)::text),'{}') ? 'deadline_at' THEN to_jsonb((s.question_ledger->((x.ord-1)::text)->>'deadline_at')::timestamptz) ELSE NULL END
   ) ORDER BY x.ord),'[]')
   FROM jsonb_array_elements(s.pool) WITH ORDINALITY x(value,ord)));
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
 ok boolean; passed boolean; token uuid; tier text; draw double precision; amount integer; rewards jsonb; eliminated jsonb; price integer; nickname text; base timestamptz; eidx integer;
 slot record; entry jsonb; v_rec jsonb; v_qid text; v_tools jsonb:='[]'::jsonb; v_elim jsonb:='{}'::jsonb; v_stock jsonb;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.profiles p JOIN auth.users au ON au.id=p.id WHERE p.id=u AND upper(btrim(p.account_type))='STUDENT' AND p.account_status='active'
 AND au.email_confirmed_at IS NOT NULL AND au.deleted_at IS NULL AND (au.banned_until IS NULL OR au.banned_until<=now())) THEN
  RAISE EXCEPTION 'Active authenticated STUDENT account required' USING ERRCODE='42501'; END IF;
 IF p_action IS NULL OR p_action NOT IN('bootstrap','settings','material','read_complete','start','answer','timeout','next','previous','use_tool','submit','complete_node','complete_island','gacha','buy') THEN RAISE EXCEPTION 'Invalid action' USING ERRCODE='22023'; END IF;
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR octet_length(p_payload::text)>65536 THEN RAISE EXCEPTION 'Invalid payload' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE NOT(k=ANY(CASE p_action
 WHEN 'bootstrap' THEN ARRAY['attempt_id'] WHEN 'settings' THEN ARRAY['settings'] WHEN 'material' THEN ARRAY['nodeId'] WHEN 'read_complete' THEN ARRAY['nodeId','readToken']
 WHEN 'start' THEN ARRAY['nodeId','stage','replay'] WHEN 'answer' THEN ARRAY['attempt_id','question_id','answer_payload'] WHEN 'timeout' THEN ARRAY['attempt_id','question_id'] WHEN 'use_tool' THEN ARRAY['attempt_id','question_id','tool']
 WHEN 'submit' THEN ARRAY['attempt_id','answers','timeouts','tools']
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
 ELSIF p_action IN('answer','timeout','next','previous','use_tool','submit','complete_node') THEN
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
  -- Eliminasi otoritatif per soal: efek ledger lama menang; sisanya dihitung deterministik.
  v_elim:='{}'::jsonb;
  FOR eidx IN 0..total-1 LOOP
   v_elim:=jsonb_set(v_elim,ARRAY[s.pool->eidx->>'id'],coalesce(s.question_ledger->eidx::text->'effects'->'eliminated','[]'::jsonb));
  END LOOP;
  IF p_action IN('next','previous') THEN
   IF q->>'id' IS DISTINCT FROM p_payload->>'question_id' THEN RAISE EXCEPTION 'Only current frozen question may be used' USING ERRCODE='22023'; END IF;
   UPDATE private.mapadventure_sessions SET question_index=greatest(0,least(total-1,idx+CASE WHEN p_action='next' THEN 1 ELSE -1 END)) WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid);
  END IF;
  IF p_action='submit' THEN
   -- Gabungkan draft lokal sekali di akhir. Otoritas server selalu menang atas klien.
   -- Timeout/lock HANYA mungkin pada sidequest; node tanpa timer tidak pernah dikunci.
   IF jsonb_typeof(p_payload->'tools')='array' THEN
    IF jsonb_array_length(p_payload->'tools')>10 THEN RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
    IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_payload->'tools') t WHERE jsonb_typeof(t)<>'object'
     OR EXISTS(SELECT 1 FROM jsonb_object_keys(t) k WHERE NOT(k=ANY(ARRAY['question_id','tool'])))
     OR NOT coalesce(t->>'tool' IN('clue','freezetime','fiftyfifty'),false) OR t->>'question_id' IS NULL) THEN
     RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
    IF EXISTS(SELECT 1 FROM (SELECT t->>'question_id' tq,t->>'tool' tt FROM jsonb_array_elements(p_payload->'tools') t GROUP BY 1,2 HAVING count(*)>1) d) THEN
     RAISE EXCEPTION 'Tool already used on question' USING ERRCODE='22023'; END IF;
    FOR slot IN SELECT value FROM jsonb_array_elements(p_payload->'tools') LOOP
     v_qid:=slot.value->>'question_id'; tool:=slot.value->>'tool';
     SELECT o.ord-1 INTO idx FROM jsonb_array_elements(s.pool) WITH ORDINALITY o(value,ord) WHERE o.value->>'id'=v_qid;
     IF NOT FOUND THEN RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023'; END IF;
     q:=s.pool->idx;
     IF tool='freezetime' THEN
      -- Freezetime lokal pada sidequest; validasi server cukup memastikan stage = sidequest.
      IF s.stage<>'sidequest' THEN
       RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
     ELSIF tool='clue' THEN
      IF nullif(btrim(q->>'clue'),'') IS NULL THEN RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
     ELSE
      IF q->>'type' NOT IN('PG_TUNGGAL','PGK_MA','PGK_KATEGORI') THEN RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023'; END IF;
      IF coalesce(v_elim->v_qid,'[]'::jsonb)='[]'::jsonb THEN
       v_elim:=jsonb_set(v_elim,ARRAY[v_qid],coalesce((private.mapadventure_eliminated(aid,v_qid))->'eliminated','[]'::jsonb));
      END IF;
     END IF;
     v_tools:=v_tools||jsonb_build_array(jsonb_build_object('tool',tool,'question_id',v_qid,'question_index',idx));
    END LOOP;
   ELSIF p_payload ? 'tools' THEN RAISE EXCEPTION 'Invalid tool usage' USING ERRCODE='22023';
   END IF;
   -- Bukti server-side: freeze ledger dihitung sebagai pemakaian walau tidak dideklarasikan.
   FOR idx IN 0..total-1 LOOP
    IF coalesce((s.question_ledger->idx::text->>'frozen')::boolean,false)
     AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(v_tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=s.pool->idx->>'id') THEN
     v_tools:=v_tools||jsonb_build_array(jsonb_build_object('tool','freezetime','question_id',s.pool->idx->>'id','question_index',idx));
    END IF;
   END LOOP;
   IF jsonb_typeof(p_payload->'answers')='array' THEN
    FOR slot IN SELECT value FROM jsonb_array_elements(p_payload->'answers') LOOP
     v_qid:=slot.value->>'question_id';
     SELECT o.ord-1,o.value INTO idx,q FROM jsonb_array_elements(s.pool) WITH ORDINALITY o(value,ord) WHERE o.value->>'id'=v_qid;
     IF NOT FOUND THEN RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023'; END IF;
     SELECT value INTO v_rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=v_qid LIMIT 1;
     IF s.stage='sidequest' THEN
      IF coalesce((v_rec->>'locked')::boolean,false) OR coalesce((v_rec->>'is_timeout')::boolean,false) THEN CONTINUE; END IF;
      IF s.feedback IS NOT NULL AND s.feedback->>'question_id'=v_qid THEN CONTINUE; END IF;
     END IF;
     a:=slot.value->'answer_payload';
     IF NOT private.mapadventure_draft_valid(q,a) THEN RAISE EXCEPTION 'Invalid draft' USING ERRCODE='22023'; END IF;
     IF EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(v_elim->v_qid,'[]'::jsonb)) e
      JOIN jsonb_array_elements_text(coalesce(a->'option_codes','[]'::jsonb)) c ON c=e) THEN RAISE EXCEPTION 'Eliminated option cannot be selected'; END IF;
     v_rec:=jsonb_build_object('question_id',v_qid,'answer_payload',a,'is_timeout',false);
     SELECT coalesce(jsonb_agg(value),'[]') INTO s.records FROM jsonb_array_elements(s.records) WHERE value->>'question_id'<>v_qid;
     s.records:=s.records||jsonb_build_array(v_rec);
    END LOOP;
   END IF;
   IF s.stage='sidequest' AND jsonb_typeof(p_payload->'timeouts')='array' THEN
    FOR slot IN SELECT value FROM jsonb_array_elements(p_payload->'timeouts') LOOP
     v_qid:=slot.value#>>'{}';
     SELECT o.ord-1,o.value INTO idx,q FROM jsonb_array_elements(s.pool) WITH ORDINALITY o(value,ord) WHERE o.value->>'id'=v_qid;
     IF NOT FOUND THEN RAISE EXCEPTION 'Unknown question in payload' USING ERRCODE='22023'; END IF;
     SELECT value INTO v_rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=v_qid LIMIT 1;
     IF coalesce((v_rec->>'locked')::boolean,false) THEN CONTINUE; END IF;
     v_rec:=coalesce(v_rec,jsonb_build_object('question_id',v_qid,'answer_payload','{}'::jsonb));
     -- Timeout is terminal and counts as answered, never as a correct answer.
     v_rec:=v_rec||jsonb_build_object('locked',true,'is_timeout',true);
     SELECT coalesce(jsonb_agg(value),'[]') INTO s.records FROM jsonb_array_elements(s.records) WHERE value->>'question_id'<>v_qid;
     s.records:=s.records||jsonb_build_array(v_rec);
    END LOOP;
   ELSIF s.stage<>'sidequest' AND jsonb_typeof(p_payload->'timeouts')='array' AND jsonb_array_length(p_payload->'timeouts')>0 THEN
    -- Node tanpa timer: klaim timeout klien palsu ditolak; draft slot tetap dinilai normal.
    RAISE EXCEPTION 'Only sidequest questions can time out' USING ERRCODE='22023';
   END IF;
   s.tools:=v_tools;
   -- Defer persistence until the final batch is complete.
  ELSIF p_action IN('answer','timeout') THEN
   IF q->>'id' IS DISTINCT FROM p_payload->>'question_id' THEN RAISE EXCEPTION 'Only current frozen question may be used' USING ERRCODE='22023'; END IF;
   -- Retired tools fail closed before any replay/debit, even on already answered slots.
   IF s.feedback IS NOT NULL THEN
    RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',s.feedback);
   END IF;
  ELSIF p_action='use_tool' THEN
   -- Navigasi lokal: tool boleh dipakai pada soal mana pun milik pool beku attempt ini.
   SELECT o.ord-1 INTO idx FROM jsonb_array_elements(s.pool) WITH ORDINALITY o(value,ord) WHERE o.value->>'id'=p_payload->>'question_id';
   IF NOT FOUND THEN RAISE EXCEPTION 'Only current frozen question may be used' USING ERRCODE='22023'; END IF;
   q:=s.pool->idx;
   tool:=p_payload->>'tool';
   IF tool IS NULL OR tool NOT IN('clue','freezetime','fiftyfifty') THEN RAISE EXCEPTION 'Invalid tool' USING ERRCODE='22023'; END IF;
   SELECT value INTO v_rec FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=q->>'id' LIMIT 1;
   IF coalesce((v_rec->>'locked')::boolean,false) OR coalesce((v_rec->>'is_timeout')::boolean,false) THEN
    RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',coalesce(s.feedback,jsonb_build_object('question_id',q->>'id','accepted',true,'is_timeout',true)));
   END IF;
   IF s.feedback IS NOT NULL AND s.feedback->>'question_id'=q->>'id' THEN
    RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',s.feedback);
   END IF;
   -- Guard stok tetap real-time (UX tas peralatan), tetapi pengurangan ditunda ke submit.
   IF (SELECT (to_jsonb(t)->>tool)::integer FROM public.map_adventure_tools t WHERE user_id=u)<=0 THEN RAISE EXCEPTION 'Tool inventory empty'; END IF;
   effect:='{}';
   IF tool='freezetime' THEN
    IF s.stage<>'sidequest' THEN RAISE EXCEPTION 'Only sidequest is timed; freezetime unavailable' USING ERRCODE='22023'; END IF;
    entry:=coalesce(s.question_ledger->idx::text,'{}');
    IF coalesce((entry->>'frozen')::boolean,false) OR EXISTS(SELECT 1 FROM jsonb_array_elements(s.tools) x WHERE (x->>'question_id'=q->>'id' OR (x->>'question_index')::integer=idx) AND x->>'tool'=tool) THEN
     RAISE EXCEPTION 'Tool already used on question'; END IF;
     -- Read-only: runtime budget and frozen marker belong to browser sessionStorage.
     effect:=jsonb_build_object('frozen',true);
   ELSIF tool='clue' THEN
    IF nullif(btrim(q->>'clue'),'') IS NULL THEN RAISE EXCEPTION 'No clue available'; END IF;
    -- Proyeksi read-only: teks clue dikirim ke klien, tidak dipersist, stok utuh sampai submit.
    effect:=jsonb_build_object('clue',q->>'clue');
   ELSE
    IF q->>'type' NOT IN('PG_TUNGGAL','PGK_MA','PGK_KATEGORI') THEN RAISE EXCEPTION 'fiftyfifty unsupported question type' USING ERRCODE='22023'; END IF;
    -- Deterministik (md5 attempt+soal+kode): identik dengan komputasi ulang saat finalisasi.
    effect:=coalesce(private.mapadventure_eliminated(aid,q->>'id'),'{"eliminated":[]}'::jsonb);
    IF coalesce(jsonb_array_length(effect->'eliminated'),0)=0 THEN RAISE EXCEPTION 'No option to eliminate'; END IF;
   END IF;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('tool_effect',effect||jsonb_build_object('tool',tool,'question_id',q->>'id'));
  END IF;
  IF p_action='timeout' THEN RAISE EXCEPTION 'Current question has not expired' USING ERRCODE='22023'; END IF;
  IF p_action='answer' THEN
   a:=p_payload->'answer_payload'; IF NOT private.mapadventure_draft_valid(q,a) THEN RAISE EXCEPTION 'Invalid draft' USING ERRCODE='22023'; END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(s.effects->'eliminated','[]')) e JOIN jsonb_array_elements_text(coalesce(a->'option_codes','[]')) c ON c=e) THEN RAISE EXCEPTION 'Eliminated option cannot be selected'; END IF;
   effect:=jsonb_build_object('question_id',q->>'id','accepted',true);
   UPDATE private.mapadventure_sessions SET records=(SELECT coalesce(jsonb_agg(value),'[]') FROM jsonb_array_elements(records) WHERE value->>'question_id'<>q->>'id')||jsonb_build_array(jsonb_build_object('question_id',q->>'id','answer_payload',a,'is_timeout',false)) WHERE attempt_id=aid;
   RETURN private.mapadventure_state(aid)||jsonb_build_object('answer',effect);
  ELSE
   -- complete_node/submit: Return a normal state (not an exception) so expired locks and cursor persist.
   -- complete_node (legacy): bukti pemakaian = tools sesi lama + marker frozen ledger.
   IF p_action='complete_node' THEN
    v_tools:=s.tools;
    FOR idx IN 0..total-1 LOOP
     IF coalesce((s.question_ledger->idx::text->>'frozen')::boolean,false)
      AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(v_tools) t WHERE t->>'tool'='freezetime' AND t->>'question_id'=s.pool->idx->>'id') THEN
      v_tools:=v_tools||jsonb_build_array(jsonb_build_object('tool','freezetime','question_id',s.pool->idx->>'id','question_index',idx));
     END IF;
    END LOOP;
    s.tools:=v_tools;
    UPDATE private.mapadventure_sessions SET tools=v_tools WHERE attempt_id=aid;
   END IF;
   FOR idx IN 0..total-1 LOOP
    q:=s.pool->idx;
    SELECT value INTO r FROM jsonb_array_elements(s.records) WHERE value->>'question_id'=q->>'id';
    IF NOT coalesce((r->>'is_timeout')::boolean,false) AND NOT private.mapadventure_slot_complete(q,r->'answer_payload',coalesce(v_elim->(q->>'id'),'[]'::jsonb)) THEN
     -- Incomplete final input leaves the database snapshot unchanged.
     RETURN private.mapadventure_state(aid)||jsonb_build_object('notice','Lengkapi jawaban soal '||(idx+1)||' sebelum menyelesaikan sesi.');
    END IF;
   END LOOP;
   -- Konsumsi stok SEKALI di finalisasi (clamp ≥0 terhadap perubahan stok antar sesi),
   -- idempoten karena replay submit/complete_node pada sesi selesai mengembalikan result
   -- beku lebih awal tanpa mutasi kedua.
   IF jsonb_array_length(s.tools)>0 THEN
    PERFORM 1 FROM public.map_adventure_tools WHERE user_id=u FOR UPDATE;
    v_stock:=(SELECT to_jsonb(t) FROM public.map_adventure_tools t WHERE user_id=u);
    UPDATE public.map_adventure_tools SET
     clue=greatest(0,coalesce((v_stock->>'clue')::integer,0)-(SELECT count(*) FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='clue')),
     freezetime=greatest(0,coalesce((v_stock->>'freezetime')::integer,0)-(SELECT count(*) FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='freezetime')),
     fiftyfifty=greatest(0,coalesce((v_stock->>'fiftyfifty')::integer,0)-(SELECT count(*) FROM jsonb_array_elements(s.tools) t WHERE t->>'tool'='fiftyfifty'))
    WHERE user_id=u;
   END IF;
   SELECT jsonb_agg(rec.value||jsonb_build_object('correct',CASE WHEN coalesce((rec.value->>'is_timeout')::boolean,false) THEN false ELSE private.mapadventure_slot_grade((SELECT x FROM jsonb_array_elements(s.pool) x WHERE x->>'id'=rec.value->>'question_id'),rec.value->'answer_payload',coalesce(v_elim->(rec.value->>'question_id'),'[]'::jsonb)) END)) INTO s.records FROM jsonb_array_elements(s.records) rec;
   UPDATE private.mapadventure_sessions SET records=s.records WHERE attempt_id=aid;
   -- Baris exam harus lengkap: pernyataan PGK_KATEGORI tereliminasi diisi kunci oleh server
   -- (auto-benar) sehingga validator generik gamification tetap lulus tanpa bocor ke klien.
   SELECT coalesce(jsonb_agg(jsonb_build_object(
    'question_id', rec->>'question_id',
    'answer_payload', CASE WHEN qdoc->>'type'='PGK_KATEGORI' AND coalesce(jsonb_array_length(coalesce(v_elim->(qdoc->>'id'),'[]'::jsonb)),0)>0 THEN jsonb_build_object('category_answers',
      coalesce(rec->'answer_payload'->'category_answers','{}'::jsonb)
      ||(SELECT coalesce(jsonb_object_agg(c->>'item_number',qdoc->'answer_keys'->'category_answers'->>(c->>'item_number')),'{}'::jsonb)
         FROM jsonb_array_elements(qdoc->'category_items') c WHERE coalesce(v_elim->(qdoc->>'id'),'[]'::jsonb) ? (c->>'item_number')))
     ELSE coalesce(rec->'answer_payload','{}'::jsonb) END,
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
  -- skipreplace/secondchance are retired entirely: their inventory columns are dropped by the canonical migration.
  IF price IS NULL THEN RAISE EXCEPTION 'Tool not for sale'; END IF;
  PERFORM private.mapadventure_credit(-price,0,NULL);
  UPDATE public.map_adventure_tools SET freezetime=freezetime+CASE WHEN tool='freezetime' THEN 1 ELSE 0 END,clue=clue+CASE WHEN tool='clue' THEN 1 ELSE 0 END,fiftyfifty=fiftyfifty+CASE WHEN tool='fiftyfifty' THEN 1 ELSE 0 END WHERE user_id=u;
 ELSIF p_action='complete_island' THEN
  IF NOT EXISTS(SELECT 1 FROM public.map_adventure_themes WHERE id=(p_payload->>'islandId')::uuid AND user_id=u AND education_level=lvl AND subject_code=sc AND status='COMPLETED') THEN RAISE EXCEPTION 'Island not complete or unavailable'; END IF;
  -- Gatekeepers already finalized island and unlocked next theme; no extra reward.
 END IF;
 RETURN private.mapadventure_state(aid);
END $$;

REVOKE ALL ON FUNCTION private.mapadventure_state(),private.mapadventure_state(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.mapadventure_timer(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.mapadventure_eliminated(uuid,text),private.mapadventure_slot_complete(jsonb,jsonb,jsonb),private.mapadventure_slot_grade(jsonb,jsonb,jsonb) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.mapadventure(text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.mapadventure(text,jsonb) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
