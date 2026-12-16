import React from "react";
import LearningMaterial from "@/components/learning-material";
import { normalizeType, normalizePayload } from "@/lib/student/exam";

export function QuestionNavigation({
  questions = [],
  id = "review-question-navigation",
  title = "Navigasi Soal",
  getHref = (index) => `#review-question-${index + 1}`,
  renderItem,
  className = "",
}) {
  return (
    <div id={id} className={`scroll-mt-24 rounded-xl border border-slate-300 bg-white p-5 text-slate-900 shadow-sm dark:border-slate-700 dark:bg-slate-900 dark:text-slate-100 ${className}`}>
      <h2 className="text-xl font-extrabold">{title}</h2>
      <nav
        className="mt-4 flex flex-wrap gap-2"
        aria-label="Navigasi soal"
        onClick={(event) => {
          const link = event.target.closest?.('a[href^="#review-question-"]');
          if (!link || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
          const scope = event.currentTarget.closest('[role="dialog"]') || document;
          const target = scope.querySelector(link.getAttribute("href"));
          if (!target) return;
          // Review navigation scrolls locally without adding hash/history entries.
          event.preventDefault();
          target.scrollIntoView({ behavior: "smooth", block: "start" });
        }}
      >
        {questions.map((item, index) => (
          <React.Fragment key={item.question_id || index}>
            {renderItem ? renderItem(item, index) : (
              <a
                href={getHref(index)}
                className="grid h-10 w-10 place-items-center rounded-lg border border-slate-200 bg-slate-100 text-sm font-bold text-slate-600 transition hover:scale-105 dark:border-slate-700 dark:bg-slate-800 dark:text-slate-200"
              >
                {item.question_order || index + 1}
              </a>
            )}
          </React.Fragment>
        ))}
      </nav>
    </div>
  );
}

export function QuestionReviewList({
  questions = [],
  getStatus = (item) => item.is_correct === true ? "BENAR" : item.is_correct === false ? "SALAH" : "PERIKSA JAWABAN",
  getTypeLabel,
  renderAnswer = (item) => <RenderAnswer item={item} />,
  className = "",
}) {
  return (
    <section className={`space-y-5 ${className}`}>
      {questions.map((item, index) => {
        const correct = item.is_correct === true;
        const incorrect = item.is_correct === false;
        return (
          <article
            id={`review-question-${index + 1}`}
            key={item.question_id || index}
            className={`scroll-mt-24 rounded-xl border p-5 text-slate-900 shadow-sm dark:text-slate-100 ${
              correct ? "border-green-200 bg-green-50/30 dark:border-green-800 dark:bg-green-950/40" : incorrect ? "border-red-200 bg-red-50/30 dark:border-red-800 dark:bg-red-950/40" : "border-slate-200 bg-white dark:border-slate-700 dark:bg-slate-900"
            }`}
          >
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h3 className="font-bold text-slate-900 dark:text-slate-100">Soal Nomor {item.question_order || index + 1}</h3>
              <span className={`rounded-full px-3 py-1 text-xs font-bold ${correct ? "bg-green-100 text-green-700 dark:bg-green-900 dark:text-green-200" : incorrect ? "bg-red-100 text-red-700 dark:bg-red-900 dark:text-red-200" : "bg-slate-100 text-slate-600 dark:bg-slate-800 dark:text-slate-200"}`}>
                {getStatus(item)}
              </span>
            </div>
            {getTypeLabel && <p className="mt-2 text-xs font-semibold text-blue-700 dark:text-blue-300">{getTypeLabel(item)}</p>}
            {item.stimulus?.content_text && (
              <div className="mt-4 rounded-lg bg-slate-50 p-4 text-sm leading-6 text-slate-900 dark:bg-slate-800 dark:text-slate-100">
                <LearningMaterial value={item.stimulus.content_text} />
              </div>
            )}
            <div className="mt-4 text-sm font-medium leading-7 text-slate-900 dark:text-slate-100">
              <LearningMaterial value={item.question_text} />
            </div>
            {renderAnswer(item)}
            {item.explanation && (
              <div className="mt-4 rounded-lg border border-blue-100 bg-blue-50 p-4 dark:border-blue-800 dark:bg-blue-950/40">
                <p className="text-xs font-bold uppercase text-blue-700 dark:text-blue-300">Pembahasan</p>
                <div className="mt-2 text-sm leading-6 text-slate-700 dark:text-slate-200">
                  <LearningMaterial value={item.explanation} />
                </div>
              </div>
            )}
          </article>
        );
      })}
    </section>
  );
}

export function RenderAnswer({ item }) {
  if (!item) return null;
  const payload = normalizePayload(item.answer_payload);
  const type = normalizeType(item.question_type);

  if (type === "PGK_KATEGORI") {
    return (
      <div className="mt-4 space-y-3">
        {(item.category_items || []).map((category) => {
          const student = String(
            payload.category_answers[String(category.item_number)] || "Belum dijawab"
          ).toUpperCase();
          const correct = String(category.correct_category || "-").toUpperCase();
          const isCorrect = student === correct;
          return (
            <div key={category.item_number} className={`rounded-lg border p-3 text-sm text-slate-900 dark:text-slate-100 ${isCorrect ? "border-green-300 bg-green-50 dark:border-green-700 dark:bg-green-950/40" : "border-red-300 bg-red-50 dark:border-red-700 dark:bg-red-950/40"}`}>
            <div className="flex flex-wrap items-start gap-2">
              <span className="font-bold">{category.item_number}.</span>
              <div className="choice-media min-w-0 flex-1">
                <LearningMaterial value={category.item_text} />
              </div>
              <div className="ml-auto flex w-full shrink-0 flex-col items-start gap-1 text-left text-xs sm:w-auto sm:items-end sm:text-right">
                <span>Jawaban siswa: <strong>{student}</strong></span>
                <span className="font-semibold text-green-700 dark:text-green-300">Kunci jawaban: {correct}</span>
              </div>
            </div>
            </div>
          );
        })}
      </div>
    );
  }

  return (
    <div className="mt-4 space-y-2">
      {(item.options || []).map((option) => {
        const selected = payload.option_codes.includes(option.option_code);
        // Pada PGK_MA, kunci yang tidak dipilih siswa termasuk jawaban meleset
        // sehingga tetap ditandai merah, bukan hijau.
        const missedCorrect =
          type === "PGK_MA" && option.is_correct === true && !selected;
        const boxClass =
          option.is_correct && !missedCorrect
            ? "border-green-300 bg-green-50 dark:border-green-700 dark:bg-green-950/40"
            : selected || missedCorrect
              ? "border-red-300 bg-red-50 dark:border-red-700 dark:bg-red-950/40"
              : "border-slate-200 bg-white dark:border-slate-700 dark:bg-slate-800";
        return (
          <div key={option.option_code} className={`rounded-lg border p-3 text-sm text-slate-900 dark:text-slate-100 ${boxClass}`}>
            <div className="flex items-start gap-2">
              <span className="font-bold">{option.option_code}.</span>
              <div className="choice-media min-w-0 flex-1">
                <LearningMaterial value={option.option_text} />
              </div>
              {(selected || option.is_correct) && (
                <span className="ml-auto flex shrink-0 flex-col items-end gap-1 text-right text-xs font-bold">
                  {selected && <span className="text-slate-700 dark:text-slate-200">Jawaban siswa</span>}
                  {option.is_correct && (
                    <span className="text-green-700 dark:text-green-300">Kunci jawaban</span>
                  )}
                </span>
              )}
            </div>
          </div>
        );
      })}
    </div>
  );
}