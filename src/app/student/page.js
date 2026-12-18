"use client";

import Link from "next/link";
import Image from "next/image";
import { useCallback, useEffect, useMemo, useState, useSyncExternalStore } from "react";
import { Zap } from "lucide-react";
import { useRouter } from "next/navigation";
import { supabase } from "@/lib/supabase";
import { getTimeGreeting } from "@/lib/student/greeting.mjs";
import { formatWhatsAppMessage } from "@/lib/student/whatsapp-message.mjs";
import PortalHeader from "@/components/portal-header";
import StudentActionTables from "@/components/student/action-tables";
import DeepeningTopics from "@/components/student/deepening-topics";
import { HISTORY_ALL_LIMIT, filterCompletedHistoryRows, getHistoryPage, getHistoryTypeLabel } from "@/lib/student/history.mjs";

function subscribeToClock(onChange) {
  const timer = window.setInterval(onChange, 30_000);
  window.addEventListener("focus", onChange);
  document.addEventListener("visibilitychange", onChange);
  return () => {
    window.clearInterval(timer);
    window.removeEventListener("focus", onChange);
    document.removeEventListener("visibilitychange", onChange);
  };
}

const getGreetingSnapshot = () => getTimeGreeting();
const getServerGreetingSnapshot = () => "Selamat Datang";

// Paket langganan; kini menyatu di dashboard siswa sebagai panel "langganan".
const plans = [
  {
    name: "Siswa Mandiri",
    action: "Aktifkan Sekarang",
    messageSetting: "WA_MSG_SISWA",
    price: "Rp49.000",
    suffix: "sekali bayar sampai lulus",
    tone: "blue",
    features: [
      "Simulasi TKA berbasis CBT",
      "Latihan soal sesuai jenjang",
      "Riwayat hasil dan review jawaban",
      "Rekomendasi belajar dari hasil pengerjaan",
    ],
  },
  {
    name: "Sekolah",
    action: "Aktifkan Sekarang",
    messageSetting: "WA_MSG_SEKOLAH",
    price: "Rp25.000",
    suffix: "per siswa",
    tone: "blue",
    features: [
      "Dashboard sekolah dan pengelolaan siswa",
      "Jadwal try-out bersama",
      "Penugasan latihan dengan batas waktu",
      "Monitoring hasil belajar dan peringkat",
    ],
  },
];

function normalizeWhatsAppNumber(value) {
  const digits = String(value || "").replace(/\D/g, "");
  if (!digits) return "";
  // 08xx -> 628xx agar valid untuk tautan wa.me.
  if (digits.startsWith("0")) return `62${digits.slice(1)}`;
  return digits;
}

async function openActivationWhatsApp(plan) {
  // Ambil nomor dan pesan dari tabel settings lewat RPC get_setting.
  const [{ data: numberData }, { data: messageData }] = await Promise.all([
    supabase.rpc("get_setting", { p_name: "WA_NUMBER" }),
    supabase.rpc("get_setting", { p_name: plan.messageSetting }),
  ]);

  const number = normalizeWhatsAppNumber(numberData);

  // Setting nomor WA belum tersedia; tidak melakukan apa-apa.
  if (!number) return;

  const { data: userData, error: userError } = await supabase.auth.getUser();
  if (userError || !userData?.user) return;
  const { data: profileData, error: profileError } = await supabase
    .from("profiles")
    .select("*")
    .eq("id", userData.user.id)
    .maybeSingle();
  if (profileError) return;
  const message = formatWhatsAppMessage(messageData, {
    ...profileData,
    email: userData.user.email || "",
  }).trim();

  const url = `https://wa.me/${number}${
    message ? `?text=${encodeURIComponent(message)}` : ""
  }`;
  window.open(url, "_blank", "noopener,noreferrer");
}

