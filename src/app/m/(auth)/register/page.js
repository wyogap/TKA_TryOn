"use client";

import { useEffect, useRef, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { Eye, EyeOff } from "lucide-react";
import { supabase } from "@/lib/supabase";
import { educationLevels, registrationEducationLevel } from "@/lib/student/registration.mjs";
import { text } from "@/lib/school/onboarding.mjs";

const inputClass =
  "mt-1 w-full rounded-2xl border border-slate-200 bg-white px-4 py-3 text-base outline-none focus:border-indigo-500";

function PasswordField({ name, label, autoComplete }) {
  const [show, setShow] = useState(false);
  return (
    <label className="block text-sm font-semibold">
      {label}
      <span className="relative mt-1 block">
        <input
          name={name}
          type={show ? "text" : "password"}
          autoComplete={autoComplete}
          minLength={8}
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
  );
}

export default function MobileRegister() {
  const router = useRouter();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");

  useEffect(() => {
    if (!notice) return;
    const timer = setTimeout(() => {
      setNotice("");
    }, 3500);
    return () => clearTimeout(timer);
  }, [notice]);
  const lock = useRef(false);

  async function submit(event) {
    event.preventDefault();
    if (lock.current) return;
    const values = Object.fromEntries(new FormData(event.currentTarget));
    setError("");
    try {
      const name = text(values.full_name, "Nama lengkap", 2, 160);
      const educationLevel = registrationEducationLevel({ level: null }, values.education_level);
      if (String(values.password).length < 8) throw new Error("Kata sandi minimal 8 karakter.");
      if (values.password !== values.confirm_password) throw new Error("Konfirmasi kata sandi tidak sama.");
      lock.current = true;
      setBusy(true);
      const { data, error: signUpError } = await supabase.auth.signUp({
        email: String(values.email).trim(),
        password: values.password,
        options: {
          data: { full_name: name, education_level: educationLevel, registration_method: "independent" },
          emailRedirectTo: window.location.origin,
        },
      });
      if (signUpError) throw signUpError;
      setNotice("Pendaftaran berhasil dikirim. Cek emailmu untuk konfirmasi akun, lalu masuk.");
      if (data.session && data.user?.email_confirmed_at) router.replace("/m/beranda");
    } catch (caught) {
      setError(caught.message || "Pendaftaran belum berhasil.");
    } finally {
      lock.current = false;
      setBusy(false);
    }
  }

  return (
    <main className="min-h-0 flex-1 overflow-y-auto px-6 pb-8 pt-[max(env(safe-area-inset-top),24px)]">
      <div className="mx-auto max-w-sm space-y-4">
        <Link href="/m/login" className="inline-block py-2 text-sm font-semibold text-indigo-600 dark:text-white">
          ← Kembali
        </Link>
        <h1 className="text-2xl font-extrabold">Daftar akun</h1>

        <form onSubmit={submit} className="space-y-3">
          <fieldset disabled={busy} className="space-y-3">
            <label className="block text-sm font-semibold">
              Nama lengkap
              <input name="full_name" autoComplete="name" minLength={2} maxLength={160} required className={inputClass} />
            </label>
            <label className="block text-sm font-semibold">
              Email
              <input name="email" type="email" inputMode="email" autoComplete="email" required className={inputClass} />
            </label>
            <PasswordField name="password" label="Kata sandi" autoComplete="new-password" />
            <PasswordField name="confirm_password" label="Ulangi kata sandi" autoComplete="new-password" />
            <label className="block text-sm font-semibold">
              Jenjang pendidikan
              <select name="education_level" required defaultValue="" className={inputClass}>
                <option value="" disabled>
                  Pilih jenjang
                </option>
                {educationLevels.map((level) => (
                  <option key={level.value} value={level.value}>
                    {level.label}
                  </option>
                ))}
              </select>
            </label>
          </fieldset>
          {(error || notice) && (
            <div
              role={error ? "alert" : "status"}
              aria-live="polite"
              className="pointer-events-none fixed inset-x-0 bottom-[calc(env(safe-area-inset-bottom)+4.5rem)] z-[110] flex justify-center px-4"
            >
              <div
                className={`pointer-events-auto flex items-center gap-3 rounded-2xl border px-4 py-2.5 text-sm font-bold shadow-xl backdrop-blur-sm ${
                  error
                    ? "border-rose-300 bg-rose-50/95 text-rose-700 dark:border-rose-700 dark:bg-rose-950/95 dark:text-rose-200"
                    : "border-emerald-300 bg-emerald-50/95 text-emerald-700 dark:border-emerald-700 dark:bg-emerald-950/95 dark:text-emerald-200"
                }`}
              >
                <span>{error || notice}</span>
                {error && (
                  <button
                    type="button"
                    onClick={() => setError("")}
                    aria-label="Tutup"
                    className="shrink-0 rounded-lg px-1.5 py-0.5 text-xs font-extrabold hover:bg-rose-200/60 dark:hover:bg-rose-900/60"
                  >
                    ✕
                  </button>
                )}
              </div>
            </div>
          )}
          <button
            type="submit"
            disabled={busy}
            className="w-full rounded-full bg-indigo-600 px-5 py-3 text-base font-bold text-white disabled:opacity-60"
          >
            {busy ? "Memproses…" : "Daftar"}
          </button>
        </form>
        <p className="text-center text-sm text-slate-500">
          Sudah punya akun?{" "}
          <Link href="/m/login" className="font-bold text-indigo-600 dark:text-white">
            Masuk
          </Link>
        </p>
      </div>
    </main>
  );
}
