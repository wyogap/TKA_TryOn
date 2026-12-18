import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';

const read = path => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const require = createRequire(import.meta.url);
const tables = {
  profiles: ['full_name', 'email', 'nisn', 'account_type', 'account_status', 'education_level', 'is_managed', 'is_subscribed'],
  subjects: ['subject_code', 'name', 'education_level_id', 'is_active'],
  subject_topics: ['subject_code', 'theme', 'topic', 'syllabus'],
  schools: ['name', 'npsn', 'school_type_id', 'city', 'province', 'status'],
  school_types: ['id', 'name', 'education_level_id'],
  education_levels: ['id', 'name', 'grade'],
  settings: ['group', 'name', 'value', 'type', 'options', 'description'],
};
const routes = ['users', 'subjects', 'topics', 'schools', 'school-types', 'education-levels', 'settings'];
const tick = () => new Promise(resolve => setImmediate(resolve));

// Compile the real shared component and execute its hooks/handlers, without a DOM dependency.
function harness(table = 'settings', columns = tables[table].map(key => ({ key, label: key }))) {
  const { transformSync } = require('next/dist/build/swc');
  const { code } = transformSync(read('src/components/admin/master-data-workspace.js'), {
    filename: 'master-data-workspace.js',
    jsc: { parser: { syntax: 'ecmascript', jsx: true }, transform: { react: { runtime: 'classic' } } },
    module: { type: 'commonjs' },
  });
  const state = [], deps = [], cleanups = [], pending = [], calls = [];
  let cursor = 0;
  const hooks = {
    useState(initial) {
      const i = cursor++;
      if (!(i in state)) state[i] = initial;
      return [state[i], value => { state[i] = typeof value === 'function' ? value(state[i]) : value; }];
    },
    useEffect(fn, next) {
      const i = cursor++;
      if (!deps[i] || next.some((v, j) => !Object.is(v, deps[i][j]))) {
        deps[i] = next;
        pending.push(() => { cleanups[i]?.(); cleanups[i] = fn(); });
      }
    },
    useMemo: fn => fn(),
    useCallback: fn => fn,
  };
  const rpc = (name, args) => ({ abortSignal(signal) {
    let resolve, reject;
    const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
    calls.push({ name, args, signal, resolve, reject });
    // Intentionally ignore abort here to exercise stale-response protection too.
    return promise;
  } });
  const React = { createElement: (type, props, ...children) => ({ type, props: props || {}, children }) };
  const compiled = { exports: {} };
  const mockRequire = name => name === 'react' ? hooks : name === '@/lib/supabase' ? { supabase: { rpc } }
    : name === 'next/navigation' ? { useRouter: () => ({}) } : { default: 'stub' };
  new Function('require', 'module', 'exports', 'React', code)(mockRequire, compiled, compiled.exports, React);
  const render = () => { cursor = 0; return compiled.exports.default({ table, title: table, columns, fields: [] }); };
  const nodes = tree => !tree || typeof tree !== 'object' ? [] : Array.isArray(tree) ? tree.flatMap(nodes) : [tree, ...tree.children.flatMap(nodes)];
  return {
    calls, nodes, render,
    flush: () => { pending.splice(0).forEach(fn => fn()); },
    close: () => cleanups.forEach(fn => fn?.()),
    button: (tree, label) => nodes(tree).find(n => n.type === 'button' && n.props['aria-label'] === label),
    header: (tree, key) => nodes(tree).find(n => n.type === 'th' && n.props.key === key),
  };
}

