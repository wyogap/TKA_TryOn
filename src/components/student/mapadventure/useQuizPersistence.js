"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { markRefreshCache } from "@/lib/student/competency-session";
import {
  buildAnswer,
  clearDrafts,
  computeLocalToolEffect,
  loadDrafts,
  mergeAnswers,
  sanitizeToolEffects,
  sanitizeToolUsage,
  saveDrafts,
} from "@/lib/student/mapadventure-client";
import useQuizClock from "./useQuizClock";

// Only exact payload confirmation can release navigation. A reconciliation response
// containing an older server draft is not acknowledgement of the latest local edit.
export function sameAnswer(left, right) {
  const normalize = value => JSON.stringify({
    options: [...(value?.option_codes || [])].sort(),
    categories: Object.entries(value?.category_answers || {}).sort(([a], [b]) => a.localeCompare(b)),
  });
  return normalize(left) === normalize(right);
}

function slotSeconds(item, effects = {}) {
  const explicit = Number(item?.total_seconds);
  const estimate = Number(item?.estimate_minutes);
  const base = Number.isFinite(explicit) && explicit > 0
    ? explicit
    : Math.max(1, (Number.isFinite(estimate) && estimate > 0 ? estimate : 2) * 60);
  return base + (effects?.frozen && !item?.effects?.frozen ? 30 : 0);
}

