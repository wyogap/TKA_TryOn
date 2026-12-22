"use client";

import { Suspense, useCallback, useEffect, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { useSearchParams } from "next/navigation";
import { supabase } from "@/lib/supabase";
import { formatTime } from "@/lib/student/exam.js";
import { getSubjectSessionConflict } from "@/lib/student/subject-session";
import { saveSubjectOverallScore } from "@/lib/student/competency-session";
import { useBackNavigationLock } from "@/lib/use-back-navigation-lock";
import {
  incompleteMessage,
  initialQuestionIndex,
  isStrictMode,
  nextAnswer,
  normalizeAttempt,
  questionStatus,
  remainingFrom,
  rpcNames,
  summarize,
  timerTone,
  toMobileExamHref,
  unansweredNumbers,
} from "@/lib/m/cbt.mjs";
import { onBackButton, setExamSecure } from "@/lib/m/native";
import { lockOnServer } from "@/lib/m/exam-lock";
import ExamQuestion from "@/components/m/exam-question";
import useExamGuard from "@/components/m/use-exam-guard";
import { Notice } from "@/components/m/ui";

const TYPE_LABEL = { TRYOUT: "Simulasi TKA", EXERCISE: "Latihan Soal", ASSIGNMENT: "Tugas Sekolah", ASSESSMENT: "Penilaian Awal" };
const TONE = { normal: "bg-amber-100 text-amber-800", warn: "bg-orange-200 text-orange-900", critical: "bg-rose-200 text-rose-800" };
const CELL = {
  current: "border-indigo-600 text-indigo-700 font-extrabold bg-white",
  flagged: "border-amber-500 bg-amber-500 text-white",
  answered: "border-indigo-600 bg-indigo-600 text-white",
  empty: "border-slate-200 bg-white text-slate-700",
};

function Sheet({ title, onClose, children }) {
  return (
    <div className="absolute inset-0 z-30 flex items-end bg-black/50" onClick={onClose}>
      <div
        role="dialog"
        aria-modal="true"
        aria-label={title}
        onClick={(event) => event.stopPropagation()}
        className="max-h-[85%] w-full space-y-3 overflow-y-auto rounded-t-3xl bg-white p-4 pb-[max(env(safe-area-inset-bottom),16px)]"
      >
        <h2 className="text-base font-extrabold">{title}</h2>
        {children}
      </div>
    </div>
  );
}

function ExamContent() {
  const params = useSearchParams();
  const attemptId = params.get("attemptId");
  const assignmentId = params.get("assignmentId");

  const [phase, setPhase] = useState("loading"); // loading | error | running | submitting | submit-error | done | locked
  const [error, setError] = useState(null);
  const [exam, setExam] = useState(null);
  const [answers, setAnswers] = useState({});
  const [marked, setMarked] = useState([]);
  const [index, setIndex] = useState(0);
  const [remaining, setRemaining] = useState(null);
  const [result, setResult] = useState(null);
  const [sheet, setSheet] = useState(null);
  const [toast, setToast] = useState("");
  const deadline = useRef(null);
  const answersRef = useRef({});
  const pending = useRef(new Map());
  const finishing = useRef(false);
  const examRef = useRef(null);
  const indexRef = useRef(0);
  const lastReason = useRef("manual");

  const strict = isStrictMode(exam?.attemptType);

  useEffect(() => {
    indexRef.current = index;
  }, [index]);

  const finish = useCallback(async (reason) => {
    const current = examRef.current;
    if (finishing.current || !current) return;
    // Gerbang manual: semua soal harus terjawab lengkap (PGK_KATEGORI = semua pernyataan terisi).
    if (reason === "manual") {
      const numbers = unansweredNumbers(current.questions, answersRef.current);
      if (numbers.length) {
        setSheet(null);
        setToast(incompleteMessage(numbers));
        return;
      }
    }
    finishing.current = true;
    lastReason.current = reason;
    setSheet(null);
    setPhase("submitting");
    try {
      await Promise.allSettled([...pending.current.values()]);
      // Penguncian di server (status EXPIRED) agar jawaban baru tidak diterima; cadangan: submit biasa bila RPC belum terpasang.
      const locked = reason === "locked" && isStrictMode(current.attemptType) ? await lockOnServer(supabase, current.attemptId) : null;
      if (locked) {
        setResult(locked);
        setPhase("locked");
        return;
      }
      const { data, error: submitError } = await supabase.rpc(rpcNames(current.attemptType).submit, { p_attempt_id: current.attemptId });
      if (submitError) throw submitError;
      saveSubjectOverallScore(data?.subject, data?.overall_score);
      setResult(data || {});
      setPhase(reason === "locked" ? "locked" : "done");
    } catch (caught) {
      finishing.current = false;
      setToast(caught?.message || "Jawaban belum berhasil dikirim.");
      setPhase("submit-error");
    }
  }, []);

  const getQuestionNumber = useCallback(() => indexRef.current + 1, []);
  const guard = useExamGuard({
    attemptId: exam?.attemptId ?? null,
    active: strict && phase === "running",
    getQuestionNumber,
    onLock: () => void finish("locked"),
  });
  const { sync: syncGuard } = guard;

  // Muat sesi: lanjutkan attempt, atau mulai tugas sekolah.
  useEffect(() => {
    let active = true;
    async function load() {
      // Rute sama dengan query berbeda (attempt baru/resume) tidak me-remount komponen;
      // reset state sesi agar tidak mewarisi posisi/percobaan sebelumnya.
      setIndex(0);
      setMarked([]);
      setSheet(null);
      setToast("");
      setResult(null);
      setRemaining(null);
      deadline.current = null;
      finishing.current = false;
      pending.current = new Map();
      lastReason.current = "manual";
      try {
        if (!attemptId && !assignmentId) throw new Error("Sesi ujian tidak ditemukan.");
        const { data, error: rpcError } = attemptId
          ? await supabase.rpc("resume_exam_attempt", { p_attempt_id: attemptId })
          : await supabase.rpc("start_school_assignment", { p_assignment_id: assignmentId });
        if (!active) return;
        if (rpcError) throw rpcError;
        const conflict = getSubjectSessionConflict(data);
        if (conflict) {
          setError({ message: conflict.message, href: toMobileExamHref(conflict.href), label: conflict.label });
          setPhase("error");
          return;
        }
        const normalized = normalizeAttempt(data);
        examRef.current = normalized;
        setExam(normalized);
        answersRef.current = normalized.answers;
        setAnswers(normalized.answers);
        // Mulai dari soal pertama; resume: lompat ke soal pertama yang belum terjawab lengkap.
        setIndex(initialQuestionIndex(normalized.questions, normalized.answers));
        if (normalized.remainingSeconds !== null) {
          deadline.current = Date.now() + normalized.remainingSeconds * 1000;
          setRemaining(normalized.remainingSeconds);
        }
        setPhase("running");
        if (isStrictMode(normalized.attemptType) && syncGuard(normalized.attemptId).locked) void finish("locked");
        else if (normalized.remainingSeconds === 0) void finish("timeout");
      } catch (caught) {
        if (!active) return;
        setError({ message: caught?.message || "Ujian belum berhasil dimuat." });
        setPhase("error");
      }
    }
    void load();
    return () => {
      active = false;
    };
  }, [attemptId, assignmentId, finish, syncGuard]);

  // Timer berbasis tenggat (tahan throttling saat app di latar).
  useEffect(() => {
    if (phase !== "running" || deadline.current === null) return undefined;
    const tick = () => {
      const left = remainingFrom(deadline.current);
      setRemaining(left);
      if (left <= 0) {
        window.clearInterval(timer);
        void finish("timeout");
      }
    };
    const timer = window.setInterval(tick, 1000);
    document.addEventListener("visibilitychange", tick);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", tick);
    };
  }, [phase, finish]);

  // Mode ujian Ringan: blok screenshot/rekam layar selama simulasi berlangsung.
  useEffect(() => {
    if (!strict || (phase !== "running" && phase !== "submitting")) return undefined;
    void setExamSecure(true);
    return () => {
      void setExamSecure(false);
    };
  }, [strict, phase]);

  const blockedMessage = "Ujian sedang berlangsung. Kirim jawaban untuk keluar.";
  useBackNavigationLock(strict && (phase === "running" || phase === "submitting"), {
    lockKey: "m-exam",
    onBlocked: () => setToast(blockedMessage),
    beforeUnloadMessage: blockedMessage,
  });
  useEffect(() => {
    if (!strict || phase !== "running") return undefined;
    let remove = () => {};
    let cancelled = false;
    onBackButton(() => setToast(blockedMessage)).then((fn) => {
      if (cancelled) fn();
      else remove = fn;
    });
    return () => {
      cancelled = true;
      remove();
    };
  }, [strict, phase]);

  useEffect(() => {
    if (!toast) return undefined;
    const timer = window.setTimeout(() => setToast(""), 4000);
    return () => window.clearTimeout(timer);
  }, [toast]);

  function choose(choice) {
    // Izinkan mengoreksi jawaban di fase apa pun kecuali sedang/berhasil terkirim,
    // agar percobaan kirim yang gagal (submit-error) tidak membekukan layar.
    if (!exam || phase === "loading" || phase === "submitting" || phase === "done" || phase === "locked") return;
    const question = exam.questions[index];
    const previous = answers[question.id];
    const next = nextAnswer(question, previous, choice);
    answersRef.current = { ...answersRef.current, [question.id]: next };
    setAnswers((current) => ({ ...current, [question.id]: next }));
    const number = index + 1;
    const run = (pending.current.get(question.id) || Promise.resolve())
      .then(async () => {
        const { error: saveError } = await supabase.rpc(rpcNames(exam.attemptType).save, {
          p_attempt_id: exam.attemptId,
          p_question_id: question.id,
          p_answer_payload: next,
        });
        if (saveError) throw saveError;
      })
      .catch((caught) => {
        // Kembalikan hanya bila belum diganti jawaban yang lebih baru.
        setAnswers((current) => {
          if (current[question.id] !== next) return current;
          answersRef.current = { ...answersRef.current, [question.id]: previous };
          return { ...current, [question.id]: previous };
        });
        setToast(`Jawaban nomor ${number} belum tersimpan: ${caught?.message || "periksa koneksi"}. Pilih ulang.`);
      });
    pending.current.set(question.id, run);
  }

  const summary = useMemo(() => (exam ? summarize(exam.questions, answers, marked) : null), [exam, answers, marked]);

  if (phase === "loading") {
    return <div className="grid flex-1 place-items-center" role="status"><p className="text-sm font-semibold text-slate-500">Menyiapkan ujian…</p></div>;
  }

  if (phase === "error") {
    return (
      <div className="grid flex-1 place-items-center p-6">
        <div className="w-full max-w-sm space-y-3 text-center">
          <p className="text-4xl" aria-hidden="true">⚠️</p>
          <Notice tone="error">{error?.message}</Notice>
          {error?.href && (
            <Link href={error.href} className="block rounded-full bg-indigo-600 px-5 py-3 text-sm font-bold text-white">
              {error.label || "Lanjutkan"}
            </Link>
          )}
          {attemptId && !error?.href && (
            <Link href={`/m/pembahasan?attemptId=${encodeURIComponent(attemptId)}`} className="block rounded-full bg-indigo-600 px-5 py-3 text-sm font-bold text-white">
              Lihat pembahasan
            </Link>
          )}
          <Link href="/m/beranda" className="block rounded-full border-2 border-indigo-600 px-5 py-3 text-sm font-bold text-indigo-600 dark:border-indigo-400 dark:text-white">
            Ke Beranda
          </Link>
        </div>
      </div>
    );
  }

  if (phase === "done" || phase === "locked") {
    const locked = phase === "locked";
    return (
      <div className="min-h-0 flex-1 overflow-y-auto p-6 pt-[max(env(safe-area-inset-top),24px)]">
        <div className="mx-auto max-w-sm space-y-4 text-center">
          <p className="text-5xl" aria-hidden="true">{locked ? "🔒" : "🎉"}</p>
          <h1 className="text-xl font-extrabold">{locked ? "Sesi dikunci" : "Jawaban terkirim"}</h1>
          {locked && (
            <p className="text-sm text-slate-600">
              Kamu keluar aplikasi {guard.maxExits} kali. Jawaban yang sudah terisi ({summary?.answered}/{summary?.total}) dikirim otomatis dan kejadian dicatat.
            </p>
          )}
          {result && (
            <div className="rounded-3xl border border-slate-200 bg-white p-4">
              <p className="text-xs text-slate-500">{exam?.subjectName} · {TYPE_LABEL[exam?.attemptType]}</p>
              <p className="my-2 text-5xl font-extrabold text-indigo-600 dark:text-white">{result.score ?? "—"}</p>
              <div className="flex justify-around text-sm font-bold">
                <span className="text-emerald-600">{result.correct_answers ?? 0} ✓</span>
                <span className="text-rose-600">{result.incorrect_or_unanswered ?? 0} ✗/–</span>
                <span className="text-slate-500">dari {result.total_questions ?? summary?.total}</span>
              </div>
              {result.submitted_after_deadline && <p className="mt-2 text-xs text-amber-700">Dikirim setelah waktu habis; hanya jawaban tersimpan yang dinilai.</p>}
            </div>
          )}
          {exam && (
            <Link href={`/m/pembahasan?attemptId=${encodeURIComponent(exam.attemptId)}`} className="block rounded-full bg-indigo-600 px-5 py-3 text-sm font-bold text-white">
              Lihat pembahasan
            </Link>
          )}
          <Link href="/m/beranda" className="block rounded-full border-2 border-indigo-600 px-5 py-3 text-sm font-bold text-indigo-600 dark:border-indigo-400 dark:text-white">
            Ke Beranda
          </Link>
        </div>
      </div>
    );
  }

  if (!exam) return null;
  const question = exam.questions[index];
  const last = index === exam.questions.length - 1;
  const isMarked = marked.includes(index);
  const busy = phase === "submitting";

  // PGK_KATEGORI baru dihitung terjawab bila semua pernyataan diisi; kirim diblokir dengan toast bila ada yang kosong.
  function openSubmitSheet() {
    const numbers = unansweredNumbers(exam.questions, answers);
    if (numbers.length) {
      setSheet(null);
      setToast(incompleteMessage(numbers));
      return;
    }
    setSheet("submit");
  }

  return (
    <div className="relative flex min-h-0 flex-1 flex-col">
      <header className="shrink-0 space-y-2 border-b border-slate-200 bg-white px-4 pb-2 pt-[max(env(safe-area-inset-top),10px)]">
        <div className="flex items-center justify-between gap-2">
          <div className="min-w-0">
            {strict ? (
              <p className="truncate text-[11px] font-bold text-slate-500">🔒 {exam.subjectName} · {TYPE_LABEL[exam.attemptType]}</p>
            ) : (
              <Link href="/m/beranda" className="text-[11px] font-bold text-indigo-600 dark:text-white">← Keluar (jawaban tersimpan otomatis)</Link>
            )}
            <p className="text-base font-extrabold">Soal {index + 1} / {exam.questions.length}</p>
          </div>
          {remaining !== null && (
            <span className={`shrink-0 rounded-xl px-3 py-1 text-sm font-extrabold tabular-nums ${TONE[timerTone(remaining)]}`} aria-label={`Sisa waktu ${formatTime(remaining)}`}>
              ⏱ {formatTime(remaining)}
            </span>
          )}
        </div>
        {remaining !== null && (
          <div className="h-1.5 overflow-hidden rounded-full bg-slate-100">
            <div
              className="h-full rounded-full bg-indigo-600 transition-[width] duration-300"
              style={{
                width: `${Math.max(0, Math.min(100, (remaining / (exam.durationMinutes > 0 ? exam.durationMinutes * 60 : Math.max(remaining, 1))) * 100))}%`,
              }}
            />
          </div>
        )}
      </header>

      <div className="min-h-0 flex-1 overflow-y-auto px-4 py-3">
        <ExamQuestion key={question.id} question={question} answer={answers[question.id]} onChoose={choose} disabled={busy} />
      </div>

      <footer className="shrink-0 space-y-2 border-t border-slate-200 bg-white px-4 pb-[max(env(safe-area-inset-bottom),10px)] pt-2">
        <div className="flex items-center justify-between">
          <button
            type="button"
            aria-pressed={isMarked}
            onClick={() => setMarked((current) => (current.includes(index) ? current.filter((i) => i !== index) : [...current, index]))}
            className={`min-h-10 rounded-xl px-3 text-xs font-bold ${isMarked ? "bg-amber-500 text-white" : "bg-amber-100 text-amber-800"}`}
          >
            🚩 Ragu
          </button>
          <button type="button" onClick={() => setSheet("nav")} className="min-h-10 rounded-xl bg-indigo-100 px-3 text-xs font-bold text-indigo-700">
            ▦ Daftar soal ({summary?.answered}/{summary?.total})
          </button>
        </div>
        <div className="flex gap-2">
          <button
            type="button"
            disabled={index === 0 || busy}
            onClick={() => setIndex((value) => value - 1)}
            className="min-h-12 flex-1 rounded-full border-2 border-indigo-600 text-sm font-bold text-indigo-600 disabled:opacity-40 dark:bg-indigo-600 dark:text-white"
          >
            ‹ Sebelum
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={() => (last ? openSubmitSheet() : setIndex((value) => value + 1))}
            className="min-h-12 flex-1 rounded-full bg-indigo-600 text-sm font-bold text-white disabled:opacity-60"
          >
            {last ? "Selesai" : "Lanjut ›"}
          </button>
        </div>
      </footer>

      {toast && (
        <div role="alert" className="absolute inset-x-4 top-[max(env(safe-area-inset-top),64px)] z-20 rounded-2xl bg-slate-900 px-4 py-3 text-sm text-white shadow-lg">
          {toast}
        </div>
      )}

      {sheet === "nav" && (
        <Sheet title="Daftar Soal" onClose={() => setSheet(null)}>
          <div className="flex flex-wrap gap-x-4 gap-y-1 text-[11px] text-slate-500">
            <span>● Terjawab {summary.answered}</span>
            <span>● Ragu {summary.flagged}</span>
            <span>○ Kosong {summary.unanswered}</span>
          </div>
          <div className="grid grid-cols-5 gap-2">
            {exam.questions.map((item, i) => (
              <button
                key={item.id}
                type="button"
                aria-label={`Soal ${i + 1}`}
                onClick={() => {
                  setIndex(i);
                  setSheet(null);
                }}
                className={`grid aspect-square place-items-center rounded-xl border-2 text-sm ${CELL[questionStatus(i, item, answers, marked, index)]}`}
              >
                {i + 1}
              </button>
            ))}
          </div>
          <button type="button" onClick={openSubmitSheet} className="w-full rounded-full bg-indigo-600 px-5 py-3 text-sm font-bold text-white">
            Selesai &amp; Kirim
          </button>
        </Sheet>
      )}

      {sheet === "submit" && (
        <Sheet title="Kirim jawaban?" onClose={() => setSheet(null)}>
          <p className="text-sm text-slate-600">
            Terjawab {summary.answered} dari {summary.total} soal.
            {summary.unanswered > 0 && <b className="text-rose-600"> {summary.unanswered} soal masih kosong.</b>}
            {summary.flagged > 0 && <b className="text-amber-600"> {summary.flagged} soal ditandai ragu.</b>}
          </p>
          <div className="flex gap-2">
            <button type="button" onClick={() => setSheet(null)} className="min-h-12 flex-1 rounded-full border-2 border-indigo-600 text-sm font-bold text-indigo-600">
              Periksa lagi
            </button>
            <button type="button" onClick={() => void finish("manual")} className="min-h-12 flex-1 rounded-full bg-indigo-600 text-sm font-bold text-white">
              Kirim
            </button>
          </div>
        </Sheet>
      )}

      {phase === "submitting" && (
        <div className="absolute inset-0 z-40 grid place-items-center bg-white/80" role="status">
          <p className="text-sm font-bold text-slate-700">Mengirim jawaban…</p>
        </div>
      )}

      {phase === "submit-error" && (
        <Sheet title="Jawaban belum terkirim" onClose={() => { setPhase("running"); setToast(""); }}>
          <Notice tone="error">{toast || "Periksa koneksi internet, lalu coba lagi."}</Notice>
          <div className="flex gap-2">
            <button type="button" onClick={() => { setPhase("running"); setToast(""); }} className="min-h-12 flex-1 rounded-full border-2 border-indigo-600 text-sm font-bold text-indigo-600">
              Periksa jawaban
            </button>
            <button type="button" onClick={() => void finish(lastReason.current)} className="min-h-12 flex-1 rounded-full bg-indigo-600 text-sm font-bold text-white">
              Coba kirim lagi
            </button>
          </div>
        </Sheet>
      )}

      {strict && guard.warning && phase === "running" && (
        <div className="absolute inset-0 z-50 grid place-items-center bg-black/60 p-6" role="alertdialog" aria-modal="true" aria-labelledby="exit-title">
          <div className="w-full max-w-sm space-y-3 rounded-3xl bg-white p-5 text-center">
            <p className="text-4xl" aria-hidden="true">⚠️</p>
            <h2 id="exit-title" className="text-lg font-extrabold">Kamu keluar dari ujian</h2>
            <p className="text-sm text-slate-600">
              Pelanggaran {guard.exits} dari {guard.maxExits}. Jika keluar aplikasi sekali lagi{guard.maxExits - guard.exits > 1 ? ` (${guard.maxExits - guard.exits}x lagi)` : ""}, sesi dikunci dan jawaban dikirim otomatis.
            </p>
            <p className="text-lg tracking-widest" aria-hidden="true">
              {Array.from({ length: guard.maxExits }, (_, i) => (i < guard.exits ? "●" : "○")).join(" ")}
            </p>
            <button type="button" onClick={guard.dismissWarning} className="w-full rounded-full bg-indigo-600 px-5 py-3 text-sm font-bold text-white">
              Kembali ke ujian
            </button>
          </div>
        </div>
      )}
    </div>
  );
}

export default function MobileExam() {
  return (
    <Suspense fallback={<div className="grid flex-1 place-items-center" role="status"><p className="text-sm text-slate-500">Menyiapkan ujian…</p></div>}>
      <ExamContent />
    </Suspense>
  );
}
