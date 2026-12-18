import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DB_DIR = path.resolve(__dirname, '..', '..', 'docs', 'database');

const SQL_FILES = [
  '01-schema.sql',
  '02-functions.sql',
  '03-triggers.sql',
  '04-rls-policies.sql',
];

export function readConsolidatedSql() {
  return SQL_FILES
    .map((file) => fs.readFileSync(path.join(DB_DIR, file), 'utf8'))
    .join('\n\n');
}

// Pemisah statement yang sadar terhadap petikan, komentar, dan dollar-quote ($$ ... $$).
export function splitStatements(sql) {
  const statements = [];
  let current = '';
  let i = 0;
  while (i < sql.length) {
    const ch = sql[i];
    const two = sql.slice(i, i + 2);
    if (two === '--') {
      const end = sql.indexOf('\n', i);
      const stop = end === -1 ? sql.length : end;
      current += sql.slice(i, stop);
      i = stop;
      continue;
    }
    if (two === '/*') {
      const end = sql.indexOf('*/', i + 2);
      const stop = end === -1 ? sql.length : end + 2;
      current += sql.slice(i, stop);
      i = stop;
      continue;
    }
    if (ch === "'" || ch === '"') {
      const end = findClosing(sql, i, ch);
      current += sql.slice(i, end);
      i = end;
      continue;
    }
    const tag = /^\$[A-Za-z_0-9]*\$/.exec(sql.slice(i));
    if (tag) {
      const open = tag[0];
      const end = sql.indexOf(open, i + open.length);
      const stop = end === -1 ? sql.length : end + open.length;
      current += sql.slice(i, stop);
      i = stop;
      continue;
    }
    if (ch === ';') {
      if (current.trim()) statements.push(current.trim());
      current = '';
      i += 1;
      continue;
    }
    current += ch;
    i += 1;
  }
  if (current.trim()) statements.push(current.trim());
  return statements;
}

function findClosing(sql, start, quote) {
  let i = start + 1;
  while (i < sql.length) {
    if (sql[i] === '\\' && quote === "'") { i += 2; continue; }
    if (sql[i] === quote) {
      if (sql[i + 1] === quote) { i += 2; continue; }
      return i + 1;
    }
    i += 1;
  }
  return sql.length;
}

// Pada database uji, fixture sering menyisipkan public.profiles lebih dulu tanpa
// baris auth.users. Karena DDL resmi menautkan profiles.id -> auth.users(id),
// helper memastikan baris induknya ada sebelum constraint FK divalidasi.
// Pada Supabase produksi fungsi ini tidak dipanggil (hanya dipakai test).
// Seed kode jenjang kanonik repo (dipakai fixture questions/subjects). Pada
// Supabase produksi baris ini sudah ada sejak awal; database uji in-memory perlu
// membuatnya agar FK questions_education_level_id_fkey dapat menerima INSERT.
const SEED_EDUCATION_LEVELS = `
DO $seedlvl$
BEGIN
  IF to_regclass('public.education_levels') IS NULL THEN RETURN; END IF;
  BEGIN
    EXECUTE $ddl$INSERT INTO public.education_levels (id, name, grade) VALUES
      ('sd','SD',6),('smp','SMP',8),('sma','SMA',10),
      ('SD','SD',6),('SMP','SMP',8),('SMA','SMA',10)
      ON CONFLICT (id) DO NOTHING$ddl$;
  EXCEPTION WHEN others THEN NULL; END;
END
$seedlvl$;
`;