// Latihan/Misi Sampingan/Pos Penjaga: dengan proyeksi session.questions dari server
// (migrasi manual migration-mapadventure-local-answers.sql), jawaban, navigasi, timeout,
// dan PEMAKAIAN TOOL disimpan di state lokal + sessionStorage. Hanya "Selesaikan sesi"
// yang mengirim satu batch (action submit) berisi jawaban + timeouts + daftar pemakaian
// tool; stok/ledger tool baru dikurangi server saat finalisasi submit (crash = stok utuh).
// Tanpa proyeksi (server lama), perilaku lama per-jawaban + RPC use_tool tetap dipakai.
export default function useQuizPersistence({ session, run, busy = false, inventory = {}, onToolUse }) {
  const local = Array.isArray(session.questions) && session.questions.length > 0;
  const timedStage = session.stage === "sidequest";
  const cached = useMemo(() => (local ? loadDrafts(session.attempt_id) : null), [local, session.attempt_id]);
  const [cursor, setCursor] = useState(() => {
    if (!local) return session.index || 0;
    const last = session.questions.length - 1;
    const remembered = cached?.cursor;
    const base = Number.isInteger(remembered) && remembered >= 0 && remembered <= last ? remembered : session.index || 0;
    return Math.min(Math.max(0, base), last);
  });
  const [answers, setAnswers] = useState(() => (local ? mergeAnswers(session, cached) : {}));
  // Node tanpa timer (practice/gatekeeper) tidak pernah timeout: draft timeout lama dibuang.
  const [timeouts, setTimeouts] = useState(() => (local && timedStage
    ? (cached?.timeouts || []).filter(id => (session.questions || []).some(item => item.id === id && !item.locked && !item.is_timeout))
    : []));
  const [started, setStarted] = useState({});
  const elapsed = useRef({ ...(cached?.elapsed || {}) });
  const finalized = useRef(false);
  const [toolUses, setToolUses] = useState(() => (local ? sanitizeToolUsage(cached?.tools) : []));
  const [toolEffects, setToolEffects] = useState(() => (local ? sanitizeToolEffects(cached?.effects) : {}));
  const [toolPending, setToolPending] = useState(false);
  const [draft, setDraft] = useState(() => session.answer_payload || {});
  const [status, setStatus] = useState("");
  const [unsaved, setUnsaved] = useState(false);
  const [navigating, setNavigating] = useState(false);
  const navigationLock = useRef(false);
  const pending = useRef(null), flight = useRef(null), active = useRef(false);
  const retry = useRef(null), failures = useRef(0);
  const slot = local ? session.questions[Math.min(cursor, session.questions.length - 1)] || null : session.question;
  const slotLocked = local && timedStage && !!slot && (slot.locked === true || slot.is_timeout === true || timeouts.includes(slot.id));
  const feedback = local ? (slotLocked ? { question_id: slot.id, accepted: true, is_timeout: slot.is_timeout === true || timeouts.includes(slot.id) } : null) : session.feedback;
  // Efek slot = proyeksi server (ledger lama/freezetime) digabung efek tool lokal terbaru.
  function slotEffects(questionId) {
    if (!questionId) return {};
    const server = local ? (session.questions.find(item => item.id === questionId)?.effects || {}) : (session.effects || {});
    return { ...server, ...(toolEffects[questionId] || {}) };
  }
  // Design decision: displayed-slot budget, not an absolute wall-clock deadline.
  // Legacy deadlines cannot describe navigation performed entirely on this client.
  const currentSlotEffects = slot ? slotEffects(slot.id) : {};
  const slotDeadline = local && timedStage && slot && !slotLocked && started[slot.id]
    ? started[slot.id] + Math.max(0, slotSeconds(slot, currentSlotEffects) * 1000 - (elapsed.current[slot.id] || 0))
    : null;
  const view = local ? {
    ...session,
    index: cursor,
    question: slot,
    feedback,
    answer_payload: answers[slot?.id] || {},
    effects: currentSlotEffects,
    deadline_at: slotDeadline ? new Date(slotDeadline).toISOString() : null,
    remaining_seconds: slotDeadline ? Math.max(0, (slotDeadline - Date.now()) / 1000) : null,
    total_seconds: slot ? slotSeconds(slot, currentSlotEffects) : null,
    clock_received_at: performance.now(),
  } : session;
  // Ledger pemakaian untuk UI: bukti server (sesi lama) + pemakaian lokal sesi ini.
  const toolLedger = local
    ? [...(session.tools || []), ...toolUses.map(use => ({ tool: use.tool, question_id: use.question_id, question_index: (session.questions || []).findIndex(item => item.id === use.question_id) }))]
    : session.tools || [];
  // Tas peralatan lokal: stok server dikurangi pemakaian yang belum disubmit.
  const localInventory = useMemo(() => Object.fromEntries(Object.keys(inventory).map(key => [
    key, Math.max(0, (Number(inventory[key]) || 0) - toolUses.filter(use => use.tool === key).length),
  ])), [inventory, toolUses]);
  const latest = useRef({ session, run, local, view, answers, timeouts, started, cursor, tools: toolUses, effects: toolEffects, readOnly: false });
  useEffect(() => { latest.current = { session, run, local, view, answers, timeouts, started, cursor, tools: toolUses, effects: toolEffects, readOnly }; });
  // Sinkronkan pemakaian lokal ke halaman (tas peralatan menampilkan stok efektif).
  useEffect(() => {
    if (!local || !onToolUse) return;
    onToolUse({ attempt_id: session.attempt_id, uses: toolUses });
  }, [local, onToolUse, session.attempt_id, toolUses]);
  function persist(overrides = {}) {
    const current = latest.current;
    const next = {
      answers: current.answers, timeouts: current.timeouts,
      started: current.started, elapsed: elapsed.current, cursor: current.cursor,
      tools: current.tools, effects: current.effects, ...overrides,
    };
    if (!finalized.current) saveDrafts(current.session.attempt_id, next);
    return next;
  }
  function markTimedOut(questionId) {
    // Node tanpa timer: pertanyaan TIDAK PERNAH timeout dan jawaban TIDAK PERNAH dikunci.
    if (!local || !timedStage || !questionId) return;
    const item = (session.questions || []).find(entry => entry.id === questionId);
    if (!item || item.locked === true || item.is_timeout === true) return;
    setTimeouts(current => {
      if (current.includes(questionId)) return current;
      const next = [...current, questionId];
      persist({ timeouts: next });
      return next;
    });
  }
  function request(action, payload = {}) {
    // Jawaban tidak pernah dikirim per-aksi pada mode lokal; timeout pun dicatat lokal.
    if (local && action === "timeout") { markTimedOut(payload.question_id); return Promise.resolve(view); }
    return run(action, payload);
  }
  const clock = useQuizClock(view, request, busy);
  const readOnly = timedStage
    ? (local ? (!!feedback || (clock.timed && clock.seconds === 0)) : (!!session.feedback || (clock.timed && clock.seconds === 0)))
    : false;
  // Pause on navigation/unmount; resume only when the question is displayed again.
  // Checkpoint preserves active time across refresh without charging closed-popup time.
  const slotId = slot?.id;
  useEffect(() => {
    if (!local || !timedStage || !slotId || slotLocked) {
      setStarted({});
      return;
    }
    const began = Date.now();
    setStarted({ [slotId]: began });
    const checkpoint = () => persist({ elapsed: {
      ...elapsed.current, [slotId]: (elapsed.current[slotId] || 0) + Math.max(0, Date.now() - began),
    } });
    const interval = setInterval(checkpoint, 1000);
    return () => {
      clearInterval(interval);
      elapsed.current = { ...elapsed.current, [slotId]: (elapsed.current[slotId] || 0) + Math.max(0, Date.now() - began) };
      // Cleanup runs before the latest-state effect. Preserve the timeout/draft
      // just written by this transition rather than overwriting it with old refs.
      if (!finalized.current) saveDrafts(session.attempt_id, {
        ...(loadDrafts(session.attempt_id) || {}), elapsed: elapsed.current,
      });
    };
  }, [local, timedStage, session.attempt_id, slotId, slotLocked]);
  // Tool lokal memakai budget slot; server memvalidasi efek dan stok saat submit.
  function scrubEliminatedDraft(item, currentAnswers, questionId, eliminated) {
    if (!Array.isArray(eliminated) || !eliminated.length) return currentAnswers;
    const existing = currentAnswers[questionId];
    if (!existing || typeof existing !== "object") return currentAnswers;
    if (item?.type === "PGK_KATEGORI" && existing.category_answers) {
      const kept = Object.fromEntries(
        Object.entries(existing.category_answers).filter(([key]) => !eliminated.includes(String(key))),
      );
      const next = { ...currentAnswers };
      if (Object.keys(kept).length) next[questionId] = { category_answers: kept };
      else delete next[questionId];
      return next;
    }
    if (Array.isArray(existing.option_codes)) {
      const kept = existing.option_codes.filter(code => !eliminated.includes(code));
      const next = { ...currentAnswers };
      if (kept.length) next[questionId] = { option_codes: kept };
      else delete next[questionId];
      return next;
    }
    return currentAnswers;
  }
  const applyTool = useCallback(async function consumeTool(toolId, questionId) {
    const current = latest.current;
    if (!current.local || !questionId || navigationLock.current) return null;
    if (current.tools.some(use => use.question_id === questionId && use.tool === toolId)) return null;
    const item = (current.session.questions || []).find(entry => entry.id === questionId);
    if (!item || current.readOnly || current.timeouts.includes(questionId) || item.locked === true || item.is_timeout === true) return null;
    const localEffect = computeLocalToolEffect(toolId, item, current.session.stage);
    if (localEffect) {
      const nextTools = [...current.tools, { question_id: questionId, tool: toolId }];
      const nextEffects = { ...current.effects, [questionId]: { ...(current.effects[questionId] || {}), ...localEffect } };
      const nextAnswers = scrubEliminatedDraft(item, current.answers, questionId, localEffect.eliminated);
      setToolUses(nextTools);
      setToolEffects(nextEffects);
      if (nextAnswers !== current.answers) {
        setAnswers(nextAnswers);
        persist({ answers: nextAnswers, tools: nextTools, effects: nextEffects });
      } else {
        persist({ tools: nextTools, effects: nextEffects });
      }
      return { tool_effect: { tool: toolId, question_id: questionId, ...localEffect } };
    }
    setToolPending(true);
    try {
      const saved = await current.run("use_tool", { attempt_id: current.session.attempt_id, question_id: questionId, tool: toolId });
      if (!saved) return null; // Gagal/rejected: tidak ada pemakaian maupun efek yang dicatat.
      const effect = saved.tool_effect || {};
      const clean = {};
      if (Array.isArray(effect.eliminated) && effect.eliminated.length) clean.eliminated = effect.eliminated;
      if (typeof effect.clue === "string" && effect.clue) clean.clue = effect.clue;
      if (effect.frozen === true) clean.frozen = true;
      const nextTools = [...current.tools, { question_id: questionId, tool: toolId }];
      const nextEffects = { ...current.effects, [questionId]: { ...(current.effects[questionId] || {}), ...clean } };
      const nextAnswers = scrubEliminatedDraft(item, current.answers, questionId, clean.eliminated);
      setToolUses(nextTools);
      setToolEffects(nextEffects);
      if (nextAnswers !== current.answers) {
        setAnswers(nextAnswers);
        persist({ answers: nextAnswers, tools: nextTools, effects: nextEffects });
      } else {
        persist({ tools: nextTools, effects: nextEffects });
      }
      return saved;
    } finally {
      if (latest.current === current || active.current) setToolPending(false);
    }
  }, []);
  const flush = useCallback(async function savePending() {
    if (latest.current.local) return true;
    clearTimeout(retry.current);
    if (flight.current) return flight.current;
    if (!pending.current) return true;
    if (latest.current.readOnly) {
      const { session: current, run: dispatch } = latest.current;
      const saved = await dispatch("bootstrap", { attempt_id: current.attempt_id });
      if (!active.current) return false;
      if (saved?.session?.attempt_id === current.attempt_id && saved.session.question?.id === current.question.id && saved.session.feedback) {
        pending.current = null; setUnsaved(false);
        setStatus("Waktu habis sebelum perubahan terakhir tersimpan. Hanya jawaban terkonfirmasi di server yang digunakan.");
        return true;
      }
      return false;
    }
    const work = async () => {
      while (active.current && pending.current && !latest.current.readOnly && !latest.current.local) {
        const value = pending.current;
        const { session: current, run: dispatch } = latest.current;
        let saved = null;
        try { saved = await dispatch("answer", { attempt_id: current.attempt_id, question_id: current.question.id, answer_payload: value }); } catch { /* Retain draft and retry below. */ }
        if (!active.current) return false;
        if (saved?.session?.attempt_id === current.attempt_id && saved.session.question?.id === current.question.id && sameAnswer(saved.session.answer_payload, value)) {
          failures.current = 0;
          if (pending.current === value) { pending.current = null; setUnsaved(false); setStatus(""); }
        } else {
          setStatus("Jawaban belum tersimpan. Koneksi akan dicoba kembali otomatis; jangan tutup halaman.");
          const delay = Math.min(30000, 1000 * 2 ** Math.min(failures.current++, 5));
          retry.current = setTimeout(() => { void savePending(); }, delay);
          return false;
        }
      }
      return !pending.current;
    };
    flight.current = work();
    try { return await flight.current; } finally { flight.current = null; }
  }, []);
  useEffect(() => {
    active.current = true;
    const recover = () => { if (pending.current && !latest.current.local) void flush(); };
    const warn = event => { if (pending.current && !latest.current.local) { event.preventDefault(); event.returnValue = ""; } };
    window.addEventListener("beforeunload", warn);
    window.addEventListener("online", recover);
    window.addEventListener("focus", recover);
    return () => {
      active.current = false; clearTimeout(retry.current);
      window.removeEventListener("beforeunload", warn);
      window.removeEventListener("online", recover);
      window.removeEventListener("focus", recover);
    };
  }, [flush]);
  // Sinkronisasi jawaban server (resume/submit-gagal) tanpa menimpa draft lokal terbaru.
  useEffect(() => {
    if (!local) return;
    setAnswers(current => {
      const next = mergeAnswers(session, { answers: current });
      return JSON.stringify(next) === JSON.stringify(current) ? current : next;
    });
    setTimeouts(current => {
      if (!timedStage) return current.length ? [] : current;
      const next = current.filter(id => (session.questions || []).some(item => item.id === id && !item.locked && !item.is_timeout));
      return next.length === current.length ? current : next;
    });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [local, session.questions]);
  function changeDraft(value) {
    if (latest.current.readOnly || navigationLock.current) return;
    if (latest.current.local) {
      const id = latest.current.view.question?.id;
      if (!id) return;
      const next = { ...latest.current.answers, [id]: value };
      setAnswers(next);
      persist({ answers: next });
      return;
    }
    // The transient "Menyimpan jawaban…" notice is intentionally not shown; only
    // failures (and the expired-time reconciliation) surface status text.
    pending.current = value; setDraft(value); setUnsaved(true);
    void flush();
  }
  async function navigate(action, payload) {
    if (navigationLock.current) return null;
    if (latest.current.local) {
      const { session: current, view: shown, answers: stored, timeouts: expired, tools: used } = latest.current;
      const questions = current.questions || [];
      if (action === "next" || action === "previous") {
        const target = Math.min(Math.max(0, shown.index + (action === "next" ? 1 : -1)), questions.length - 1);
        setCursor(target);
        persist({ cursor: target });
        return shown;
      }
      if (action === "complete_node") {
        // Validasi lokal penuh sebelum satu-satunya kiriman batch ke server.
        for (let index = 0; index < questions.length; index++) {
          const item = questions[index];
          if (item.locked === true || item.is_timeout === true || expired.includes(item.id)) continue;
          try { buildAnswer(item, stored[item.id] || {}, slotEffects(item.id)); }
          catch {
            setCursor(index);
            setStatus(`Lengkapi jawaban soal ${index + 1} sebelum menyelesaikan sesi.`);
            return null;
          }
        }
        setStatus("");
        navigationLock.current = true; setNavigating(true);
        try {
          const batch = questions
            .filter(item => !expired.includes(item.id) && item.locked !== true && item.is_timeout !== true && Object.keys(stored[item.id] || {}).length > 0)
            .map(item => ({ question_id: item.id, answer_payload: buildAnswer(item, stored[item.id], slotEffects(item.id)) }));
          const timeoutIds = questions
            .filter(item => expired.includes(item.id) && item.locked !== true && item.is_timeout !== true)
            .map(item => item.id);
          // Pemakaian tool lokal ikut disubmit; server memvalidasi lalu mengurangi stok.
          const toolList = used
            .filter(use => questions.some(item => item.id === use.question_id))
            .map(({ question_id, tool }) => ({ question_id, tool }));
          const saved = await latest.current.run("submit", {
            attempt_id: current.attempt_id,
            nodeId: current.nodeId,
            ...(batch.length ? { answers: batch } : {}),
            ...(timeoutIds.length ? { timeouts: timeoutIds } : {}),
            ...(toolList.length ? { tools: toolList } : {}),
          });
          if (saved?.result) {
            // Finalisasi server terkonfirmasi: hasil ditampilkan oleh useMapAdventure.
            markRefreshCache();
            finalized.current = true;
            clearDrafts(current.attempt_id);
            setStatus("");
          } else if (saved) {
            // Status belum pasti (rekonsiliasi) atau penolakan validasi server: draft lokal
            // tetap disimpan agar dapat dikirim ulang setelah koneksi/pelengkapan.
            setStatus(saved.notice || "Pengiriman belum dikonfirmasi server. Jawaban tersimpan di perangkat; coba lagi.");
          } else {
            setStatus("Pengiriman gagal. Jawaban tersimpan di perangkat; periksa koneksi lalu coba lagi.");
          }
          return saved;
        } finally {
          navigationLock.current = false;
          if (active.current) setNavigating(false);
        }
      }
      return null;
    }
    navigationLock.current = true; setNavigating(true);
    try {
      if (await flush()) return await latest.current.run(action, payload);
      return null;
    } finally {
      navigationLock.current = false;
      if (active.current) setNavigating(false);
    }
  }
  return {
    session: view, local, draft: local ? (answers[slot?.id] || {}) : draft,
    answers, timeouts, unsaved: local ? false : unsaved, navigating, status,
    readOnly, seconds: clock.seconds, timed: clock.timed, totalSeconds: clock.totalSeconds, percent: clock.percent,
    changeDraft, navigate, markTimedOut,
    // Kontrak tool lokal (mode questions): ledger gabungan untuk UI, stok efektif, applyTool.
    tools: toolLedger, inventory: local ? localInventory : inventory, applyTool, toolPending,
    slotEffects,
  };
}