export function SubscriptionPlans() {
  return (
    <div className="grid gap-6 md:grid-cols-2">
      {plans.map((plan) => (
        <article key={plan.name} className={`border p-6 sm:p-8 ${plan.tone === "blue" ? "rounded-xl border-slate-300 bg-white text-slate-900 dark:border-slate-700 dark:bg-slate-900 dark:text-slate-100" : "rounded-xl border-slate-300 bg-slate-900 text-white dark:border-slate-700"}`}>
          <p className={`text-sm font-bold ${plan.tone === "blue" ? "text-blue-700 dark:text-blue-400" : "text-blue-200"}`}>{plan.name}</p>
          <div className="mt-4 flex flex-wrap items-baseline gap-2">
            <span className="text-4xl font-black">{plan.price}</span>
            <span className={`text-sm ${plan.tone === "blue" ? "text-slate-500 dark:text-slate-400" : "text-slate-300"}`}>{plan.suffix}</span>
          </div>
          <ul className={`mt-7 space-y-3 text-sm ${plan.tone === "blue" ? "text-slate-600 dark:text-slate-300" : "text-slate-200"}`}>
            {plan.features.map((feature) => <li key={feature} className="flex gap-3"><span className="font-bold text-blue-400" aria-hidden="true">✓</span><span>{feature}</span></li>)}
          </ul>
          <button
            type="button"
            onClick={() => openActivationWhatsApp(plan)}
            className={`mt-8 block w-full rounded-lg px-5 py-3 text-center text-sm font-bold ${plan.tone === "blue" ? "bg-blue-700 text-white hover:bg-blue-800" : "bg-white text-slate-900 hover:bg-blue-50"}`}
          >
            {plan.action}
          </button>
        </article>
      ))}
    </div>
  );
}

const services = [
  {
    code: "mapadventure",
    title: "Petualangan Peta",
    description: "Jelajahi pulau materi, latihan, dan tantangan dengan peralatan belajar.",
    status: "MULAI PETUALANGAN",
    href: "/student/mapadventure",
    theme: "game",
    cardClass: "bg-gradient-to-br from-[#2563eb] via-[#3b4cca] to-[#5b21b6] text-white shadow-lg shadow-indigo-900/20",
    buttonClass: "bg-gradient-to-b from-[#f59e0b] via-[#d97706] to-[#b45309] text-white border border-[#fbbf24]/70 shadow-[0_4px_12px_rgba(0,0,0,0.3),inset_0_1px_0_rgba(255,255,255,0.45)] hover:brightness-105 focus-visible:ring-amber-300",
    image: "/gamification-mapadventure.png",
    imageClass: "right-1 bottom-9 h-36 sm:h-40",
  },
  {
    code: "virtualpet",
    title: "Sahabat Virtual",
    description: "Adopsi dan rawat sahabat belajarmu.",
    status: "KUNJUNGI PELIHARAAN",
    href: "/student/virtualpet",
    theme: "game",
    cardClass: "bg-gradient-to-br from-[#1d8a78] via-[#1b8d63] to-[#15803d] text-white shadow-lg shadow-emerald-950/20",
    buttonClass: "bg-gradient-to-b from-[#fde047] via-[#facc15] to-[#eab308] text-[#1e293b] border border-[#fef08a]/80 shadow-[0_4px_12px_rgba(0,0,0,0.25),inset_0_1px_0_rgba(255,255,255,0.65)] hover:brightness-105 focus-visible:ring-yellow-200",
    image: "/gamification-virtualpet.png",
    imageClass: "right-1 bottom-9 h-32 sm:h-36",
  },
  {
    code: "fightboss",
    title: "Boss Fight",
    description: "Belajar sambil bertarung melawan boss atau bermain bersama teman.",
    status: "MULAI BERTARUNG",
    href: "/student/fightboss",
    theme: "game",
    cardClass: "bg-gradient-to-br from-[#f97316] via-[#dc2626] to-[#581c87] text-white shadow-lg shadow-rose-950/25",
    buttonClass: "bg-gradient-to-r from-[#fde047] from-20% via-[#b91c1c] via-55% to-[#7f1d1d] border border-[#fde047]/50 shadow-[0_4px_12px_rgba(0,0,0,0.35),inset_0_1px_0_rgba(255,255,255,0.4)] hover:brightness-105 focus-visible:ring-orange-300",
    image: "/gamification-bossfight.png",
    imageClass: "right-1 bottom-9 h-32 sm:h-36",
  },
  {
    code: "tryout",
    title: "Simulasi TKA",
    description:
      "Kerjakan simulasi ujian dengan tampilan CBT, batas waktu, navigasi soal, dan mekanisme pengerjaan terstruktur.",
    status: "MULAI SIMULASI",
    href: "/student/tryout",
    buttonClass:
      "bg-sky-400 text-slate-950 hover:bg-sky-500 focus-visible:ring-sky-200",
  },
  {
    code: "exercise",
    title: "Latihan Soal",
    description:
      "Latihan berdasarkan jenjang pendidikan, mata pelajaran, dan kompetensi yang diujikan.",
    status: "MULAI LATIHAN",
    href: "/student/exercise",
    buttonClass:
      "bg-violet-600 text-white hover:bg-violet-700 focus-visible:ring-violet-200",
  },
  {
    code: "review",
    title: "Hasil dan Evaluasi",
    description:
      "Lihat hasil pengerjaan dan identifikasi kompetensi yang perlu ditingkatkan.",
    status: "LIHAT HASIL",
    href: "/student/results",
    buttonClass:
      "bg-cyan-600 text-white hover:bg-cyan-700 focus-visible:ring-cyan-200",
  },
];

