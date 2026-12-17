import { execConsolidatedSql, readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import { pathToFileURL } from "node:url";

const read = (path) => readFile(new URL(`../${path}`, import.meta.url), "utf8");
const migration = "docs/database/02-functions.sql";

test("lockdown: RLS aktif, policy own-row, revoke klien, fail closed, transaksional", async () => {
  const raw = await read(migration);
  // Abaikan baris komentar saat memeriksa pernyataan yang boleh/tidak boleh ada.
  const sql = raw.split(/\r?\n/).filter((line) => !line.trimStart().startsWith("--")).join("\n");
  assert.match(sql, /^BEGIN;$/m);
  assert.match(sql, /^COMMIT;$/m);
  assert.match(sql, /ALTER TABLE public\.student_competency ENABLE ROW LEVEL SECURITY;/);
  assert.match(sql, /CREATE POLICY student_competency_select_own[\s\S]*FOR SELECT\s+TO authenticated\s+USING \(user_id = auth\.uid\(\)\);/);
  assert.match(sql, /REVOKE ALL ON public\.student_competency FROM PUBLIC, anon, authenticated;/);
  // Owner (postgres) menulis lewat fungsi SECURITY DEFINER -> FORCE RLS justru merusak generator.
  assert.doesNotMatch(sql, /FORCE ROW LEVEL SECURITY/);
  // Fail closed: verifikasi RLS + tidak ada grant klien tersisa, sebelum COMMIT.
  assert.match(sql, /IF NOT COALESCE\(v_rls, false\) THEN\s+RAISE EXCEPTION 'RLS gagal aktif/);
  assert.match(sql, /RAISE EXCEPTION 'Masih ada grant klien pada public\.student_competency/);
  assert.ok(sql.indexOf("END $$;") < sql.indexOf("NOTIFY pgrst, 'reload schema';"));
  assert.ok(sql.indexOf("NOTIFY pgrst, 'reload schema';") < sql.lastIndexOf("COMMIT;"));
  // Tidak boleh ada DROP tabel/kolom atau perubahan objek lain.
  assert.doesNotMatch(sql, /^\s*DROP TABLE|^\s*ALTER COLUMN|^\s*DROP COLUMN/m);
  assert.deepEqual(
    (sql.match(/^\s*(ALTER|GRANT|REVOKE)\s.*$/gm) || []).map((line) => line.trim()),
    [
      "ALTER TABLE public.student_competency ENABLE ROW LEVEL SECURITY;",
      "REVOKE ALL ON public.student_competency FROM PUBLIC, anon, authenticated;",
    ],
  );
});

test("tidak ada lagi query langsung tabel student_competency dari klien", async () => {
  const sources = [
    "src/lib/student/deepening.mjs",
    "src/app/m/(app)/beranda/page.js",
    "src/app/m/(app)/aktivitas/page.js",
    "src/app/m/(app)/review/page.js",
    "src/app/student/results/page.js",
    "src/app/student/page.js",
    "src/app/school/page.js",
  ];
  for (const path of sources) {
    const code = await read(path);
    assert.doesNotMatch(code, /from\(\s*["']student_competency["']\s*\)/, `${path} masih membaca tabel langsung`);
  }
});

const cached = "C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js";
const modulePath = process.env.COMPETENCY_LOCKDOWN_PGLITE_MODULE || (existsSync(cached) ? cached : undefined);

test(
  "disposable PostgreSQL: setelah lockdown, klien ditolak tapi jalur RPC SECURITY DEFINER tetap berfungsi",
  { skip: !modulePath },
  async (t) => {
    const { PGlite } = await import(pathToFileURL(modulePath).href);
    const db = new PGlite();
    t.after(() => db.close());

    await db.exec(`
      CREATE ROLE anon; CREATE ROLE authenticated;
      CREATE SCHEMA auth;
      CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS
        $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
      CREATE TABLE public.student_competency(
        user_id uuid, subject text, theme text, topic text, competency_level text);
      -- Keadaan saat ini (04-rls-policies.sql sudah diterapkan):
      -- grant select + policy own-row.
      GRANT SELECT ON public.student_competency TO authenticated;
      ALTER TABLE public.student_competency ENABLE ROW LEVEL SECURITY;
      CREATE POLICY student_competency_select_own ON public.student_competency
        FOR SELECT TO authenticated USING (user_id = auth.uid());
      -- Jalur resmi: fungsi SECURITY DEFINER milik owner (postgres) membaca seluruh baris target.
      CREATE FUNCTION public.get_student_competency() RETURNS bigint
      LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
      DECLARE v_count bigint;
      BEGIN
        SELECT count(*) INTO v_count FROM public.student_competency WHERE user_id = auth.uid();
        RETURN v_count;
      END $$;
      GRANT EXECUTE ON FUNCTION public.get_student_competency() TO authenticated;
      INSERT INTO public.student_competency VALUES
        ('11111111-1111-1111-1111-111111111111', 'mat-sd', 'T1', 'P1', 'KURANG'),
        ('22222222-2222-2222-2222-222222222222', 'mat-sd', 'T1', 'P2', 'KURANG');
    `);

    const owner = "11111111-1111-1111-1111-111111111111";
    await db.query("SELECT set_config('request.jwt.claim.sub', $1, false)", [owner]);

    // Sebelum lockdown: SELECT langsung sebagai authenticated diizinkan (policy own-row).
    await db.exec("SET ROLE authenticated");
    const before = await db.query("SELECT count(*)::int AS n FROM public.student_competency");
    assert.equal(before.rows[0].n, 1, "sebelum lockdown hanya baris milik sendiri yang terlihat");
    await db.exec("RESET ROLE");

    // Terapkan lockdown dua kali (idempoten).
    const sql = await read(migration);
    await db.exec(sql);
    await db.exec(sql);

    // Sesudah: query langsung diblokir untuk authenticated dan anon.
    await db.exec("SET ROLE authenticated");
    await assert.rejects(
      () => db.query("SELECT count(*) FROM public.student_competency"),
      /permission denied/i,
      "authenticated tidak boleh lagi membaca tabel langsung",
    );
    // Jalur RPC (SECURITY DEFINER) tetap berfungsi penuh untuk pemilik baris.
    const viaRpc = await db.query("SELECT public.get_student_competency() AS n");
    assert.equal(viaRpc.rows[0].n, 1, "RPC definer tetap mengembalikan baris milik sendiri");
    await db.exec("RESET ROLE");
    await db.exec("SET ROLE anon");
    await assert.rejects(
      () => db.query("SELECT count(*) FROM public.student_competency"),
      /permission denied/i,
      "anon tidak boleh membaca tabel",
    );
    await db.exec("RESET ROLE");

    // State akhir: RLS aktif, tidak ada grant tersisa untuk peran klien.
    const rls = await db.query(
      "SELECT relrowsecurity AS on FROM pg_class WHERE oid = 'public.student_competency'::regclass",
    );
    assert.equal(rls.rows[0].on, true);
    const grants = await db.query(
      `SELECT grantee FROM information_schema.role_table_grants
       WHERE table_name = 'student_competency' AND grantee IN ('anon', 'authenticated', 'PUBLIC')`,
    );
    assert.equal(grants.rows.length, 0, "grant klien harus sudah dicabut");
  },
);
