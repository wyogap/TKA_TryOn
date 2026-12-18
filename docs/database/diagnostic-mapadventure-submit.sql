-- Operator only; read-only, no JWTs, credentials, question keys or student identifiers.
BEGIN READ ONLY;
SELECT n.nspname AS schema, p.proname, pg_get_function_identity_arguments(p.oid) AS arguments,
       r.rolname AS owner, p.prosecdef AS security_definer, p.proconfig AS configuration,
       has_function_privilege('authenticated',p.oid,'EXECUTE') AS authenticated_execute,
       has_function_privilege('anon',p.oid,'EXECUTE') AS anon_execute,
       md5(p.prosrc) AS body_fingerprint
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace JOIN pg_roles r ON r.oid=p.proowner
WHERE n.nspname IN ('public','private') AND p.proname IN
 ('mapadventure','submit_gamification_attempt','recalc_student_competency','recalc_school_competency',
  'generate_school_competency','school_require','school_actor','mapadventure_guard_exam','get_setting');
SELECT value='1' AS auto_calc_enabled FROM public.settings
WHERE "group"='SYSTEM' AND name='AUTO_CALC_COMPETENCY';
SELECT p.proname,
 position('private.school_require(p_school_uid)' in p.prosrc)>0 AS requires_operator_membership,
 position('private.generate_school_competency(p_school_uid, v_subject)' in p.prosrc)>0 AS private_worker_installed,
 position('p.is_managed IS TRUE' in p.prosrc)>0 AS managed_own_attempt_guard_installed
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='public' AND p.proname='recalc_school_competency';
SELECT c.relname AS table_name,t.tgname,t.tgenabled
FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
WHERE NOT t.tgisinternal AND c.oid IN ('public.exam_attempts'::regclass,
 'public.exam_attempt_answers'::regclass,'public.exam_attempt_questions'::regclass,'public.profiles'::regclass);
ROLLBACK;
