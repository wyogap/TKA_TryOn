export const TOOLS = [
  { id: "clue", name: "Petunjuk", price: 30, symbol: "💡" },
  { id: "fiftyfifty", name: "50 : 50", price: 50, symbol: "◐" },
  { id: "freezetime", name: "Freeze Time", price: 40, symbol: "❄️", timedOnly: true },
];
export const STAGES = [
  { id: "material", name: "Kemah Ilmu", symbol: "⛺" },
  { id: "practice", name: "Latihan", symbol: "🏋️", requirement: "Syarat lulus: 100% jawaban benar" },
  { id: "sidequest", name: "Misi Sampingan", symbol: "⚔️", requirement: "Syarat lulus: 100% jawaban benar", selection: "5 soal: prioritaskan SUSAH/SULIT atau SEDANG dengan estimasi >5 menit; kekurangan diisi SEDANG lainnya. Tidak pernah MUDAH, termasuk yang >5 menit." },
  { id: "mysterychest", name: "Peti Misteri", symbol: "🎁" },
  { id: "gatekeeper", name: "Pos Penjaga", symbol: "🏰", requirement: "Syarat lulus: 80% jawaban benar", selection: "5 soal hanya SEDANG. Tidak beralih ke MUDAH atau SUSAH/SULIT bila bank kurang." },
];
export function safeMaterialUrl(value) {
  try {
    const url = new URL(value);
    if (!["https:", "http:"].includes(url.protocol) || url.username || url.password) return null;
    return { href: url.href, pdf: /\.pdf$/i.test(url.pathname) };
  } catch { return null; }
}
export function categoryLabels(item) {
  return [...new Set((item.category_label || "").split("/").map(s => s.trim()).filter(Boolean))];
}
// Pernyataan PGK_KATEGORI yang dieliminasi 50:50 dihitung benar oleh server (auto-benar)
// sehingga siswa tidak wajib mengisinya; helper ini dipakai validasi lokal dan proyeksi UI.
export function eliminatedStatements(question, effects = {}) {
  return question?.type === "PGK_KATEGORI" && Array.isArray(effects.eliminated) ? effects.eliminated : [];
}
export function buildAnswer(question, draft = {}, effects = {}) {
  if (question.type === "PGK_KATEGORI") {
    const categories = draft.category_answers || {};
    const eliminated = eliminatedStatements(question, effects);
    if (!question.category_items.every(item => eliminated.includes(String(item.item_number)) || categoryLabels(item).includes(categories[item.item_number]))) throw new Error("Lengkapi seluruh kategori jawaban.");
    return { category_answers: Object.fromEntries(question.category_items
      .filter(item => !eliminated.includes(String(item.item_number)))
      .map(item => [item.item_number, categories[item.item_number]])) };
  }
  const codes = draft.option_codes || [];
  if (codes.length === 0 || (question.type === "PG_TUNGGAL" && codes.length !== 1)) throw new Error("Pilih satu jawaban.");
  if (new Set(codes).size !== codes.length || codes.some(code => !question.options.some(o => o.option_code === code) || effects.eliminated?.includes(code))) throw new Error("Pilihan tidak tersedia. Periksa kembali jawaban.");
  return { option_codes: [...codes] };
}
// Adapt finalized server records only; never infer correctness or regrade in the browser.
export function mapadventureReviewRecords(review = []) {
  return review.map((record, questionIndex) => {
    const q = record.question;
    const options = q.options || [];
    const answer = record.answer_payload || {};
    const indices = (answer.option_codes || []).map(code => options.findIndex(option => option.option_code === code)).filter(index => index >= 0);
    return {
      questionIndex, correct: record.correct === true,
      selected: record.is_timeout ? null : q.type === "PGK_KATEGORI" ? answer.category_answers || {} : q.type === "PGK_MA" ? indices : indices[0] ?? null,
      question: { ...q, question: q.text, optionDetails: options, options: options.map(option => option.option_text),
        ...(q.answer_keys ? { answer_keys: { options: q.answer_keys.option_codes, categories: q.answer_keys.category_answers } } : {}) },
    };
  });
}
export function openGachaChest(request, nodeId, chestTier) {
  return request("gacha", { nodeId, ...(chestTier === undefined ? {} : { chestTier }) });
}

