-- Maintenance manual, BUKAN migration otomatis. Baca DELETE_VIRTUALPET_ATTEMPTS.md.
-- Backup + uji restore dahulu; jalankan seluruh file dengan admin/owner BYPASSRLS.
-- DESTRUCTIVE PERMANENT: COMMIT menghapus data permanen, bukan dry-run.
-- WAJIB backup lengkap + uji restore dan hentikan trafik penulis/worker dahulu.
-- Exact subject_name, BUKAN gamification_app: VirtualPet modern dengan nama mapel
-- asli tidak termasuk. Reward/balance/inventory/kompetensi/counter TIDAK dibalik.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';
SET LOCAL row_security = off;
SET LOCAL search_path = pg_catalog, public;
SELECT current_database() AS database_name, current_user AS maintenance_role;

-- Fixed reviewed plan, not arbitrary catalog-driven deletion. Optional migrations
-- may be absent; core VirtualPet tables are required by the statements below.
CREATE TEMP TABLE vp_plan (rel text PRIMARY KEY, col text NOT NULL, action text NOT NULL, seq int) ON COMMIT DROP;
INSERT INTO vp_plan VALUES
 ('public.exam_attempt_answers','attempt_id','delete',10),
 ('public.exam_attempt_questions','attempt_id','delete',20),
 ('public.a02_attempt_metadata','attempt_id','delete',30),
 ('public.a02_attempt_context','attempt_id','delete',40),
 ('public.a02_trial_uses','attempt_id','delete',50),
 ('public.learning_package_attempts','attempt_id','delete',60),
 ('public.school_assignment_recipients','attempt_id','clear',70),
 ('private.bossfight_sessions','attempt_id','delete',80),
 ('private.mapadventure_sessions','attempt_id','delete',90),
 ('private.virtualpet_sessions','attempt_id','delete',100),
 ('public.virtual_pets','quiz_attempt_id','pet',110),
 ('public.exam_attempts','id','root',120);
CREATE TEMP TABLE vp_counts (relation text, action text, rows bigint) ON COMMIT DROP;
CREATE TEMP TABLE vp_guards (rel text, name text, state "char") ON COMMIT DROP;

-- Lock root first, then every existing reviewed relation before reading targets.
-- ACCESS EXCLUSIVE prevents concurrent writes and protects transactional trigger DDL.
LOCK TABLE public.exam_attempts IN ACCESS EXCLUSIVE MODE;
DO $$ DECLARE p record; BEGIN
 FOR p IN SELECT * FROM pg_temp.vp_plan WHERE action <> 'root' ORDER BY rel LOOP
  IF to_regclass(p.rel) IS NOT NULL THEN
   EXECUTE format('LOCK TABLE %s IN ACCESS EXCLUSIVE MODE',to_regclass(p.rel));
  END IF;
 END LOOP;
END $$;
CREATE TEMP TABLE vp_targets ON COMMIT DROP AS
 SELECT id,user_id FROM public.exam_attempts WHERE subject_name = 'VirtualPet' FOR UPDATE;
CREATE UNIQUE INDEX ON vp_targets(id);
SELECT count(*) AS target_attempts, count(DISTINCT user_id) AS affected_users FROM vp_targets;

