"use client";

import { Suspense, useEffect, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import PortalHeader from "@/components/portal-header";
import DashboardBreadcrumb from "@/components/dashboard-breadcrumb";
import ResultsTrendChart from "@/components/student/results-trend-chart";
import { supabase } from "@/lib/supabase";
import { calculateSummaryScore } from "@/lib/student/results-summary.mjs";
import { startDeepeningExercise } from "@/lib/student/deepening.mjs";
import { getSubjectSessionError } from "@/lib/student/subject-session";

// =====================================================
// KONSTANTA TAMPILAN
// =====================================================

const COMPETENCY_LABELS = {
  KUAT: { label: "Kuat", tone: "border-emerald-200 bg-emerald-50 text-emerald-700", bar: "bg-emerald-600" },
  CUKUP: { label: "Cukup", tone: "border-amber-200 bg-amber-50 text-amber-700", bar: "bg-amber-500" },
  KURANG: { label: "Kurang", tone: "border-rose-200 bg-rose-50 text-rose-700", bar: "bg-rose-600" },
  NA: { label: "Belum Terukur", tone: "border-slate-200 bg-slate-50 text-slate-600", bar: "bg-slate-400" },
};

const TRYOUT_TONE = { accent: "#7c3aed", label: "Tryout" };
const EXAM_TONE = { accent: "#2563eb", label: "Latihan & Tugas" };

function competencyMeta(level) {
  return COMPETENCY_LABELS[String(level || "").toUpperCase()] || COMPETENCY_LABELS.NA;
}

function normalizeKey(value) {
  return String(value || "").trim().toLowerCase().replace(/\s+/g, " ");
}

function attemptTime(attempt) {
  return new Date(attempt.submitted_at || attempt.started_at || 0).getTime();
}

function chartPoint(attempt) {
  const label = new Date(attemptTime(attempt));
  const valid = Number.isFinite(label.getTime());
  return {
    attemptId: attempt.attempt_id,
    subject: attempt.subject_name || "Mata pelajaran",
    score: Number(attempt.score || 0),
    completedAt: attempt.submitted_at || attempt.started_at || null,
    label: valid
      ? label.toLocaleDateString("id-ID", { day: "2-digit", month: "short" })
      : "Sesi",
  };
}

// =====================================================
// PENGELAMAN DATA PER MATA PELAJARAN
// =====================================================

function buildSubjectSections({ subjects = [], attempts = [], competency = [] }) {
  const attemptsBySubject = new Map();
  const competencyBySubject = new Map();

  const pushAttempt = (key, attempt) => {
    if (!attemptsBySubject.has(key)) attemptsBySubject.set(key, []);
    attemptsBySubject.get(key).push(attempt);
  };
  const pushCompetency = (key, row) => {
    if (!competencyBySubject.has(key)) competencyBySubject.set(key, []);
    competencyBySubject.get(key).push(row);
  };

  attempts.forEach((attempt) => {
    pushAttempt(normalizeKey(attempt.subject_name), attempt);
  });
  competency.forEach((row) => {
    pushCompetency(normalizeKey(row.subject), row);
  });

  const declared = subjects.map((subject) => ({
    key: normalizeKey(subject.subject_code),
    nameKey: normalizeKey(subject.name),
    title: subject.name || subject.subject_code || "Mata pelajaran",
  }));

  const seen = new Set();
  const sections = [];

  const resolveAttempts = (entry) =>
    attemptsBySubject.get(entry.nameKey) || attemptsBySubject.get(entry.key) || [];
  const resolveCompetency = (entry) =>
    competencyBySubject.get(entry.key) || competencyBySubject.get(entry.nameKey) || [];

  declared.forEach((entry) => {
    seen.add(entry.key);
    seen.add(entry.nameKey);
    sections.push({ ...entry, attempts: resolveAttempts(entry), competency: resolveCompetency(entry) });
  });

  // Bila daftar mapel jenjang belum tersedia, tampilkan riwayat/kompetensi apa adanya agar tidak kosong.
  const extras = new Map();
  if (declared.length === 0) {
    const addExtra = (rawKey, title) => {
      const key = normalizeKey(rawKey);
      if (!key || seen.has(key)) return null;
      if (!extras.has(key)) extras.set(key, { key, nameKey: key, title: title || rawKey, attempts: [], competency: [] });
      const section = extras.get(key);
      if (title && section.title === rawKey) section.title = title;
      return section;
    };
    attempts.forEach((attempt) => {
      const section = addExtra(attempt.subject_name, attempt.subject_name);
      if (section) section.attempts.push(attempt);
    });
    competency.forEach((row) => {
      const section = addExtra(row.subject, row.subject_label || row.subject);
      if (section) section.competency.push(row);
    });
  }

  extras.forEach((section) => sections.push(section));

  return sections
    .sort((a, b) => String(a.title).localeCompare(String(b.title), "id"))
    .map((section) => {
      const ordered = section.attempts
        .slice()
        .sort((a, b) => attemptTime(a) - attemptTime(b));
      const tryout = ordered.filter((a) => ["tryout", "assessment"].includes(normalizeKey(a.attempt_type))).slice(-5);
      const exam = ordered
        .filter((a) => ["exercise", "practice", "assignment"].includes(normalizeKey(a.attempt_type)))
        .slice(-5);

      const themes = new Map();
      section.competency.forEach((row) => {
        const themeKey = normalizeKey(row.theme) || "tema belum tersedia";
        if (!themes.has(themeKey)) themes.set(themeKey, { title: row.theme || "Tema belum tersedia", topics: [] });
        themes.get(themeKey).topics.push(row);
      });

      const grouped = [...themes.values()]
        .map((theme) => ({
          ...theme,
          topics: theme.topics.sort((a, b) => String(a.topic).localeCompare(String(b.topic), "id")),
        }))
        .sort((a, b) => String(a.title).localeCompare(String(b.title), "id"));

      return {
        ...section,
        tryout,
        exam,
        themes: grouped,
        summaryScore: calculateSummaryScore({ competency: section.competency }),
        hasData: ordered.length > 0 || section.competency.length > 0,
      };
    });
}

// =====================================================
// TAMPILAN PER MATA PELAJARAN
// =====================================================

function SubjectSection({ section, index, onPractice, starting }) {
  return (
    <section
      aria-labelledby={`subject-title-${index}`}
      className="mt-8 border-t border-slate-200 pt-6 dark:border-slate-800 sm:mt-6 sm:rounded-2xl sm:border sm:bg-white sm:p-6 sm:shadow-sm sm:dark:bg-slate-900"
    >
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-bold uppercase tracking-[0.16em] text-blue-700 dark:text-blue-400">
            Mata pelajaran {index + 1}
          </p>
          <h2 id={`subject-title-${index}`} className="mt-2 text-2xl font-black tracking-tight text-slate-950 dark:text-slate-100">
            {section.title}
          </h2>
        </div>
        <p className="text-sm text-slate-500 dark:text-slate-400">
          {section.attempts.length} sesi tersimpan · {section.competency.length} topik terukur
        </p>
      </div>

      <div className="mt-5 grid gap-4 lg:grid-cols-2">
        <ResultsTrendChart
          title="Skor Tryout"
          sessions={section.tryout.map(chartPoint)}
          accent={TRYOUT_TONE.accent}
          emptyText="Belum ada tryout selesai pada mata pelajaran ini."
        />
        <ResultsTrendChart
          title="Skor Latihan & Tugas"
          sessions={section.exam.map(chartPoint)}
          accent={EXAM_TONE.accent}
          emptyText="Belum ada latihan atau tugas selesai pada mata pelajaran ini."
        />
      </div>

      <div className="mt-6">
        <h3 className="text-sm font-bold uppercase tracking-wider text-slate-500">Kompetensi per tema</h3>
        {!section.themes.length ? (
          <p className="mt-3 rounded-lg border border-dashed border-slate-300 bg-slate-50 p-4 text-sm text-slate-600">
            Kompetensi belum tersedia untuk mata pelajaran ini. Jalankan perhitungan kompetensi setelah siswa menyelesaikan soal.
          </p>
        ) : (
          <div className="mt-3 space-y-4">
            {section.themes.map((theme) => (
              <article key={`${section.key}-${theme.title}`} className="overflow-hidden rounded-xl border border-slate-200 bg-white">
                <header className="flex flex-wrap items-center justify-between gap-2 border-b border-slate-200 bg-slate-50 px-4 py-3">
                  <h4 className="font-bold text-slate-900">{theme.title}</h4>
                  <span className="text-xs text-slate-500">{theme.topics.length} topik</span>
                </header>
                <ul>
                  {theme.topics.map((topic) => {
                    const meta = competencyMeta(topic.competency_level);
                    const answered = Number(topic.no_of_questions || 0);
                    const correct = Number(topic.correct_answers || 0);
                    return (
                      <li
                        key={`${section.key}-${theme.title}-${topic.topic}`}
                        className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-3 border-t border-slate-200 px-4 py-3 first:border-t-0 sm:flex sm:flex-wrap sm:items-center sm:justify-between"
                      >
                        <div className="min-w-0 sm:flex-1">
                          <p className="break-words whitespace-normal font-semibold text-slate-900">{topic.topic}</p>
                          <p className="mt-1 text-xs text-slate-500">
                            Dikerjakan <strong className="text-slate-700">{answered}</strong> · Benar{" "}
                            <strong className="text-slate-700">{correct}</strong>
                          </p>
                        </div>
                        <div className="flex flex-col items-end gap-1.5 sm:ml-auto sm:flex-row sm:items-center sm:gap-3">
                          <span className="h-1.5 w-20 overflow-hidden rounded-full bg-slate-100 sm:w-24">
                            <span
                              className={`block h-full rounded-full ${meta.bar}`}
                              style={{ width: `${answered > 0 ? Math.min(100, (correct / answered) * 100) : 0}%` }}
                            />
                          </span>
                          <span className={`shrink-0 rounded-full border px-2.5 py-0.5 text-xs font-bold sm:px-3 sm:py-1 ${meta.tone}`}>
                            {meta.label}
                          </span>
                        </div>
                        {onPractice && (
                          <button
                            type="button"
                            disabled={starting}
                            aria-label={`Latihan Soal: ${section.title}, ${topic.theme || theme.title}, ${topic.topic}`}
                            onClick={() =>
                              onPractice({
                                subject: topic.subject,
                                theme: topic.theme || theme.title,
                                topic: topic.topic,
                              })
                            }
                            className="col-span-2 justify-self-start rounded-lg bg-blue-700 px-3 py-1.5 text-xs font-bold text-white hover:bg-blue-800 disabled:opacity-50 sm:col-span-1 sm:shrink-0"
                          >
                            Latihan Soal
                          </button>
                        )}
                      </li>
                    );
                  })}
                </ul>
              </article>
            ))}
          </div>
        )}
      </div>
    </section>
  );
}

// =====================================================
// HALAMAN
// =====================================================

function ResultsContent() {
  const router = useRouter();
  const params = useSearchParams();
  const requestedUser = params.get("userId") || params.get("user_id") || "";

  const [viewer, setViewer] = useState(null);
  const [students, setStudents] = useState([]);
  const [payload, setPayload] = useState({ viewer: null, subjects: [], attempts: [], competency: [] });
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [signingOut, setSigningOut] = useState(false);
  const [reloadToken, setReloadToken] = useState(0);
  const [startingExercise, setStartingExercise] = useState(false);
  const [practiceToast, setPracticeToast] = useState(null);
  const practiceBusy = useRef(false);
  const mounted = useRef(false);

  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);

  useEffect(() => {
    if (!practiceToast) return undefined;
    const timer = window.setTimeout(() => setPracticeToast(null), practiceToast.href ? 8000 : 5000);
    return () => window.clearTimeout(timer);
  }, [practiceToast]);

  async function startTopicExercise(item) {
    if (practiceBusy.current) return;
    practiceBusy.current = true;
    setStartingExercise(true);
    setPracticeToast(null);
    try {
      const result = await startDeepeningExercise(supabase, item);
      if (!mounted.current) return;
      if (result.conflict) {
        setPracticeToast({
          type: "warning",
          text: result.conflict.message,
          href: result.conflict.href,
          label: result.conflict.label,
        });
      } else {
        router.push(result.href);
      }
    } catch (err) {
      if (mounted.current) {
        setPracticeToast({
          type: "error",
          text: getSubjectSessionError(err, "Latihan belum berhasil dimulai."),
        });
      }
    } finally {
      practiceBusy.current = false;
      if (mounted.current) setStartingExercise(false);
    }
  }

  // Parameter URL adalah satu-satunya sumber pilihan siswa.
  const selectedUser = requestedUser;

  useEffect(() => {
    let active = true;

    async function load() {
      try {
        const { data: sessionData, error: sessionError } = await supabase.auth.getUser();
        if (!active) return;
        if (sessionError) throw sessionError;
        if (!sessionData?.user) throw new Error("Sesi login tidak ditemukan. Silakan masuk kembali.");

        const { data: profile, error: profileError } = await supabase
          .from("profiles")
          .select("account_type, full_name")
          .eq("id", sessionData.user.id)
          .maybeSingle();
        if (!active) return;
        if (profileError) throw profileError;

        const accountType = String(profile?.account_type || "").toUpperCase();
        const isManagerAccount = accountType === "SCHOOL" || accountType === "ADMIN";
        setViewer({ accountType, fullName: profile?.full_name || "Siswa" });

        // v2: tryouts dan exercises sudah dipotong ke p_limit (5) attempt SUBMITTED terbaru
        // PER mata pelajaran, persis kebutuhan kedua grafik per mapel di halaman ini.
        const { data, error: rpcError } = await supabase.rpc("get_student_results_v2", {
          p_user_id: isManagerAccount ? selectedUser || null : null,
          p_limit: 5,
        });
        if (!active) return;
        if (rpcError) throw rpcError;

        setStudents(Array.isArray(data?.students) ? data.students : []);
        // VirtualPet adalah gamifikasi, bukan mata pelajaran: jangan pernah
        // dimasukkan ke pengelompokan hasil/kompetensi meskipun RPC mengirimnya.
        const isVirtualpet = (value) => normalizeKey(value) === "virtualpet";
        // Grafik: bucket tryouts -> Skor Tryout, bucket exercises -> Skor Latihan & Tugas.
        // Bucket gamifications sengaja tidak dipakai di halaman Hasil.
        const attempts = [...(Array.isArray(data?.tryouts) ? data.tryouts : []), ...(Array.isArray(data?.exercises) ? data.exercises : [])].filter(
          (attempt) => !isVirtualpet(attempt.subject_name),
        );
        setPayload({
          viewer: data?.viewer || null,
          subjects: Array.isArray(data?.subjects) ? data.subjects : [],
          attempts,
          competency: (Array.isArray(data?.competency) ? data.competency : []).filter((row) => !isVirtualpet(row.subject)),
        });
        setError("");
      } catch (err) {
        if (active) setError(err.message || "Hasil belajar belum berhasil dimuat.");
      } finally {
        if (active) setLoading(false);
      }
    }

    void load();
    return () => { active = false; };
  }, [selectedUser, reloadToken]);

  async function handleSignOut() {
    setSigningOut(true);
    await supabase.auth.signOut();
    router.replace("/");
  }

  function chooseStudent(event) {
    const value = event.target.value;
    // Parameter URL menjadi sumber tunggal pilihan siswa.
    router.replace(value ? `/student/results?userId=${encodeURIComponent(value)}` : "/student/results");
  }

  const sections = useMemo(() => buildSubjectSections(payload), [payload]);
  const isManager = ["SCHOOL", "ADMIN"].includes(String(viewer?.accountType || ""));
  const studentName =
    payload.viewer?.full_name ||
    students.find((student) => student.id === selectedUser)?.full_name ||
    viewer?.fullName ||
    "Siswa";

  return (
    <main className="min-h-screen bg-slate-50 text-slate-800">
      <PortalHeader displayName={studentName} signingOut={signingOut} onSignOut={handleSignOut} />

        <div className="mx-auto max-w-7xl px-5 py-8 lg:px-8">
        <DashboardBreadcrumb current="Hasil Belajar" />
       <section id="greeting" className="mb-10 scroll-mt-28">
          <div className="mb-5">
          <h1 className="mt-2 text-2xl font-extrabold tracking-tight text-slate-950 sm:text-3xl">
            Kompetensi dan Hasil Belajar
          </h1>
          <p className="mt-2 text-sm leading-6 text-slate-600 sm:text-base">
            
            {isManager
              ? `${studentName}.`
              : "Perkembangan nilai dan kompetensi belajar berdasarkan mata pelajaran."}
          </p>
          </div>
        </section>

        {!loading && !error && sections.length > 0 && (
          <section className="mb-6 min-w-0" aria-label="Ringkasan skor per mata pelajaran">
            <div className="mt-3 flex flex-wrap items-stretch justify-between gap-3">
            {sections.map((section) => (
              <article key={`summary-${section.key}`} className="min-w-0 flex-1 basis-40 rounded-xl border border-slate-200 bg-white p-4 shadow-sm">
                <p className="truncate text-xs font-bold uppercase tracking-wide text-slate-500">{section.title}</p>
                {section.summaryScore === null ? (
                  <p className="mt-2 text-sm font-bold text-slate-500">Belum ada skor</p>
                ) : (
                  <p className="mt-2 text-2xl font-black text-blue-700">{section.summaryScore.toFixed(2)}</p>
                )}
                <p className="mt-1 text-xs text-slate-500">Nilai kompetensi rata-rata (0-100)</p>
              </article>
            ))}
            </div>
          </section>
        )}

        {error && (
          <div role="alert" className="mt-5 rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-900">
            {error}
            <button
              type="button"
              onClick={() => setReloadToken((value) => value + 1)}
              className="mt-3 block rounded-lg border border-amber-400 px-4 py-2 font-bold hover:bg-amber-100"
            >
              Coba muat ulang
            </button>
          </div>
        )}
 
          {isManager && !selectedUser && (
            <div className="mt-5 rounded-xl border border-slate-200 bg-slate-50 p-4">
              <label htmlFor="student-picker" className="block text-sm font-bold text-slate-800">
                Siswa
              </label>
              <select
                id="student-picker"
                value={selectedUser}
                onChange={chooseStudent}
                disabled={loading}
                className="mt-2 block min-h-11 w-full max-w-md rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm font-semibold text-slate-900 disabled:opacity-60"
              >
                <option value="">Pilih siswa…</option>
                {students.map((student) => (
                  <option key={student.id} value={student.id}>
                    {student.full_name || "Tanpa nama"}
                    {student.nisn ? ` · ${student.nisn}` : ""}
                    {student.education_level ? ` · ${student.education_level.toUpperCase()}` : ""}
                  </option>
                ))}
              </select>
              {students.length === 0 && !loading && (
                <p className="mt-2 text-xs text-slate-500">Belum ada siswa terdaftar pada akun ini.</p>
              )}
            </div>
          )}

        {loading ? (
          <p role="status" className="mt-8 rounded-2xl border border-slate-200 bg-white p-8 text-center font-semibold text-slate-600">
            Memuat hasil belajar…
          </p>
        ) : isManager && !selectedUser ? (
          <p className="mt-8 rounded-2xl border border-dashed border-slate-300 bg-white p-8 text-center text-slate-600">
            Pilih siswa terlebih dahulu untuk menampilkan grafik dan kompetensi.
          </p>
        ) : sections.length === 0 || sections.every((section) => !section.hasData) ? (
          <p className="mt-8 rounded-2xl border border-dashed border-slate-300 bg-white p-8 text-center text-slate-600">
            Belum ada hasil belajar yang tersimpan.
          </p>
        ) : (
          sections.map((section, index) => (
            <SubjectSection
              key={`${section.key}-${index}`}
              section={section}
              index={index}
              onPractice={!isManager ? startTopicExercise : null}
              starting={startingExercise}
            />
          ))
        )}

      {practiceToast && (
        <div
          role={practiceToast.type === "error" ? "alert" : "status"}
          aria-live={practiceToast.type === "error" ? "assertive" : "polite"}
          className={`fixed bottom-4 left-1/2 z-50 flex w-[calc(100%-2rem)] max-w-md -translate-x-1/2 items-start justify-between gap-3 rounded-xl border px-4 py-3 text-sm shadow-lg ${
            practiceToast.type === "error"
              ? "border-red-300 bg-red-50 text-red-800"
              : "border-amber-300 bg-amber-50 text-amber-900"
          }`}
        >
          <div className="min-w-0 flex-1">
            <p className="font-medium">{practiceToast.text}</p>
            {practiceToast.href && (
              <Link href={practiceToast.href} className="mt-1.5 inline-block font-bold underline">
                {practiceToast.label}
              </Link>
            )}
          </div>
          <button
            type="button"
            aria-label="Tutup notifikasi"
            onClick={() => setPracticeToast(null)}
            className="shrink-0 rounded-md px-1.5 py-0.5 text-base font-bold leading-none opacity-70 hover:opacity-100"
          >
            ×
          </button>
        </div>
      )}

</div>
    </main>
  );
}

export default function StudentResultsPage() {
  return (
    <Suspense fallback={<p role="status" className="grid min-h-screen place-items-center text-slate-600">Memuat hasil…</p>}>
      <ResultsContent />
    </Suspense>
  );
}
