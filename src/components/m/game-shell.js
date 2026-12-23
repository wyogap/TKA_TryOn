"use client";

import { useEffect, useRef } from "react";
import Link from "next/link";
import { ChevronLeft } from "lucide-react";

/**
 * Cangkang layar game (Petualangan Peta, Boss Fight). Menanamkan komponen web yang sama (layout layar kecil)
 * di dalam area scroll sendiri. Komponen web mengukur posisi lewat event scroll window, jadi scroll area ini
 * diteruskan sebagai event scroll window. Header sticky agar kontrol melayang tidak tertutup.
 */
export default function GameShell({ children }) {
  const scroller = useRef(null);

  useEffect(() => {
    const element = scroller.current;
    if (!element) return undefined;
    const forward = () => window.dispatchEvent(new Event("scroll"));
    element.addEventListener("scroll", forward, { passive: true });
    return () => element.removeEventListener("scroll", forward);
  }, []);

  return (
    <div className="m-game flex min-h-0 flex-1 flex-col pb-[env(safe-area-inset-bottom)]">
      <header className="sticky top-0 z-30 shrink-0 border-b border-slate-200 bg-white px-3 pt-[env(safe-area-inset-top)] sm:px-0">
        <div className="mx-auto w-full max-w-[1024px] sm:px-3">
          <Link href="/m/aktivitas" className="flex min-h-11 items-center gap-1 text-sm font-bold text-indigo-600 dark:text-white">
            <ChevronLeft size={18} aria-hidden="true" />
            Permainan
          </Link>
        </div>
      </header>
      <main ref={scroller} className="min-h-0 flex-1 overflow-y-auto overscroll-contain [scrollbar-gutter:stable]">
        <div className="mx-auto w-full max-w-[1024px]">
          {children}
        </div>
      </main>
    </div>
  );
}