// Kontrak jawaban lokal (Latihan/Misi Sampingan/Pos Penjaga): draft disimpan di
// sessionStorage per attempt (ketahanan refresh, bukan penyimpanan lintas akun karena
// sessionStorage dibersihkan saat tab ditutup dan invalidasi akun menghapus view key).
const DRAFT_PREFIX = "mapadventure-drafts:";
export function draftKey(attemptId) { return `${DRAFT_PREFIX}${attemptId}`; }
// Pemakaian tool lokal: whitelist ketat; efek hanya membawa field yang aman direkonstruksi
// (clue/eliminated/frozen). Stok server tidak pernah terpotong sebelum submit, sehingga
// crash = draft hilang = stok utuh kembali.
const LOCAL_TOOLS = ["clue", "fiftyfifty", "freezetime"];
export function sanitizeToolUsage(value) {
  return Array.isArray(value)
    ? value.filter(item => item && typeof item === "object" && !Array.isArray(item) &&
      typeof item.question_id === "string" && LOCAL_TOOLS.includes(item.tool))
      .map(item => ({ question_id: item.question_id, tool: item.tool }))
    : [];
}
export function sanitizeToolEffects(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return {};
  const out = {};
  for (const [questionId, effect] of Object.entries(value)) {
    if (!effect || typeof effect !== "object" || Array.isArray(effect)) continue;
    const clean = {};
    if (Array.isArray(effect.eliminated)) clean.eliminated = effect.eliminated.filter(code => typeof code === "string");
    if (typeof effect.clue === "string" && effect.clue.length <= 2000) clean.clue = effect.clue;
    if (effect.frozen === true) clean.frozen = true;
    if (Object.keys(clean).length) out[questionId] = clean;
  }
  return out;
}
export function loadDrafts(attemptId) {
  if (!attemptId) return null;
  try {
    const parsed = JSON.parse(sessionStorage.getItem(draftKey(attemptId)) || "null");
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return null;
    const validDraft = value => value !== null && typeof value === "object" && !Array.isArray(value) &&
      (Array.isArray(value.option_codes) || (value.category_answers !== null && typeof value.category_answers === "object"));
    const answers = parsed.answers && typeof parsed.answers === "object" && !Array.isArray(parsed.answers)
      ? Object.fromEntries(Object.entries(parsed.answers).filter(([, value]) => validDraft(value)))
      : {};
    const timeouts = Array.isArray(parsed.timeouts) ? parsed.timeouts.filter(id => typeof id === "string") : [];
    const started = parsed.started && typeof parsed.started === "object" && !Array.isArray(parsed.started)
      ? Object.fromEntries(Object.entries(parsed.started).filter(([key, value]) => typeof key === "string" && Number.isFinite(value)))
      : {};
    const cursor = Number.isInteger(parsed.cursor) && parsed.cursor >= 0 ? parsed.cursor : null;
    const tools = sanitizeToolUsage(parsed.tools);
    const effects = sanitizeToolEffects(parsed.effects);
    const elapsed = parsed.elapsed && typeof parsed.elapsed === "object" && !Array.isArray(parsed.elapsed)
      ? Object.fromEntries(Object.entries(parsed.elapsed).filter(([, value]) => Number.isFinite(value) && value >= 0)) : {};
    return { answers, timeouts, started, elapsed, cursor, tools, effects };
  } catch { return null; }
}
export function saveDrafts(attemptId, value) {
  if (!attemptId) return;
  try { sessionStorage.setItem(draftKey(attemptId), JSON.stringify(value)); } catch { /* Ketahanan refresh bersifat opsional. */ }
}
export function clearDrafts(attemptId) {
  if (!attemptId) return;
  try { sessionStorage.removeItem(draftKey(attemptId)); } catch { /* Abaikan storage tidak tersedia. */ }
}
// Penggabungan resume: slot terkunci/timeout selalu memakai record server; slot terbuka
// memprioritaskan draft lokal terbaru di atas jawaban server lama (alur legacy per-jawaban).
export function mergeAnswers(session, saved = {}) {
  const merged = {};
  for (const item of session?.questions || []) {
    const server = item.answer_payload && Object.keys(item.answer_payload).length ? item.answer_payload : null;
    const local = saved?.answers?.[item.id];
    const hasLocal = !!local && Object.keys(local).length > 0;
    if (item.locked === true || item.is_timeout === true) {
      if (server) merged[item.id] = server;
    } else if (hasLocal) merged[item.id] = local;
    else if (server) merged[item.id] = server;
  }
  return merged;
}

