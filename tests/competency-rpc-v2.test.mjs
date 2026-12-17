import { readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const sql = readConsolidatedSql();

function body(name) {
  const start = sql.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`);
  assert.ok(start >= 0, `fungsi tidak ditemukan: ${name}`);
  return sql.slice(start, sql.indexOf("$function$;", start) + 11);
}

test("get_student_competency: fungsi baru, default NULL, mengembalikan jsonb", () => {
  const fn = body("get_student_competency");
  assert.match(fn, /p_user_id uuid DEFAULT NULL/);
  assert.match(fn, /p_subject text DEFAULT NULL/);
  assert.match(fn, /RETURNS jsonb/);
  assert.match(fn, /SECURITY DEFINER/);
  assert.match(fn, /SET search_path = pg_catalog/);
  // p_user_id NULL = user login; target wajib siswa.
  assert.match(fn, /v_target := COALESCE\(p_user_id, v_actor\)/);
  assert.match(fn, /v_target_type IS DISTINCT FROM 'student'/);
});

test("get_student_competency: otorisasi siswa/admin/sekolah asal dan bangkitkan saat kosong", () => {
  const fn = body("get_student_competency");
  // Operator sekolah = account_type 'school' dengan school_id sekolah yang dimaksud; dibandingkan school_id.
  assert.match(fn, /v_actor_type = 'school'[\s\S]*v_actor_school = v_target_school/);
  assert.match(fn, /v_actor_type = 'admin'/);
  assert.match(fn, /RAISE EXCEPTION 'Tidak berwenang melihat kompetensi siswa ini\.' USING ERRCODE = '42501'/);
  // Kompetensi kosong dibangkitkan lewat helper privat, per mapel target dan jenjang siswa.
  assert.match(fn, /PERFORM private\.generate_student_competency\(v_target, v_subject\.subject_code\)/);
  assert.match(fn, /IF NOT EXISTS \([\s\S]*?FROM public\.student_competency sc/);
  assert.match(fn, /v_target_level NOT IN \('sd', 'smp', 'sma'\)[\s\S]*RETURN '\[\]'::jsonb/);
  // Hasil akhir berupa daftar kompetensi dengan label mapel.
  assert.match(fn, /'subject_label', coalesce\(s\.name, sc\.subject\)/);
  assert.match(fn, /RETURN v_rows/);
});

test("get_student_results_v2: filter mapel dan tiga bucket attempts p_limit terbaru per mapel", () => {
  const fn = body("get_student_results_v2");
  assert.match(fn, /RETURNS jsonb/);
  assert.match(fn, /p_user_id uuid DEFAULT NULL/);
  assert.match(fn, /p_subject text DEFAULT NULL/);
  assert.match(fn, /p_limit integer DEFAULT 5/);
  // Batas dijepit agar pemanggil tidak bisa meminta riwayat tanpa batas.
  assert.match(fn, /v_limit integer := LEAST\(GREATEST\(COALESCE\(p_limit, 5\), 1\), 500\)/);
  // Bucket dipisah dan dibatasi p_limit terbaru PER mapel, hanya SUBMITTED.
  assert.match(fn, /e\.attempt_status = 'SUBMITTED'/);
  assert.match(fn, /WHEN s\.attempt_type = 'TRYOUT' THEN 'tryouts'/);
  assert.match(fn, /WHEN s\.attempt_type = 'GAMIFICATION' THEN 'gamifications'/);
  assert.match(fn, /ELSE 'exercises' END/);
  assert.match(fn, /PARTITION BY lower\(btrim\(coalesce\(s\.subject_name, ''\)\)\)/);
  assert.match(fn, /WHERE r\.bucket_rank <= v_limit/);
  assert.match(fn, /row_number\(\) OVER \(/);
  // Bentuk return memakai kunci terpisah, bukan attempts datar.
  assert.match(fn, /'tryouts', v_tryouts/);
  assert.match(fn, /'exercises', v_exercises/);
  assert.match(fn, /'gamifications', v_gamifications/);
  assert.doesNotMatch(fn, /'attempts',/);
  // Filter mapel: kode mapel dikenali lewat relasi subjects (nama atau kode attempt cocok).
  assert.match(fn, /lower\(btrim\(coalesce\(e\.subject_name, ''\)\)\) = lower\(btrim\(f\.name\)\)/);
  // Bangkitkan kompetensi kosong hanya untuk mapel target.
  assert.match(fn, /PERFORM private\.generate_student_competency\(v_target, v_subject\.subject_code\)/);
});

test("m/review memakai get_student_results_v2 dengan p_limit dan menggabungkan bucket", () => {
  const review = read("src/app/m/(app)/review/page.js");
  assert.match(review, /supabase\.rpc\("get_student_results_v2", \{\s*p_subject: subject \|\| null,\s*p_limit: 5,\s*\}\)/);
  // v2 tidak mengirim attempts datar -> payload harus digabung dari tiga bucket.
  assert.match(review, /attempts: mergeResultAttempts\(data\)/);
  assert.doesNotMatch(review, /supabase\.rpc\("get_student_results"/);
});

test("migrasi transaksional, fail closed pada grant, tanpa mengubah objek lain", () => {
  assert.match(sql, /^BEGIN;$/m);
  assert.match(sql, /^COMMIT;$/m);
  assert.match(sql, /NOTIFY pgrst, 'reload schema';/);
  for (const name of ["get_student_competency(uuid, text)", "get_student_results_v2(uuid, text, integer)"]) {
    assert.match(sql, new RegExp(`REVOKE ALL ON FUNCTION public\\.${name.replace(/[()]/g, "\\$&")} FROM PUBLIC, anon;`));
    assert.match(sql, new RegExp(`GRANT EXECUTE ON FUNCTION public\\.${name.replace(/[()]/g, "\\$&")} TO authenticated;`));
  }
  // Satu-satunya DROP: overload draft 2-argumen milik fungsi baru ini (hindari panggilan ambigu).
  const drops = (sql.match(/^[ \t]*DROP\s.*$/gm) || []).map((line) => line.trim());
  assert.deepEqual(drops, ["DROP FUNCTION IF EXISTS public.get_student_results_v2(uuid, text);"]);
  assert.doesNotMatch(sql, /^\s*ALTER\s/m);
  assert.doesNotMatch(sql, /CREATE OR REPLACE FUNCTION (?!public\.(get_student_competency|get_student_results_v2))/);
  assert.equal((sql.match(/CREATE OR REPLACE FUNCTION/g) || []).length, 2);
  // generate_student_competency publik yang lama tidak boleh disentuh.
  assert.doesNotMatch(sql, /CREATE OR REPLACE FUNCTION public\.generate_student_competency/);
  assert.doesNotMatch(sql, /REVOKE[^;]*\bgenerate_student_competency\(uuid, text\)[^;]*FROM[^\n]*PUBLIC/i);
});
