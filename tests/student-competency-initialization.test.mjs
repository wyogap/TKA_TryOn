import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const read = path => readFile(new URL(`../${path}`, import.meta.url), "utf8");
const sql = await read("docs/database/migration-initialize-student-competency.sql");
const initializer = sql.slice(sql.indexOf("CREATE OR REPLACE FUNCTION private.initialize_student_competency"));

test("jenjang NULL/kosong/spasi dilewati sebelum pemilihan mapel dan generator", () => {
  assert.match(initializer, /v_level text := NULLIF\(lower\(btrim\(NEW\.education_level\)\), ''\)/);
  assert.match(initializer, /IF v_level IS NULL THEN\s+RETURN NEW;\s+END IF;\s+FOR v_subject IN/);
  assert.ok(initializer.indexOf("IF v_level IS NULL") < initializer.indexOf("PERFORM private.generate_student_competency"));
});

test("mapel dipilih melalui relasi kode tepat dan metadata jenjang ternormalisasi", () => {
  assert.match(initializer, /JOIN public\.subjects s ON s\.subject_code = t\.subject_code/);
  assert.match(initializer, /AND lower\(btrim\(s\.education_level_id\)\) = v_level/);
  assert.match(initializer, /SELECT DISTINCT btrim\(t\.subject_code\)[\s\S]*ORDER BY 1/);
  const selection = initializer.slice(initializer.indexOf("FOR v_subject IN"), initializer.indexOf("  LOOP"));
  assert.doesNotMatch(selection, /ILIKE|\bLIKE\b|substring|strpos|\bright\s*\(|\bleft\s*\(|\bOR\b/i);
  assert.equal((initializer.match(/CREATE TRIGGER/g) || []).length, 1);
  assert.doesNotMatch(initializer, /\bUPDATE\b|\bis_active\b/);
});

test("kedua jalur membuat profil di database, bukan memanggil generator dari browser", async () => {
  for (const path of ["src/app/register/page.js", "src/components/register-modal.js"]) {
    const ui = await read(path);
    assert.match(ui, /supabase\.auth\.signUp\(/);
    assert.doesNotMatch(ui, /generate_student_competency/);
  }
  const school = await read("src/app/school/page.js");
  assert.match(school, /supabase\.rpc\("create_school_student"/);
  const rpc = await read("docs/database/migration-school-student-management.sql");
  assert.match(rpc, /INSERT INTO auth\.users[\s\S]*INSERT INTO public\.profiles/);
  assert.match(rpc, /ON CONFLICT \(id\) DO UPDATE/);
  assert.match(await read("docs/database/migration-stage-5-addendum-foundation.sql"), /FUNCTION private\.handle_new_user\(\)[\s\S]*INSERT INTO public\.profiles/);
});

test("trigger hanya saat insert siswa dan memanggil generator privat per kode subject unik", () => {
  assert.match(sql, /AFTER INSERT ON public\.profiles\s+FOR EACH ROW EXECUTE FUNCTION private\.initialize_student_competency\(\)/);
  assert.match(sql, /NEW\.account_type[\s\S]*IS DISTINCT FROM 'STUDENT' THEN\s+RETURN NEW/);
  assert.match(sql, /SELECT DISTINCT btrim\(t\.subject_code\)/);
  assert.match(sql, /NULLIF\(btrim\(t\.subject_code\), ''\) IS NOT NULL/);
  assert.match(sql, /PERFORM private\.generate_student_competency\(NEW\.id, v_subject\)/);
  assert.doesNotMatch(sql, /AFTER UPDATE|set_config|pg_trigger_depth|EXCEPTION WHEN/);
});

test("RPC tetap self/admin; helper tidak diberikan kepada klien", () => {
  const wrapper = sql.slice(sql.indexOf("CREATE OR REPLACE FUNCTION public.generate_student_competency"), sql.indexOf("CREATE OR REPLACE FUNCTION private.initialize_student_competency"));
  assert.match(wrapper, /v_user_id IS NULL OR v_actor IS NULL/);
  assert.match(wrapper, /v_user_id IS DISTINCT FROM v_actor\s+AND NOT COALESCE\(private\.is_super_admin\(\), false\)/);
  assert.match(wrapper, /PERFORM private\.generate_student_competency\(v_user_id, p_subject\)/);
  for (const signature of ["generate_student_competency(uuid, text)", "initialize_student_competency()"]) {
    assert.ok(sql.includes(`REVOKE ALL ON FUNCTION private.${signature} FROM PUBLIC, anon, authenticated, service_role;`));
    assert.ok(sql.includes(`ALTER FUNCTION private.${signature} OWNER TO postgres;`));
  }
  assert.doesNotMatch(sql, /GRANT EXECUTE ON FUNCTION private\./);
  assert.match(sql, /SECURITY DEFINER SET search_path = pg_catalog/);
});

test("inti generator identik dengan implementasi lama, transaksi dan advisory lock dipertahankan", async () => {
  const old = await read("docs/database/migration-create-competency-tables.sql");
  const body = input => {
    const text = input.replace(/\r\n/g, "\n");
    return text.slice(text.indexOf("  PERFORM pg_advisory_xact_lock("), text.indexOf("\nEND;\n$$;", text.indexOf("  PERFORM pg_advisory_xact_lock(")));
  };
  assert.equal(body(sql), body(old));
  assert.equal((sql.match(/CREATE OR REPLACE FUNCTION/g) || []).length, 3);
  assert.doesNotMatch(sql, /public\.generate_school_competency/);
  assert.match(sql, /^BEGIN;/m);
  assert.match(sql, /^COMMIT;/m);
  assert.match(sql, /DROP TRIGGER IF EXISTS initialize_student_competency/);
  assert.doesNotMatch(sql, /UPDATE public\.profiles|INSERT INTO public\.profiles/);
});
