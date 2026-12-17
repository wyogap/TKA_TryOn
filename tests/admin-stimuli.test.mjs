import { readConsolidatedSql } from './helpers/consolidated-sql.mjs';
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { sanitizeLearningMaterial } from "../src/lib/admin/learning-material.mjs";

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), "utf8");

test("API /api/admin/stimuli menolak non-superadmin, memvalidasi input, dan mensanitasi content_text", async () => {
  let identity = null;
  let profile = { account_type: "ADMIN", account_status: "active" };
  let roleRow = null;
  let called = null;

  const source = read("src/app/api/admin/stimuli/route.js")
    .replace(/^import .*;\r?\n/gm, "")
    .replace("export async function POST", "async function POST");

  const handler = new Function(
    "getBearerToken",
    "getUser",
    "sanitizeLearningMaterial",
    `${source}; return POST;`,
  )(
    () => "token",
    async () => identity,
    sanitizeLearningMaterial,
  );

  const req = (body) =>
    new Request("http://localhost/api/admin/stimuli", {
      method: "POST",
      body: JSON.stringify(body),
    });

  assert.equal((await handler(req({ action: "metadata" }))).status, 401);

  identity = {
    user: { id: "u1" },
    supabase: {
      from: (table) => ({
        select: () => ({
          eq: () =>
            table === "profiles"
              ? { single: async () => ({ data: profile, error: null }) }
              : {
                  eq: () => ({
                    maybeSingle: async () => ({ data: roleRow, error: null }),
                  }),
                },
        }),
      }),
      rpc: async (name, args) => {
        called = { name, args };
        return { data: { rows: [] }, error: null };
      },
    },
  };

  // ADMIN biasa tanpa role super_admin harus ditolak 403
  assert.equal((await handler(req({ action: "metadata" }))).status, 403);

  roleRow = { role: "super_admin" };
  assert.equal((await handler(req({ action: "invalid" }))).status, 400);
  assert.equal(
    (await handler(req({ action: "search", offset: -1 }))).status,
    400,
  );

  const saveRes = await handler(
    req({
      action: "save",
      id: "stim-1",
      stimulus_type: "TEKS",
      title: " Judul ",
      content_text: '<p>Aman</p><script>alert(1)</script>',
      usage_rights: "ORISINAL",
    }),
  );
  assert.equal(saveRes.status, 200);
  assert.equal(called.name, "admin_stimuli");
  assert.equal(called.args.p_action, "save");
  assert.equal(called.args.p_payload.title, "Judul");
  assert.doesNotMatch(called.args.p_payload.content_text, /script/);
});

test("SQL 02-functions.sql membatasi super admin dan tidak membuat question_versions baru", () => {
  const sql = readConsolidatedSql();
  assert.match(sql, /private\.is_super_admin\(\)/);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.admin_stimuli\(text, jsonb\) FROM PUBLIC, anon;/);
  assert.match(sql, /UPDATE public\.question_stimuli/);
  assert.doesNotMatch(sql, /INSERT INTO public\.question_versions/i);
  assert.match(sql, /v_level IS NULL OR EXISTS/);
  assert.match(sql, /v_subject IS NULL OR EXISTS/);
});

test("halaman /admin/stimuli memakai modal, navigasi atas/bawah, rich text editor, dan Save tetap membuka popup", () => {
  const page = read("src/app/admin/stimuli/page.js");
  for (const marker of [
    "user_global_roles",
    "super_admin",
    "MasterRichTextEditor",
    "QuestionBankModal",
    'reviewNav("Navigasi stimulus atas")',
    'reviewNav("Navigasi stimulus bawah")',
    "fixed bottom-4 left-1/2",
  ]) {
    assert.ok(page.includes(marker), `Missing ${marker}`);
  }
});
