"use client";

import { useRef, useState, useMemo } from "react";
import { buildAnswers, clearDrafts, loadDrafts, mergeAnswers, missingVirtualpetAnswers, saveDrafts, virtualpetReviewRecords } from "@/lib/student/virtualpet-client";
import { BossFightReview } from "@/components/student/fightboss/BossFightQuestions";
import GamificationQuizModal from "@/components/student/gamification-quiz-modal";

function mediaUrl(value) {
  try { const url = new URL(value); return ["https:", "http:"].includes(url.protocol) ? url.href : null; } catch { return null; }
}

// Review hanya dari records otoritatif server (migrasi lokal-answers): kunci jawaban
// dan penilaian final tidak pernah dihitung atau dikirim di luar result beku.
export function VirtualpetAnswerReview({ records }) {
  return <BossFightReview records={virtualpetReviewRecords(records || [])} pvp={false} title="Review Hasil Kuis" navigationId="virtualpet-review-navigation" />;
}

export default function VirtualpetQuiz({ session, busy, error, onFinish, onNotify }) {
  // Kontrak jawaban lokal (KUIZ/HOTS/PENYELAMATAN): jawaban hanya di state + sessionStorage
  // ter-scoped attempt; SATU RPC finish berisi seluruh jawaban saat submit akhir.
  const local = Array.isArray(session.questions) && session.questions.length > 0;
  const cached = useMemo(() => (local ? loadDrafts(session.attempt_id) : null), [local, session.attempt_id]);
  const [drafts, setDrafts] = useState(() => (local ? mergeAnswers(session, cached) : {}));
  const [index, setIndex] = useState(() => {
    if (!local) return 0;
    const last = session.questions.length - 1;
    const remembered = cached?.cursor;
    return Math.min(Math.max(0, Number.isInteger(remembered) ? remembered : 0), last);
  });
  const finishing = useRef(false);
  const [validation, setValidation] = useState("");
  const [toast, setToast] = useState("");
  const toastTimer = useRef(null);
  function showToast(message) {
    setToast(message);
    if (toastTimer.current) clearTimeout(toastTimer.current);
    toastTimer.current = setTimeout(() => setToast(""), 4000);
  }
  // Freeze the exact finish payload even on an ambiguous network failure.
  const [submitted, setSubmitted] = useState(null);
  const q = local ? session.questions[Math.min(index, session.questions.length - 1)] : session.questions[index];
  const draft = drafts[q.id] || { option_codes: [], category_answers: {} };
  const frozen = busy || !!submitted;
  const last = index === session.questions.length - 1;
  function persist(next, cursor = index) {
    if (local) saveDrafts(session.attempt_id, { answers: next, cursor });
  }
  function selectOption(code) {
    if (frozen) return;
    const selected = draft.option_codes || [];
    const option_codes = q.type === "PG_TUNGGAL" ? [code] : selected.includes(code) ? selected.filter(item => item !== code) : [...selected, code];
    const next = { ...drafts, [q.id]: { option_codes } };
    setDrafts(next);
    persist(next);
  }
  function navigate(next) { setIndex(next); setValidation(""); setToast(""); persist(drafts, next); }
  async function finish() {
    if (!last || busy || finishing.current) return;
    const missing = missingVirtualpetAnswers(session, drafts);
    if (!submitted && missing.length) {
      showToast(`Lengkapi jawaban soal ${missing.map(i => i + 1).join(", ")} sebelum menyelesaikan kuis.`);
      setIndex(missing[0]);
      persist(drafts, missing[0]);
      return;
    }
    finishing.current = true;
    try {
      const payload = submitted || { attempt_id: session.attempt_id, answers: buildAnswers(session, drafts) };
      setSubmitted(payload);
      setValidation("");
      const saved = await onFinish(payload);
      // Finalisasi server terkonfirmasi: draft lokal dibersihkan. Kegagalan/pending
      // meninggalkan draft agar tahan refresh dan dapat dikirim ulang.
      if (saved) clearDrafts(session.attempt_id);
    } catch (failure) { setValidation(failure.message); }
    finally { finishing.current = false; }
  }
  return (
    <GamificationQuizModal
      title={session.scenario}
      subtitle={`${q.subject} · Lulus minimal 80%`}
      questionIndex={index}
      totalQuestions={session.total}
      timed={false}
      question={q}
      selection={(q.options || []).flatMap((option, i) => (draft.option_codes?.includes(option.option_code) ? [i] : []))}
      selected={(q.options || []).findIndex((option) => draft.option_codes?.includes(option.option_code))}
      categories={draft.category_answers || {}}
      disabled={frozen}
      onSelect={(i) => selectOption(q.options[i].option_code)}
      onCategory={(number, value) => {
        if (frozen) return;
        const next = { ...drafts, [q.id]: { category_answers: { ...draft.category_answers, [number]: value } } };
        setDrafts(next);
        persist(next);
      }}
      errorMessage={validation || error}
      toastMessage={toast}
      statusMessage={
        submitted
          ? "Jawaban dikunci untuk pengiriman ulang sesi yang sama. Hadiah hanya diputuskan server."
          : ""
      }
      canPrev={index > 0}
      hasNext={!last}
      onPrev={() => navigate(index - 1)}
      onNext={() => navigate(index + 1)}
      onFinish={finish}
      finishLabel={busy ? "Mengirim…" : submitted ? "Kirim ulang" : "Selesaikan kuis"}
      busy={busy}
      titleId="vp-question-title"
    />
  );
}
