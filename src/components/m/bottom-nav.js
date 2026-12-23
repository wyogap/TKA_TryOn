"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { History, Home, Target, User } from "lucide-react";

const TABS = [
  { href: "/m/beranda", label: "Beranda", Icon: Home },
  { href: "/m/aktivitas", label: "Aktivitas", Icon: Target },
  { href: "/m/riwayat", label: "Riwayat", Icon: History },
  { href: "/m/profil", label: "Profil", Icon: User },
];

export default function BottomNav() {
  const pathname = usePathname() || "";
  return (
    <nav
      aria-label="Navigasi utama"
      className="shrink-0 border-t border-slate-200 bg-white pb-[env(safe-area-inset-bottom)] dark:border-slate-700"
    >
      <div className="mx-auto flex w-full max-w-[1024px] items-center justify-around">
      {TABS.map(({ href, label, Icon }) => {
        // Review per mapel dibuka dari Beranda; Simulasi/Latihan bagian dari Aktivitas.
        const active =
          pathname === href ||
          pathname.startsWith(`${href}/`) ||
          (href === "/m/beranda" && pathname.startsWith("/m/review")) ||
          (href === "/m/beranda" && pathname.startsWith("/m/tugas")) ||
      (href === "/m/riwayat" && pathname.startsWith("/m/pembahasan")) ||
          (href === "/m/aktivitas" && ["/m/simulasi", "/m/latihan", "/m/sahabat"].some((prefix) => pathname.startsWith(prefix)));
        return (
          <Link
            key={href}
            href={href}
            aria-current={active ? "page" : undefined}
            className={`flex min-h-14 flex-1 flex-col items-center justify-center gap-0.5 text-[11px] ${active ? "font-bold text-indigo-600" : "text-slate-500"}`}
          >
            <span className={`rounded-2xl px-4 py-1 ${active ? "bg-indigo-100" : ""}`}>
              <Icon size={20} aria-hidden="true" />
            </span>
            {label}
          </Link>
        );
      })}
      </div>
    </nav>
  );
}
