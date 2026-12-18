"use client";

import { useEffect, useRef, useState } from "react";
import { usePathname } from "next/navigation";
import { PRELOAD_KEYS, isPreloadPending } from "@/lib/m/preload.mjs";

/**
 * Menampilkan toast bottom-center saat perpindahan halaman mobile (/m/*)
 * memakan waktu lebih dari 350 ms, lalu otomatis hilang saat halaman tujuan aktif.
 */
export default function RouteLoadingToast() {
  const pathname = usePathname();
  const [navigatingTo, setNavigatingTo] = useState(null);
  const delayRef = useRef(null);
  const safetyRef = useRef(null);

  useEffect(() => {
    setNavigatingTo(null);
  }, [pathname]);

  useEffect(() => {
    if (navigatingTo === null) return;
    const timer = setTimeout(() => setNavigatingTo(null), 2000);
    return () => clearTimeout(timer);
  }, [navigatingTo]);

  useEffect(() => {
    const clearTimers = () => {
      if (delayRef.current) clearTimeout(delayRef.current);
      if (safetyRef.current) clearTimeout(safetyRef.current);
      delayRef.current = null;
      safetyRef.current = null;
    };

    const handleClick = (event) => {
      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
        return;
      }
      const anchor = event.target?.closest?.("a[href]");
      if (!anchor || anchor.target === "_blank" || anchor.hasAttribute("download")) return;
      const href = anchor.getAttribute("href") || "";
      if (!href.startsWith("/m")) return;
      const targetPath = href.split("?")[0].split("#")[0];
      const currentFull = `${window.location.pathname}${window.location.search}`;
      if (targetPath === pathname || href === currentFull) return;

      clearTimers();
      if (pathname === "/m/beranda" && isPreloadPending(PRELOAD_KEYS.weakCompetency)) {
        setNavigatingTo(pathname);
        safetyRef.current = setTimeout(() => setNavigatingTo(null), 2500);
        return;
      }
      delayRef.current = setTimeout(() => {
        setNavigatingTo(pathname);
        safetyRef.current = setTimeout(() => setNavigatingTo(null), 2500);
      }, 350);
    };

    document.addEventListener("click", handleClick, true);
    return () => {
      clearTimers();
      document.removeEventListener("click", handleClick, true);
    };
  }, [pathname]);

  // Toast otomatis hilang saat pathname berubah: navigatingTo menyimpan path ASAL
  // sehingga perbandingan di bawah bernilai false begitu halaman tujuan aktif.
  const visible = navigatingTo !== null && navigatingTo === pathname;
  if (!visible) return null;

  return (
    <div
      role="status"
      aria-live="polite"
      className="pointer-events-none fixed inset-x-0 bottom-[calc(env(safe-area-inset-bottom)+4.5rem)] z-[90] flex justify-center px-4"
    >
      <div className="inline-flex items-center gap-2.5 rounded-2xl border border-indigo-200 bg-white/95 px-4 py-2.5 text-sm font-bold text-indigo-700 shadow-xl backdrop-blur-sm dark:border-indigo-700 dark:bg-slate-900/95 dark:text-indigo-200">
        <span
          aria-hidden="true"
          className="h-4 w-4 animate-spin rounded-full border-2 border-indigo-600 border-t-transparent dark:border-indigo-400 dark:border-t-transparent"
        />
        <span>Memuat halaman…</span>
      </div>
    </div>
  );
}
