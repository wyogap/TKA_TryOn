import { markCacheLoaded, shouldSkipWeakCompetencyLoad } from "../student/competency-session.mjs";

// Cache RAM kecil untuk pre-load data halaman /m dari Beranda (stale-while-revalidate).
// In-memory saja: cukup selama sesi SPA/Capacitor hidup; halaman tujuan tetap revalidasi ke server.
const store = new Map();
// Permintaan yang sedang berjalan per kunci: halaman lain boleh "ikut" hasil yang sama
// daripada memicu RPC berat kedua (get_student_competency menghitung ulang kompetensi).
const pending = new Map();

export const PRELOAD_KEYS = {
  // Daftar kompetensi (get_student_competency) dipakai bersama Beranda dan Aktivitas.
  weakCompetency: "m-weak:competency",
  riwayatHistory: "m-riwayat:history",
  studentActivity: "m-beranda:activity",
};

const DEFAULT_MAX_AGE_MS = 5 * 60_000;

export function setPreload(key, value) {
  if (value === null || value === undefined) return;
  store.set(key, { value, at: Date.now() });
}

export function isPreloadPending(key) {
  return pending.has(key);
}

/** Nilai cache bila masih segar; null bila belum ada atau sudah kedaluwarsa. */
export function getPreload(key, maxAgeMs = DEFAULT_MAX_AGE_MS) {
  const entry = store.get(key);
  if (!entry) return null;
  if (Date.now() - entry.at > maxAgeMs) {
    store.delete(key);
    return null;
  }
  return entry.value;
}

/** Jalankan loader (pengembalian {data, error} ala supabase) dan simpan hasilnya ke cache. */
export function beginLoad(key, loader) {
  const run = (async () => {
    try {
      const result = await loader();
      if (!result?.error) {
        setPreload(key, result?.data);
        if (key === PRELOAD_KEYS.weakCompetency || key === PRELOAD_KEYS.riwayatHistory || key === PRELOAD_KEYS.studentActivity) markCacheLoaded();
      }
      return result;
    } catch (caught) {
      // Bentuk seperti error RPC supabase agar pemanggil tidak perlu try/catch.
      return { data: null, error: caught };
    } finally {
      pending.delete(key);
    }
  })();
  pending.set(key, run);
  return run;
}

/**
 * Muat data halaman: pakai cache segar → {data, error:null}; gabung permintaan berjalan →
 * hasil loader; selain itu mulai permintaan baru via beginLoad.
 */
export async function loadCached(key, loader, maxAgeMs = DEFAULT_MAX_AGE_MS) {
  const cached = getPreload(key, maxAgeMs);
  const isTracked = key === PRELOAD_KEYS.weakCompetency || key === PRELOAD_KEYS.riwayatHistory || key === PRELOAD_KEYS.studentActivity;
  if (cached !== null && (!isTracked || shouldSkipWeakCompetencyLoad(maxAgeMs))) {
    return { data: cached, error: null };
  }
  const inflight = pending.get(key);
  if (inflight) return inflight;
  return beginLoad(key, loader);
}

export function clearPreload(key) {
  if (key === undefined) {
    store.clear();
    pending.clear();
  } else {
    store.delete(key);
    pending.delete(key);
  }
}