function formatAttemptDate(value) {
  if (!value) return "";
  return new Date(value).toLocaleString("id-ID", {
    dateStyle: "medium",
    timeStyle: "short",
  });
}

function getActivityDays() {
  const today = new Date();
  today.setHours(0, 0, 0, 0);
  return Array.from({ length: 10 }, (_, index) => {
    const date = new Date(today);
    date.setDate(today.getDate() - (9 - index));
    return date;
  });
}

function sameCalendarDay(value, date) {
  if (!value) return false;
  const attemptDate = new Date(value);
  return (
    attemptDate.getFullYear() === date.getFullYear() &&
    attemptDate.getMonth() === date.getMonth() &&
    attemptDate.getDate() === date.getDate()
  );
}

function ActivityBadge({ attempts }) {
  const days = useMemo(() => getActivityDays(), []);
  return (
    <section id="activity-badge" className="mb-10" aria-label="Badge aktivitas 10 hari terakhir">
      <div className="mx-auto grid w-full grid-cols-5 gap-x-2 gap-y-5 sm:flex sm:items-start sm:justify-between sm:gap-x-3">
        {days.map((date) => {
          const active = attempts.some((attempt) => sameCalendarDay(attempt.started_at || attempt.created_at || attempt.submitted_at, date));
          const dayLabel = date.toLocaleDateString("id-ID", { weekday: "long" });
          return (
            <div key={date.toISOString()} className="flex min-w-0 flex-1 flex-col items-center gap-2 text-center">
              <span className={`text-[10px] font-extrabold capitalize sm:text-xs ${active ? "text-black" : "text-slate-400"}`}>{dayLabel}</span>
              <span className={`grid size-12 place-items-center rounded-full border-2 bg-white text-2xl text-black transition duration-300 sm:size-14 sm:text-3xl ${active ? "border-orange-400 shadow-lg shadow-orange-100 ring-4 ring-orange-50" : "border-slate-300 bg-transparent text-slate-400"}`} aria-label={`${dayLabel}, ${active ? "ada aktivitas" : "tidak ada aktivitas"}`}>
                <span aria-hidden="true" className={active ? "drop-shadow-[0_2px_2px_rgba(127,29,29,0.35)]" : "grayscale opacity-70"}>🔥</span>
              </span>
              <span className={`text-[10px] font-bold sm:text-xs ${active ? "text-black" : "text-slate-400"}`}>{date.getDate()}</span>
            </div>
          );
        })}
      </div>
      <p className="mt-6 text-center text-sm text-slate-600">
        Ingin mengakses TKA TryOut langsung dari HP tanpa membuka browser?{" "}
        <a
          href="https://tka.temansiswa.com/apk/tka-tryout-release.apk"
          download
          className="font-bold text-blue-600 underline underline-offset-2 hover:text-blue-700"
        >
          Unduh aplikasi Android di sini!
        </a>
      </p>
    </section>
  );
}

