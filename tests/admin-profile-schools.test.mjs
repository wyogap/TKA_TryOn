import { execConsolidatedSql, readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { loadMasterReference, schoolsForLevel, schoolLabel, schoolSearchText } from "../src/lib/admin/profile-schools.mjs";
import { buildMasterPayload } from "../src/lib/admin/master-fields.mjs";
const read = (path) => readFile(new URL(`../${path}`, import.meta.url), "utf8");
let engine = process.env.ADMIN_MASTER_PGLITE_MODULE;
if (!engine) { try { engine = import.meta.resolve("@electric-sql/pglite"); } catch {} }
const cached = "C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js";
if (!engine && existsSync(cached)) engine = cached;
if (engine && !engine.startsWith("file:")) engine = pathToFileURL(engine).href;

test("PGlite actual trigger: valid, mismatch, null, partial update and legacy preservation", { skip: !engine }, async (t) => {
  const { PGlite } = await import(engine);
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`CREATE ROLE anon; CREATE ROLE authenticated; CREATE SCHEMA private;
    CREATE FUNCTION private.is_super_admin() RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
    CREATE TABLE public.school_types(id text PRIMARY KEY, education_level_id text);
    CREATE TABLE public.schools(id uuid PRIMARY KEY, school_type_id text);
    CREATE TABLE public.profiles(id integer PRIMARY KEY, education_level text, school_id uuid, full_name text);
    INSERT INTO school_types VALUES ('SD01', ' SD '), ('SMP01', 'smp');
    INSERT INTO schools VALUES ('00000000-0000-0000-0000-000000000001', 'SD01');
    INSERT INTO profiles VALUES (9, 'smp', '00000000-0000-0000-0000-000000000001', 'legacy');`);
  const sql = readConsolidatedSql();
  await db.exec(sql); await db.exec(sql);
  await db.exec(`INSERT INTO profiles VALUES (1, 'sd', '00000000-0000-0000-0000-000000000001', 'valid');
    INSERT INTO profiles VALUES (2, NULL, NULL, 'unlinked');
    UPDATE profiles SET school_id = school_id, full_name = 'preserved' WHERE id = 9;`);
  await assert.rejects(db.exec("UPDATE profiles SET education_level = 'smp' WHERE id = 1"), (err) => err.code === "22023");
  await assert.rejects(db.exec("INSERT INTO profiles VALUES (3, NULL, '00000000-0000-0000-0000-000000000001', 'invalid')"), (err) => err.code === "22023");
  await assert.rejects(db.exec("INSERT INTO profiles VALUES (4, 'sd', '00000000-0000-0000-0000-000000000099', 'missing')"), (err) => err.code === "22023");
  await db.exec("UPDATE profiles SET education_level = 'smp', school_id = NULL WHERE id = 1");
  assert.equal((await db.query("SELECT school_id FROM profiles WHERE id = 1")).rows[0].school_id, null);
});

const schools = [
  { id: "uuid-a", name: "Sekolah Sama", school_type_id: "SD01", npsn: "12345678", city: "Solo" },
  { id: "uuid-b", name: "Sekolah Sama", school_type_id: "SMP01", city: "Bandung" },
];
const types = [{ id: "SD01", education_level_id: " SD " }, { id: "SMP01", education_level_id: "smp" }];

test("school selection joins type to normalized level, not school name/prefix", () => {
  assert.deepEqual(schoolsForLevel(schools, types, "sd"), [schools[0]]);
  assert.deepEqual(schoolsForLevel(schools, types, "SMP"), [schools[1]]);
  assert.deepEqual(schoolsForLevel(schools, types, ""), []);
  assert.deepEqual(schoolsForLevel(schools, [], "sd"), []);
  assert.equal(schoolLabel({ ...schools[0], province: "Jawa Tengah" }), "12345678 - Sekolah Sama - uuid-a");
  assert.equal(schoolLabel(schools[1]), " - Sekolah Sama - uuid-b");
  assert.notEqual(schoolLabel(schools[0]), schoolLabel(schools[1]));
});

