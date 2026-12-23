"use client";

import MobileGuard from "@/components/m/mobile-guard";
import BottomNav from "@/components/m/bottom-nav";

// Area terautentikasi: guard + bottom nav 4 tab.
export default function AppLayout({ children }) {
  return (
    <MobileGuard>
      <main className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-4 pb-6 pt-[max(env(safe-area-inset-top),16px)] [scrollbar-gutter:stable]">
        <div className="mx-auto w-full max-w-[1024px]">{children}</div>
      </main>
      <BottomNav />
    </MobileGuard>
  );
}