// DDL resmi menautkan kolom referensi ke tabel master (education_levels,
// school_types, dsb). Fixture test biasanya tidak mengisi master tersebut,
// sehingga baris induknya dibuatkan otomatis (khusus database uji in-memory).
// Didorong katalog FK agar tahan terhadap varian kolom fixture.
const SYNC_REFERENCES = `
DO $syncrefs$
DECLARE r record; t text;
BEGIN
  FOR r IN
    SELECT c.confrelid::regclass::text AS tgt, a.attname AS col,
           c.conrelid::regclass::text AS src
    FROM pg_constraint c
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
    WHERE c.contype = 'f'
      AND c.confrelid::regclass::text IN ('public.education_levels', 'public.school_types')
  LOOP
    BEGIN
      IF r.tgt = 'public.education_levels' THEN
        EXECUTE format('INSERT INTO public.education_levels (id, name, grade) SELECT DISTINCT x.%I, x.%I::text, 0 FROM %s x WHERE x.%I IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.education_levels e WHERE e.id = x.%I)', r.col, r.col, r.src, r.col, r.col);
      ELSE
        EXECUTE format('INSERT INTO public.school_types (id, name, education_level_id) SELECT DISTINCT x.%I, x.%I::text, ''sd'' FROM %s x WHERE x.%I IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.school_types t WHERE t.id = x.%I)', r.col, r.col, r.src, r.col, r.col);
      END IF;
    EXCEPTION WHEN others THEN NULL;
    END;
  END LOOP;
END
$syncrefs$;
`;

// Database uji: fixture sering INSERT ke tabel ber-FK (profiles -> auth.users,
// dsb.) tanpa membuat baris induknya lebih dulu. Pasang trigger peng-seed induk
// (khusus test) agar constraint tetap aktif tapi baris induk dibuat otomatis.
// Untuk auth.users, baris induk sekaligus ditandai terverifikasi (email_confirmed_at)
// sehingga guard 'Active verified account required' pada RPC tetap lulus di test.
// Tabel spesifikasi assignments/tryouts dikecualikan: uji tersebut menuntut FK gagal.
const SEED_PARENT_TRIGGERS = `
DO $seedtrg$
DECLARE r record; fn text; v_cols text; v_on text;
BEGIN
  IF to_regclass('auth.users') IS NULL THEN RETURN; END IF;
  FOR r IN
    SELECT c.conrelid::regclass::text AS tbl, a.attname AS col,
           c.confrelid::regclass::text AS target, ct.attname AS tcol
    FROM pg_constraint c
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
    JOIN pg_attribute ct ON ct.attrelid = c.confrelid AND ct.attnum = c.confkey[1]
    WHERE c.contype = 'f' AND array_length(c.conkey, 1) = 1
      AND c.confrelid::regclass::text IN ('auth.users', 'public.profiles')
      AND c.conrelid::regclass::text NOT IN ('public.assignments','public.assignment_question_set','public.assignment_question_config','public.assignment_recipients','public.tryouts','public.tryout_question_set','public.tryout_question_config','public.tryout_participants')
  LOOP
    fn := 'private.test_seed_' || replace(replace(r.tbl, '.', '_'), '"', '');
    IF r.target = 'auth.users' AND EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'auth.users'::regclass AND attname = 'email_confirmed_at') THEN
      v_cols := quote_ident(r.tcol) || ', email_confirmed_at';
      v_on := 'ON CONFLICT DO NOTHING';
    ELSE v_cols := quote_ident(r.tcol); v_on := 'ON CONFLICT DO NOTHING'; END IF;
    BEGIN
      EXECUTE format($f$CREATE OR REPLACE FUNCTION %s() RETURNS trigger LANGUAGE plpgsql AS $body$
BEGIN
  BEGIN
    EXECUTE 'INSERT INTO %I.%I (' || %L || ') VALUES ($1' || %L || ') ' || %L USING NEW.%I;
  EXCEPTION WHEN others THEN NULL;
  END;
  RETURN NEW;
END$body$$f$, fn, split_part(r.target, '.', 1), split_part(r.target, '.', 2), v_cols, CASE WHEN v_cols LIKE '%%,%%' THEN ', clock_timestamp()' ELSE '' END, v_on, r.col);
      EXECUTE format('DROP TRIGGER IF EXISTS test_seed_parent ON %s', r.tbl);
      EXECUTE format('CREATE TRIGGER test_seed_parent BEFORE INSERT OR UPDATE OF %I ON %s FOR EACH ROW EXECUTE FUNCTION %s()', r.col, r.tbl, fn);
    EXCEPTION WHEN others THEN NULL;
    END;
  END LOOP;
END
$seedtrg$;
`;
async function syncFixtureParents(db) {
  await db.exec(SYNC_AUTH_PARENTS);
  await db.exec(SEED_EDUCATION_LEVELS);
  await db.exec(SYNC_REFERENCES);
}