-- Recursive incoming FK audit, including indirect CASCADE/SET NULL dependencies.
-- Only single-column attempt_id -> exam_attempts.id and the three pet pointers
-- are reviewed. Unknown indirect dependencies abort even if currently empty.
DO $$ DECLARE c record; p record; a text[]; b text[]; tr record; BEGIN
 FOR p IN SELECT * FROM pg_temp.vp_plan WHERE to_regclass(rel) IS NOT NULL LOOP
  IF EXISTS (SELECT 1 FROM pg_class WHERE oid=to_regclass(p.rel) AND (relkind <> 'r' OR relispartition))
    OR EXISTS (SELECT 1 FROM pg_inherits WHERE inhparent=to_regclass(p.rel) OR inhrelid=to_regclass(p.rel)) THEN
   RAISE EXCEPTION 'Partition/inheritance requires review: %',p.rel;
  END IF;
 END LOOP;
 FOR c IN
  WITH RECURSIVE graph(rel) AS (
   SELECT 'public.exam_attempts'::regclass::oid
   UNION SELECT fk.conrelid FROM pg_constraint fk JOIN graph g ON fk.confrelid=g.rel WHERE fk.contype='f'
  ) SELECT DISTINCT fk.* FROM pg_constraint fk JOIN graph g ON fk.confrelid=g.rel WHERE fk.contype='f'
 LOOP
  SELECT array_agg(attname::text ORDER BY ord) INTO a FROM unnest(c.conkey) WITH ORDINALITY k(num,ord)
   JOIN pg_attribute ON attrelid=c.conrelid AND attnum=num;
  SELECT array_agg(attname::text ORDER BY ord) INTO b FROM unnest(c.confkey) WITH ORDINALITY k(num,ord)
   JOIN pg_attribute ON attrelid=c.confrelid AND attnum=num;
  IF c.confrelid <> 'public.exam_attempts'::regclass OR b <> ARRAY['id'] OR NOT EXISTS (
   SELECT 1 FROM pg_temp.vp_plan plan WHERE to_regclass(plan.rel)=c.conrelid AND plan.action <> 'root'
    AND (a=ARRAY[plan.col] OR (plan.action='pet' AND a IN (ARRAY['hots_attempt_id'],ARRAY['saving_attempt_id'])))) THEN
   RAISE EXCEPTION 'Unreviewed FK % on %: %',c.conname,c.conrelid::regclass,pg_get_constraintdef(c.oid);
  END IF;
  IF NOT c.convalidated THEN RAISE EXCEPTION 'Unvalidated FK: %',c.conname; END IF;
 END LOOP;
 -- Check only events executed by this plan: DELETE=8, UPDATE=16 (pg_trigger).
 -- Children/root are deleted; assignment/pet pointers are updated. INSERT-only
 -- and UPDATE-only guards on deleted tables remain enabled and are not invoked.
 -- Unknown relevant triggers still fail closed, even if disabled or no targets.
 FOR tr IN SELECT t.*,plan.rel FROM pg_trigger t JOIN pg_temp.vp_plan plan ON to_regclass(plan.rel)=t.tgrelid
  WHERE NOT t.tgisinternal
   AND (t.tgtype & CASE WHEN plan.action IN ('clear','pet') THEN 16 ELSE 8 END) <> 0 LOOP
  IF (tr.rel IN ('public.exam_attempts','public.exam_attempt_answers','public.exam_attempt_questions')
      AND tr.tgname IN ('virtualpet_guard','bossfight_guard','mapadventure_guard')
      AND tr.tgfoid = to_regprocedure('private.' || tr.tgname || '_exam()'))
    OR (tr.rel IN ('public.a02_attempt_context','public.a02_attempt_metadata') AND tr.tgname='a02_freeze'
      AND tr.tgfoid=to_regprocedure('private.a02_freeze()')) THEN
   INSERT INTO pg_temp.vp_guards VALUES(tr.rel,tr.tgname,tr.tgenabled);
  ELSE RAISE EXCEPTION 'Unreviewed write trigger %.%',tr.rel,tr.tgname;
  END IF;
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_rewrite r JOIN pg_temp.vp_plan plan ON to_regclass(plan.rel)=r.ev_class WHERE r.rulename <> '_RETURN') THEN
  RAISE EXCEPTION 'Write rules require review';
 END IF;
END $$;
-- Catalog snapshot for operator audit; FK triggers remain enabled throughout.
SELECT rel,name,state AS original_trigger_state FROM vp_guards ORDER BY rel,name;
DO $$ DECLARE g record; BEGIN
 FOR g IN SELECT * FROM pg_temp.vp_guards LOOP
  EXECUTE format('ALTER TABLE %s DISABLE TRIGGER %I',to_regclass(g.rel),g.name);
 END LOOP;
END $$;

