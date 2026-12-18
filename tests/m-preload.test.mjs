import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { PRELOAD_KEYS, beginLoad, clearPreload, getPreload, loadCached, setPreload } from "../src/lib/m/preload.mjs";

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");

test("cache pre-load menyimpan, kedaluwarsa, dan membatasi nilai kosong", () => {
  clearPreload();
  assert.equal(getPreload(PRELOAD_KEYS.riwayatHistory), null);
  setPreload(PRELOAD_KEYS.riwayatHistory, null);
  assert.equal(getPreload(PRELOAD_KEYS.riwayatHistory), null, "nilai null tidak boleh disimpan");
  setPreload(PRELOAD_KEYS.riwayatHistory, [{ attempt_id: "a" }]);
  assert.deepEqual(getPreload(PRELOAD_KEYS.riwayatHistory), [{ attempt_id: "a" }]);
  assert.equal(getPreload(PRELOAD_KEYS.riwayatHistory, -1), null, "entri kedaluwarsa tidak dikembalikan");
  setPreload(PRELOAD_KEYS.riwayatHistory, [{ attempt_id: "b" }]);
  clearPreload(PRELOAD_KEYS.riwayatHistory);
  assert.equal(getPreload(PRELOAD_KEYS.riwayatHistory), null);
});

test("beranda memuat kompetensi lewat beginLoad, riwayat tidak dipreload, prefetch rute tab sebelah", () => {
  const home = read("src/app/m/(app)/beranda/page.js");
  // "Perlu Pendalaman" kini bersumber dari RPC get_student_competency (bukan payload results).
  assert.match(home, /beginLoad\(PRELOAD_KEYS\.weakCompetency, \(\) =>\s*supabase\.rpc\("get_student_competency"\)\)/);
  // Riwayat tidak lagi dipreload dari Beranda; slotnya placeholder tanpa RPC.
  assert.doesNotMatch(home, /beginLoad\(PRELOAD_KEYS\.riwayatHistory/);
  assert.match(home, /Promise\.resolve\(\{ data: null \}\)/);
  assert.match(home, /router\.prefetch\("\/m\/aktivitas"\);/);
  assert.match(home, /router\.prefetch\("\/m\/riwayat"\);/);
  // Sumber data riwayat kini hanya halaman Riwayat (500 terakhir), bukan tanpa batas.
  assert.doesNotMatch(home, /get_student_history", \{ p_limit: 0 \}/);
});

test("aktivitas dan riwayat memakai cache serta gabung permintaan berjalan (beban RPC tidak dobel)", async () => {
  clearPreload();
  // Simulasi browser: riwayatHistory kini ikut gerbang kesegaran sesi (REFRESH_CACHE/CACHE_TS).
  const store = new Map();
  globalThis.window = {
    sessionStorage: {
      getItem: (key) => (store.has(key) ? store.get(key) : null),
      setItem: (key, value) => store.set(key, String(value)),
    },
  };
  try {
    let calls = 0;
    const loader = async () => {
      calls += 1;
      await new Promise((resolve) => setTimeout(resolve, 20));
      return { data: [{ attempt_id: "x" }], error: null };
    };
    const first = beginLoad(PRELOAD_KEYS.riwayatHistory, loader);
    const second = await loadCached(PRELOAD_KEYS.riwayatHistory, loader);
    assert.equal(await first, second, "permintaan kedua harus mengikuti promise yang sedang berjalan");
    assert.equal(calls, 1, "RPC berat hanya boleh dijalankan sekali");
    // Setelah selesai, hasil tersimpan di cache: loadCached berikutnya tidak memanggil loader.
    const third = await loadCached(PRELOAD_KEYS.riwayatHistory, loader);
    assert.equal(calls, 1);
    assert.deepEqual(third.data, [{ attempt_id: "x" }]);
    // Loader yang meledak dikembalikan sebagai { data: null, error } ala supabase.
    clearPreload();
    const broken = await loadCached(PRELOAD_KEYS.weakCompetency, () => Promise.reject(new Error("offline")));
    assert.equal(broken.data, null);
    assert.equal(broken.error.message, "offline");
  } finally {
    delete globalThis.window;
  }
  const activity = read("src/app/m/(app)/aktivitas/page.js");
  const history = read("src/app/m/(app)/riwayat/page.js");
  assert.match(activity, /loadCached\(PRELOAD_KEYS\.weakCompetency/);
  assert.match(activity, /const cached = getPreload\(PRELOAD_KEYS\.weakCompetency\);/);
  assert.match(history, /loadCached\(PRELOAD_KEYS\.riwayatHistory/);
});

test("aktivitas dan beranda memakai RPC get_student_competency untuk Perlu Pendalaman", () => {
  const activity = read("src/app/m/(app)/aktivitas/page.js");
  const home = read("src/app/m/(app)/beranda/page.js");
  assert.match(activity, /supabase\.rpc\("get_student_competency"\)/);
  assert.doesNotMatch(activity, /supabase\.rpc\("get_student_results"/);
  assert.match(home, /supabase\.rpc\("get_student_competency"\)/);
  // Skor Kompetensi Beranda kini ikut sumber get_student_competency; get_student_results tidak dipakai lagi.
  assert.doesNotMatch(home, /supabase\.rpc\("get_student_results"/);
  // generate_student_competency lama tidak boleh dipanggil ulang dari layar /m.
  assert.doesNotMatch(activity, /supabase\.rpc\("generate_student_competency"/);
  assert.doesNotMatch(home, /supabase\.rpc\("generate_student_competency"/);
});

test("daftar riwayat dibatasi maksimal 500 entri terakhir", () => {
  const history = read("src/app/m/(app)/riwayat/page.js");
  assert.match(history, /get_student_history", \{ p_limit: 500 \}/);
  assert.match(history, /filterCompletedHistoryRows\(cached\)\.slice\(0, 500\)/);
  assert.match(history, /filterCompletedHistoryRows\(data\)\.slice\(0, 500\)/);
});
