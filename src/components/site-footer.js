"use client";

import Link from "next/link";
import { useTheme } from "@/components/theme-provider";

export default function SiteFooter() {
  const { theme } = useTheme();
  const light = theme === "light";

  return (
    <footer
      className="border-t border-slate-200 bg-slate-50 text-slate-400"
    >
      <div className="mx-auto flex max-w-7xl flex-col justify-between gap-2 px-5 py-6 text-xs md:flex-row lg:px-8">
        <p>© 2026 TKA TryOut by TemanSiswa.Com. All rights reserved.</p>
        <div className="flex flex-wrap items-center gap-x-4 gap-y-1">
          <Link href="/privacy" className="underline-offset-2 hover:underline">
            Kebijakan Privasi
          </Link>
          <Link href="/terms" className="underline-offset-2 hover:underline">
            Persyaratan Layanan
          </Link>
          <p>SKILL ON • CONFIDENCE ON</p>
        </div>
      </div>
    </footer>
  );
}
