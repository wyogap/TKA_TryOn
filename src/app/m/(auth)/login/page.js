"use client";

import { useRef, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { Eye, EyeOff } from "lucide-react";
import { supabase } from "@/lib/supabase";
import BrandLogo from "@/components/brand-logo";

function errorMessage(error) {
  const message = String(error?.message || "");
  if (/email not confirmed/i.test(message)) return "Email belum diverifikasi. Cek inbox dan folder spam.";
  if (/invalid login credentials/i.test(message)) return "Email atau kata sandi salah.";
  return message || "Masuk belum berhasil. Coba lagi.";
}

export default function MobileLogin() {
  const router = useRouter();
  const [show, setShow] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const lock = useRef(false);

  async function submit(event) {
    event.preventDefault();
    if (lock.current) return;
    const values = Object.fromEntries(new FormData(event.currentTarget));
    lock.current = true;
    setBusy(true);
    setError("");
    try {
      const { error: signInError } = await supabase.auth.signInWithPassword({
        email: String(values.email || "").trim(),
        password: String(values.password || ""),
      });
      if (signInError) throw signInError;
      router.replace("/m/beranda");
    } catch (caught) {
      setError(errorMessage(caught));
    } finally {
      lock.current = false;
      setBusy(false);
    }
  }

  return (
    <main className="min-h-0 flex-1 overflow-y-auto px-6 pb-8 pt-[max(env(safe-area-inset-top),32px)]">
      <div className="mx-auto flex min-h-full max-w-sm flex-col justify-center gap-5">
        <div className="text-center">
          <BrandLogo className="mx-auto h-[90px] w-[90px]" priority />
          <h1 className="mt-2 text-2xl font-extrabold">TKA TryOut</h1>
          <p className="mt-1 text-sm text-slate-500">by TemanSiswa.Com</p>
        </div>

        <form onSubmit={submit} className="space-y-3">
          <fieldset disabled={busy} className="space-y-3">
            <label className="block text-sm font-semibold">
              Email
              <input
                name="email"
                type="email"
                inputMode="email"
                autoComplete="email"
                required
                className="mt-1 w-full rounded-2xl border border-slate-200 bg-white px-4 py-3 text-base outline-none focus:border-indigo-500"
              />
            </label>
            <label className="block text-sm font-semibold">
              Kata sandi
              <span className="relative mt-1 block">
                <input
                  name="password"
                  type={show ? "text" : "password"}
                  autoComplete="current-password"
                  required
                  className="w-full rounded-2xl border border-slate-200 bg-white px-4 py-3 pr-12 text-base outline-none focus:border-indigo-500"
                />
                <button
                  type="button"
                  onClick={() => setShow((value) => !value)}
                  aria-label={show ? "Sembunyikan kata sandi" : "Tampilkan kata sandi"}
                  className="absolute inset-y-0 right-0 grid w-12 place-items-center text-slate-500"
                >
                  {show ? <EyeOff size={18} /> : <Eye size={18} />}
                </button>
              </span>
            </label>
          </fieldset>
          {error && (
            <p role="alert" className="rounded-xl bg-rose-50 px-3 py-2 text-sm text-rose-700">
              {error}
            </p>
          )}
          <button
            type="submit"
            disabled={busy}
            className="w-full rounded-full bg-indigo-600 px-5 py-3 text-base font-bold text-white disabled:opacity-60"
          >
            {busy ? "Memproses…" : "Masuk"}
          </button>
        </form>

        <Link
          href="/m/register"
          className="rounded-full border-2 border-indigo-600 px-5 py-3 text-center text-base font-bold text-indigo-600 dark:border-indigo-400 dark:text-indigo-300"
        >
          Daftar akun baru
        </Link>
      </div>
    </main>
  );
}