test("search retains name, NPSN, location and UUID independently of option labels", () => {
  const text = schoolSearchText({ ...schools[0], province: "Jawa Tengah" });
  assert.equal(text, "Sekolah Sama · NPSN 12345678 · Solo · Jawa Tengah · uuid-a");
  for (const query of ["sekolah sama", "12345678", "solo", "jawa tengah", "uuid-a"]) {
    assert.ok(text.toLocaleLowerCase("id").includes(query));
  }
});

test("payload persists UUID or optional null, never label", () => {
  const fields = [{ name: "school_id", type: "school" }];
  assert.deepEqual(buildMasterPayload(fields, { school_id: "uuid-a" }, true), { school_id: "uuid-a" });
  assert.deepEqual(buildMasterPayload(fields, { school_id: "" }, true), { school_id: null });
});

function clientFor(pages, calls) {
  return { rpc(name, params) {
    calls.push({ name, ...params });
    return { abortSignal: async () => pages.shift() };
  } };
}
test("reference consumes all server-capped pages, even beyond 500 rows", async () => {
  const pages = [0, 1, 2].map((page) => ({ data: { total: 603, rows: Array.from({ length: 201 }, (_, index) => ({ id: page * 201 + index })) } }));
  const calls = [];
  const result = await loadMasterReference(clientFor(pages, calls), "schools", new AbortController().signal);
  assert.equal(result.length, 603);
  assert.deepEqual(calls.map((call) => call.p_offset), [0, 201, 402]);
  assert.ok(calls.every((call) => call.name === "admin_master_list" && call.p_sort_column === "id"));
});

test("reference fails closed for errors, truncation, duplicate paging and abort", async () => {
  for (const pages of [
    [{ error: new Error("denied") }],
    [{ data: { total: 1, rows: [] } }],
    [{ data: { total: 2, rows: [{ id: 1 }, { id: 1 }] } }],
    [{ data: {} }],
  ]) await assert.rejects(loadMasterReference(clientFor(pages, []), "schools", new AbortController().signal));
  const controller = new AbortController();
  controller.abort();
  const calls = [];
  await assert.rejects(loadMasterReference(clientFor([], calls), "schools", controller.signal));
  assert.equal(calls.length, 0);
});

test("UI wiring preserves existing value, guards races and exposes native keyboard controls", async () => {
  const source = await read("src/components/admin/profile-school-select.js");
  assert.match(source, /school\.id === value/);
  assert.match(source, /schoolSearchText\(school\)\.toLocaleLowerCase\("id"\)\.includes\(query\)/);
  assert.match(source, /value=\{school\.id\}>\{schoolLabel\(school\)\}/);
  assert.match(source, /if \(reference && !valid\)/);
  assert.match(source, /onChange\(""\)/);
  assert.match(source, /active = false; controller\.abort\(\)/);
  assert.match(source, /if \(active\) setReference/);
  assert.match(source, /<select id="master-school_id"/);
  assert.match(source, /htmlFor="master-school-search"/);
  assert.match(source, /role="status"/);
  assert.match(source, /role="alert"/);
  assert.match(source, /Coba lagi/);
  const workspace = await read("src/components/admin/master-data-workspace.js");
  assert.match(workspace, /table === "profiles" && !schoolReady/);
  assert.match(workspace, /onReady=\{setSchoolReady\}/);
  const page = await read("src/app/admin/master/users/page.js");
  assert.match(page, /name: "school_id", label: "Sekolah", type: "school"/);
});

test("SQL guard protects effective row for partial RPC saves without new roles/RLS", async () => {
  const sql = readConsolidatedSql();
  assert.match(sql, /private\.is_super_admin\(\)/);
  assert.match(sql, /NEW\.school_id IS NULL THEN RETURN NEW/);
  assert.match(sql, /NEW\.school_id IS NOT DISTINCT FROM OLD\.school_id/);
  assert.match(sql, /JOIN public\.school_types st ON st\.id = s\.school_type_id/);
  assert.match(sql, /lower\(btrim\(st\.education_level_id\)\) = lower\(btrim\(NEW\.education_level\)\)/);
  assert.match(sql, /BEFORE INSERT OR UPDATE OF school_id, education_level/);
  assert.match(sql, /SET search_path = pg_catalog/);
  assert.match(sql, /REVOKE ALL ON FUNCTION/);
  assert.doesNotMatch(sql, /CREATE POLICY|DISABLE ROW LEVEL|service_role|GRANT /i);
});
