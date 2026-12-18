import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import { pathToFileURL } from "node:url";

const cached = "C:/Users/Yoga 7/AppData/Local/npm-cache/_npx/5451a941ffe99421/node_modules/@electric-sql/pglite/dist/index.js";
const modulePath = process.env.COMPETENCY_V2_PGLITE_MODULE || (existsSync(cached) ? cached : undefined);
const normalizeName = (value) => String(value || "").trim().toLowerCase();

test(
  "disposable PostgreSQL: get_student_competency & get_student_results_v2 berjalan dan membucket attempts",
  { skip: !modulePath },
  async (t) => {
    const { PGlite } = await import(pathToFileURL(modulePath).href);
    const db = new PGlite();
    t.after(() => db.close());

    await db.exec(`
      CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
      CREATE SCHEMA auth; CREATE SCHEMA private;
      CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS
        $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
      CREATE TABLE public.profiles(
        id uuid PRIMARY KEY, account_type text, school_id uuid,
        education_level text, full_name text, nisn text);
      CREATE TABLE public.education_levels(id text PRIMARY KEY, grade integer);
      CREATE TABLE public.subjects(
        subject_code text PRIMARY KEY, name text, education_level_id text, is_active boolean DEFAULT true);
      CREATE TABLE public.student_competency(
        user_id uuid, subject text, theme text, topic text,
        no_of_questions integer, correct_anwers integer, score numeric, competency_level text);
      CREATE TABLE public.exam_attempts(
        id uuid PRIMARY KEY, user_id uuid, attempt_type text, attempt_status text,
        gamification_app text, subject_name text, grade integer, score numeric,
        total_questions integer, correct_answers integer,
        started_at timestamptz, submitted_at timestamptz);
      -- Generator privat stub no-op dipakai draft v2; migration rename menggantinya dengan body
      -- kanonik yang benar-benar dieksekusi (loop ipa-sd tanpa baris kompetensi), jadi tabel
      -- pendukung generator + helper koreksi jawaban ikut dibuat.
      CREATE TABLE public.subject_topics(subject_code text, theme text, topic text);
      CREATE TABLE public.questions(id uuid PRIMARY KEY, subject_code text, theme text, topic text, question_type text);
      CREATE TABLE public.question_versions(id uuid PRIMARY KEY);
      CREATE TABLE public.exam_attempt_questions(attempt_id uuid, question_id uuid, question_version_id uuid);
      CREATE TABLE public.exam_attempt_answers(attempt_id uuid, question_id uuid, answer_payload jsonb, answered_at timestamptz);
      CREATE FUNCTION private.exam_answer_is_correct(uuid, text, jsonb) RETURNS boolean LANGUAGE sql AS
        $$ SELECT false $$;
      CREATE FUNCTION private.is_super_admin() RETURNS boolean LANGUAGE sql AS
        $$ SELECT false $$;
      CREATE FUNCTION public.get_competency_level(numeric) RETURNS text LANGUAGE sql STABLE AS
        $$ SELECT CASE WHEN $1 >= 80 THEN 'KUAT' WHEN $1 >= 60 THEN 'CUKUP' WHEN $1 >= 0 THEN 'KURANG' ELSE 'NA' END $$;
      CREATE FUNCTION private.generate_student_competency(uuid, text) RETURNS void LANGUAGE plpgsql AS
        $$ BEGIN RETURN; END $$;
      INSERT INTO public.education_levels VALUES ('sd', 6);
    `);

    // Terapkan migration (meniru penerapan manual di Supabase SQL Editor).
    const migration = await readFile(
      new URL("../docs/database/migration-competency-rpc-and-results-v2.sql", import.meta.url),
      "utf8",
    );
    await db.exec(migration);
    // Fixture memakai kolom lama "correct_anwers" (state database live sebelum rename); body plpgsql
    // baru divalidasi saat dipanggil, jadi migration rename diterapkan dulu sebelum fungsi dieksekusi.
    const renameMigration = await readFile(
      new URL("../docs/database/migration-rename-correct-anwers.sql", import.meta.url),
      "utf8",
    );

    const student = (await db.query("SELECT gen_random_uuid() AS id")).rows[0].id;
    const other = (await db.query("SELECT gen_random_uuid() AS id")).rows[0].id;
    await db.query(
      `INSERT INTO public.profiles(id, account_type, education_level, full_name)
       VALUES ($1, 'student', 'sd', 'Siswa Uji'), ($2, 'student', 'sd', 'Siswa Lain')`,
      [student, other],
    );
    await db.query(
      `INSERT INTO public.subjects(subject_code, name, education_level_id, is_active)
       VALUES ('mat-sd', 'Matematika', 'sd', true),
              ('bindo-sd', 'Bahasa Indonesia', 'sd', true),
              ('ipa-sd', 'IPA', 'sd', true),
              ('mat-smp', 'Matematika SMP', 'smp', true)`,
    );
    // Kompetensi diisi acak agar urutan hasil (subject_label, theme, topic) teruji.
    await db.query(
      `INSERT INTO public.student_competency(user_id, subject, theme, topic, no_of_questions, correct_anwers, score, competency_level)
       VALUES
         ($1, 'bindo-sd', 'Tema B', 'Topik 2', 10, 5, 50, 'KURANG'),
         ($1, 'mat-sd',  'Tema A', 'Topik 2', 10, 9, 90, 'KUAT'),
         ($1, 'mat-sd',  'Tema A', 'Topik 1', 10, 4, 40, 'KURANG'),
         ($1, 'bindo-sd','Tema B', 'Topik 1', 10, 8, 80, 'CUKUP')`,
      [student],
    );
    const base = Date.parse("2026-01-01T00:00:00Z");
    const rows = [];
    for (let i = 0; i < 7; i += 1) {
      rows.push([`tryout-${i}`, "TRYOUT", null, "Matematika", i]);
    }
    for (let i = 0; i < 6; i += 1) {
      rows.push([`exercise-${i}`, "EXERCISE", null, "Matematika", i]);
    }
    for (let i = 0; i < 6; i += 1) {
      rows.push([`game-${i}`, "GAMIFICATION", "BOSSFIGHT", "Matematika", i]);
    }
    for (const [tag, type, app, subject, i] of rows) {
      await db.query(
        `INSERT INTO public.exam_attempts(id, user_id, attempt_type, attempt_status, gamification_app, subject_name, grade, score, total_questions, correct_answers, started_at, submitted_at)
         VALUES (gen_random_uuid(), $1, $2, 'SUBMITTED', $3, $4, 6, 70, 10, 7,
                 to_timestamp($5::double precision + $6::double precision),
                 to_timestamp($5::double precision + $6::double precision))`,
        [student, type, app, subject, base / 1000, i],
      );
    }
    // Mapel kedua: 4 tryout tambahan -> membuktikan batas p_limit berlaku PER mapel.
    for (let i = 0; i < 4; i += 1) {
      await db.query(
        `INSERT INTO public.exam_attempts(id, user_id, attempt_type, attempt_status, gamification_app, subject_name, grade, score, total_questions, correct_answers, started_at, submitted_at)
         VALUES (gen_random_uuid(), $1, 'TRYOUT', 'SUBMITTED', NULL, 'Bahasa Indonesia', 6, 60, 10, 6,
                 to_timestamp($2::double precision + $3::double precision),
                 to_timestamp($2::double precision + $3::double precision))`,
        [student, base / 1000, 100 + i],
      );
    }
    // Attempt IN_PROGRESS + milik siswa lain + mapel berbeda: tidak boleh masuk bucket.
    await db.query(
      `INSERT INTO public.exam_attempts(id, user_id, attempt_type, attempt_status, gamification_app, subject_name, grade, score, total_questions, correct_answers, started_at, submitted_at)
       VALUES (gen_random_uuid(), $1, 'TRYOUT', 'IN_PROGRESS', NULL, 'Matematika', 6, 10, 10, 1, to_timestamp($2::double precision), NULL),
              (gen_random_uuid(), $3, 'TRYOUT', 'SUBMITTED', NULL, 'Matematika', 6, 10, 10, 1, to_timestamp($2::double precision), to_timestamp($2::double precision))`,
      [student, base / 1000, other],
    );

    const asStudent = async (uid) => {
      await db.query("SELECT set_config('request.jwt.claim.sub', $1, false)", [uid]);
    };

    await asStudent(student);

    // 0) Terapkan migration rename (kolom + lima fungsi) lalu jalankan lagi untuk idempotensi.
    await db.exec(renameMigration);
    await db.exec(renameMigration);
    const columns = await db.query(
      `SELECT column_name FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'student_competency'
         AND column_name IN ('correct_anwers', 'correct_answers')`,
    );
    assert.deepEqual(
      columns.rows.map((row) => row.column_name).sort(),
      ["correct_answers"],
      "hanya kolom correct_answers yang tersisa setelah rename",
    );
    const staleFns = await db.query(
      `SELECT p.proname FROM pg_catalog.pg_proc p
       JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname IN ('public', 'private') AND p.prosrc LIKE '%correct_anwers%'`,
    );
    assert.deepEqual(staleFns.rows, [], "tidak boleh ada fungsi yang masih merujuk kolom lama");

    // 1) get_student_competency(NULL, NULL): dulu gagal dengan "column c.theme does not exist".
    const all = await db.query("SELECT public.get_student_competency(NULL, NULL) AS rows");
    const competency = all.rows[0].rows;
    assert.ok(Array.isArray(competency), "hasil harus berupa array jsonb");
    assert.equal(competency.length, 4, "semua baris kompetensi siswa target kembali");
    for (const row of competency) {
      for (const key of ["subject", "subject_label", "theme", "topic", "no_of_questions", "correct_answers", "score", "competency_level"]) {
        assert.ok(Object.hasOwn(row, key), `baris kompetensi harus punya kunci ${key}`);
      }
    }
    // Urutan: label mapel, lalu theme, lalu topic.
    assert.deepEqual(
      competency.map((row) => [row.subject_label, row.theme, row.topic]),
      [
        ["Bahasa Indonesia", "Tema B", "Topik 1"],
        ["Bahasa Indonesia", "Tema B", "Topik 2"],
        ["Matematika", "Tema A", "Topik 1"],
        ["Matematika", "Tema A", "Topik 2"],
      ],
    );

    // 2) Filter mapel via kode maupun nama.
    const byCode = await db.query("SELECT public.get_student_competency(NULL, 'mat-sd') AS rows");
    assert.equal(byCode.rows[0].rows.length, 2);
    assert.ok(byCode.rows[0].rows.every((row) => row.subject === "mat-sd"));
    const byName = await db.query("SELECT public.get_student_competency(NULL, 'Bahasa Indonesia') AS rows");
    assert.equal(byName.rows[0].rows.length, 2);
    assert.ok(byName.rows[0].rows.every((row) => row.subject === "bindo-sd"));

    // 3) get_student_results_v2(NULL, NULL): bucket terpisah, p_limit per mapel, hanya SUBMITTED sendiri.
    const v2 = (await db.query("SELECT public.get_student_results_v2(NULL, NULL) AS out")).rows[0].out;
    for (const key of ["viewer", "students", "subjects", "tryouts", "exercises", "gamifications", "competency"]) {
      assert.ok(Object.hasOwn(v2, key), `payload v2 harus punya kunci ${key}`);
    }
    assert.ok(!Object.hasOwn(v2, "attempts"), "v2 tidak lagi mengembalikan attempts datar");
    // 5 tryout Matematika + 4 tryout Bahasa Indonesia: batas per mapel, bukan global.
    assert.equal(v2.tryouts.length, 9, "p_limit berlaku per mata pelajaran");
    const tryoutMat = v2.tryouts.filter((a) => normalizeName(a.subject_name) === "matematika");
    const tryoutBindo = v2.tryouts.filter((a) => normalizeName(a.subject_name) === "bahasa indonesia");
    assert.equal(tryoutMat.length, 5, "tryout Matematika dipotong ke 5 terbaru");
    assert.equal(tryoutBindo.length, 4, "tryout Bahasa Indonesia belum mencapai batas");
    assert.equal(v2.exercises.length, 5, "exercises dipotong ke 5 terbaru");
    assert.equal(v2.gamifications.length, 5, "gamifications dipotong ke 5 terbaru");
    // p_limit kecil memotong tiap mapel; p_limit besar mengembalikan lebih banyak.
    const v2Two = (await db.query("SELECT public.get_student_results_v2(NULL, NULL, 2) AS out")).rows[0].out;
    assert.equal(v2Two.tryouts.length, 4, "p_limit=2 -> 2 per mapel x 2 mapel");
    const v2Big = (await db.query("SELECT public.get_student_results_v2(NULL, NULL, 200) AS out")).rows[0].out;
    assert.equal(v2Big.tryouts.length, 11, "p_limit=200 -> seluruh tryout tersimpan");
    assert.equal(v2Big.exercises.length, 6);
    assert.equal(v2Big.gamifications.length, 6);
    assert.ok(v2.tryouts.every((a) => a.attempt_type === "TRYOUT"));
    assert.ok(v2.gamifications.every((a) => a.attempt_type === "GAMIFICATION"));
    assert.ok(v2.exercises.every((a) => a.attempt_type === "EXERCISE"));
    // Terurut newest-first berdasarkan started_at DESC.
    const tryoutTimes = v2.tryouts.map((a) => Date.parse(a.started_at));
    assert.deepEqual(tryoutTimes, [...tryoutTimes].sort((x, y) => y - x));
    assert.equal(v2.competency.length, 4);
    // Baris competency v2 ikut membawa subject_label (dipakai fallback penamaan m/review).
    assert.ok(v2.competency.every((row) => typeof row.subject_label === "string" && row.subject_label));

    // 4) get_student_results_v2 dengan filter mapel.
    const v2Mat = (await db.query("SELECT public.get_student_results_v2(NULL, 'mat-sd') AS out")).rows[0].out;
    assert.equal(v2Mat.competency.length, 2, "kompetency terfilter mapel");
    assert.ok(v2Mat.competency.every((row) => row.subject === "mat-sd"));
    assert.ok(v2Mat.tryouts.length <= 5);

    // 5) Otorisasi: siswa lain tidak boleh membaca kompetensi siswa target.
    await asStudent(other);
    await assert.rejects(
      () => db.query("SELECT public.get_student_competency($1, NULL)", [student]),
      /Tidak berwenang/i,
      "siswa lain harus ditolak (42501)",
    );
    await assert.rejects(
      () => db.query("SELECT public.get_student_results_v2($1, NULL)", [student]),
      /Tidak berwenang|luar sekolahmu/i,
      "siswa lain harus ditolak pada v2",
    );

    // 6) Tanpa login -> ditolak.
    await db.query("SELECT set_config('request.jwt.claim.sub', '', false)");
    await assert.rejects(
      () => db.query("SELECT public.get_student_competency(NULL, NULL)"),
      /login/i,
      "akses anonim harus ditolak",
    );
  },
);