export function computeLocalToolEffect(toolId, question, stage) {
  if (!question) return null;
  if (toolId === "freezetime") {
    return stage === "sidequest" ? { frozen: true } : null;
  }
  if (toolId === "clue") {
    return typeof question.clue === "string" && question.clue.trim() ? { clue: question.clue } : null;
  }
  if (toolId === "fiftyfifty") {
    if (question.type === "PGK_KATEGORI") {
      const items = question.category_items || [];
      if (items.length < 2) return { eliminated: [] };
      const k = Math.min(Math.max(1, Math.floor(items.length / 2)), items.length - 1);
      return { eliminated: items.slice(0, k).map(item => String(item.item_number)) };
    }
    if (!question.answer_keys || !Array.isArray(question.answer_keys.option_codes)) return null;
    const options = question.options || [];
    const keys = new Set(question.answer_keys.option_codes);
    const wrong = options.filter(option => !keys.has(option.option_code));
    if (options.length <= 1 || wrong.length <= 0) return { eliminated: [] };
    const k = Math.min(Math.floor(options.length / 2), wrong.length);
    return { eliminated: wrong.slice(0, Math.max(0, k)).map(option => option.option_code) };
  }
  return null;
}

// Display server time using monotonic elapsed time, never the browser wall clock.
export function questionSecondsLeft(session, elapsedMs = 0) {
  if (session?.stage !== "sidequest" || session?.feedback || !session?.deadline_at) return null;
  const remaining = Number.isFinite(session.remaining_seconds) ? session.remaining_seconds :
    (Date.parse(session.deadline_at) - Date.parse(session.server_now)) / 1000;
  return Math.max(0, Math.ceil(remaining - Math.max(0, elapsedMs) / 1000));
}

export function matchingSession(state, { nodeId, stage }) {
  return state?.sessions?.find(session => session.nodeId === nodeId && session.stage === stage) || null;
}

