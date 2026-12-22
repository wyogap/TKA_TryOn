"use client";

import { Suspense, useEffect, useMemo, useState } from "react";
import Link from "next/link";
import { useSearchParams } from "next/navigation";
import { ChevronLeft } from "lucide-react";
import LearningMaterial from "@/components/learning-material";
import { supabase } from "@/lib/supabase";
import { getTypeLabel, normalizeType } from "@/lib/student/exam.js";
import {
  REVIEW_FILTERS,
  STATUS_LABEL,
  buildAttemptCompetency,
  categoryState,
  filterIndexes,
  optionState,
  reviewStatus,
  reviewSummary,
  reviewTypeLabel,
} from "@/lib/m/review.mjs";
import { Card, LevelChip, Notice } from "@/components/m/ui";

const CELL = {
  correct: "border-emerald-300 bg-emerald-100 text-emerald-700",
  wrong: "border-rose-300 bg-rose-100 text-rose-700",
  unanswered: "border-slate-200 bg-slate-100 text-slate-600",
};
const BOX = {
  key: "border-emerald-300 bg-emerald-50",
  wrong: "border-rose-300 bg-rose-50",
  neutral: "border-slate-200 bg-white",
};

function Answers({ item }) {
  if (normalizeType(item.question_type) === "PGK_KATEGORI") {
    return (
      <div className="space-y-2">
        {(item.category_items || []).map((category) => {
          const state = categoryState(item, category);
          return (
            <div key={category.item_number} className={`rounded-2xl border p-3 text-sm ${state.correct ? BOX.key : BOX.wrong}`}>
              <div className="flex gap-2">
                <b>{category.item_number}.</b>
                <div className="min-w-0 flex-1"><LearningMaterial value={category.item_text} /></div>
              </div>
              <p className="mt-1 text-xs">Jawabanmu: <b>{state.student}</b></p>
              <p className="text-xs font-semibold text-emerald-700">Kunci: {state.key}</p>
            </div>
          );
        })}
      </div>
    );
  }
  return (
    <div className="space-y-2">
      {(item.options || []).map((option) => {
        const state = optionState(item, option);
        return (
          <div key={option.option_code} className={`rounded-2xl border p-3 text-sm ${BOX[state.tone]}`}>
            <div className="flex items-start gap-2">
              <b>{option.option_code}.</b>
              <div className="min-w-0 flex-1"><LearningMaterial value={option.option_text} /></div>
            </div>
            {(state.selected || state.isKey) && (
              <p className="mt-1 flex gap-3 text-[11px] font-bold">
                {state.selected && <span className="text-slate-700">Jawabanmu</span>}
                {state.isKey && <span className="text-emerald-700">✓ Kunci</span>}
              </p>
            )}
          </div>
        );
      })}
    </div>
  );
}