test('all seven master pages use shared sortable headers; action and opt-out columns are not buttons', async t => {
  for (const [i, [table, keys]] of Object.entries(tables).entries()) {
    const page = read(`src/app/admin/master/${routes[i]}/page.js`);
    assert.match(page, /<MasterDataWorkspace/);
    for (const key of keys) assert.ok(page.includes(`key: "${key}"`), `${table}.${key}`);
    const h = harness(table); t.after(h.close);
    let tree = h.render();
    for (const key of keys) {
      const th = h.header(tree, key);
      assert.equal(th.props.scope, 'col');
      assert.equal(th.props['aria-sort'], 'none');
      const button = h.nodes(th).find(n => n.type === 'button');
      assert.equal(button.props.type, 'button');
      assert.match(button.props.className, /focus-visible:/);
      assert.ok(h.nodes(th).some(n => n.props['aria-hidden'] === 'true' && n.children.includes('↕')));
      button.props.onClick(); tree = h.render();
      assert.equal(h.header(tree, key).props['aria-sort'], 'ascending');
      h.flush(); await tick();
      assert.equal(h.calls.at(-1).args.p_sort_column, key);
      assert.equal(h.calls.at(-1).args.p_sort_direction, 'asc');
      h.calls.at(-1).resolve({ data: { rows: [], total: 0 } }); await tick();
    }
    const action = h.nodes(tree).find(n => n.type === 'th' && n.children.includes('Aksi'));
    assert.equal(action.props['aria-sort'], undefined);
    assert.equal(h.nodes(action).filter(n => n.type === 'button').length, 0);
  }
  const h = harness('settings', [{ key: 'row_number', label: '#', sortable: false }]); t.after(h.close);
  const th = h.header(h.render(), 'row_number');
  assert.equal(th.props['aria-sort'], undefined);
  assert.equal(h.nodes(th).filter(n => n.type === 'button').length, 0);
});

test('real workspace click toggles/reset page, keeps search/size, cancels old loads and ignores stale success/error', async t => {
  const h = harness(); t.after(h.close);
  let tree = h.render(); h.flush(); await tick();
  h.calls[0].resolve({ data: { rows: [], total: 80 } }); await tick();
  tree = h.render();
  h.nodes(tree).find(n => n.props.id === 'master-search').props.onChange({ target: { value: '  needle  ' } });
  h.render(); h.flush();
  await new Promise(resolve => setTimeout(resolve, 380));
  h.render(); h.flush(); await tick();
  assert.equal(h.calls.at(-1).args.p_search, 'needle');
  h.calls.at(-1).resolve({ data: { rows: [], total: 80 } }); await tick();
  tree = h.render(); h.button(tree, 'Halaman berikutnya').props.onClick();
  h.render(); h.flush(); await tick();
  const old = h.calls.at(-1);
  assert.equal(old.args.p_offset, 25);
  tree = h.render(); h.button(tree, 'Urutkan name menaik').props.onClick();
  tree = h.render(); h.flush(); await tick();
  assert.equal(old.signal.aborted, true);
  const ascending = h.calls.at(-1);
  assert.deepEqual(ascending.args, { p_table: 'settings', p_search: 'needle', p_limit: 25, p_offset: 0, p_sort_column: 'name', p_sort_direction: 'asc' });
  assert.equal(h.header(tree, 'name').props['aria-sort'], 'ascending');
  h.button(tree, 'Urutkan name menurun').props.onClick();
  tree = h.render(); h.flush(); await tick();
  assert.equal(ascending.signal.aborted, true);
  assert.equal(h.header(tree, 'name').props['aria-sort'], 'descending');
  assert.equal(h.header(tree, 'group').props['aria-sort'], 'none');
  const latest = h.calls.at(-1);
  assert.equal(latest.args.p_sort_direction, 'desc');
  latest.resolve({ data: { rows: [{ id: 'new', name: 'latest' }], total: 1 } }); await tick();
  old.resolve({ data: { rows: [{ id: 'old', name: 'stale' }], total: 80 } });
  ascending.reject(new Error('stale failure')); await tick();
  tree = h.render();
  assert.ok(h.nodes(tree).some(n => n.type === 'td' && n.children.includes('latest')));
  assert.ok(!h.nodes(tree).some(n => n.children.includes('stale') || n.props.role === 'alert'));
  const count = h.calls.length;
  h.render(); h.flush(); await tick(); h.render(); h.flush(); await tick();
  assert.equal(h.calls.length, count, 'no effect reload loop');
  h.button(tree, 'Urutkan group menaik').props.onClick();
  h.render(); h.flush(); await tick();
  assert.equal(h.calls.at(-1).args.p_sort_direction, 'asc');
});

let engine = process.env.ADMIN_MASTER_PGLITE_MODULE;
if (!engine) { try { engine = import.meta.resolve('@electric-sql/pglite'); } catch {} }
const cached = 'C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js';
if (!engine && existsSync(cached)) engine = cached;
if (engine && !engine.startsWith('file:')) engine = pathToFileURL(engine).href;

