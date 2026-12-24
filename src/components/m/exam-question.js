"use client";

import { useEffect, useRef, useState } from "react";
import LearningMaterial from "@/components/learning-material";
import ImageZoomModal from "@/components/m/image-zoom-modal";
import { getCategoryOptions, getTypeLabel, normalizePayload } from "@/lib/student/exam.js";

function Choice({ role, checked, label, content, onSelect }) {
  return (
    <div
      role={role}
      aria-checked={checked}
      tabIndex={0}
      onClick={onSelect}
      onKeyDown={(event) => {
        if (event.key === " " || event.key === "Enter") {
          event.preventDefault();
          onSelect();
        }
      }}
      className={`flex min-h-12 cursor-pointer items-start gap-3 rounded-2xl border-2 p-3 text-sm ${checked ? "border-indigo-600 bg-indigo-50" : "border-slate-200 bg-white"}`}
    >
      <span
        className={`grid size-6 shrink-0 place-items-center text-xs font-bold ${role === "checkbox" ? "rounded-md" : "rounded-full"} ${checked ? "bg-indigo-600 text-white" : "bg-indigo-100 text-indigo-700"}`}
        aria-hidden="true"
      >
        {checked && role === "checkbox" ? "✓" : label}
      </span>
      <span className="min-w-0 flex-1">{content}</span>
    </div>
  );
}

export default function ExamQuestion({ question, answer, onChoose, disabled }) {
  const [zoomImage, setZoomImage] = useState(null);
  const stimulusRef = useRef(null);

  useEffect(() => {
    const root = stimulusRef.current;
    if (!root) return;
    const images = root.querySelectorAll("img");
    images.forEach((img) => {
      let anchor = img.nextElementSibling;
      if (anchor?.dataset?.imgHint !== "true") {
        const hint = document.createElement("span");
        hint.dataset.imgHint = "true";
        hint.className = "mt-1 block text-[11px] font-medium text-slate-500 dark:text-slate-400";
        hint.textContent = "Klik/Tap untuk menampilkan gambar dengan ukuran penuh";
        img.insertAdjacentElement("afterend", hint);
        anchor = hint;
      }
      // Collapse multiple consecutive <br> right after the hint into a single <br>
      let next = anchor.nextSibling;
      while (next && next.nodeType === Node.TEXT_NODE && !next.textContent.trim()) {
        next = next.nextSibling;
      }
      if (next?.nodeName === "BR") {
        let afterBr = next.nextSibling;
        while (afterBr) {
          if (afterBr.nodeType === Node.TEXT_NODE && !afterBr.textContent.trim()) {
            afterBr = afterBr.nextSibling;
            continue;
          }
          if (afterBr.nodeName === "BR") {
            const toRemove = afterBr;
            afterBr = afterBr.nextSibling;
            toRemove.remove();
            continue;
          }
          break;
        }
      }
    });
  });
  const payload = normalizePayload(answer);
  const fallbackOptions = question.categoryOptions.length ? question.categoryOptions : ["BENAR", "SALAH"];

  function handleImageClick(event) {
    const target = event.target;
    if (target?.tagName === "IMG" && target.src) {
      event.stopPropagation();
      setZoomImage({ src: target.src, alt: target.alt || "Gambar soal" });
    }
  }

  return (
    <div
      onClick={handleImageClick}
      className={`space-y-3 [&_img]:cursor-zoom-in ${disabled ? "pointer-events-none opacity-60" : ""}`}
    >
      {(question.stimulus || question.stimulusImage) && (
        <details open className="rounded-2xl border border-slate-200 bg-white p-3">
          <summary className="cursor-pointer text-xs font-bold text-indigo-700 dark:text-slate-300">Bacaan / stimulus</summary>
          <div ref={stimulusRef} className="mt-2 text-sm">
            {question.stimulusImage && (
              // eslint-disable-next-line @next/next/no-img-element
              <img src={question.stimulusImage} alt="Gambar stimulus soal" className="mb-2 max-h-60 w-full rounded-xl object-contain" />
            )}
            {question.stimulus && <LearningMaterial value={question.stimulus} />}
          </div>
        </details>
      )}

      <div className="rounded-2xl border border-slate-200 bg-white p-3 text-sm leading-relaxed">
        <LearningMaterial value={question.text} />
      </div>
      <p className="text-[11px] font-semibold text-slate-500">{getTypeLabel(question.type)}</p>

      {question.type === "PGK_KATEGORI" ? (
        <div className="space-y-3">
          {question.items.map((item) => {
            const own = getCategoryOptions([item]);
            const options = own.length ? own : fallbackOptions;
            const selected = payload.category_answers[String(item.item_number)];
            return (
              <div key={item.item_number} className="rounded-2xl border border-slate-200 bg-white p-3">
                <div className="text-sm">
                  <LearningMaterial value={item.item_text} />
                </div>
                <div className="mt-2 flex flex-wrap gap-2" role="radiogroup" aria-label={`Kategori pernyataan ${item.item_number}`}>
                  {options.map((category) => (
                    <button
                      key={category}
                      type="button"
                      role="radio"
                      aria-checked={selected === category}
                      onClick={() => onChoose({ item: item.item_number, category })}
                      className={`min-h-10 rounded-xl border-2 px-3 text-xs font-bold ${selected === category ? "border-indigo-600 bg-indigo-600 text-white" : "border-slate-200 bg-white text-slate-700"}`}
                    >
                      {category}
                    </button>
                  ))}
                </div>
              </div>
            );
          })}
        </div>
      ) : (
        <div className="space-y-2" role={question.type === "PGK_MA" ? "group" : "radiogroup"} aria-label="Pilihan jawaban">
          {question.options.map((option, index) => (
            <Choice
              key={option.option_code}
              role={question.type === "PGK_MA" ? "checkbox" : "radio"}
              checked={payload.option_codes.includes(option.option_code)}
              label={option.option_code || String.fromCharCode(65 + index)}
              content={<LearningMaterial value={option.option_text} />}
              onSelect={() => onChoose(option.option_code)}
            />
          ))}
        </div>
      )}
      {zoomImage && (
        <ImageZoomModal
          src={zoomImage.src}
          alt={zoomImage.alt}
          onClose={() => setZoomImage(null)}
        />
      )}
    </div>
  );
}