export function createMapadventureClient({ getSession, actions, rpc = null, fetcher = fetch, onIdentityChange = () => {} }) {
  let busy = false;
  let owner = null;
  let pending = null;
  const changed = () => Object.assign(new Error("Akun berubah. Muat ulang MapAdventure."), { code: "ACCOUNT_CHANGED" });
  const invalidate = () => { pending = null; onIdentityChange(); throw changed(); };
  async function send(action, payload) {
    const { data, error } = await getSession();
    const session = data?.session;
    if (error || !session?.access_token || !session.user?.id) return invalidate();
    const userId = session.user.id;
    if (owner && owner !== userId) return invalidate();
    owner = userId;
    if (rpc) {
      const started = performance.now();
      const { data: rpcData, error: rpcError } = await rpc(action, payload);
      if (rpcError) throw Object.assign(new Error(rpcError.message || "Perintah MapAdventure gagal."), { rejected: true, code: rpcError.code });
      if (rpcData?.session) {
        rpcData.session.clock_received_at = performance.now();
        if (typeof rpcData.session.remaining_seconds === "number") rpcData.session.remaining_seconds = Math.max(0, rpcData.session.remaining_seconds - (performance.now() - started) / 1000);
      }
      const current = await getSession();
      if (current.error || current.data?.session?.user?.id !== userId) return invalidate();
      return rpcData;
    }
    const bridge = await fetcher("/api/mapadventure/session", { method: "POST", credentials: "same-origin", cache: "no-store", headers: { Authorization: `Bearer ${session.access_token}` } });
    if (bridge.status === 401) return invalidate();
    if (!bridge.ok) throw new Error("Gagal memperbarui sesi MapAdventure.");
    const body = await bridge.json();
    if (body.userId !== userId) return invalidate();
    const beforeAction = await getSession();
    if (beforeAction.error || beforeAction.data?.session?.user?.id !== userId) return invalidate();
    const started = performance.now();
    const result = await actions[action](payload, userId);
    if (result.ok && result.data.session) {
      // Conservative network allowance; never grants extra time for transit latency.
      result.data.session.clock_received_at = performance.now();
      if (typeof result.data.session.remaining_seconds === "number") result.data.session.remaining_seconds = Math.max(0, result.data.session.remaining_seconds - (performance.now() - started) / 1000);
    }
    const current = await getSession();
    if (current.error || current.data?.session?.user?.id !== userId || (result.ok && result.userId !== userId) || result.code === "ACCOUNT_CHANGED") return invalidate();
    if (!result.ok) throw Object.assign(new Error(result.error || "Perintah MapAdventure gagal."), { rejected: true, code: result.code });
    return result.data;
  }
  function answerAdvanced(state, previous) {
    const s = state.session;
    return !s || s.attempt_id !== previous.attempt_id || s.question?.id !== previous.question_id || s.feedback?.question_id === previous.question_id;
  }
  async function reconcile(saved) {
    if (saved.action === "start") {
      // A start may have committed. Discover only its node/stage, never replay it
      // or substitute an unrelated attempt from another subject or stage.
      const state = await send("bootstrap", {});
      const descriptor = matchingSession(state, saved.payload);
      return descriptor ? send("bootstrap", { attempt_id: descriptor.attempt_id }) : state;
    }
    return send("bootstrap", saved.attempt_id ? { attempt_id: saved.attempt_id } : {});
  }
  return async function request(action, payload = {}) {
    if (busy) throw new Error("Perintah sebelumnya masih diproses.");
    busy = true;
    try {
      // Reconcile uncertain drafts; never overwrite newer server data with an old retry.
      if (pending) {
        const saved = pending;
        const state = await reconcile(saved);
        if (saved.action === "answer" || !["answer", "timeout"].includes(saved.action) || answerAdvanced(state, saved)) {
          pending = null;
          return { ...state, notice: "Data tersimpan sudah dimuat ulang. Periksa hasil sebelum melanjutkan." };
        }
        if (action !== saved.action || payload.attempt_id !== saved.attempt_id || payload.question_id !== saved.question_id) { pending = null; return state; }
        payload = saved.payload; // an answer/timeout retry keeps the same frozen keys
      }
      const attempt = { action, payload: structuredClone(payload), attempt_id: payload.attempt_id, question_id: payload.question_id };
      try {
        const state = await send(action, payload);
        pending = null;
        return state;
      } catch (error) {
        if (error.code === "ACCOUNT_CHANGED" || error.rejected) { pending = null; throw error; }
        // A lost start may have reconciled a stale completed node. Never replay
        // that click automatically into a new attempt; inspect server state first.
        if (["start", "answer", "timeout", "next", "previous", "submit", "complete_node", "use_tool", "buy"].includes(action)) {
          pending = attempt;
          try {
            const state = await reconcile(attempt);
            if (action === "answer" || !["answer", "timeout"].includes(action) || answerAdvanced(state, attempt)) {
              pending = null;
              return { ...state, notice: "Koneksi terputus; data server dimuat ulang. Periksa jawaban, alat, dan saldo. Pembelian/pemakaian tidak diulang otomatis." };
            }
          } catch (failure) { if (failure.code === "ACCOUNT_CHANGED") throw failure; }
        }
        throw new Error("Koneksi terputus. Coba lagi untuk memeriksa data tersimpan; jawaban belum dihapus.");
      }
    } finally { busy = false; }
  };
}
