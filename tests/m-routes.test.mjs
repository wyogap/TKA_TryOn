import assert from "node:assert/strict";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import test from "node:test";

const root = new URL("..", import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, "$1");
const mobileApp = join(root, "src", "app", "m");

function walk(directory) {
  return readdirSync(directory).flatMap((name) => {
    const path = join(directory, name);
    return statSync(path).isDirectory() ? walk(path) : [path];
  });
}

// Rute /m yang tersedia: path folder tanpa route group "(x)".
function routes() {
  return new Set(
    walk(mobileApp)
      .filter((file) => file.endsWith("page.js"))
      .map((file) => {
        const parts = relative(mobileApp, join(file, "..")).split(/[\\/]/).filter((part) => part && !/^\(.*\)$/.test(part));
        return `/m${parts.length ? `/${parts.join("/")}` : ""}`;
      }),
  );
}

const sources = [
  ...walk(mobileApp),
  ...walk(join(root, "src", "components", "m")),
  ...walk(join(root, "src", "lib", "m")),
].filter((file) => /\.(js|mjs)$/.test(file));

test("semua tautan /m/... mengarah ke halaman yang ada", () => {
  const available = routes();
  const missing = [];
  for (const file of sources) {
    const text = readFileSync(file, "utf8");
    for (const match of text.matchAll(/["'`](\/m(?:\/[a-z-]+)*)(?:[?"'`$]|\/\$)/g)) {
      if (!available.has(match[1]) && match[1] !== "/m") missing.push(`${relative(root, file)} → ${match[1]}`);
    }
  }
  assert.deepEqual(missing, []);
});

test("layar game mobile tidak merender bottom navigation", () => {
  const appLayout = readFileSync(join(mobileApp, "(app)", "layout.js"), "utf8");
  const gameLayout = readFileSync(join(mobileApp, "(game)", "layout.js"), "utf8");
  // (app): seluruh layar game pindah ke group (game), jadi bottom nav selalu dirender.
  assert.match(appLayout, /<BottomNav \/>/);
  assert.doesNotMatch(appLayout, /GAME_PATHS|hideBottomNav/);
  // (game) memuat Sahabat, Peta, dan Boss tanpa bottom nav sama sekali.
  assert.doesNotMatch(gameLayout, /BottomNav/);
});

test("rute inti mobile tersedia", () => {
  const available = routes();
  for (const route of ["/m", "/m/login", "/m/register", "/m/beranda", "/m/aktivitas", "/m/riwayat", "/m/profil", "/m/review", "/m/simulasi", "/m/latihan", "/m/ujian", "/m/pembahasan", "/m/tugas", "/m/sahabat", "/m/peta", "/m/boss"]) {
    assert.ok(available.has(route), `rute hilang: ${route}`);
  }
});

test("halaman mobile tidak lagi mengarah ke layar web siswa kecuali pembahasan lama", () => {
  const offenders = [];
  for (const file of sources) {
    const text = readFileSync(file, "utf8");
    for (const match of text.matchAll(/["'`](\/student\/[a-z/\-[\]]*)/g)) offenders.push(`${relative(root, file)} → ${match[1]}`);
  }
  // Satu-satunya rujukan yang sah: konversi href web → mobile di lib/m/cbt.mjs.
  assert.deepEqual(offenders.filter((item) => !item.includes("lib\\m\\cbt.mjs") && !item.includes("lib/m/cbt.mjs")), []);
});

test("aplikasi ada di kerangka Capacitor", () => {
  assert.ok(existsSync(join(root, "capacitor.config.json")));
});
