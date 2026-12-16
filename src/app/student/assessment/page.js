"use client";

import { useEffect, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import TryoutAccessGuard from "@/components/student/tryout-access-guard";
import PortalHeader from "@/components/portal-header";
import DashboardBreadcrumb from "@/components/dashboard-breadcrumb";
import { getSubjectSessionConflict, getSubjectSessionError } from "@/lib/student/subject-session";
import { supabase } from "@/lib/supabase";

export default function StudentAssessmentPage() {
  const router = useRouter();
  const [profile, setProfile] = useState(null);
  const [subjects, setSubjects] = useState([]);
  const [selectedCode, setSelectedCode] = useState("");
  const [loading, setLoading] = useState(true);
  const [starting, setStarting] = useState(false);
  const [signingOut, setSigningOut] = useState(false);
  const [error, setError] = useState("");
  const [conflict, setConflict] = useState(null);

  useEffect(() => {
    let mounted = true;

    async function load() {
      try {
        const { data: userData, error: userError } = await supabase.auth.getUser();
        if (userError) throw userError;
        if (!userData?.user) {
          router.replace("/");
          return;
        }

        const [{ data: profileData, error: profileError }, { data: subjectsData, error: subjectsError }] =
          await Promise.all([
            supabase
              .from("profiles")
              .select("full_name, education_level, is_managed")
              .eq("id", userData.user.id)
              .maybeSingle(),
            supabase.rpc("get_student_assessment_subjects"),
          ]);

        if (profileError) throw profileError;
        if (subjectsError) throw subjectsError;
        if (!mounted) return;

        const list = Array.isArray(subjectsData) ? subjectsData : [];
        setProfile(profileData || { full_name: userData.user.email?.split("@")[0] || "Siswa" });
        setSubjects(list);
      } catch (err) {
        if (mounted) {
          setError(err?.message || "Daftar mata pelajaran penilaian awal belum berhasil dimuat.");
        }
      } finally {
        if (mounted) setLoading(false);
      }
    }

    void load();
    return () => {
      mounted = false;
    };
  }, [router]);

  const selectedSubject = subjects.find((item) => item.subject_code === selectedCode) || null;
  const canStart = Boolean(selectedSubject) && !loading && !starting;

  async function handleSignOut() {
    setSigningOut(true);
    await supabase.auth.signOut();
    router.replace("/");
  }

  async function handleStart() {
    if (!selectedSubject || starting) return;
    setStarting(true);
    setError("");
    setConflict(null);

    try {
      const { data, error: rpcError } = await supabase.rpc("start_student_assessment", {
        p_subject_code: selectedSubject.subject_code,
      });
      if (rpcError) throw rpcError;

      const foundConflict = getSubjectSessionConflict(data);
      if (foundConflict) {
        setConflict(foundConflict);
        return;
      }

      if (!data?.attempt_id) {
        throw new Error("Server tidak mengembalikan sesi penilaian awal.");
      }

      router.push(`/student/challenge?attemptId=${encodeURIComponent(data.attempt_id)}`);
    } catch (err) {
      setError(getSubjectSessionError(err, "Penilaian awal belum berhasil dimulai. Silakan coba kembali."));
    } finally {
      setStarting(false);
    }
  }

  return (
    <TryoutAccessGuard>
      <main className="min-h-screen bg-slate-50 text-slate-800">
        <PortalHeader
          displayName={profile?.full_name || "Siswa"}
          isManaged={profile?.is_managed}
          signingOut={signingOut}
          onSignOut={handleSignOut}
        />

        <div className="mx-auto max-w-6xl px-5 py-8 lg:px-8">
          <DashboardBreadcrumb current="Penilaian Awal" />

          {/* PAGE TITLE */}
          <section className="mb-8">
            <h2 className="mt-2 text-2xl font-extrabold tracking-tight text-slate-950 sm:text-3xl">
              Penilaian Awal
            </h2>

            <p className="mt-3 max-w-3xl text-sm leading-6 text-slate-600 sm:text-base">
              Ukur kemampuanmu saat ini
            </p>
          </section>

          {/* PILIH MATA PELAJARAN */}
          <section className="mb-7 rounded-xl border border-slate-200 bg-white p-5 shadow-sm sm:p-6">
            <div>
              <div className="flex flex-wrap items-center justify-between gap-3">
                <div>
                  <h4 className="font-bold text-slate-900">
                    Pilih Mata Pelajaran
                  </h4>
                  <p className="mt-1 text-sm text-slate-500">
                    Pilih mata pelajaran yang belum pernah dinilai untuk memetakan penguasaan materi dan mendapatkan rekomendasi belajar.
                  </p>
                </div>
              </div>

              {loading ? (
                <p role="status" className="mt-4 text-sm text-slate-500">
                  Memuat mata pelajaran…
                </p>
              ) : subjects.length > 0 ? (
                <div className="mt-4 grid gap-3 sm:grid-cols-2" role="radiogroup" aria-label="Mata pelajaran">
                  {subjects.map((subject, index) => {
                    const checked = selectedCode === subject.subject_code;

                    return (
                      <label
                        key={subject.subject_code}
                        className={`flex cursor-pointer items-center gap-4 rounded-xl border-2 p-4 transition ${
                          checked
                            ? "border-blue-600 bg-blue-50"
                            : "border-slate-200 bg-white hover:border-blue-300"
                        }`}
                      >
                        <input
                          type="radio"
                          name="assessment-subject"
                          checked={checked}
                          onChange={() => {
                            setSelectedCode(subject.subject_code);
                            setError("");
                            setConflict(null);
                          }}
                          className="h-5 w-5 accent-blue-700"
                        />

                        <div className="flex-1">
                          <p className="font-bold text-slate-900">
                            {subject.name}
                          </p>
                          <p className="mt-1 text-xs font-semibold text-slate-500">
                            {checked ? "DIPILIH" : "BELUM DIPILIH"}
                          </p>
                        </div>

                        <span className="flex h-9 w-9 items-center justify-center rounded-lg bg-blue-100 font-bold text-blue-700">
                          {index + 1}
                        </span>
                      </label>
                    );
                  })}
                </div>
              ) : (
                <div className="mt-4 rounded-lg bg-emerald-50 p-4 text-sm text-emerald-800">
                  Semua mata pelajaran untuk jenjangmu sudah memiliki hasil Penilaian Awal.{" "}
                  <Link href="/student" className="font-bold underline">
                    Kembali ke Dashboard
                  </Link>
                </div>
              )}
            </div>
          </section>

          {/* RINGKASAN */}
          <section className="rounded-xl border border-slate-200 bg-white p-5 shadow-sm sm:p-6">
            <h3 className="text-lg font-bold text-slate-900">
              Ringkasan Konfigurasi
            </h3>

            <div className="mt-5 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              <div className="rounded-lg bg-slate-50 p-4">
                <p className="text-xs text-slate-500">Mata Pelajaran</p>
                <p className="mt-2 font-bold text-slate-900">
                  {selectedSubject?.name || "Belum dipilih"}
                </p>
              </div>

              <div className="rounded-lg bg-slate-50 p-4">
                <p className="text-xs text-slate-500">Jumlah Soal</p>
                <p className="mt-2 font-bold text-slate-900">
                  {selectedSubject ? "Maks. 30 soal" : "—"}
                </p>
              </div>

              <div className="rounded-lg bg-slate-50 p-4">
                <p className="text-xs text-slate-500">Durasi</p>
                <p className="mt-2 font-bold text-slate-900">
                  Tidak ada batas waktu
                </p>
              </div>
            </div>

            {conflict && (
              <div role="status" className="mt-5 rounded-lg bg-amber-50 p-4 text-sm text-amber-900">
                <p>{conflict.message}</p>
                {conflict.href && (
                  <Link href={conflict.href} className="mt-3 inline-block font-bold underline">
                    {conflict.label || "Lanjutkan sesi aktif"}
                  </Link>
                )}
              </div>
            )}
            {error && <p role="alert" className="mt-5 text-sm text-red-700">{error}</p>}
            <button
              type="button"
              disabled={!canStart}
              onClick={handleStart}
              className="mt-5 w-full rounded-xl bg-blue-700 px-5 py-3.5 text-sm font-bold text-white hover:bg-blue-800 disabled:cursor-not-allowed disabled:bg-slate-300"
            >
              {starting ? "Menyiapkan Penilaian Awal..." : "Mulai Penilaian Awal"}
            </button>
          </section>
        </div>
      </main>
    </TryoutAccessGuard>
  );
}
