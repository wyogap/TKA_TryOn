-- Perbaikan peringatan Supabase Database Linter (auth_rls_initplan &
-- multiple_permissive_policies) pada tabel yang dilalui query stress test.
--
-- 1) Bungkus panggilan auth.<fn>() / current_setting() di dalam kebijakan RLS
--    dengan subquery initplan:  auth.uid()  ->  (SELECT auth.uid())
--    sehingga hanya dievaluasi SEKALI per query, bukan per baris.
--    (https://supabase.com/docs/guides/database/postgres/row-level-security#call-functions-with-select)
--    Pendekatan idempoten: initplan lama di-unwrap lalu semua panggilan di-wrap ulang.
-- 2) Hapus kebijakan permissive yang DUPLIKAT (tabel/command/role/ekspresi sama)
--    pada user_global_roles — linter "multiple_permissive_policies".
--
-- Jalankan di Supabase SQL Editor sebagai postgres (pemilik tabel-tabel ini).
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

DO $$
DECLARE
  r record;
  v_qual text;
  v_check text;
  v_cmd text;
  v_roles text;
  v_kind text;
  v_clause text;
  v_fixed integer := 0;
  v_dropped_dup integer := 0;
BEGIN
  -- =====================================================
  -- 1. initplan-kan auth.* / current_setting() pada tabel target
  -- =====================================================
  FOR r IN
    SELECT
      n.nspname AS schemaname,
      c.relname AS tablename,
      p.polname AS policyname,
      p.polcmd AS polcmd,
      p.polpermissive AS permissive,
      pg_get_expr(p.polqual, p.polrelid) AS qual,
      pg_get_expr(p.polwithcheck, p.polrelid) AS chk,
      (
        SELECT string_agg(rol.rolname, ', ' ORDER BY rol.rolname)
        FROM unnest(p.polroles) AS rid
        JOIN pg_roles rol ON rol.oid = rid
      ) AS rolelist
    FROM pg_policy p
    JOIN pg_class c ON c.oid = p.polrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname IN (
        'user_global_roles', 'exam_attempts', 'exam_attempt_questions',
        'exam_attempt_answers', 'education_level_change_requests',
        'education_level_history', 'student_competency'
      )
  LOOP
    CONTINUE WHEN r.qual IS NULL AND r.chk IS NULL;

    v_qual  := coalesce(r.qual, 'true');
    v_check := r.chk;

    -- Langkah idempoten: kembalikan initplan lama ke bentuk telanjang,
    -- lalu bungkus SEMUA panggilan auth.*/current_setting() sebagai initplan.
    v_qual := regexp_replace(v_qual, '\(\s*SELECT\s+(auth\.\w+\(\))\s*\)', '\1', 'g');
    v_qual := regexp_replace(v_qual, '\(\s*SELECT\s+(current_setting\([^)]*\))\s*\)', '\1', 'g');
    v_qual := regexp_replace(v_qual, 'auth\.(uid|role|email|jwt|claim|role_claim)\(\)',
                            '(SELECT auth.\1())', 'g');
    v_qual := regexp_replace(v_qual, '(current_setting\([^)]*\))',
                            '(SELECT \1)', 'g');
    IF v_check IS NOT NULL THEN
      v_check := regexp_replace(v_check, '\(\s*SELECT\s+(auth\.\w+\(\))\s*\)', '\1', 'g');
      v_check := regexp_replace(v_check, '\(\s*SELECT\s+(current_setting\([^)]*\))\s*\)', '\1', 'g');
      v_check := regexp_replace(v_check, 'auth\.(uid|role|email|jwt|claim|role_claim)\(\)',
                               '(SELECT auth.\1())', 'g');
      v_check := regexp_replace(v_check, '(current_setting\([^)]*\))', '(SELECT \1)', 'g');
    END IF;

    v_cmd := CASE r.polcmd
      WHEN 'r' THEN 'FOR SELECT'
      WHEN 'a' THEN 'FOR INSERT'
      WHEN 'w' THEN 'FOR UPDATE'
      WHEN 'd' THEN 'FOR DELETE'
      ELSE 'FOR ALL'
    END;
    v_roles := CASE WHEN r.rolelist IS NULL OR r.rolelist = '' THEN ''
      ELSE ' TO ' || r.rolelist END;
    v_kind := CASE WHEN r.permissive THEN ' AS PERMISSIVE ' ELSE ' AS RESTRICTIVE ' END;
    v_clause := ' USING (' || v_qual || ')'
      || CASE WHEN v_check IS NOT NULL THEN ' WITH CHECK (' || v_check || ')' ELSE '' END;

    EXECUTE format('DROP POLICY IF EXISTS %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
    EXECUTE format(
      'CREATE POLICY %I ON %I.%I%s%s%s%s',
      r.policyname, r.schemaname, r.tablename, v_kind, v_cmd, v_roles, v_clause);
    v_fixed := v_fixed + 1;
    RAISE NOTICE 'initplan: %.% policy %', r.schemaname, r.tablename, r.policyname;
  END LOOP;

  -- =====================================================
  -- 2. Hapus kebijakan permissive identik yang duplikat pada user_global_roles
  --    (mis. "Users can read own global roles" vs "user_global_roles_select_own")
  -- =====================================================
  FOR r IN
    SELECT schemaname, tablename, policyname
    FROM (
      SELECT
        n.nspname AS schemaname,
        c.relname AS tablename,
        p.polname AS policyname,
        row_number() OVER (
          PARTITION BY p.polrelid, p.polcmd, p.polroles, pg_get_expr(p.polqual, p.polrelid)
          ORDER BY length(p.polname), p.polname
        ) AS rn
      FROM pg_policy p
      JOIN pg_class c ON c.oid = p.polrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname = 'user_global_roles'
        AND p.polpermissive
    ) d
    WHERE d.rn > 1
  LOOP
    EXECUTE format('DROP POLICY %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
    v_dropped_dup := v_dropped_dup + 1;
    RAISE NOTICE 'duplikat dihapus: %.% policy %', r.schemaname, r.tablename, r.policyname;
  END LOOP;

  -- =====================================================
  -- 3. Gabungkan kebijakan permissive SISA yang berbeda ekspresi
  --    pada user_global_roles (linter tetap menandai >1 kebijakan
  --    untuk role/command yang sama, meski ekspresinya beda).
  --    Hasil: satu kebijakan gabungan dengan OR.
  -- =====================================================
  IF EXISTS (
    SELECT 1
    FROM pg_policy p
    JOIN pg_class c ON c.oid = p.polrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = 'user_global_roles' AND p.polpermissive
    GROUP BY p.polrelid, p.polcmd, p.polroles
    HAVING count(*) > 1
  ) THEN
    FOR r IN
      SELECT
        p.polcmd,
        (SELECT string_agg(rol.rolname, ', ' ORDER BY rol.rolname)
           FROM unnest(p.polroles) rid JOIN pg_roles rol ON rol.oid = rid) AS rolelist,
        string_agg(
          format('DROP POLICY IF EXISTS %I ON public.user_global_roles;', p.polname)
          || E'\n', ' '
        ) AS drops,
        string_agg('(' || coalesce(pg_get_expr(p.polqual, p.polrelid), 'true') || ')', ' OR ') AS merged_qual
      FROM pg_policy p
      JOIN pg_class c ON c.oid = p.polrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname = 'user_global_roles' AND p.polpermissive
      GROUP BY p.polcmd, p.polroles
    LOOP
      EXECUTE r.drops;
      EXECUTE format(
        'CREATE POLICY user_global_roles_%s ON public.user_global_roles AS PERMISSIVE FOR %s%s USING (%s)',
        CASE r.polcmd WHEN 'r' THEN 'select_merged' WHEN 'a' THEN 'insert_merged'
                      WHEN 'w' THEN 'update_merged' WHEN 'd' THEN 'delete_merged'
                      ELSE 'all_merged' END,
        CASE r.polcmd WHEN 'r' THEN 'SELECT' WHEN 'a' THEN 'INSERT'
                      WHEN 'w' THEN 'UPDATE' WHEN 'd' THEN 'DELETE' ELSE 'ALL' END,
        CASE WHEN r.rolelist IS NULL OR r.rolelist = '' THEN '' ELSE ' TO ' || r.rolelist END,
        r.merged_qual);
      RAISE NOTICE 'user_global_roles: kebijakan permissive digabung jadi satu (OR).';
    END LOOP;
  END IF;

  RAISE NOTICE 'Selesai: % kebijakan di-initplan-kan, % kebijakan duplikat dihapus.',
    v_fixed, v_dropped_dup;
END;
$$;

COMMIT;

-- Verifikasi: jalankan ulang Database Linter di dashboard; peringatan
-- 0003 auth_rls_initplan dan 0006 multiple_permissive_policies untuk tabel
-- di atas harus hilang.
