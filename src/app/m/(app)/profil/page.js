"use client";

import { useEffect, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { ChevronRight, Zap } from "lucide-react";
import { supabase } from "@/lib/supabase";
import { useMobileUser } from "@/components/m/mobile-guard";
import { useTheme } from "@/components/theme-provider";
import { Card } from "@/components/m/ui";
import { APP_INFO } from "@/lib/m/app-info";
import { canEditProfile, initialsOf } from "@/lib/m/profile.mjs";
import ChangePasswordModal from "@/components/change-password-modal";

const EDUCATION = { sd: "SD / MI", smp: "SMP / MTs", sma: "SMA / MA / SMK" };
const THEME_OPTIONS = [
  { value: "system", label: "System" },
  { value: "dark", label: "Dark" },
  { value: "light", label: "Light" },
];

function ModeSwitcher() {
  const { preference, setPreference } = useTheme();
  return (
    <Card>
      <div className="flex items-center justify-between gap-3">
        <span className="text-sm font-bold">Tampilan</span>
        <div role="radiogroup" aria-label="Mode tampilan" className="flex rounded-full border border-slate-200 bg-slate-100 p-0.5">
          {THEME_OPTIONS.map((option) => (
            <button
              key={option.value}
              type="button"
              role="radio"
              aria-checked={preference === option.value}
              onClick={() => setPreference(option.value)}
              className={`min-h-9 rounded-full px-3 text-xs font-bold ${preference === option.value ? "bg-indigo-600 text-white" : "text-slate-600"}`}
            >
              {option.label}
            </button>
          ))}
        </div>
      </div>
    </Card>
  );
}

export default function MobileProfile() {
  const router = useRouter();
  const { user, profile, reload } = useMobileUser();
  const [busy, setBusy] = useState(false);
  const [passwordOpen, setPasswordOpen] = useState(false);
  const name = profile?.nickname || profile?.full_name || user?.email?.split("@")[0] || "Siswa";
  const xp = Number(profile?.xp_score ?? 0);

  useEffect(() => {
    void reload();
  }, [reload]);

  async function signOut() {
    setBusy(true);
    try {
      await supabase.auth.signOut();
      router.replace("/m/login");
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="space-y-4">
      <h1 className="text-xl font-extrabold">Profil</h1>
      <Card className="space-y-3">
        <div className="flex items-center gap-3">
          <span className="grid size-14 shrink-0 place-items-center overflow-hidden rounded-full bg-indigo-100 text-lg font-extrabold text-indigo-700">
            {profile?.avatar_url ? (
              // eslint-disable-next-line @next/next/no-img-element
              <img src={profile.avatar_url} alt={`Foto ${name}`} className="h-full w-full object-cover" />
            ) : (
              <span aria-hidden="true">{initialsOf(profile?.full_name || name)}</span>
            )}
          </span>
          <div className="min-w-0">
            <p className="truncate text-base font-extrabold">{profile?.full_name || name}</p>
            <p className="truncate text-xs text-slate-500">{user?.email}</p>
            {profile?.education_level && <p className="text-xs text-slate-500">{EDUCATION[String(profile.education_level).toLowerCase()] || profile.education_level}</p>}
          </div>
        </div>
        {canEditProfile(profile) && (
          <Link href="/m/profil/ubah" className="block rounded-full border-2 border-indigo-600 px-5 py-2.5 text-center text-sm font-bold text-indigo-600 dark:border-indigo-400 dark:text-indigo-300 dark:hover:bg-indigo-950/40">
            Perbarui
          </Link>
        )}
      </Card>

      <div className="flex">
        <span
          aria-label={`XP Score ${xp.toLocaleString("id-ID")}`}
          className="inline-flex items-center gap-1.5 rounded-full border border-amber-300 bg-amber-50 px-3.5 py-1.5 text-sm font-extrabold text-amber-800"
        >
          <Zap size={15} className="fill-amber-500 text-amber-600" aria-hidden="true" />
          {xp.toLocaleString("id-ID")} XP
        </span>
      </div>

      <ModeSwitcher />

      <Card>
        <div className="flex items-center justify-between">
          <span className="text-sm font-bold">Langganan</span>
          <span className={`rounded-lg px-2 py-0.5 text-[11px] font-bold ${profile?.is_subscribed === true ? "bg-emerald-100 text-emerald-700" : "bg-slate-100 text-slate-600"}`}>
            {profile?.is_subscribed === true ? "Aktif" : "Belum berlangganan"}
          </span>
        </div>
      </Card>

      <Card>
        <button
          type="button"
          onClick={() => setPasswordOpen(true)}
          className="flex w-full items-center justify-between text-left"
        >
          <span className="text-sm font-bold">Ubah Password</span>
          <ChevronRight size={18} className="text-slate-400" aria-hidden="true" />
        </button>
      </Card>

      <button
        type="button"
        disabled={busy}
        onClick={signOut}
        className="w-full rounded-full border-2 border-rose-600 px-5 py-3 text-base font-bold text-rose-600 disabled:opacity-60"
      >
        {busy ? "Keluar…" : "Keluar"}
      </button>

      <ChangePasswordModal open={passwordOpen} onClose={() => setPasswordOpen(false)} />

      <p className="pb-2 text-center text-[11px] leading-5 text-slate-400">
        {APP_INFO.name} Mobile · versi {APP_INFO.version}
        <br />
        oleh {APP_INFO.publisher} · {APP_INFO.tagline}
        <br />© {APP_INFO.year} {APP_INFO.publisher}. All rights reserved.
      </p>
    </div>
  );
}