function ReviewContent() {
  const attemptId = useSearchParams().get("attemptId") || "";
  const filterKey = attemptId ? `m-pembahasan-filter:${attemptId}` : "m-pembahasan-filter";
  const [state, setState] = useState({ loading: true, review: null, error: "" });
  const [filter, setFilter] = useState(() => {
    try {
      const saved = typeof window !== "undefined" ? window.sessionStorage.getItem(filterKey) : null;
      return ["all", "wrong", "correct", "unanswered", "competency"].includes(saved) ? saved : "all";
    } catch {
      return "all";
    }
  });
  const [cursor, setCursor] = useState(0);

  function selectFilter(next) {
    setFilter(next);
    setCursor(0);
    try {
      window.sessionStorage.setItem(filterKey, next);
    } catch {}
  }

  useEffect(() => {
    let active = true;
    async function load() {
      if (!attemptId) {
        setState({ loading: false, review: null, error: "Sesi tidak ditemukan." });
        return;
      }
      const { data, error } = await supabase.rpc("get_exam_attempt_review", { p_attempt_id: attemptId });
      if (!active) return;
      if (error) setState({ loading: false, review: null, error: error.message || "Pembahasan belum berhasil dimuat." });
      else if (!data) setState({ loading: false, review: null, error: "Data pembahasan belum tersedia." });
      else {
        const type = String(data.attempt_type || "").toUpperCase();
        if (type !== "TRYOUT" && type !== "ASSESSMENT") {
          setFilter((current) => {
            if (current !== "competency") return current;
            try {
              window.sessionStorage.setItem(filterKey, "all");
            } catch {}
            return "all";
          });
        }
        setState({ loading: false, review: data, error: "" });
      }
    }
    void load();
    return () => {
      active = false;
    };
  }, [attemptId, filterKey]);

  const questions = useMemo(() => state.review?.questions || [], [state.review]);
  const attemptType = String(state.review?.attempt_type || "").toUpperCase();
  const showCompetencyTab = attemptType === "ASSESSMENT" || attemptType === "TRYOUT";
  const competencyGroups = useMemo(
    () => (showCompetencyTab ? buildAttemptCompetency(questions) : []),
    [showCompetencyTab, questions],
  );
  const summary = useMemo(() => (state.review ? reviewSummary(state.review) : null), [state.review]);
  const indexes = useMemo(() => (filter === "competency" ? [] : filterIndexes(questions, filter)), [questions, filter]);
  const position = Math.min(cursor, Math.max(0, indexes.length - 1));
  const currentIndex = indexes[position];
  const item = currentIndex === undefined ? null : questions[currentIndex];

  return (
    <div className="space-y-4">
      <Link href="/m/riwayat" className="flex min-h-11 items-center gap-1 text-sm font-bold text-indigo-600 dark:text-white">
        <ChevronLeft size={18} aria-hidden="true" />
        Pembahasan
      </Link>
      {state.loading && <p role="status" className="py-8 text-center text-sm text-slate-500">Memuat pembahasan…</p>}
      {state.error && <Notice tone="error">{state.error}</Notice>}

      {summary && (
        <Card>
          <p className="text-xs text-slate-500">{reviewTypeLabel(state.review.attempt_type)}</p>
          <div className="mt-1 flex items-end justify-between">
            <p className="text-4xl font-extrabold text-indigo-600 dark:text-white">{summary.score.toFixed(0)}</p>
            <div className="text-right text-xs">
              <p><b className="text-emerald-600">{summary.counts.correct} benar</b> · <b className="text-rose-600">{summary.counts.wrong} salah</b> · <b className="text-slate-500">{summary.counts.unanswered} kosong</b></p>
              <p className="text-slate-500">
                {formatDurationHHMM(state.review)
                  ? `dikerjakan ${formatDurationHHMM(state.review)} menit`
                  : `dari ${summary.total} soal`}
              </p>
            </div>
          </div>
        </Card>
      )}

      {questions.length > 0 && (
        <>
          <div className="flex gap-2 overflow-x-auto [scrollbar-width:none] [&::-webkit-scrollbar]:hidden" role="tablist" aria-label="Filter soal">
            {REVIEW_FILTERS.map((entry) => (
              <button
                key={entry.id}
                type="button"
                role="tab"
                aria-selected={filter === entry.id}
                onClick={() => selectFilter(entry.id)}
                className={`shrink-0 rounded-xl px-3.5 py-1.5 text-xs font-bold ${filter === entry.id ? "bg-indigo-600 text-white" : "bg-indigo-100 text-indigo-700"}`}
              >
                {entry.label}
              </button>
            ))}
            {showCompetencyTab && (
              <button
                type="button"
                role="tab"
                aria-selected={filter === "competency"}
                onClick={() => selectFilter("competency")}
                className={`shrink-0 rounded-xl px-3.5 py-1.5 text-xs font-bold ${filter === "competency" ? "bg-indigo-600 text-white" : "bg-indigo-100 text-indigo-700"}`}
              >
                Kompetensi
              </button>
            )}
          </div>
          {filter === "competency" ? (
            <div className="space-y-3" aria-label="Kompetensi per tema dan topik">
              {competencyGroups.map((group) => (
                <Card key={group.theme} className="space-y-2.5">
                  <p className="text-sm font-extrabold text-slate-900 dark:text-white">{group.theme}</p>
                  <div className="divide-y divide-slate-100 dark:divide-slate-800">
                    {group.topics.map((topic) => (
                      <div key={topic.topic} className="flex items-center justify-between gap-3 py-2 first:pt-0 last:pb-0">
                        <div className="min-w-0">
                          <p className="break-words text-xs font-bold text-slate-800 dark:text-slate-100">{topic.topic}</p>
                          <p className="text-[11px] text-slate-500">
                            {topic.correct}/{topic.total} benar ({topic.score}%)
                          </p>
                        </div>
                        <LevelChip level={topic.level} />
                      </div>
                    ))}
                  </div>
                </Card>
              ))}
            </div>
          ) : (
            <>
              <div className="flex gap-2 overflow-x-auto pb-1 [scrollbar-width:none] [&::-webkit-scrollbar]:hidden" aria-label="Nomor soal">
                {indexes.map((index, i) => (
                  <button
                    key={questions[index].question_id || index}
                    type="button"
                    aria-label={`Soal ${questions[index].question_order || index + 1}: ${STATUS_LABEL[reviewStatus(questions[index])]}`}
                    aria-current={i === position ? "true" : undefined}
                    onClick={() => setCursor(i)}
                    className={`grid size-10 shrink-0 place-items-center rounded-xl border-2 text-sm font-bold ${CELL[reviewStatus(questions[index])]} ${i === position ? "ring-2 ring-indigo-600 ring-offset-1" : ""}`}
                  >
                    {questions[index].question_order || index + 1}
                  </button>
                ))}
              </div>
              {indexes.length === 0 && <Notice tone="info">Tidak ada soal pada filter ini.</Notice>}
            </>
          )}
        </>
      )}

      {filter !== "competency" && item && (
        <article className="space-y-3" aria-label={`Soal nomor ${item.question_order || currentIndex + 1}`}>
          <div className="flex items-center justify-between">
            <h2 className="text-base font-extrabold">Soal {item.question_order || currentIndex + 1}</h2>
            <span className={`rounded-lg px-2 py-0.5 text-[11px] font-bold ${CELL[reviewStatus(item)]}`}>{STATUS_LABEL[reviewStatus(item)]}</span>
          </div>
          <p className="text-[11px] font-semibold text-slate-500">{getTypeLabel(normalizeType(item.question_type))}</p>
          {item.stimulus?.content_text && (
            <div className="rounded-2xl border border-slate-200 bg-white p-3 text-sm"><LearningMaterial value={item.stimulus.content_text} /></div>
          )}
          <div className="rounded-2xl border border-slate-200 bg-white p-3 text-sm leading-relaxed"><LearningMaterial value={item.question_text} /></div>
          <Answers item={item} />
          {item.explanation && (
            <div className="rounded-2xl border border-indigo-100 bg-indigo-50 p-3">
              <p className="text-xs font-bold text-indigo-700">💡 Pembahasan</p>
              <div className="mt-1 text-sm"><LearningMaterial value={item.explanation} /></div>
            </div>
          )}
          <div className="flex gap-2 pt-1">
            <button type="button" disabled={position === 0} onClick={() => setCursor(position - 1)} className="min-h-12 flex-1 rounded-full border-2 border-indigo-600 text-sm font-bold text-indigo-600 disabled:opacity-40 dark:bg-indigo-600 dark:text-white">‹ Sebelum</button>
            <button type="button" disabled={position >= indexes.length - 1} onClick={() => setCursor(position + 1)} className="min-h-12 flex-1 rounded-full bg-indigo-600 text-sm font-bold text-white disabled:opacity-40">Lanjut ›</button>
          </div>
        </article>
      )}
    </div>
  );
}

function formatDurationHHMM(review) {
  const start = review?.started_at ? new Date(review.started_at).getTime() : NaN;
  const end = review?.submitted_at ? new Date(review.submitted_at).getTime() : NaN;
  if (!Number.isFinite(start) || !Number.isFinite(end) || end < start) return null;
  const totalMinutes = Math.floor((end - start) / 60000);
  const hh = String(Math.floor(totalMinutes / 60)).padStart(2, "0");
  const mm = String(totalMinutes % 60).padStart(2, "0");
  return `${hh}:${mm}`;
}

export default function MobileReviewAttempt() {
  return (
    <Suspense fallback={<p role="status" className="py-8 text-center text-sm text-slate-500">Memuat pembahasan…</p>}>
      <ReviewContent />
    </Suspense>
  );
}
