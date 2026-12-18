"use client";

import { startTransition, useCallback, useEffect, useRef, useState } from "react";
import { supabase } from "@/lib/supabase";
import { bootstrapMapadventure, settingsMapadventure, materialMapadventure, readCompleteMapadventure, startMapadventure, answerMapadventure, timeoutMapadventure, nextMapadventure, previousMapadventure, useToolMapadventure, buyMapadventure, mapadventure_complete_node, mapadventure_submit_node, mapadventure_complete_island, mapadventure_open_gatcha } from "@/app/actions/mapadventure";
import { createMapadventureClient, openGachaChest } from "@/lib/student/mapadventure-client";

const actions = {
  bootstrap: bootstrapMapadventure, settings: settingsMapadventure, material: materialMapadventure,
  read_complete: readCompleteMapadventure, start: startMapadventure, answer: answerMapadventure,
  timeout: timeoutMapadventure, next: nextMapadventure, previous: previousMapadventure, use_tool: useToolMapadventure, buy: buyMapadventure,
  complete_node: (p, userId) => mapadventure_complete_node(userId, p.nodeId, undefined, undefined, p.attempt_id),
  // Submit batch: seluruh jawaban + pemakaian tool lokal dikirim sekali di akhir node
  // (action RPC "submit"); server memvalidasi lalu mengurangi stok/ledger saat finalisasi.
  submit: (p, userId) => mapadventure_submit_node(userId, p.nodeId, p.answers, p.timeouts, p.tools, p.attempt_id),
  complete_island: (p, userId) => mapadventure_complete_island(userId, p.islandId),
  gacha: (p, userId) => mapadventure_open_gatcha(userId, p.chestTier, p.nodeId),
};
export default function useMapAdventure() {
  const [state, setState] = useState(null);
  const [selection, setViewSelection] = useState(null);
  const [quizOpen, setQuizOpen] = useState(false);
  const viewKey = useRef(null);
  const setSelection = useCallback(value => {
    setViewSelection(value);
    try { if (viewKey.current) sessionStorage.setItem(viewKey.current, JSON.stringify(value)); } catch { /* Optional navigation memory. */ }
  }, []);
  const closeQuiz = useCallback(() => setQuizOpen(false), []);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [tips, setTips] = useState(null);
  const [hideTips, setHideTips] = useState(false);
  const [material, setMaterial] = useState(null);
  const materialGeneration = useRef(0);
  const closeMaterial = useCallback(() => {
    materialGeneration.current += 1;
    setMaterial(null);
  }, []);
  const [result, setResult] = useState(null);
  const [reward, setReward] = useState(null);
  // Pemakaian tool local session (belum disubmit ke server) agar "tas peralatan"
  // menampilkan stok efektif; server baru mengurangi ledger saat finalisasi submit.
  const [localTools, setLocalTools] = useState({ attempt_id: null, uses: [] });
  const lock = useRef(false);
  const mounted = useRef(false);
  const generation = useRef(0);
  const owner = useRef(null);
  const client = useRef(null);
  const tipsSeen = useRef(false);
  const invalidate = useCallback(() => {
    generation.current += 1;
    owner.current = null;
    try { if (viewKey.current) sessionStorage.removeItem(viewKey.current); } catch { /* Optional navigation memory. */ }
    viewKey.current = null;
    setViewSelection(null); setQuizOpen(false);
    client.current = null;
    tipsSeen.current = false;
    setLocalTools({ attempt_id: null, uses: [] });
    setState(null); setTips(null); setMaterial(null); setResult(null); setReward(null); setNotice(""); setHideTips(false);
    setError("Sesi atau akun berubah. Muat ulang data akun saat ini.");
    // Revoke the HttpOnly bridge too; never send a token from an auth callback.
    void fetch("/api/mapadventure/session", { method: "DELETE", credentials: "same-origin", cache: "no-store", keepalive: true }).catch(() => {});
  }, []);
  const run = useCallback((action, payload = {}, context = {}) => {
    if (lock.current) return Promise.resolve(null);
    lock.current = true;
    setBusy(true); setError(""); setNotice("");
    const version = generation.current;
    const materialVersion = materialGeneration.current;
    if (!client.current) client.current = createMapadventureClient({
      getSession: async () => {
        const response = await supabase.auth.getSession();
        if (!mounted.current || version !== generation.current) {
          throw Object.assign(new Error("Sesi akun sudah berubah."), { code: "ACCOUNT_CHANGED" });
        }
        if (!owner.current) owner.current = response.data?.session?.user?.id ?? null;
        return response;
      }, actions, rpc: (act, pl) => supabase.rpc("mapadventure", { p_action: act, p_payload: pl }), onIdentityChange: () => { if (mounted.current && version === generation.current) invalidate(); },
    });
    const request = client.current;
    return new Promise(resolve => startTransition(async () => {
      try {
        const data = await request(action, payload, context);
        if (!mounted.current || version !== generation.current) return resolve(null);
        const key = `mapadventure-view:${owner.current}:${data.subject_code}`;
        if (viewKey.current !== key) {
          viewKey.current = key;
          let saved = null;
          try { saved = JSON.parse(sessionStorage.getItem(key) || "null"); } catch { /* Ignore invalid navigation memory. */ }
          const savedNode = data.nodes.find(node => node.id === saved?.node && node.theme_id === saved?.island);
          const savedIsland = data.islands.find(island => island.id === saved?.island);
          setViewSelection(savedNode ? { island: savedNode.theme_id, node: savedNode.id } : savedIsland ? { island: savedIsland.id } : null);
          setQuizOpen(false);
        }
        // Loading the map never opens a quiz. Only a matching stage click can.
        const hasLocalQuestions = Array.isArray(data.session?.questions) && data.session.questions.length > 0;
        if (data.session && !hasLocalQuestions) {
          setQuizOpen(false);
          setState({ ...data, session: null });
          setHideTips(data.settings.SHOW_TIPS === "0");
          setError("Migrasi database MapAdventure (migration-mapadventure-local-answers.sql) belum aktif. Hubungi administrator.");
          return resolve(null);
        }
        if (action === "start") {
          const matches = data.session?.nodeId === payload.nodeId && data.session?.stage === payload.stage;
          setQuizOpen(matches);
          if (matches) { setTips(null); setMaterial(null); setResult(null); setReward(null); }
        }
        if (!data.session) setQuizOpen(false);
        setState(data); setHideTips(data.settings.SHOW_TIPS === "0");
        setNotice(data.notice || "");
        if (!tipsSeen.current) {
          tipsSeen.current = true;
          if (action !== "start" && data.settings.SHOW_TIPS === "1" && data.tip?.message) setTips(data.tip);
        }
        if (data.material && materialVersion === materialGeneration.current &&
          (action !== "material" || data.material.nodeId === payload.nodeId)) setMaterial(data.material);
        if (data.result) setResult(data.result);
        if (data.reward) setReward(data.reward);
        resolve(data);
      } catch (failure) {
        if (mounted.current && version === generation.current) {
          setError(failure.message);
          if (action === "start") setQuizOpen(false);
        }
        resolve(null);
      } finally {
        lock.current = false;
        if (mounted.current) setBusy(false);
      }
    }));
  }, [invalidate]);
  useEffect(() => {
    mounted.current = true;
    const timer = setTimeout(() => { void run("bootstrap"); }, 0);
    const { data } = supabase.auth.onAuthStateChange((event, session) => {
      if (event === "SIGNED_OUT" || (owner.current && owner.current !== session?.user?.id)) invalidate();
    });
    // StrictMode replays setup/cleanup synchronously; cancelling this deferred
    // initial request deduplicates bootstrap without a module/global user cache.
    return () => { mounted.current = false; generation.current += 1; client.current = null; clearTimeout(timer); data.subscription.unsubscribe(); };
  }, [run, invalidate]);
  async function updateTips(checked) {
    if (lock.current) return;
    const previous = hideTips;
    const version = generation.current;
    setHideTips(checked);
    const saved = await run("settings", { settings: { SHOW_TIPS: checked ? "0" : "1" } });
    if (!saved && version === generation.current) setHideTips(previous);
  }
  const closeFeedback = useCallback(() => { setError(""); setNotice(""); }, []);
  const reportError = useCallback(message => { setNotice(""); setError(message); }, []);
  const inventory = state ? {
    ...state.inventory,
    ...Object.fromEntries(Object.keys(state.inventory || {}).map(tool => [tool,
      Math.max(0, (Number(state.inventory[tool]) || 0) -
        (state.session && localTools.attempt_id === state.session.attempt_id
          ? localTools.uses.filter(use => use.tool === tool).length : 0))])),
  } : null;
  return { state: state ? { ...state, inventory } : state, rawInventory: state?.inventory, inventory, busy, error, notice, tips, hideTips, updateTips, run, closeFeedback, reportError,
    localTools, setLocalTools,
    selection, setSelection, quizOpen, closeQuiz,
    material, closeMaterial, result, closeResult: () => setResult(null),
    reward, closeReward: () => setReward(null), closeTips: () => setTips(null),
    openGachaChest: (nodeId, tier) => openGachaChest(run, nodeId, tier) };
}