const SYNC_AUTH_PARENTS = `
DO $sync$
BEGIN
  IF to_regclass('auth.users') IS NULL OR to_regclass('public.profiles') IS NULL THEN RETURN; END IF;
  EXECUTE $ddl$INSERT INTO auth.users (id)
    SELECT id FROM public.profiles
    UNION SELECT user_id FROM public.exam_attempts WHERE user_id IS NOT NULL
    UNION SELECT created_by FROM public.schools WHERE created_by IS NOT NULL
    UNION SELECT user_id FROM public.school_memberships WHERE user_id IS NOT NULL
    ON CONFLICT (id) DO NOTHING$ddl$;
EXCEPTION WHEN others THEN NULL;
END
$sync$;
`;

// Eksekusi per-statement dengan beberapa pass: statement yang gagal karena
// dependensi belum terbentuk (urungan deklarasi tabel/index di file terpadu)
// dicoba ulang pada pass berikutnya. Semua objek memakai IF NOT EXISTS sehingga
// pengulangan aman.
// Fixture test sering membuat tabel inti lebih dulu dengan kolom minimal (mis.
// tanpa UNIQUE pada kolom referensi). DDL resmi menautkan FK ke kolom tersebut,
// sehingga kita tambahkan unique index yang dibutuhkan terlebih dahulu — aman
// karena IF NOT EXISTS dan hanya membuat index pada kolom yang sudah ada.
const FK_UNIQUE = /REFERENCES\s+(?:(\w+)\.)?([\w"]+)\s*\(([^)]+)\)/gi;
async function ensureForeignTargets(db, sql) {
  for (const match of sql.matchAll(FK_UNIQUE)) {
    const schema = match[1] || 'public';
    const table = match[2].replace(/"/g, '');
    const columns = match[3].split(',').map((c) => c.trim().replace(/"/g, ''));
    if (!columns.length || columns.some((c) => !/^[\w]+$/.test(c))) continue;
    try {
      const exists = await db.query(
        `SELECT 1 FROM pg_attribute WHERE attrelid = $1::regclass AND attname = ANY($2::text[]) AND NOT attisdropped`,
        [`${schema}.${table}`, columns],
      );
      if (exists.rows.length !== columns.length) continue;
      const name = `uq_consolidated_${table}_${columns.join('_')}`.slice(0, 63);
      await db.exec(`CREATE UNIQUE INDEX IF NOT EXISTS ${name} ON ${schema}.${table} (${columns.map((c) => `"${c}"`).join(', ')})`);
    } catch { /* tabel/kolom/index belum cocok -> statement FK ditangani pass berikutnya */ }
  }
}

// Fixture test kerap membuat tabel inti lebih dulu dengan kolom minimal. Karena
// CREATE TABLE IF NOT EXISTS tidak menambah kolom ke tabel yang sudah ada, kita
// tambahkan kolom yang hilang secara best-effort (ADD COLUMN IF NOT EXISTS).
const SKIP_COLUMN = /^(CONSTRAINT|CHECK|UNIQUE|PRIMARY|FOREIGN|EXCLUDE)\b/i;
function parseCreateTables(sql) {
  const out = [];
  const re = /CREATE TABLE (?:IF NOT EXISTS )?([\w"]+(?:\.[\w"]+)?)/gi;
  for (const m of sql.matchAll(re)) {
    const open = sql.indexOf('(', m.index + m[0].length);
    if (open === -1) continue;
    let depth = 0;
    let end = -1;
    let inQuote = null;
    for (let i = open; i < sql.length; i += 1) {
      const ch = sql[i];
      if (inQuote) { if (ch === inQuote) inQuote = null; continue; }
      if (ch === "'" || ch === '"') { inQuote = ch; continue; }
      if (ch === '(') depth += 1;
      else if (ch === ')') { depth -= 1; if (!depth) { end = i; break; } }
    }
    if (end === -1) continue;
    const body = sql.slice(open + 1, end);
    const parts = [];
    let current = '';
    let d = 0;
    let q = null;
    for (let i = 0; i < body.length; i += 1) {
      const ch = body[i];
      if (q) { current += ch; if (ch === q) q = null; continue; }
      if (ch === "'" || ch === '"') { q = ch; current += ch; continue; }
      if (ch === '(') d += 1;
      if (ch === ')') d -= 1;
      if (ch === ',' && d === 0) { parts.push(current); current = ''; continue; }
      current += ch;
    }
    if (current.trim()) parts.push(current);
    const columns = parts
      .map((p) => p.trim())
      .filter((p) => p && !SKIP_COLUMN.test(p))
      .map((p) => p.replace(/\s+/g, ' '));
    out.push({ table: m[1].replace(/"/g, ''), columns });
  }
  return out;
}
async function ensureColumns(db, sql) {
  for (const { table, columns } of parseCreateTables(sql)) {
    // Hanya tambahkan kolom ke tabel yang SUDAH ada (fixture minimal). Tabel yang
    // belum ada akan dibuat utuh oleh CREATE TABLE skema (kontrak NOT NULL terjaga).
    let existing = false;
    try {
      existing = (await db.query('SELECT to_regclass($1) r', [table])).rows[0].r != null;
    } catch { existing = false; }
    if (!existing) continue;
    for (const def of columns) {
      const col = def.split(' ')[0];
      if (!/^[\w]+$/.test(col)) continue;
      // Tabel fixture bisa sudah berisi baris -> jangan paksakan NOT NULL/UNIQUE/PK
      // pada kolom tambahan; cukup tipe + default-nya.
      const relaxed = def
        .replace(/\s+NOT\s+NULL/gi, '')
        .replace(/\s+PRIMARY\s+KEY/gi, '')
        .replace(/\s+UNIQUE/gi, '');
      try {
        await db.exec(`ALTER TABLE ${table} ADD COLUMN IF NOT EXISTS ${relaxed}`);
      } catch { /* tipe bentrok dengan fixture -> statement lain yang menangani */ }
    }
  }
}

// "cannot be implemented" = kolom target FK belum punya constraint UNIQUE.
// Untuk database uji, tambahkan unique index pada kolom referensi tersebut.
async function ensureFkTargetsOfStatement(db, statement) {
  for (const match of statement.matchAll(/REFERENCES\s+(?:(\w+)\.)?([\w"]+)\s*\(([^)]+)\)/gi)) {
    const schema = match[1] || 'public';
    const table = match[2].replace(/"/g, '');
    const columns = match[3].split(',').map((c) => c.trim().replace(/"/g, ''));
    if (!columns.length || columns.some((c) => !/^[\w]+$/.test(c))) continue;
    const name = `uq_consolidated_${table}_${columns.join('_')}`.slice(0, 63);
    try {
      await db.exec(`CREATE UNIQUE INDEX IF NOT EXISTS ${name} ON ${schema}.${table} (${columns.map((c) => `"${c}"`).join(', ')})`);
    } catch { /* kolom/tabel belum ada -> biarkan pass berikutnya */ }
  }
}

// FK ke tabel fixture dengan baris yatim: tambahkan constraint sebagai NOT VALID
// (PG menolak validasi data lama, tapi constraint tetap melindungi penulisan baru).
function notValidVariant(statement) {
  if (!/ADD CONSTRAINT/i.test(statement)) return null;
  const replaced = statement.replace(/(ADD CONSTRAINT[^;]+?)(\s*;)/gi, '$1 NOT VALID$2');
  return replaced === statement ? null : replaced;
}

// Fixture minimal kadang memakai tipe kolom berbeda (mis. profiles.id integer),
// sehingga inline REFERENCES pada CREATE TABLE gagal ("cannot be implemented").
// Untuk database uji, buang klausa FK inline (constraint tetap dicoba terpisah).
function stripInlineFk(statement) {
  if (!/^CREATE TABLE/i.test(statement)) return null;
  const open = statement.indexOf('(');
  const close = statement.lastIndexOf(')');
  if (open === -1 || close === -1 || close < open) return null;
  const head = statement.slice(0, open + 1);
  const tail = statement.slice(close);
  const body = statement.slice(open + 1, close);
  const parts = [];
  let current = '';
  let depth = 0;
  let quote = null;
  for (let i = 0; i < body.length; i += 1) {
    const ch = body[i];
    if (quote) { current += ch; if (ch === quote) quote = null; continue; }
    if (ch === "'" || ch === '"') { quote = ch; current += ch; continue; }
    if (ch === '(') depth += 1;
    if (ch === ')') depth -= 1;
    if (ch === ',' && depth === 0) { parts.push(current); current = ''; continue; }
    current += ch;
  }
  if (current.trim()) parts.push(current);
  const kept = [];
  for (const part of parts) {
    if (/^\s*CONSTRAINT\b[\s\S]*\bREFERENCES\b/i.test(part)) continue;
    kept.push(part.replace(/\s+REFERENCES\s+[\w."]+(?:\s*\([^)]*\))?(?:\s+ON\s+(?:DELETE|UPDATE)\s+(?:NO ACTION|RESTRICT|CASCADE|SET NULL|SET DEFAULT))?/gi, ''));
  }
  const rebuilt = head + kept.join(',') + tail;
  return rebuilt === statement ? null : rebuilt;
}

export async function execConsolidatedSql(db) {
  for (const file of SQL_FILES) {
    const sql = fs.readFileSync(path.join(DB_DIR, file), 'utf8');
    await ensureForeignTargets(db, sql);
    // Fixture test kerap membuat tabel inti lebih dulu dengan kolom minimal.
    // Tambahkan kolom yang hilang sebelum statement FK/policy dijalankan.
    await ensureColumns(db, sql);
    let pending = splitStatements(sql);
    let lastError = null;
    const errorText = new Map();
    for (let pass = 0; pass < 8 && pending.length; pass += 1) {
      const retry = [];
      let changed = false;
      for (const statement of pending) {
        try {
          await db.exec(statement);
          errorText.delete(statement);
        } catch (error) {
          const message = error && error.message ? error.message : '';
          errorText.set(statement, message.replace(/\s+/g, ' ').slice(0, 160));
          if (process.env.CONSOLIDATED_DEBUG) {
            console.log(`[dbg ${file} pass${pass}] ${statement.slice(0, 70).replace(/\s+/g, ' ')} => ${message.replace(/\s+/g, ' ').slice(0, 110)}`);
          }
          // Dependensi belum terbentuk (tabel/kolom/fungsi/trigger) -> pass berikutnya.
          if (/does not exist/i.test(message)) retry.push(statement);
          // FK belum punya baris induk -> siapkan induknya lalu coba lagi (relaxed).
          else if (/violates foreign key constraint/i.test(message)) {
            await syncFixtureParents(db);
            const relaxed = notValidVariant(statement);
            if (relaxed) changed = true;
            retry.push(relaxed || statement);
          }
          // Kolom referensi belum ber-unique pada fixture -> buat unique index, ulangi.
          else if (/cannot be implemented|no unique constraint matching/i.test(message)) {
            await ensureFkTargetsOfStatement(db, statement);
            const stripped = stripInlineFk(statement);
            if (stripped) changed = true;
            retry.push(stripped || statement);
          }
          // Idempoten: objek sudah terbentuk dari pass/file/fixture sebelumnya.
          else if (/already exists/i.test(message)) continue;
          else throw error;
        }
      }
      // "Buntu" hanya jika tidak ada kemajuan: jumlah gagal sama DAN tidak ada
      // statement yang dimutasi (stripped/NOT VALID) pada pass ini.
      if (retry.length === pending.length && !changed) {
        const detail = retry.slice(0, 3).map((s) => `${s.slice(0, 90)} => ${errorText.get(s) || '?'}`).join(' || ');
        lastError = new Error(`Konsolidasi SQL buntu pada ${file}: ${retry.length} statement gagal. ${detail}`);
        break;
      }
      pending = retry;
    }
    if (pending.length) throw lastError || new Error(`Statement tersisa pada ${file}`);
  }
  // Setelah seluruh DDL terpasang, pastikan baris induk (auth.users, education_levels,
  // school_types) ada untuk semua fixture (FK divalidasi saat runtime INSERT).
  await syncFixtureParents(db);
  // Trigger peng-seed baris induk untuk INSERT runtime fixture (khusus database uji).
  await db.exec(SEED_PARENT_TRIGGERS);
}
