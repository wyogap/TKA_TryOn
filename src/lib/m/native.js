// Jembatan ke fitur native Capacitor (aman dipanggil di browser: semua no-op).
import { Capacitor, registerPlugin } from "@capacitor/core";

const ExamSecure = registerPlugin("ExamSecure");

export const isNative = () => Capacitor.isNativePlatform();

/** Buka URL di browser sistem pada aplikasi native (mis. untuk unduh PDF). */
export async function openExternalUrl(url) {
  if (!url) return;
  if (isNative()) {
    try {
      const { Browser } = await import("@capacitor/browser");
      await Browser.open({ url });
      return;
    } catch {
      // Fallback jika plugin Browser belum tersedia pada build native lama.
    }
  }
  if (typeof document === "undefined") return;
  const anchor = document.createElement("a");
  anchor.href = url;
  anchor.target = "_blank";
  anchor.rel = "noopener noreferrer";
  anchor.style.display = "none";
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
}

/** FLAG_SECURE: blok screenshot & rekam layar (hanya Android native). */
export async function setExamSecure(enabled) {
  if (!isNative()) return;
  try {
    if (enabled) await ExamSecure.enable();
    else await ExamSecure.disable();
  } catch {
    // Plugin belum tersedia pada build lama; jangan menghentikan ujian.
  }
}

/** Dengarkan app masuk/keluar latar (native). Mengembalikan fungsi pelepas. */
export async function onAppActiveChange(callback) {
  if (!isNative()) return () => {};
  try {
    const { App } = await import("@capacitor/app");
    const handle = await App.addListener("appStateChange", ({ isActive }) => callback(isActive));
    return () => handle.remove();
  } catch {
    return () => {};
  }
}

/** Tombol Back perangkat (native). Handler terakhir yang didaftarkan dipanggil lebih dulu. */
const backHandlers = [];
let backListener = null;

async function ensureBackListener() {
  if (backListener) return;
  backListener = Promise.resolve(null);
  try {
    const { App } = await import("@capacitor/app");
    backListener = App.addListener("backButton", () => {
      const top = backHandlers[backHandlers.length - 1];
      if (top) top();
      else App.exitApp();
    });
    await backListener;
  } catch {
    backListener = null;
  }
}

export async function onBackButton(callback) {
  if (!isNative()) return () => {};
  backHandlers.push(callback);
  await ensureBackListener();
  return () => {
    const i = backHandlers.lastIndexOf(callback);
    if (i >= 0) backHandlers.splice(i, 1);
  };
}

/** Keluar dari aplikasi (native). */
export async function exitApp() {
  if (!isNative()) return;
  try {
    const { App } = await import("@capacitor/app");
    await App.exitApp();
  } catch {}
}

/** Deep link yang masuk saat app berjalan (native). */
export async function onDeepLink(callback) {
  if (!isNative()) return () => {};
  try {
    const { App } = await import("@capacitor/app");
    const handle = await App.addListener("appUrlOpen", ({ url }) => callback(url));
    return () => handle.remove();
  } catch {
    return () => {};
  }
}