export function StudentDashboard({ requireIndependentStudent = false } = {}) {
  const router = useRouter();
  const greeting = useSyncExternalStore(
    subscribeToClock,
    getGreetingSnapshot,
    getServerGreetingSnapshot,
  );
  const [profile, setProfile] = useState(null);
  const [activeAttempts, setActiveAttempts] = useState([]);
  const [assessmentSubjects, setAssessmentSubjects] = useState([]);
  const [history, setHistory] = useState([]);
  const [activityAttempts, setActivityAttempts] = useState([]);
  const [showAllHistory, setShowAllHistory] = useState(false);
  const [historyPage, setHistoryPage] = useState(1);
  const historyPaging = getHistoryPage(history, historyPage);
  const visibleHistory = showAllHistory ? historyPaging.rows : history;
  const [historyLoading, setHistoryLoading] = useState(false);
  const [historyError, setHistoryError] = useState("");
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [signingOut, setSigningOut] = useState(false);
  const [redirecting, setRedirecting] = useState(false);
  const [unsubscribed, setUnsubscribed] = useState(false);
  const [managedActionsVisible, setManagedActionsVisible] = useState(null);

  useEffect(() => {
    let mounted = true;

    async function loadDashboard() {
      let denied = false;

      try {
        const { data: userData, error: userError } =
          await supabase.auth.getUser();
        if (userError) throw userError;
        if (!userData.user) {
          denied = true;
          setRedirecting(true);
          router.replace("/");
          return;
        }

        const { data: profileData, error: profileError } = await supabase
          .from("profiles")
          .select(
            "account_type, is_managed, is_subscribed, full_name, education_level, profile_completed, xp_score",
          )
          .eq("id", userData.user.id)
          .maybeSingle();
        if (profileError) throw profileError;
        if (!mounted) return;
        if (
          requireIndependentStudent &&
          (String(profileData?.account_type || "").toUpperCase() !== "STUDENT" ||
            profileData?.is_managed !== false)
        ) {
          denied = true;
          setRedirecting(true);
          router.replace("/home");
          return;
        }
        // Langganan hanya menentukan penawaran paket, bukan visibilitas dashboard.
        // Akses fitur dan kuota tetap diperiksa di halaman fitur masing-masing.
        setUnsubscribed(profileData?.is_subscribed !== true);

        const [
          { data: attemptsData, error: attemptsError },
          { data: historyData, error: historyError },
          { data: activityData, error: activityError },
          assessmentResult,
        ] = await Promise.all([
          supabase.rpc("get_student_active_attempts"),
          supabase.rpc("get_student_history", { p_limit: 5 }),
          supabase.rpc("get_student_activity", { p_days: 10 }),
          supabase.rpc("get_student_assessment_subjects").then(
            (res) => res,
            () => ({ data: [], error: null }),
          ),
        ]);
        if (attemptsError) throw attemptsError;
        if (historyError) throw historyError;
        if (activityError) throw activityError;
        if (!mounted) return;
        setProfile(
          profileData || {
            full_name: userData.user.email?.split("@")[0] || "Siswa",
          },
        );
        setActiveAttempts(Array.isArray(attemptsData) ? attemptsData : []);
        const isCompletedAttempt = (item) => {
          const status = String(item?.attempt_status ?? item?.status ?? "").trim().toUpperCase();
          return !status || status === "SUBMITTED" || status === "EXPIRED";
        };
        setHistory(
          Array.isArray(historyData)
            ? (historyData.every(isCompletedAttempt) ? historyData : historyData.filter(isCompletedAttempt))
            : [],
        );
        setActivityAttempts(
          Array.isArray(activityData)
            ? activityData
                .filter((d) => d?.active && d?.date)
                .map((d) => ({ submitted_at: `${d.date}T12:00:00+07:00`, status: "SUBMITTED" }))
            : [],
        );
        setAssessmentSubjects(
          !assessmentResult?.error && Array.isArray(assessmentResult?.data)
            ? assessmentResult.data
            : [],
        );
      } catch (err) {
        if (mounted)
          setError(err.message || "Dashboard belum berhasil dimuat.");
      } finally {
        if (mounted && !denied) setLoading(false);
      }
    }

    void loadDashboard();
    return () => {
      mounted = false;
    };
  }, [router, requireIndependentStudent]);

  const initials = useMemo(() => {
    const name = profile?.full_name || "Siswa";
    return (
      name
        .split(/\s+/)
        .filter(Boolean)
        .slice(0, 2)
        .map((part) => part[0])
        .join("")
        .toUpperCase() || "S"
    );
  }, [profile]);

  async function toggleHistory() {
    if (historyLoading) return;
    const nextShowAll = !showAllHistory;
    setHistoryLoading(true);
    setHistoryError("");
    try {
      const { data, error: requestError } = await supabase.rpc(
        "get_student_history",
        {
          p_limit: nextShowAll ? HISTORY_ALL_LIMIT : 5,
        },
      );
      if (requestError) throw requestError;
      if (!Array.isArray(data))
        throw new Error("Respons riwayat server tidak valid.");
      setHistory(filterCompletedHistoryRows(data));
      setHistoryPage(1);
      setShowAllHistory(nextShowAll);
    } catch (err) {
      setHistoryError(err.message || "Riwayat belum berhasil dimuat.");
    } finally {
      setHistoryLoading(false);
    }
  }

  const handleManagedActionsVisibility = useCallback((visible) => {
    setManagedActionsVisible(visible);
  }, []);

  async function handleSignOut() {
    setSigningOut(true);
    await supabase.auth.signOut();
    router.replace("/");
  }

  if (redirecting) {
    // Jangan pernah merender isi dashboard saat akun tidak berhak mengaksesnya.
    return (
      <main className="grid min-h-screen place-items-center bg-slate-50">
        <p role="status" className="font-semibold text-slate-600">Mengalihkan…</p>
      </main>
    );
  }

  if (loading) {
    return (
      <main className="grid min-h-screen place-items-center bg-slate-50">
        <p className="font-semibold text-slate-600">Memuat ruang belajar…</p>
      </main>
    );
  }

  return (
    <main className="min-h-screen bg-slate-50 text-slate-800">
      <PortalHeader
        displayName={profile?.full_name || "Siswa"}
        isManaged={profile?.is_managed}
        signingOut={signingOut}
        onSignOut={handleSignOut}
      />

      <div className="mx-auto max-w-7xl px-5 py-8 lg:px-8">
        {error && (
          <div
            role="alert"
            aria-live="assertive"
            className="mb-6 rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-800"
          >
            {error}
          </div>
        )}

        <section id="greeting" className="mb-10 scroll-mt-28">
          <div className="mb-5">
            <h2 className="mt-2 text-2xl font-extrabold tracking-tight text-slate-950 sm:text-3xl">
              {greeting}, {profile?.full_name || "Siswa"} 👋{" "}
              <span
                aria-label={`XP Score ${Number(profile?.xp_score ?? 0).toLocaleString("id-ID")}`}
                className="ml-1 inline-flex items-center gap-1.5 whitespace-nowrap rounded-full border border-amber-300 bg-amber-50 px-3 py-1 align-middle text-xs font-extrabold tracking-normal text-amber-800 shadow-xs sm:text-sm"
              >
                <Zap className="h-3.5 w-3.5 fill-amber-500 text-amber-600 sm:h-4 sm:w-4" aria-hidden="true" />
                <span>{Number(profile?.xp_score ?? 0).toLocaleString("id-ID")} XP</span>
              </span>
            </h2>
            <p
              id="quote"
              className="mt-2 text-sm leading-6 text-slate-600 sm:text-base"
            >
              {unsubscribed
                ? "Ayo berlangganan untuk bisa menggunakan semua fitur. Daftar satu sekolah, lebih murah dan lebih banyak fitur."
                : "Lanjutkan latihan, kerjakan simulasi, dan pantau perkembangan belajarmu."}
            </p>
          </div>
        </section>

        {unsubscribed && (
          <section id="langganan" className="mb-10 scroll-mt-28">
            <SubscriptionPlans />
          </section>
        )}

        <ActivityBadge attempts={activityAttempts} />

        {((profile?.is_managed !== true &&
            profile?.profile_completed !== true) ||
          (profile?.is_managed === true && managedActionsVisible !== false)) && (
          <section id="action" hidden className="mb-10 scroll-mt-28">
            {profile?.is_managed === true ? (
            <StudentActionTables onVisibilityChange={handleManagedActionsVisibility} />
          ) : (
            <div className="mt-4">
              <Link
                id="profile-link"
                href="/student/profile"
                className="group relative inline-flex min-h-14 items-center gap-3 overflow-hidden rounded-full bg-gradient-to-r from-red-500 via-rose-500 to-orange-400 px-7 py-4 text-base font-extrabold text-white shadow-lg shadow-red-200/70 ring-2 ring-white/70 transition duration-300 hover:-translate-y-0.5 hover:from-red-600 hover:via-rose-600 hover:to-orange-500 hover:shadow-xl hover:shadow-red-300/70 focus:outline-none focus:ring-4 focus:ring-red-200"
              >
                <span className="pointer-events-none absolute inset-0 -translate-x-full bg-gradient-to-r from-transparent via-white/30 to-transparent transition-transform duration-700 ease-out group-hover:translate-x-full" aria-hidden="true" />
                <span className="relative grid size-9 shrink-0 place-items-center rounded-full bg-white/20 ring-1 ring-white/40 transition-transform duration-300 group-hover:scale-110" aria-hidden="true">
                  <svg viewBox="0 0 24 24" fill="currentColor" className="size-5">
                    <path d="M12 2l1.9 5.7 5.6 1.9-5.6 1.9L12 17.2l-1.9-5.7-5.6-1.9 5.6-1.9L12 2z" />
                    <path d="M19 14l.9 2.6 2.6.9-2.6.9-.9 2.6-.9-2.6-2.6-.9 2.6-.9.9-2.6z" opacity=".7" />
                  </svg>
                </span>
                <span className="relative">Lengkapi Profil</span>
                <span className="relative text-lg transition-transform duration-300 group-hover:translate-x-1" aria-hidden="true">
                  →
                </span>
              </Link>
            </div>
            )}
          </section>
        )}

        {assessmentSubjects.length > 0 && (
          <section
            aria-label="Penilaian Awal"
            className="mb-8 flex flex-col gap-4 rounded-2xl border border-indigo-200 bg-gradient-to-r from-indigo-50 via-white to-sky-50 p-6 shadow-sm dark:border-indigo-800 dark:from-indigo-950 dark:via-slate-900 dark:to-sky-950 sm:flex-row sm:items-center sm:justify-between"
          >
            <div>
              <h2 className="text-base font-normal text-slate-950 dark:text-slate-100">
                Ukur kemampuanmu saat ini agar proses belajar kamu jadi lebih efektif.
              </h2>
            </div>
            <Link
              href="/student/assessment"
              className="inline-flex min-h-11 shrink-0 items-center justify-center rounded-xl bg-indigo-600 px-5 py-2.5 text-sm font-bold text-white shadow-sm transition hover:bg-indigo-700 dark:bg-indigo-500 dark:hover:bg-indigo-400"
            >
              Mulai Penilaian →
            </Link>
          </section>
        )}

        <section id="layanan" className="mb-10 scroll-mt-28">
          <div className="mb-5">
            <h2
              id="label-layanan"
              className="text-2xl font-extrabold tracking-tight text-slate-950"
            >
              Pilih aktifitas kamu
            </h2>
          </div>
          <div className="grid gap-5 md:grid-cols-3">
            {services.map((service) =>
              service.theme === "game" ? (
                <article
                  key={service.code}
                  className={`relative flex min-h-[210px] flex-col overflow-hidden rounded-2xl p-6 transition duration-300 hover:-translate-y-1.5 hover:shadow-xl ${service.cardClass}`}
                >
                  {/* Dekorasi latar sesuai tema masing-masing game */}
                  {service.code === "mapadventure" && (
                    <div aria-hidden="true" className="pointer-events-none absolute inset-0 overflow-hidden">
                      <svg viewBox="0 0 360 220" className="h-full w-full opacity-15" fill="currentColor">
                        <path d="M30 45q30-15 65-5t45 30q-10 35-45 45t-55-20q-25-20-10-50Zm145-10q45-10 85 15t30 55q-35 20-75 5t-55-40q-5-25 15-35Z" />
                      </svg>
                      <span className="absolute right-24 top-3 text-sm text-amber-300">✦</span>
                      <span className="absolute right-4 top-8 text-xs text-amber-200">✦</span>
                      <span className="absolute bottom-14 left-3 text-xs text-amber-300">✦</span>
                    </div>
                  )}
                  {service.code === "virtualpet" && (
                    <div aria-hidden="true" className="pointer-events-none absolute inset-0 overflow-hidden">
                      <span className="absolute -left-6 -top-6 h-24 w-24 rounded-full bg-white/10" />
                      <span className="absolute left-28 top-6 h-12 w-12 rounded-full bg-white/10" />
                      <span className="absolute right-28 top-12 h-8 w-8 rounded-full bg-white/10" />
                      <span className="absolute right-32 top-14 text-sm text-rose-400 drop-shadow">❤️</span>
                      <span className="absolute right-4 top-10 text-sm opacity-35">🐾</span>
                      <svg viewBox="0 0 360 44" preserveAspectRatio="none" className="absolute inset-x-0 bottom-10 h-11 w-full text-emerald-950/20" fill="currentColor">
                        <path d="M0 44V28l18-12 14 14 22-18 16 18 20-14 18 16 24-18 18 18 22-16 18 16 24-18 20 18 22-14 18 16 24-18 20 18 22-16 20 16v14Z" />
                      </svg>
                    </div>
                  )}
                  {service.code === "fightboss" && (
                    <div aria-hidden="true" className="pointer-events-none absolute inset-0 overflow-hidden">
                      <span className="absolute -right-8 -top-8 h-36 w-36 rounded-full bg-orange-400/20 blur-xl" />
                      <span className="absolute left-1/2 top-3 -translate-x-4 text-xl drop-shadow">⚔️</span>
                      <span className="absolute right-32 top-7 text-xs text-amber-300">✦</span>
                      <svg viewBox="0 0 120 80" className="absolute bottom-0 left-0 h-16 w-24 text-orange-400/35" fill="currentColor">
                        <path d="M0 80V45q16 12 22-8 14 22 28 8-6 18 14 35H0Z" />
                      </svg>
                    </div>
                  )}
                  <Image
                    src={service.image}
                    alt=""
                    width={160}
                    height={160}
                    aria-hidden="true"
                    className={`pointer-events-none absolute w-auto select-none object-contain drop-shadow-[0_8px_14px_rgba(15,23,42,0.38)] ${service.imageClass}`}
                  />
                  <h4 className="relative z-10 text-xl font-extrabold tracking-tight text-white drop-shadow-[0_1px_2px_rgba(0,0,0,0.3)]">
                    {service.title}
                  </h4>
                  <p className="relative z-10 mt-2.5 flex-1 pr-24 text-sm leading-6 text-white/95 drop-shadow-[0_1px_2px_rgba(0,0,0,0.22)] sm:pr-28">
                    {service.description}
                  </p>
                  <div className="relative z-10 mt-5">
                    {service.code === "mapadventure" && (
                      <span aria-hidden="true" className="pointer-events-none absolute -bottom-2 -left-2 z-20 grid size-8 place-items-center rounded-full bg-gradient-to-b from-amber-300 to-amber-500 text-xs shadow-md ring-2 ring-amber-100/80">
                        🏅
                      </span>
                    )}
                    <Link
                      href={service.href}
                      className={`relative flex min-h-11 items-center justify-center rounded-xl px-4 py-2.5 text-sm font-extrabold tracking-wide transition focus-visible:outline-none focus-visible:ring-4 ${service.buttonClass}`}
                    >
                      {service.code === "fightboss" ? (
                        <span className="inline-flex items-center gap-1.5 drop-shadow-[0_1px_1px_rgba(0,0,0,0.35)]">
                          <span className="text-[#1e293b]">MULAI</span>
                          <span className="text-white">BERTARUNG →</span>
                        </span>
                      ) : (
                        `${service.status} →`
                      )}
                    </Link>
                  </div>
                </article>
              ) : (
                <article
                  key={service.code}
                  className="flex flex-col rounded-2xl border border-slate-200 bg-white p-6 shadow-sm transition hover:border-blue-300 hover:-translate-y-2 hover:rotate-1"
                >
                  <h4 className="text-lg font-extrabold text-slate-900">
                    {service.title}
                  </h4>
                  <p className="mt-3 flex-1 text-sm leading-6 text-slate-500">
                    {service.description}
                  </p>
                  <Link
                    href={service.href}
                    className={`mt-6 flex min-h-11 items-center justify-center rounded-lg px-4 py-3 text-sm font-bold transition focus-visible:outline-none focus-visible:ring-4 ${service.buttonClass}`}
                  >
                    {service.status} →
                  </Link>
                </article>
              ),
            )}
          </div>
        </section>

        <DeepeningTopics />

        <section id="riwayat" className="mb-10 scroll-mt-28">
          <div className="mb-5 flex flex-wrap items-center gap-3">
            <h2
              id="label-riwayat"
              className="text-2xl font-extrabold tracking-tight text-slate-950"
            >
              {showAllHistory ? "Riwayat" : "Riwayat (5 Terakhir)"}
            </h2>
            <button
              type="button"
              onClick={toggleHistory}
              disabled={historyLoading}
              aria-controls="history-table"
              aria-pressed={showAllHistory}
              className="rounded-lg border border-blue-200 bg-white px-4 py-2 text-sm font-bold text-blue-700 hover:bg-blue-50 disabled:cursor-wait disabled:opacity-60 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-blue-700"
            >
              {historyLoading
                ? "Memuat riwayat…"
                : showAllHistory
                  ? "Tampilkan 5 Terakhir"
                  : "Tampilkan Semua"}
            </button>
          </div>
          <div className="overflow-x-auto rounded-2xl border border-slate-200 bg-white shadow-sm">
            {historyError && (
              <p role="alert" className="p-4 text-sm text-amber-800">
                {historyError}
              </p>
            )}
            <table
              id="history-table"
              aria-busy={historyLoading}
              className="min-w-full text-left text-sm"
            >
              <thead className="border-b border-slate-200 bg-slate-50 text-xs uppercase tracking-wide text-slate-500">
                <tr>
                  <th scope="col" className="px-5 py-4 font-bold">
                    #
                  </th>
                  <th className="px-5 py-4 font-bold">Tanggal</th>
                  <th className="px-5 py-4 font-bold">Tipe</th>
                  <th className="px-5 py-4 font-bold">Mata Pelajaran</th>
                  <th className="px-5 py-4 font-bold">Nilai</th>
                  <th className="px-5 py-4 text-right font-bold">Aksi</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-100">
                {visibleHistory.length ? (
                  visibleHistory.map((attempt, index) => (
                    <tr key={attempt.attempt_id} className="text-slate-700">
                      <td className="px-5 py-3">{(showAllHistory ? historyPaging.offset : 0) + index + 1}</td>
                      <td className="whitespace-nowrap px-5 py-3">
                        {formatAttemptDate(attempt.started_at)}
                      </td>
                      <td className="px-5 py-3">
                        {getHistoryTypeLabel(attempt)}
                      </td>
                      <td className="px-5 py-3">
                        {attempt.subject_name || "-"}
                      </td>
                      <td className="px-5 py-3 font-bold">
                        {attempt.score ?? "-"}
                      </td>
                      <td className="px-5 py-3 text-right">
                        <Link
                          href={`/student/review/${encodeURIComponent(attempt.attempt_id)}`}
                          aria-label={`Review ${attempt.subject_name || "simulasi"}`}
                          className="inline-flex rounded-lg bg-blue-700 px-4 py-2 font-bold text-white hover:bg-blue-800 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-blue-700"
                        >
                          Review
                        </Link>
                      </td>
                    </tr>
                  ))
                ) : (
                  <tr>
                    <td
                      colSpan="6"
                      className="px-5 py-8 text-center text-slate-500"
                    >
                      Belum ada riwayat simulasi.
                    </td>
                  </tr>
                )}
              </tbody>
            </table>
            {showAllHistory && (
              <nav aria-label="Paginasi riwayat" className="flex flex-wrap items-center justify-between gap-3 border-t border-slate-200 px-5 py-4">
                <p aria-live="polite" aria-atomic="true" className="text-sm text-slate-500">
                  Halaman {historyPaging.page} dari {historyPaging.totalPages} · {historyPaging.total} data · 10 baris per halaman (maksimal 500 data terbaru)
                </p>
                <div className="flex gap-2">
                  <button type="button" aria-controls="history-table" disabled={historyLoading || historyPaging.page <= 1} onClick={() => setHistoryPage(historyPaging.page - 1)} className="rounded-lg border px-3 py-2 text-sm font-bold disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-blue-700">Sebelumnya</button>
                  <button type="button" aria-controls="history-table" disabled={historyLoading || historyPaging.page >= historyPaging.totalPages} onClick={() => setHistoryPage(historyPaging.page + 1)} className="rounded-lg border px-3 py-2 text-sm font-bold disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-blue-700">Berikutnya</button>
                </div>
              </nav>
            )}
          </div>
        </section>
      </div>
    </main>
  );
}

export default function StudentRoutePage() {
  return <StudentDashboard />;
}