test('PGlite actual RPC: upgrade/reapply, global filtered sorting, types, ties, whitelist and ACL', { skip: !engine && 'Set ADMIN_MASTER_PGLITE_MODULE to local PGlite' }, async t => {
  const { PGlite } = await import(engine);
  const db = new PGlite(); t.after(() => db.close());
  await db.exec(`CREATE ROLE anon; CREATE ROLE authenticated; CREATE SCHEMA auth; CREATE SCHEMA private;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('test.uid',true),'')::uuid $$;
    CREATE FUNCTION private.is_super_admin() RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT coalesce(current_setting('test.admin',true),'false')='true' $$;
    GRANT USAGE ON SCHEMA public, auth TO authenticated, anon;
    CREATE TABLE auth.users(id uuid PRIMARY KEY, email text);
    CREATE TABLE profiles(id uuid PRIMARY KEY, full_name text, nickname text, education_level text, account_type text, account_status text, nisn text, wa_number text, school_id uuid, is_managed boolean, is_subscribed boolean, is_verified boolean, profile_completed boolean, created_at timestamptz);
    CREATE TABLE subjects(id uuid PRIMARY KEY, subject_code text, name text, education_level_id text, is_active boolean, created_at timestamptz);
    CREATE TABLE schools(id uuid PRIMARY KEY, name text, npsn text, school_type_id text, address text, city text, province text, status text, created_by uuid, created_at timestamptz);
    CREATE TABLE school_types(id text PRIMARY KEY, name text, education_level_id text);
    CREATE TABLE education_levels(id text PRIMARY KEY, name text, grade integer, created_at timestamptz);
    CREATE FUNCTION admin_master_list(p_table text,p_search text DEFAULT NULL,p_limit integer DEFAULT 200,p_offset integer DEFAULT 0) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
    CREATE VIEW master_dependency AS SELECT admin_master_list('settings');`);
  await db.exec(read('docs/database/migration-create-settings-table.sql'));
  await db.exec(read('docs/database/migration-create-subject-topics.sql'));
  await db.exec(read('docs/database/migration-admin-settings-topics-security.sql'));
  const migration = read('docs/database/migration-admin-master-data.sql');
  await assert.rejects(db.exec(migration), e => e.code === '2BP01');
  await db.exec('ROLLBACK; DROP VIEW master_dependency');
  await db.exec(migration); await db.exec(migration);
  const signatures = (await db.query("SELECT pronargs FROM pg_proc WHERE proname='admin_master_list'")).rows;
  assert.deepEqual(signatures, [{ pronargs: 6 }], 'exactly one public signature after upgrade/reapply');
  await db.exec(`INSERT INTO settings(id,"group",name,value,type,options,description)
    SELECT ('00000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid, 'SORT', 'Name '||lpad((71-i)::text,3,'0'), i::text, 'TEXT', '', CASE WHEN i%3=0 THEN 'other' ELSE 'needle' END FROM generate_series(1,70) i;
    INSERT INTO education_levels VALUES ('a','needle',10,'2025-01-01'),('b','needle',2,'2024-01-01'),('c','needle',2,NULL),('d','needle',NULL,'2026-01-01');
    INSERT INTO subjects VALUES ('00000000-0000-0000-0000-000000000001','Z','needle','sd',true,'2025-01-01'),('00000000-0000-0000-0000-000000000002','A','needle','sma',false,'2024-01-01'),('00000000-0000-0000-0000-000000000003','B','needle','smp',NULL,NULL);
    INSERT INTO profiles(id,full_name) VALUES ('00000000-0000-0000-0000-000000000001','needle'),('00000000-0000-0000-0000-000000000002','needle'),('00000000-0000-0000-0000-000000000003','needle');
    INSERT INTO auth.users VALUES ('00000000-0000-0000-0000-000000000001',' z@test '),('00000000-0000-0000-0000-000000000002','a@test');
    SELECT set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
    SELECT set_config('test.admin','true',false); SET ROLE authenticated;`);
  const list = async (table, search, limit, offset, col, dir = 'asc') => (await db.query('SELECT admin_master_list($1,$2,$3,$4,$5,$6) result', [table, search, limit, offset, col, dir])).rows[0].result;
  // Every displayed column on every entity is accepted even for empty tables.
  for (const [table, columns] of Object.entries(tables)) for (const column of columns) for (const direction of ['asc', 'desc']) await list(table, 'needle', 25, 0, column, direction);
  for (const direction of ['asc', 'desc']) {
    const expected = (await db.query(`SELECT id::text,name FROM (SELECT ('00000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid id,'Name '||lpad((71-i)::text,3,'0') name FROM generate_series(1,70) i WHERE i%3<>0) x ORDER BY name ${direction},id`)).rows;
    const pages = [];
    for (let offset = 0; offset < 47; offset += 7) {
      const result = await list('settings', 'needle', 7, offset, 'name', direction);
      assert.equal(result.total, 47); assert.equal(result.limit, 7); assert.equal(result.offset, offset);
      pages.push(...result.rows);
    }
    assert.deepEqual(pages.map(r => r.id), expected.map(r => r.id));
    assert.equal(new Set(pages.map(r => r.id)).size, 47);
    // Full ties remain PK ascending even when primary direction is descending.
    const ties = [];
    for (let offset = 0; offset < 47; offset += 9) ties.push(...(await list('settings', 'needle', 9, offset, 'description', direction)).rows);
    assert.deepEqual(ties.map(r => r.id), [...ties].sort((a,b) => a.id.localeCompare(b.id)).map(r => r.id));
  }
  assert.deepEqual((await list('education_levels', null, 25, 0, 'grade')).rows.map(r => r.id), ['b','c','a','d']);
  assert.deepEqual((await list('education_levels', null, 25, 0, 'grade', 'desc')).rows.map(r => r.id), ['a','b','c','d']);
  assert.deepEqual((await list('education_levels', null, 25, 0, 'created_at', 'desc')).rows.map(r => r.id), ['d','a','b','c']);
  assert.deepEqual((await list('subjects', null, 25, 0, 'is_active')).rows.map(r => r.is_active), [false,true,null]);
  assert.deepEqual((await list('subjects', null, 25, 0, 'is_active', 'desc')).rows.map(r => r.is_active), [true,false,null]);
  assert.deepEqual((await list('profiles', null, 25, 0, 'email')).rows.map(r => r.email), ['a@test','z@test',null]);
  assert.deepEqual((await list('profiles', null, 25, 0, 'email', 'desc')).rows.map(r => r.email), ['z@test','a@test',null]);
  for (const [table, col, dir] of [['settings','name; DROP TABLE settings','asc'],['settings','unknown','asc'],['settings','','asc'],['subjects','group','asc'],['settings','name','asc; SELECT 1'],['settings','name','sideways'],['settings',null,''],['subject_topics','learning_material','asc']]) {
    await assert.rejects(list(table, null, 25, 0, col, dir), e => e.code === '22023');
  }
  // Backward compatible calls resolve with 1, 2, 3 or 4 positional/named args.
  for (const args of ["'settings'", "'settings','needle'", "'settings','needle',25", "'settings','needle',25,0", "p_table=>'settings',p_limit=>25"]) {
    const result = (await db.query(`SELECT admin_master_list(${args}) result`)).rows[0].result;
    assert.ok(result.rows.length > 0);
  }
  assert.equal((await list('settings', 'no results', 25, 0, 'name')).total, 0);
  assert.deepEqual((await list('settings', null, 25, 500, 'name')).rows, []);
  const clamped = await list('settings', null, 999, -5, 'name');
  assert.equal(clamped.limit, 500); assert.equal(clamped.offset, 0);
  await db.exec("SELECT set_config('test.admin','false',false)");
  await assert.rejects(list('settings', null, 25, 0, 'name'), e => e.code === '42501');
  await db.exec("SELECT set_config('test.uid','',false)");
  await assert.rejects(list('settings', null, 25, 0, 'name'), e => e.code === '42501');
  await db.exec('RESET ROLE; SET ROLE anon');
  await assert.rejects(list('settings', null, 25, 0, 'name'), e => e.code === '42501');
});
