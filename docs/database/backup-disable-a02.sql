-- Inventaris read-only; ekspor hasil secara aman sebelum apply pertama.
-- Ini bukan skrip restore. Jangan timpa backup awal saat redeploy.
SELECT p.oid::regprocedure::text AS signature,
       pg_get_functiondef(p.oid) AS definition,
       pg_get_userbyid(p.proowner) AS owner,
       p.proacl::text AS raw_acl,
       coalesce(p.proacl,acldefault('f',p.proowner))::text AS effective_acl,
       pg_get_function_arguments(p.oid) AS arguments
FROM pg_proc p
WHERE p.oid IN (
  to_regprocedure('public.a02_start(uuid,boolean)'),
  to_regprocedure('public.a02_evaluation(uuid,integer)'),
  to_regprocedure('public.a02_subscription_context()'),
  to_regprocedure('private.a02_entitle(uuid,text,uuid)')
)
ORDER BY signature;