-- Clear only matching pointers; preserve the pet and all other fields/pointers.
WITH changed AS (
 UPDATE public.virtual_pets p SET
  quiz_attempt_id=CASE WHEN quiz_attempt_id IN (SELECT id FROM vp_targets) THEN NULL ELSE quiz_attempt_id END,
  hots_attempt_id=CASE WHEN hots_attempt_id IN (SELECT id FROM vp_targets) THEN NULL ELSE hots_attempt_id END,
  saving_attempt_id=CASE WHEN saving_attempt_id IN (SELECT id FROM vp_targets) THEN NULL ELSE saving_attempt_id END
 WHERE quiz_attempt_id IN (SELECT id FROM vp_targets) OR hots_attempt_id IN (SELECT id FROM vp_targets)
    OR saving_attempt_id IN (SELECT id FROM vp_targets) RETURNING 1
) INSERT INTO vp_counts SELECT 'public.virtual_pets','clear matching pointers',count(*) FROM changed;

DO $$ DECLARE p record; n bigint; remaining bigint; BEGIN
 FOR p IN SELECT * FROM pg_temp.vp_plan WHERE action IN ('delete','clear') ORDER BY seq LOOP
  IF to_regclass(p.rel) IS NULL THEN
   INSERT INTO pg_temp.vp_counts VALUES(p.rel,'absent optional table',0);
   CONTINUE;
  END IF;
  IF p.action='clear' THEN
   EXECUTE format('UPDATE %s SET %I=NULL WHERE %I IN (SELECT id FROM pg_temp.vp_targets)',to_regclass(p.rel),p.col,p.col);
  ELSE
   EXECUTE format('DELETE FROM %s WHERE %I IN (SELECT id FROM pg_temp.vp_targets)',to_regclass(p.rel),p.col);
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  INSERT INTO pg_temp.vp_counts VALUES(p.rel,p.action,n);
  EXECUTE format('SELECT count(*) FROM %s WHERE %I IN (SELECT id FROM pg_temp.vp_targets)',to_regclass(p.rel),p.col) INTO remaining;
  IF remaining <> 0 THEN RAISE EXCEPTION 'Target references remain: %',p.rel; END IF;
 END LOOP;
END $$;
WITH deleted AS (
 DELETE FROM public.exam_attempts WHERE subject_name='VirtualPet' AND id IN (SELECT id FROM vp_targets) RETURNING 1
) INSERT INTO vp_counts SELECT 'public.exam_attempts','delete',count(*) FROM deleted;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE g record; mode text; BEGIN
 IF EXISTS (SELECT 1 FROM public.exam_attempts WHERE subject_name='VirtualPet')
 OR EXISTS (SELECT 1 FROM public.exam_attempts WHERE id IN (SELECT id FROM pg_temp.vp_targets))
 OR EXISTS (SELECT 1 FROM public.virtual_pets WHERE quiz_attempt_id IN (SELECT id FROM pg_temp.vp_targets)
  OR hots_attempt_id IN (SELECT id FROM pg_temp.vp_targets) OR saving_attempt_id IN (SELECT id FROM pg_temp.vp_targets))
 OR (SELECT rows FROM pg_temp.vp_counts WHERE relation='public.exam_attempts') <> (SELECT count(*) FROM pg_temp.vp_targets) THEN
  RAISE EXCEPTION 'Target deletion/pointer verification failed';
 END IF;
 -- Restore exact original state, including ALWAYS/REPLICA/already DISABLED.
 FOR g IN SELECT * FROM pg_temp.vp_guards LOOP
  mode:=CASE g.state WHEN 'O' THEN 'ENABLE' WHEN 'A' THEN 'ENABLE ALWAYS' WHEN 'R' THEN 'ENABLE REPLICA' WHEN 'D' THEN 'DISABLE' END;
  EXECUTE format('ALTER TABLE %s %s TRIGGER %I',to_regclass(g.rel),mode,g.name);
 END LOOP;
 IF EXISTS (SELECT 1 FROM pg_temp.vp_guards saved JOIN pg_trigger t ON t.tgrelid=to_regclass(saved.rel) AND t.tgname=saved.name WHERE t.tgenabled<>saved.state) THEN
  RAISE EXCEPTION 'Trigger restoration failed';
 END IF;
END $$;
SELECT * FROM vp_counts ORDER BY relation;
-- On any error: stop execution and issue ROLLBACK on the SAME connection.
-- PERMANENT: final COMMIT persists deletions; recovery requires the tested backup.
COMMIT;
