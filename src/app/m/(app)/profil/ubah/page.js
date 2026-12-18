"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { ChevronLeft } from "lucide-react";
import { supabase } from "@/lib/supabase";
import { educationLevels } from "@/lib/student/registration.mjs";
import { useMobileUser } from "@/components/m/mobile-guard";
import { Notice } from "@/components/m/ui";
import {
  AVATAR_BUCKET,
  AVATAR_TYPES,
  avatarExtension,
  avatarPathOf,
  canEditProfile,
  initialsOf,
  profileChecklist,
  profileRpcArgs,
  validateAvatarFile,
  validateProfileForm,
} from "@/lib/m/profile.mjs";

const inputClass = "mt-1 w-full rounded-2xl border border-slate-200 bg-white px-4 py-3 text-base outline-none focus:border-indigo-500";
const EMPTY = { full_name: "", nickname: "", avatar_url: "", education_level: "", nisn: "", email: "", wa_number: "" };

export default function MobileProfileEdit() {
  const { user, profile, reload } = useMobileUser();
  const [form, setForm] = useState(EMPTY);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [avatarBusy, setAvatarBusy] = useState(false);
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
  const userId = user?.id ?? null;
  const email = user?.email || "";
  const editable = canEditProfile(profile);

  useEffect(() => {
    if (!userId) return undefined;
    let active = true;
    async function load() {
      const { data, error: loadError } = await supabase
        .from("profiles")
        .select("full_name, nickname, avatar_url, education_level, nisn, wa_number")
        .eq("id", userId)
        .maybeSingle();
      if (!active) return;
      if (loadError) setError(loadError.message || "Profil belum berhasil dimuat.");
      else {
        setForm({
          full_name: data?.full_name || "",
          nickname: data?.nickname || "",
          avatar_url: data?.avatar_url || "",
          education_level: data?.education_level || "",
          nisn: data?.nisn ? String(data.nisn).trim() : "",
          email,
          wa_number: data?.wa_number || "",
        });
      }
      setLoading(false);
    }
    void load();
    return () => {
      active = false;
    };
  }, [userId, email]);

  const checklist = useMemo(() => profileChecklist(form), [form]);
  const complete = checklist.every((item) => item.done);
  const busy = saving || avatarBusy;

  function update(name) {
    return (event) => {
      const value = event.target.value;
      setNotice("");
      setForm((previous) => ({ ...previous, [name]: value }));
    };
  }

  async function changeAvatar(event) {
    const file = event.target.files?.[0];
    event.target.value = "";
    if (!file || !userId) return;
    const invalid = validateAvatarFile(file);
    if (invalid) {
      setError(invalid);
      return;
    }
    setError("");
    setNotice("");
    setAvatarBusy(true);
    try {
      const path = `${userId}/${Date.now()}.${avatarExtension(file.type)}`;
      const { error: uploadError } = await supabase.storage.from(AVATAR_BUCKET).upload(path, file, { cacheControl: "3600", upsert: true });
      if (uploadError) throw uploadError;
      const { data } = supabase.storage.from(AVATAR_BUCKET).getPublicUrl(path);
      const previousPath = avatarPathOf(form.avatar_url);
      setForm((previous) => ({ ...previous, avatar_url: data.publicUrl }));
      setNotice("Foto berhasil diunggah. Tekan Simpan untuk menyimpan perubahan.");
      if (previousPath && previousPath !== path) await supabase.storage.from(AVATAR_BUCKET).remove([previousPath]);
    } catch (caught) {
      setError(caught.message || "Foto belum berhasil diunggah.");
    } finally {
      setAvatarBusy(false);
    }
  }

  async function submit(event) {
    event.preventDefault();
    if (lock.current) return;
    const invalid = validateProfileForm(form);
    if (invalid) {
      setError(invalid);
      return;
    }
    lock.current = true;
    setSaving(true);
    setError("");
    setNotice("");
    try {
      const { data, error: rpcError } = await supabase.rpc("update_student_profile", profileRpcArgs(form));
      if (rpcError) throw rpcError;
      setForm((previous) => ({
        ...previous,
        full_name: data?.full_name ?? previous.full_name,
        nickname: data?.nickname ?? previous.nickname,
        avatar_url: data?.avatar_url ?? previous.avatar_url,
        education_level: data?.education_level ?? previous.education_level,
        nisn: data?.nisn ?? previous.nisn,
        wa_number: data?.wa_number ?? previous.wa_number,
      }));
      setNotice(
        data?.profile_completed
          ? "Profil tersimpan dan sudah lengkap."
          : "Profil tersimpan.",
      );
      void reload();
    } catch (caught) {
      setError(caught.message || "Profil belum berhasil disimpan.");
    } finally {
      lock.current = false;
      setSaving(false);
    }
  }

  return (
    <div className="space-y-4">
      <Link href="/m/profil" className="flex min-h-11 items-center gap-1 text-sm font-bold text-indigo-600 dark:text-white">
        <ChevronLeft size={18} aria-hidden="true" />
        Perbarui Profil
      </Link>

      {!editable && <Notice tone="info">Data profil siswa binaan sekolah dikelola oleh sekolah dan tidak dapat diubah dari aplikasi.</Notice>}
      {loading && <p role="status" className="py-8 text-center text-sm text-slate-500">Memuat profil…</p>}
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

      {!loading && (
        <>
          {!complete && (
            <div className="rounded-3xl border border-amber-200 bg-amber-50 p-3.5 text-sm text-amber-900">
              <p className="font-bold">Profil belum lengkap</p>
              <ul className="mt-1 grid grid-cols-2 gap-1 text-xs">
                {checklist.map((item) => (
                  <li key={item.label}>
                    <span aria-hidden="true" className="font-bold">{item.done ? "✓" : "○"}</span> {item.label}
                  </li>
                ))}
              </ul>
            </div>
          )}

          <form onSubmit={submit} aria-busy={busy} className="space-y-3">
            <fieldset disabled={busy || !editable} className="space-y-3">
              <div className="flex items-center gap-4">
                <span className="grid size-20 shrink-0 place-items-center overflow-hidden rounded-full bg-indigo-100 text-xl font-extrabold text-indigo-700">
                  {form.avatar_url ? (
                    // eslint-disable-next-line @next/next/no-img-element
                    <img src={form.avatar_url} alt={`Foto ${form.full_name || "siswa"}`} className="h-full w-full object-cover" />
                  ) : (
                    <span aria-hidden="true">{initialsOf(form.full_name)}</span>
                  )}
                </span>
                <div className="min-w-0">
                  <label htmlFor="avatar_file" className="block text-sm font-semibold">Foto profil</label>
                  <input
                    id="avatar_file"
                    type="file"
                    accept={AVATAR_TYPES.join(",")}
                    onChange={changeAvatar}
                    className="mt-1 block w-full text-xs text-slate-600 file:mr-2 file:min-h-10 file:rounded-xl file:border-0 file:bg-indigo-600 file:px-3 file:text-xs file:font-bold file:text-white"
                  />
                  <p className="mt-1 text-[11px] text-slate-500">PNG, JPG, atau WEBP · maks. 2 MB{avatarBusy ? " · mengunggah…" : ""}</p>
                </div>
              </div>

              <label className="block text-sm font-semibold">
                Nama lengkap
                <input value={form.full_name} onChange={update("full_name")} autoComplete="name" minLength={2} maxLength={160} required className={inputClass} />
              </label>
              <label className="block text-sm font-semibold">
                Nama panggilan
                <input value={form.nickname} onChange={update("nickname")} maxLength={50} placeholder="Contoh: Aisha" className={inputClass} />
              </label>
              <label className="block text-sm font-semibold">
                Jenjang pendidikan
                <select value={form.education_level} onChange={update("education_level")} className={inputClass}>
                  <option value="">Pilih jenjang…</option>
                  {educationLevels.map((level) => (
                    <option key={level.value} value={level.value}>{level.label}</option>
                  ))}
                </select>
              </label>
              <label className="block text-sm font-semibold">
                NISN
                <input value={form.nisn} onChange={update("nisn")} inputMode="numeric" maxLength={10} placeholder="10 digit angka (opsional)" className={inputClass} />
              </label>
              <label className="block text-sm font-semibold">
                Nomor WhatsApp
                <input value={form.wa_number} onChange={update("wa_number")} type="tel" autoComplete="tel" placeholder="0812xxxxxxxx" className={inputClass} />
                <span className="mt-1 block text-[11px] font-normal text-slate-500">Dinormalisasi menjadi format +62 saat disimpan.</span>
              </label>
              <div className="rounded-2xl border border-slate-200 bg-slate-50 p-3 text-sm">
                <p className="text-xs font-semibold text-slate-500">Email akun</p>
                <p className="break-all font-bold">{form.email || "-"}</p>
                <p className="text-[11px] text-slate-500">Email tidak dapat diubah dari aplikasi.</p>
              </div>
              <button type="submit" className="w-full rounded-full bg-indigo-600 px-5 py-3.5 text-base font-bold text-white disabled:opacity-60">
                {saving ? "Menyimpan…" : "Simpan Perubahan"}
              </button>
            </fieldset>
          </form>
        </>
      )}
    </div>
  );
}
