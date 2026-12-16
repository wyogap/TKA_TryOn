"use client";

import { usePathname } from "next/navigation";
import MobileGuard from "@/components/m/mobile-guard";
import BottomNav from "@/components/m/bottom-nav";

// Area terautentikasi: guard + bottom nav 4 tab.
// Layar game (Sahabat/Peta/Boss) memakai header kembali sendiri, jadi bottom nav disembunyikan.
const GAME_PATHS = ["/m/sahabat", "/m/peta", "/m/boss"];

export default function AppLayout({ children }) {
  const pathname = usePathname();
  const isPetPage = pathname === "/m/sahabat";
  const hideBottomNav = GAME_PATHS.some((path) => pathname === path || pathname.startsWith(`${path}/`));
  const Container = isPetPage ? "div" : "main";

  return (
    <MobileGuard>
      <Container className={`min-h-0 flex-1 overflow-y-auto overscroll-contain ${isPetPage ? "p-0 pb-[env(safe-area-inset-bottom)]" : "px-4 pb-6 pt-[max(env(safe-area-inset-top),16px)]"}`}>
        {children}
      </Container>
      {!hideBottomNav && <BottomNav />}
    </MobileGuard>
  );
}
