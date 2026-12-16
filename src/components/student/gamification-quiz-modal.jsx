"use client";

import { useEffect, useState } from "react";
import { ArrowLeft, ArrowRight, X } from "lucide-react";
import { BossFightChoices } from "@/components/student/fightboss/BossFightQuestions";
import LearningMaterial from "@/components/learning-material";
import { useBackNavigationLock } from "@/lib/use-back-navigation-lock";

function safeMediaUrl(value) {
  try {
    const url = new URL(value);
    return ["https:", "http:"].includes(url.protocol) ? url.href : null;
  } catch {
    return null;
  }
}

/**
 * Pop-up kuis bersama untuk gamifikasi (VirtualPet: Kuiz/HOTS/Misi Penyelamatan
 * dan MapAdventure: Latihan/Misi Sampingan/Pos Penjaga).
 * Mendukung timer per pertanyaan (Misi Sampingan) dan daftar tool opsional per gamifikasi.
 */
export default function GamificationQuizModal({
  title,
  subtitle,
  questionIndex = 0,
  totalQuestions = 1,
  timed = false,
  seconds = 0,
  percent = 100,
  question,
  selection = [],
  selected = -1,
  categories = {},
  disabled = false,
  onSelect,
  onCategory,
  tools = [],
  clueText = "",
  errorMessage = "",
  toastMessage = "",
  statusMessage = "",
  canPrev = false,
  hasNext = false,
  onPrev,
  onNext,
  onFinish,
  finishLabel = "Selesai",
  busy = false,
  onClose,
  closeOnBackdrop = false,
  titleId = "gamification-quiz-title",
}) {
  const stimulusLink = safeMediaUrl(question?.stimulus?.file_url);
  const clampedPercent = Math.max(0, Math.min(100, Number(percent) || 0));
  const [dismissedToast, setDismissedToast] = useState("");
  useEffect(() => {
    if (!toastMessage) return;
    const timer = setTimeout(() => setDismissedToast(toastMessage), 4000);
    return () => clearTimeout(timer);
  }, [toastMessage]);
  const visibleToast = toastMessage && dismissedToast !== toastMessage ? toastMessage : "";
  useBackNavigationLock(true, {
    lockKey: "gamification-quiz-modal",
    beforeUnloadMessage: "Kuis masih berlangsung.",
  });

  return (
    <div
      onClick={(event) => {
        if (closeOnBackdrop && onClose && event.target === event.currentTarget) {
          onClose();
        }
      }}
      className="fixed inset-0 z-[60] flex items-end justify-center border-b-4 border-red-500 bg-black/50 p-0 pt-[env(safe-area-inset-top)] backdrop-blur-sm sm:items-center sm:p-5"
    >
      <section
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        className="vp-modal m-0 flex max-h-[92dvh] w-full max-w-3xl flex-col overflow-hidden rounded-t-3xl rounded-b-none border-b-4 border-blue-500 bg-white text-slate-900 shadow-2xl dark:bg-slate-900 dark:text-slate-100 sm:rounded-3xl"
      >
        <div className="shrink-0 border-b border-slate-200 px-5 py-4 dark:border-slate-800 sm:px-7">
          <div className="flex flex-wrap items-start justify-between gap-2">
            <div className="min-w-0 flex-1">
              <p className="text-sm font-bold">
                {title} · Soal {questionIndex + 1}/{totalQuestions}
                {!timed && " · Tanpa batas waktu"}
              </p>
              {subtitle && (
                <p className="mt-1 text-xs text-slate-500 dark:text-slate-400">{subtitle}</p>
              )}
            </div>
            <div className="flex shrink-0 items-center gap-2">
              {timed && (
                <span
                  role="timer"
                  className={`rounded-xl px-3 py-1 text-sm font-extrabold tabular-nums ${
                    seconds <= 10
                      ? "bg-rose-100 text-rose-700 dark:bg-rose-950/60 dark:text-rose-300"
                      : "bg-indigo-100 text-indigo-700 dark:bg-indigo-950/60 dark:text-indigo-300"
                  }`}
                  aria-label={`Sisa waktu ${seconds} detik`}
                >
                  ⏱ {seconds}d
                </span>
              )}
              {onClose && (
                <button
                  type="button"
                  onClick={onClose}
                  aria-label="Tutup"
                  className="inline-flex h-8 w-8 items-center justify-center rounded-lg border border-slate-200 text-slate-500 transition hover:bg-slate-100 hover:text-slate-800 dark:border-slate-700 dark:text-slate-400 dark:hover:bg-slate-800 dark:hover:text-slate-100"
                >
                  <X size={16} aria-hidden="true" />
                </button>
              )}
            </div>
          </div>

          {timed && (
            <div className="mt-2.5 h-1.5 overflow-hidden rounded-full bg-slate-100 dark:bg-slate-800">
              <div
                className={`h-full rounded-full transition-[width] duration-300 ${
                  seconds <= 10 ? "bg-rose-500" : "bg-indigo-600"
                }`}
                style={{ width: `${clampedPercent}%` }}
              />
            </div>
          )}
        </div>

        <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-5 py-4 sm:px-7 sm:py-5">

        {question?.stimulus && (
          <aside className="mt-0 mb-4 rounded-xl bg-slate-100/80 p-4 dark:bg-slate-800/70">
            {question.stimulus.content_text && (
              <LearningMaterial value={question.stimulus.content_text} />
            )}
            {question.stimulus.media_description && (
              <p className="mt-2 text-sm text-slate-600 dark:text-slate-300">
                {question.stimulus.media_description}
              </p>
            )}
            {stimulusLink && (
              <a
                href={stimulusLink}
                target="_blank"
                rel="noopener noreferrer"
                className="mt-2 inline-block text-sm font-semibold text-indigo-600 underline dark:text-indigo-400"
              >
                Buka media stimulus
              </a>
            )}
          </aside>
        )}

        {question?.instruction && (
          <p className="my-3 whitespace-pre-wrap text-sm text-slate-700 dark:text-slate-300">
            {question.instruction}
          </p>
        )}

        <div id={titleId} className="my-4 text-lg font-bold">
          <LearningMaterial value={question?.text || ""} />
        </div>

        <fieldset disabled={disabled} className="space-y-3">
          <BossFightChoices
            question={{
              ...question,
              optionDetails: question?.options || [],
              options: (question?.options || []).map((option) => option.option_text),
            }}
            selection={selection}
            selected={selected}
            categories={categories}
            disabled={disabled}
            showInstructions={false}
            onSelect={(...args) => {
              if (toastMessage) setDismissedToast(toastMessage);
              onSelect?.(...args);
            }}
            onCategory={(...args) => {
              if (toastMessage) setDismissedToast(toastMessage);
              onCategory?.(...args);
            }}
          />
        </fieldset>

        {clueText && (
          <p className="mt-4 whitespace-pre-wrap rounded-xl bg-amber-100 p-4 text-sm text-amber-900 dark:bg-amber-950/60 dark:text-amber-200">
            💡 {clueText}
          </p>
        )}

        {errorMessage && (
          <p role="alert" className="mt-4 text-sm text-rose-600 dark:text-rose-400">
            {errorMessage}
          </p>
        )}
        {statusMessage && (
          <p className="mt-3 text-xs text-slate-500 dark:text-slate-400">
            {statusMessage}
          </p>
        )}
        </div>

        <div className="shrink-0 space-y-2.5 border-t border-b-4 border-slate-200 border-b-emerald-500 bg-white px-5 pt-3 pb-6 dark:border-slate-800 dark:border-b-emerald-500 dark:bg-slate-900 sm:px-7">
          {(question?.type === "PGK_KATEGORI" || question?.type === "PGK_MA" || tools.length > 0) && (
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="text-xs font-semibold text-slate-600 dark:text-slate-300">
                {question?.type === "PGK_KATEGORI" && (
                  <span>
                    Terisi:{" "}
                    {
                      Object.keys(categories || {}).filter(
                        (k) =>
                          categories[k] !== undefined &&
                          categories[k] !== null &&
                          categories[k] !== "",
                      ).length
                    }{" "}
                    dari {(question.category_items || []).length} pernyataan
                  </span>
                )}
                {question?.type === "PGK_MA" && (
                  <span>Dipilih: {(selection || []).length} jawaban</span>
                )}
              </div>
              {tools.length > 0 && (
                <div className="ml-auto flex flex-wrap items-center justify-end gap-1.5">
                  {tools.map((tool) => (
                    <span
                      key={tool.id}
                      className="group relative inline-flex"
                      tabIndex={0}
                      aria-label={tool.description}
                    >
                      <button
                        type="button"
                        className="rounded-xl border border-slate-200 px-2.5 py-1.5 text-xs font-semibold disabled:opacity-40 dark:border-slate-700 sm:px-3 sm:py-2 sm:text-sm"
                        aria-label={tool.description}
                        aria-describedby={`quiz-tool-${tool.id}`}
                        disabled={tool.disabled}
                        onClick={tool.onUse}
                      >
                        <span aria-hidden="true">
                          {tool.symbol} {tool.stock}
                        </span>
                      </button>
                      <span
                        id={`quiz-tool-${tool.id}`}
                        role="tooltip"
                        className="pointer-events-none absolute bottom-full right-0 z-10 mb-2 hidden w-48 rounded-lg bg-slate-950 p-2 text-xs text-white group-hover:block group-focus-within:block"
                      >
                        {tool.description}
                      </span>
                    </span>
                  ))}
                </div>
              )}
            </div>
          )}

          <div className="grid grid-cols-2 gap-2">
            <button
              type="button"
              aria-label="Sebelum"
              disabled={!canPrev || busy}
              onClick={onPrev}
              className="inline-flex w-full items-center justify-center gap-1.5 rounded-xl border border-slate-200 px-3 py-2.5 text-sm font-bold disabled:opacity-40 dark:border-slate-700 sm:px-4"
            >
              <ArrowLeft size={16} aria-hidden="true" />
              <span>Sebelum</span>
            </button>
            {hasNext ? (
              <button
                type="button"
                aria-label="Lanjut"
                disabled={busy}
                onClick={onNext}
                className="inline-flex w-full items-center justify-center gap-1.5 rounded-xl bg-indigo-600 px-3 py-2.5 text-sm font-bold text-white disabled:opacity-40 sm:px-4"
              >
                <span>Lanjut</span>
                <ArrowRight size={16} aria-hidden="true" />
              </button>
            ) : (
              <button
                type="button"
                disabled={busy}
                onClick={() => {
                  setDismissedToast("");
                  onFinish?.();
                }}
                className="inline-flex w-full items-center justify-center gap-1.5 rounded-xl bg-emerald-600 px-4 py-2.5 text-sm font-bold text-white disabled:opacity-40"
              >
                {finishLabel}
              </button>
            )}
          </div>
        </div>
      </section>
      {visibleToast && (
        <div
          role="status"
          aria-live="polite"
          className="pointer-events-none fixed inset-x-0 bottom-6 z-[80] flex justify-center px-4"
        >
          <div className="rounded-2xl border border-amber-200 bg-white/95 px-5 py-3 text-center text-sm font-bold text-amber-800 shadow-xl backdrop-blur-sm dark:border-amber-700 dark:bg-slate-900/95 dark:text-amber-200">
            {visibleToast}
          </div>
        </div>
      )}
    </div>
  );
}
