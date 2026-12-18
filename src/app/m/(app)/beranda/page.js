"use client";

import { useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import Image from "next/image";
import { Zap } from "lucide-react";
import { supabase } from "@/lib/supabase";
import { PRELOAD_KEYS, beginLoad, getPreload, loadCached } from "@/lib/m/preload.mjs";
import { saveCompetencyOverallScores, shouldSkipWeakCompetencyLoad } from "@/lib/student/competency-session";
import { getTimeGreeting } from "@/lib/student/greeting.mjs";
import useStartExercise from "@/components/m/use-start-exercise";
import useRandomIndex from "@/components/m/use-random-index";
import { LOGO_COUNT, LOGO_SIZE, logoSrc } from "@/lib/m/logos.mjs";
import PetStatusCard from "@/components/m/pet-status-card";
import {
  activityStreak,
  attemptHref,
  buildActivityDays,
  buildSubjectScores,
  pickActiveAttempt,
  resolveLevel,
  weakTopicPerSubject,
} from "@/lib/m/student-data.mjs";
import useCompetencyLevels from "@/components/m/use-competency-levels";
import { openActivationWhatsApp } from "@/lib/m/activation";
import { assignmentHref, formatDue, homeAssignments } from "@/lib/m/assignments.mjs";
import { useMobileUser } from "@/components/m/mobile-guard";
import { Card, LevelChip, SectionTitle, Toast } from "@/components/m/ui";

function formatEvent(value) {
  if (!value) return "-";
  return new Date(value).toLocaleString("id-ID", { dateStyle: "medium", timeStyle: "short" });
}

function SubscriptionCta() {
  const [message, setMessage] = useState("");
  async function open(plan) {
    setMessage("");
    try {
      const opened = await openActivationWhatsApp(plan);
      if (!opened) setMessage("Kontak aktivasi belum tersedia. Coba lagi nanti.");
    } catch {
      setMessage("Kontak aktivasi belum dapat dibuka.");
    }
  }
  return (
    <section aria-label="Berlangganan" className="space-y-2">
      <div className="grid grid-cols-2 gap-3">
        <div className="flex flex-col rounded-3xl border border-indigo-200 bg-indigo-50 p-3.5 text-slate-900 dark:border-indigo-700 dark:bg-slate-900! dark:text-slate-100!">
          <span className="text-2xl" aria-hidden="true">🎓</span>
          <p className="mt-1 text-sm font-extrabold">Berlangganan sebagai Siswa</p>
          <p className="mt-0.5 flex-1 text-xs text-slate-600 dark:text-slate-300!">Akses penuh latihan &amp; simulasi</p>
          <button type="button" onClick={() => open("student")} className="mt-2 rounded-full bg-indigo-600 px-3 py-2 text-xs font-bold text-white">
            Berlangganan
          </button>
        </div>
        <div className="flex flex-col rounded-3xl border border-teal-200 bg-teal-50 p-3.5 text-slate-900 dark:border-teal-700 dark:bg-slate-900! dark:text-slate-100!">
          <span className="text-2xl" aria-hidden="true">🏫</span>
          <p className="mt-1 text-sm font-extrabold">Berlangganan sebagai Sekolah</p>
          <p className="mt-0.5 flex-1 text-xs text-slate-600 dark:text-slate-300!">Kelola siswa &amp; tugas kelas</p>
          <button type="button" onClick={() => open("school")} className="mt-2 rounded-full bg-teal-600 px-3 py-2 text-xs font-bold text-white">
            Ajukan Sekolah
          </button>
        </div>
      </div>
      {message && <Toast tone="warn" onDismiss={() => setMessage("")}>{message}</Toast>}
    </section>
  );
}

function ResumeCard({ attempt }) {
  const type = String(attempt.attempt_type || "").toUpperCase();
  const GAME_LABELS = { BOSSFIGHT: "Boss Fight", VIRTUALPET: "Sahabat Virtual", MAPADVENTURE: "Petualangan Peta" };
  const app = String(attempt.gamification_app ?? attempt.app ?? "").trim().toUpperCase();
  const title = type === "GAMIFICATION" ? GAME_LABELS[app] || "Permainan" : attempt.subject_name || "Sesi";
  const typeLabel = type === "TRYOUT"
    ? "Simulasi TKA"
    : type === "ASSIGNMENT"
      ? "Tugas Sekolah"
      : type === "ASSESSMENT"
        ? "Penilaian Awal"
        : type === "GAMIFICATION"
          ? "Gamifikasi"
          : "Latihan Soal";
  return (
    <section aria-label="Lanjutkan sesi aktif" className="rounded-3xl bg-gradient-to-br from-indigo-600 to-violet-600 p-4 text-white">
      <p className="text-xs text-indigo-100">▶ Lanjutkan sesi aktif</p>
      <p className="mt-0.5 text-base font-extrabold">
        {title} · {typeLabel}
      </p>
      <Link href={attemptHref(attempt)} className="mt-3 inline-block rounded-full bg-white px-4 py-2 text-sm font-bold text-indigo-700 dark:text-white">
        Lanjut
      </Link>
    </section>
  );
}

function AssessmentCta() {
  return (
    <section
      aria-label="Penilaian Awal"
      className="rounded-3xl border border-indigo-200 bg-gradient-to-br from-indigo-50 to-sky-50 p-4 dark:border-indigo-800 dark:from-indigo-950 dark:to-sky-950"
    >
      <p className="text-sm font-normal text-slate-900 dark:text-slate-100">
        Ukur kemampuanmu saat ini agar proses belajar kamu jadi lebih efektif.
      </p>
      <Link
        href="/m/asesmen"
        className="mt-3 inline-flex min-h-10 items-center justify-center rounded-full bg-indigo-600 px-4 py-2 text-xs font-bold text-white dark:bg-indigo-500"
      >
        Mulai Penilaian
      </Link>
    </section>
  );
}

function ActivityStrip({ attempts }) {
  const ref = useRef(null);
  const days = useMemo(() => buildActivityDays(attempts, new Date(), 10), [attempts]);
  const streak = activityStreak(days);

  useEffect(() => {
    // Mulai dari hari terbaru (kanan); geser ke kiri untuk melihat hingga 10 hari.
    const element = ref.current;
    if (element) element.scrollLeft = element.scrollWidth;
  }, [days]);

  return (
    <Card aria-label="Api semangat">
      <div className="flex items-center justify-between">
        <h2 className="text-sm font-extrabold">🔥 Api Semangat</h2>
        {streak > 0 && <span className="rounded-lg bg-emerald-100 px-2 py-0.5 text-[11px] font-bold text-emerald-700">Beruntun {streak} hari</span>}
      </div>
      <div ref={ref} className="mt-3 flex gap-2 overflow-x-auto [scrollbar-width:none] [&::-webkit-scrollbar]:hidden">
        {days.map((day) => (
          <div key={day.key} className={`flex w-[calc((100%-2rem)/5)] shrink-0 flex-col items-center text-[10px] ${day.today ? "font-bold text-indigo-600" : "text-slate-500"}`}>
            <span className="capitalize">{day.weekday}</span>
            <span
              className={`my-1 grid size-11 place-items-center rounded-full border-2 text-xl ${day.active ? "border-orange-400 bg-white" : "border-slate-200"}`}
              aria-label={`${day.weekday} ${day.day}: ${day.active ? "ada aktivitas" : "tidak ada aktivitas"}`}
            >
              <span aria-hidden="true" className={day.active ? "" : "opacity-40 grayscale"}>🔥</span>
            </span>
            <span>{day.day}</span>
          </div>
        ))}
      </div>
      <p className="mt-2 text-center text-[11px] text-slate-400">‹ geser untuk 10 hari terakhir</p>
    </Card>
  );
}

function WeakTopicsCta({ items }) {
  const { start, busyKey, notice, dismiss } = useStartExercise();
  if (!items.length) return null;
  return (
    <Card className="border-indigo-200">
      <p className="text-xs text-slate-500">🎯 Perlu Pendalaman</p>
      <div className="divide-y divide-slate-100">
        {items.map((item) => {
          const key = `${item.subject}|${item.theme}|${item.topic}`;
          return (
            <div key={key} className="flex items-center justify-between gap-3 py-2.5">
              <div className="min-w-0">
                <p className="break-words text-sm font-extrabold">{item.label}</p>
                <p className="text-xs text-slate-500">{item.subjectName}</p>
              </div>
              <button
                type="button"
                disabled={busyKey !== null}
                onClick={() => start(item)}
                aria-label={`Latihan Soal: ${item.subjectName}, ${item.label}`}
                className="shrink-0 rounded-full bg-indigo-600 px-3.5 py-2 text-xs font-bold text-white disabled:opacity-60"
              >
                {busyKey === key ? "Memulai…" : "Latihan Soal"}
              </button>
            </div>
          );
        })}
      </div>
      {notice && (
        <Toast tone={notice.tone} onDismiss={dismiss}>
          {notice.text}{" "}
          {notice.href && (
            <Link href={notice.href} className="font-bold underline">
              {notice.label || "Lanjutkan"}
            </Link>
          )}
        </Toast>
      )}
    </Card>
  );
}

function SubjectScores({ boxes }) {
  const scores = useMemo(() => boxes.map((box) => box.score), [boxes]);
  const levels = useCompetencyLevels(scores);
  if (!boxes.length) return null;
  return (
    <section aria-label="Skor kompetensi" className="space-y-2">
      <SectionTitle>Skor Kompetensi</SectionTitle>
      <div className="grid grid-cols-2 gap-3">
        {boxes.map((box) => (
          <Link
            key={box.code}
            href={`/m/review?subject=${encodeURIComponent(box.code)}`}
            className="min-w-0 rounded-3xl border border-slate-200 bg-white p-3 active:bg-slate-50"
          >
            <p className="truncate text-xs text-slate-500">{box.name}</p>
            <p className="text-2xl font-extrabold leading-tight">
              {box.score ?? "—"}
              <span className="text-sm font-bold text-slate-500"> / 100</span>
            </p>
            <LevelChip level={resolveLevel(levels[box.score], box.level)} />
          </Link>
        ))}
      </div>
      <p className="text-center text-[11px] text-slate-400">Ketuk kotak mapel untuk melihat Review per mapel ›</p>
    </section>
  );
}

function EventList({ title, rows, dateLabel }) {
  if (!rows?.length) return null;
  return (
    <section aria-label={title} className="space-y-2">
      <SectionTitle>{title}</SectionTitle>
      {rows.map((row) => (
        <Card key={row.id}>
          <p className="text-sm font-bold">{row.subject_name || "-"}</p>
          <p className="text-xs text-slate-500">
            {dateLabel}: {formatEvent(row.event_at)}
          </p>
        </Card>
      ))}
    </section>
  );
}

const noopSubscribe = () => () => {};
const serverGreeting = () => "Halo";

function AssignmentSection({ items, now }) {
  const rows = useMemo(() => homeAssignments(items, now), [items, now]);
  if (!rows.length) return null;
  return (
    <section aria-label="Tugas Sekolah" className="space-y-2">
      <SectionTitle
        action={
          <Link href="/m/tugas" className="text-xs font-bold text-indigo-600">
            Semua ›
          </Link>
        }
      >
        Tugas Sekolah
      </SectionTitle>
      {rows.map((item) => (
        <Card key={item.id}>
          <p className="text-sm font-bold">{item.title}</p>
          <p className="text-xs text-slate-500">
            {item.subject_name} · {item.question_count} soal · batas {formatDue(item.due_at)}
          </p>
          {item.availability.canStart ? (
            <Link href={assignmentHref(item)} className="mt-2 inline-block rounded-full bg-indigo-600 px-4 py-2 text-xs font-bold text-white">
              {item.availability.label}
            </Link>
          ) : (
            <span className="mt-2 inline-block rounded-lg bg-slate-100 px-2.5 py-1 text-xs font-bold text-slate-600">{item.availability.label}</span>
          )}
        </Card>
      ))}
    </section>
  );
}

export default function MobileHome() {
  const { profile, reload } = useMobileUser();
  const router = useRouter();
  const greeting = useSyncExternalStore(noopSubscribe, getTimeGreeting, serverGreeting);
  const [data, setData] = useState({ loading: true, error: "" });

  // Prefetch chunk rute tab sebelah sekali; idempoten walau router berubah/StrictMode.
  useEffect(() => {
    router.prefetch("/m/aktivitas");
    router.prefetch("/m/riwayat");
  }, [router]);

  useEffect(() => {
    let active = true;
    let retryTimer = null;
    let needsRetry = false;

    function scheduleRetry() {
      clearTimeout(retryTimer);
      retryTimer = setTimeout(() => {
        if (active && !document.hidden) void load();
      }, 30_000);
    }

    async function load() {
      clearTimeout(retryTimer);
      void reload();
      const managed = profile?.is_managed === true;
      const calls = [
        supabase.rpc("get_student_active_attempts"),
        // Satu sumber kompetensi untuk "Perlu Pendalaman" dan "Skor Kompetensi": RPC get_student_competency.
        (() => {
          const cachedWeak = getPreload(PRELOAD_KEYS.weakCompetency);
          if (shouldSkipWeakCompetencyLoad() && cachedWeak !== null) {
            return Promise.resolve({ data: cachedWeak, error: null });
          }
          return beginLoad(PRELOAD_KEYS.weakCompetency, () => supabase.rpc("get_student_competency"));
        })(),
        loadCached(PRELOAD_KEYS.studentActivity, () => supabase.rpc("get_student_activity", { p_days: 10 })),
        managed ? supabase.rpc("get_student_assignments") : Promise.resolve({ data: null }),
        managed ? supabase.rpc("get_student_tryouts", { p_page: 1 }) : Promise.resolve({ data: null }),
        supabase.rpc("get_student_assessment_subjects").then(
          (res) => res,
          () => ({ data: [], error: null }),
        ),
        supabase.rpc("get_most_played_gamification").then(
          (res) => res,
          () => ({ data: null, error: null }),
        ),
      ];
      const [active_, weak, history, assignments, tryouts, assessment, topGame] = await Promise.allSettled(calls);
      if (!active) return;
      const value = (settled) => (settled.status === "fulfilled" && !settled.value.error ? settled.value.data : null);
      const failed = [active_, weak, history].some((settled) => settled.status === "rejected" || settled.value?.error);
      const offline = typeof navigator !== "undefined" && navigator.onLine === false;
      needsRetry = failed || offline;
      setData({
        loading: false,
        error: failed ? "Sebagian data belum berhasil dimuat. Tarik ulang dengan membuka kembali halaman ini." : "",
        attempts: Array.isArray(value(active_)) ? value(active_) : [],
        weakCompetency: Array.isArray(value(weak)) ? value(weak) : null,
        history: Array.isArray(value(history))
          ? value(history)
              .filter((d) => d?.active && d?.date)
              .map((d) => ({ submitted_at: `${d.date}T12:00:00+07:00`, status: "SUBMITTED" }))
          : [],
        assignments: Array.isArray(value(assignments)) ? value(assignments) : [],
        now: Date.now(),
        tryouts: Array.isArray(value(tryouts)?.rows) ? value(tryouts).rows : [],
        assessmentSubjects: Array.isArray(value(assessment)) ? value(assessment) : [],
        topGamification: value(topGame),
      });
      if (needsRetry) scheduleRetry();
    }
    void load();
    const refresh = () => {
      if (!document.hidden) void load();
    };
    const onOffline = () => {
      needsRetry = true;
      scheduleRetry();
    };
    const onOnline = () => {
      if (needsRetry && !document.hidden) void load();
    };
    document.addEventListener("visibilitychange", refresh);
    window.addEventListener("offline", onOffline);
    window.addEventListener("online", onOnline);
    return () => {
      active = false;
      clearTimeout(retryTimer);
      document.removeEventListener("visibilitychange", refresh);
      window.removeEventListener("offline", onOffline);
      window.removeEventListener("online", onOnline);
    };
  }, [profile?.is_managed, reload]);

  // Satu sumber: daftar kompetensi dari RPC get_student_competency (baris memuat subject_label).
  const competency = useMemo(
    () => (Array.isArray(data.weakCompetency) ? data.weakCompetency : []),
    [data.weakCompetency],
  );
  useEffect(() => {
    if (Array.isArray(data.weakCompetency)) {
      saveCompetencyOverallScores(data.weakCompetency);
    }
  }, [data.weakCompetency]);
  const boxes = useMemo(() => buildSubjectScores({ competency }), [competency]);
  const weakList = useMemo(() => weakTopicPerSubject({ competency }), [competency]);
  const resume = useMemo(() => pickActiveAttempt(data.attempts), [data.attempts]);
  const xp = Number(profile?.xp_score ?? 0);
  const logoIndex = useRandomIndex(LOGO_COUNT);
  const [fallbackLogo, setFallbackLogo] = useState(null);
  const [lastLoadedLogo, setLastLoadedLogo] = useState(0);
  const activeLogo = fallbackLogo ?? logoIndex;

  return (
    <div className="space-y-4">
      <header className="flex items-center gap-3">
      <Image
        src={logoSrc(activeLogo)}
        alt="TKA TryOut"
        width={LOGO_SIZE.width}
        height={LOGO_SIZE.height}
        className="h-auto w-[72px] shrink-0"
        onLoad={() => setLastLoadedLogo(activeLogo)}
        onError={() => {
          if (activeLogo !== lastLoadedLogo) setFallbackLogo(lastLoadedLogo);
        }}
      />
      <div className="min-w-0">
        <p className="text-sm text-slate-500">{greeting},</p>
        <h1 className="flex flex-wrap items-center gap-2 text-xl font-extrabold">
          {profile?.full_name || "Siswa"} 👋
          <span className="inline-flex items-center gap-1 rounded-full border border-amber-300 bg-amber-50 px-2.5 py-0.5 text-xs font-extrabold text-amber-800">
            <Zap size={12} className="fill-amber-500 text-amber-600" aria-hidden="true" />
            {xp.toLocaleString("id-ID")} XP
          </span>
        </h1>
      </div>
      </header>

      {profile?.is_subscribed !== true && <SubscriptionCta />}

      {data.loading ? (
        <p role="status" className="py-8 text-center text-sm text-slate-500">Memuat ruang belajar…</p>
      ) : (
        <>
          {data.error && (
            <Toast tone="warn" onDismiss={() => setData((current) => ({ ...current, error: "" }))}>
              {data.error}
            </Toast>
          )}
          {resume && <ResumeCard attempt={resume} />}
          {Array.isArray(data.assessmentSubjects) && data.assessmentSubjects.length > 0 && (
            <AssessmentCta />
          )}
          <ActivityStrip attempts={data.history} />
          <PetStatusCard />
          {(() => {
            const app = String(data.topGamification?.gamification_app || "").toUpperCase();
            const meta =
              app === "BOSSFIGHT"
                ? {
                    href: "/m/boss",
                    title: "👹 Boss Fight",
                    text: "Learn. Battle. Level up.",
                    className: "from-[#f97316] via-[#dc2626] to-[#581c87] shadow-lg shadow-rose-950/25",
                  }
                : app === "MAPADVENTURE"
                  ? {
                      href: "/m/peta",
                      title: "🗺️ Petualangan Peta",
                      text: "Jelajahi pulau materi.",
                      className: "from-[#2563eb] via-[#3b4cca] to-[#5b21b6] shadow-lg shadow-indigo-900/20",
                    }
                  : null;
            if (!meta) return null;
            return (
              <Link
                href={meta.href}
                className={`flex items-center justify-between gap-3 rounded-3xl bg-gradient-to-br p-4 text-white ${meta.className}`}
              >
                <div className="min-w-0">
                  <p className="text-sm font-extrabold">{meta.title}</p>
                  <p className="text-xs text-white/90">{meta.text}</p>
                </div>
                <span className="shrink-0 rounded-full bg-white/20 px-4 py-2 text-xs font-bold text-white backdrop-blur-sm">
                  Main Lagi
                </span>
              </Link>
            );
          })()}
          <WeakTopicsCta items={weakList} />
          <SubjectScores boxes={boxes} />
          <AssignmentSection items={data.assignments} now={data.now} />
          <EventList title="Jadwal TryOut" rows={data.tryouts} dateLabel="Tanggal" />
        </>
      )}
    </div>
  );
}
