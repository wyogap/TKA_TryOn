"use client";

import DashboardBreadcrumb from "@/components/dashboard-breadcrumb";
import LearningMaterial from "@/components/learning-material";
import { hasMaterialContent } from "@/lib/material-content.mjs";
import MaterialReaderFrame from "./MaterialReaderFrame";
import { materialCompleted, materialWaitSeconds } from "@/lib/student/material-reader.mjs";
import { useEffect, useRef, useState } from "react";
import { motion } from "framer-motion";
import {
  ArrowLeft,
  ArrowRight,
  Backpack,
  Check,
  ChevronLeft,
  Coins,
  Map,
  Moon,
  Settings,
  Star,
  Sun,
  X,
} from "lucide-react";
import {
  mapadventureReviewRecords,
  safeMaterialUrl,
  STAGES,
  TOOLS,
} from "@/lib/student/mapadventure-client";
import {
  BossFightChoices,
  BossFightReview,
} from "@/components/student/fightboss/BossFightQuestions";
import { IslandNavigation, TopicMap } from "./IslandMap";
import useMapAdventure from "./useMapAdventure";
import { useBackNavigationLock } from "@/lib/use-back-navigation-lock";
import RecoverySettings from "./RecoverySettings";
import { useTheme } from "@/components/theme-provider";
import { isNative } from "@/lib/m/native";
import useQuizPersistence from "./useQuizPersistence";
import "./mapadventure.css";

const button =
  "rounded-2xl bg-indigo-600 px-5 py-3 font-bold text-white shadow-sm transition hover:bg-indigo-500 disabled:opacity-40";
const panel =
  "rounded-3xl border border-slate-200 bg-white p-5 shadow-sm dark:border-slate-700 dark:bg-slate-900";
const statusText = {
  LOCKED: "Terkunci",
  UNLOCKED: "Terbuka",
  COMPLETED: "Selesai",
};
function Stars({ value = 0 }) {
  return (
    <span
      className="inline-flex items-center gap-1 text-amber-500"
      aria-label={`${value} bintang`}
    >
      <Star size={16} fill="currentColor" />
      {value}
    </span>
  );
}
function Modal({
  title,
  subtitle,
  headerBadge,
  hideHeader = false,
  onClose,
  closeOnBackdrop = false,
  bodyClass = "",
  children,
}) {
  const box = useRef(null);
  useEffect(() => {
    const previous = document.activeElement;
    box.current?.focus();
    const handle = (event) => {
      // Dialog notifikasi native berada di top layer dan mengelola fokusnya sendiri.
      if (document.querySelector("dialog[open][data-map-notification], [data-material-fullscreen]")) return;
      if (event.key === "Escape") onClose?.();
      if (event.key === "Tab") {
        const nodes = box.current?.querySelectorAll(
          'button:not(:disabled), a[href], input:not(:disabled), select:not(:disabled), iframe, [tabindex="0"]',
        );
        if (!nodes?.length) {
          event.preventDefault();
          return;
        }
        const first = nodes[0],
          last = nodes[nodes.length - 1];
        if (
          event.shiftKey &&
          (document.activeElement === first ||
            document.activeElement === box.current)
        ) {
          event.preventDefault();
          last.focus();
        } else if (!event.shiftKey && document.activeElement === last) {
          event.preventDefault();
          first.focus();
        }
      }
    };
    document.addEventListener("keydown", handle);
    return () => {
      document.removeEventListener("keydown", handle);
      previous?.focus?.();
    };
  }, [onClose]);
  return (
    <div
      onClick={(event) => {
        if (closeOnBackdrop && event.target === event.currentTarget)
          onClose?.();
      }}
      className="fixed inset-0 z-50 m-0! flex items-end justify-center bg-slate-950/70 pt-[env(safe-area-inset-top)] backdrop-blur-sm sm:items-center sm:p-5"
    >
      <section
        ref={box}
        tabIndex={-1}
        role="dialog"
        aria-modal="true"
        aria-label={title}
        className="m-0 flex max-h-[92dvh] w-full max-w-3xl flex-col overflow-hidden rounded-t-3xl rounded-b-none bg-white text-slate-800 shadow-2xl dark:bg-slate-900 dark:text-slate-100 sm:rounded-3xl"
      >
        {!hideHeader && <header className="flex shrink-0 items-center justify-between gap-3 border-b border-slate-100 p-5 dark:border-slate-800 sm:px-7">
          <div className="min-w-0 flex-1">
            <div className="flex items-center gap-3">
              <h2
                className={
                  subtitle ? "text-sm font-bold" : "text-xl font-black"
                }
              >
                {title}
              </h2>
              {headerBadge}
            </div>
            {subtitle && (
              <p className="mt-1 text-xs text-slate-500">{subtitle}</p>
            )}
          </div>
          {onClose && (
            <button
              aria-label="Tutup"
              onClick={onClose}
              className="shrink-0 rounded-xl p-2 hover:bg-slate-100 dark:hover:bg-slate-800"
            >
              <X />
            </button>
          )}
        </header>}
        <div
          className={`min-h-0 overflow-y-auto overscroll-contain p-5 pb-[max(1.25rem,env(safe-area-inset-bottom))] sm:p-7 ${bodyClass}`}
        >
          {children}
        </div>
      </section>
    </div>
  );
}
function Feedback({ game, onSettings }) {
  const dialog = useRef(null);
  const message = game.quizOpen ? "" : game.error || game.notice;
  useEffect(() => {
    const element = dialog.current;
    if (message && !element.open) element.showModal();
    if (!message && element.open) element.close();
  }, [message]);
  return (
    <dialog
      ref={dialog}
      data-map-notification
      aria-labelledby="map-notification-title"
      aria-describedby="map-notification-message"
      onCancel={(event) => {
        event.preventDefault();
        game.closeFeedback();
      }}
      className="fixed inset-0 m-auto w-[calc(100%-2rem)] max-w-md rounded-3xl border-0 bg-white p-6 text-slate-800 shadow-2xl backdrop:bg-slate-950/70 dark:bg-slate-900 dark:text-slate-100"
    >
      <header className="mb-4 flex items-center justify-between gap-4">
        <h2
          id="map-notification-title"
          className={`text-xl font-black ${game.error ? "text-rose-600" : "text-indigo-600"}`}
        >
          {game.error ? "Terjadi kesalahan" : "Notifikasi"}
        </h2>
        <button
          type="button"
          aria-label="Tutup notifikasi"
          onClick={game.closeFeedback}
          className="rounded-xl p-2"
        >
          <X size={20} />
        </button>
      </header>
      <p
        id="map-notification-message"
        className="whitespace-pre-wrap leading-relaxed"
      >
        {message}
      </p>
      <button
        type="button"
        className="mt-5 block rounded-xl border px-5 py-3 font-bold"
        onClick={game.closeFeedback}
      >
        Mengerti
      </button>
      {game.error && onSettings && (
        <button type="button" className="mt-3 block rounded-xl border px-5 py-3 font-bold" onClick={onSettings}>
          Buka pengaturan
        </button>
      )}
    </dialog>
  );
}
export function MaterialReader({ material, game }) {
  return <MaterialReaderSession key={`${material.nodeId}:${material.readToken}`} material={material} game={game} />;
}
function MaterialReaderSession({ material, game }) {
  const content = useRef(null);
  const active = useRef(false), submitting = useRef(false);
  const [saving, setSaving] = useState(false);
  const completed = materialCompleted(material, game.state?.nodes);
  const [deadline] = useState(() => performance.now() + materialWaitSeconds(material) * 1000);
  const [seconds, setSeconds] = useState(() => Math.ceil(materialWaitSeconds(material)));
  const [eligible, setEligible] = useState(false);
  const [downloading, setDownloading] = useState(false);
  const [downloadError, setDownloadError] = useState("");
  const nativeApp = isNative();
  const url = safeMaterialUrl(material.url);
  const hasText = hasMaterialContent(material.text);
  useEffect(() => {
    active.current = true;
    return () => { active.current = false; };
  }, []);
  useEffect(() => {
    if (completed || seconds === 0) return;
    const tick = () => setSeconds(Math.max(0, Math.ceil((deadline - performance.now()) / 1000)));
    const timer = setInterval(tick, 250);
    document.addEventListener("visibilitychange", tick);
    return () => { clearInterval(timer); document.removeEventListener("visibilitychange", tick); };
  }, [completed, deadline, seconds]);
  async function handleDownload(href) {
    if (downloading) return;
    setDownloading(true);
    setDownloadError("");
    let filename = "materi-pembelajaran";
    try {
      const parsed = new URL(href);
      const last = decodeURIComponent(parsed.pathname.split("/").filter(Boolean).pop() || "");
      if (last) filename = last;
    } catch {}
    try {
      const response = await fetch(href);
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const blob = await response.blob();
      const objectUrl = URL.createObjectURL(blob);
      const anchor = document.createElement("a");
      anchor.href = objectUrl;
      anchor.download = filename;
      anchor.style.display = "none";
      document.body.appendChild(anchor);
      anchor.click();
      anchor.remove();
      setTimeout(() => URL.revokeObjectURL(objectUrl), 1000);
    } catch {
      // Fallback jika host tujuan memblokir CORS: picu unduhan langsung lewat browser/WebView.
      try {
        const anchor = document.createElement("a");
        anchor.href = href;
        anchor.download = filename;
        anchor.style.display = "none";
        document.body.appendChild(anchor);
        anchor.click();
        anchor.remove();
      } catch {
        setDownloadError("File belum dapat diunduh. Pastikan koneksi internet aktif.");
      }
    } finally {
      if (active.current) setDownloading(false);
    }
  }
  const disabled = saving || (completed ? false : game.busy || !eligible || seconds > 0 || (!hasText && !url));
  async function claim() {
    if (disabled || submitting.current) return;
    // Revisits explicitly close: no mutation and no second reward request.
    if (completed) { game.closeMaterial(); return; }
    submitting.current = true;
    setSaving(true);
    try {
      const saved = await game.run("read_complete", {
        nodeId: material.nodeId,
        readToken: material.readToken,
      });
      if (active.current && saved) game.closeMaterial();
    } finally {
      submitting.current = false;
      if (active.current) setSaving(false);
    }
  }
  return (
    <Modal title="⛺ Kemah Ilmu" bodyClass="map-material-dialog-body" onClose={game.closeMaterial}>
      <MaterialReaderFrame contentRef={content} onReadChange={setEligible} footer={<>
        {!completed && !eligible && <p className="mb-3 text-sm">Gulir teks sampai bagian akhir untuk melanjutkan.</p>}
        {!completed && seconds > 0 && <p className="mb-3 text-sm" role="status">Waktu baca minimum: tunggu {seconds} detik lagi.</p>}
        <button className={button} disabled={disabled} onClick={claim}>
          {saving ? "Menyimpan…" : "Selesai membaca"}
        </button>
      </>}>
      {hasText ? (
        <LearningMaterial value={material.text} />
      ) : url ? (
        <p className="mb-3 text-sm text-slate-600 dark:text-slate-300">
          {nativeApp
            ? "Materi teks belum tersedia. Unduh sumber materi melalui tombol di bawah."
            : "Materi teks belum tersedia. Buka atau unduh sumber materi melalui tautan di bawah."}
        </p>
      ) : !material.url ? (
        <p className="mb-3 text-sm text-slate-500 dark:text-slate-400">
          Materi pembelajaran belum tersedia.
        </p>
      ) : null}
      {!hasText && url?.pdf && !nativeApp && (
        <iframe
          title="PDF materi pembelajaran"
          src={url.href}
          sandbox=""
          referrerPolicy="no-referrer"
          className="mb-3 h-[45vh] w-full rounded-xl border"
        />
      )}
      {url && (
        <div className="mb-4 flex flex-wrap items-center gap-3">
          {!nativeApp && (
            <a
              href={url.href}
              target="_blank"
              rel="noopener noreferrer"
              className="inline-block font-bold text-indigo-600 underline"
            >
              Buka {url.pdf ? "PDF" : "sumber materi"} di tab baru ↗
            </a>
          )}
          <button
            type="button"
            disabled={downloading}
            onClick={() => handleDownload(url.href)}
            className="inline-flex min-h-10 items-center rounded-xl border border-indigo-200 bg-indigo-50 px-3.5 py-2 text-sm font-bold text-indigo-700 hover:bg-indigo-100 disabled:opacity-50 dark:border-indigo-800 dark:bg-indigo-950/60 dark:text-indigo-300"
          >
            {downloading ? "Mengunduh…" : `Unduh ${url.pdf ? "PDF" : "sumber materi"} ⬇️`}
          </button>
        </div>
      )}
      {downloadError && (
        <p className="mb-3 text-sm text-rose-600">{downloadError}</p>
      )}
      {material.url && !url && (
        <p className="mb-3 text-rose-600">
          Tautan materi tidak aman atau tidak valid dan tidak ditampilkan.
        </p>
      )}
      </MaterialReaderFrame>
    </Modal>
  );
}
export function Quiz({ session, game }) {
  // Mode lokal (Latihan/Misi Sampingan/Pos Penjaga dengan proyeksi questions):
  // jawaban, navigasi, timeout, dan pemakaian tool ditangani di dalam hook tanpa
  // mengubah server; hanya "Selesaikan sesi" mengirim seluruh jawaban + pemakaian
  // tool sekaligus (action submit) dan server baru mengurangi stok saat finalisasi.
  const persistence = useQuizPersistence({
    session,
    run: game.run,
    busy: game.busy,
    // Stok MENTAH dari server; hook menghitung stok efektif lokal (tanpa pengurangan ganda).
    inventory: game.rawInventory ?? game.state?.inventory,
    onToolUse: game.setLocalTools,
  });
  const { draft, unsaved, navigating, status: saveStatus, changeDraft, navigate, readOnly, seconds, timed, totalSeconds, percent } = persistence;
  const view = persistence.session;
  const q = view.question;
  // SecondChance and Ganti soal are retired; every locked answer is final.
  const visibleTools = TOOLS.filter(
    (tool) => !(tool.id === "clue" && q?.has_clue === false),
  );
  const answerDraft = readOnly ? view.answer_payload || {} : draft;
  const hasNext = view.index < view.total - 1;
  const effects = view.effects || {};
  const visibleOptions = (q?.options || []).filter(
    (option) => !effects.eliminated?.includes(option.option_code),
  );
  // PGK_KATEGORI: pernyataan tereliminasi 50:50 disembunyikan dan dihitung benar server.
  const visibleStatements = (q?.category_items || []).filter(
    (item) => !(q?.type === "PGK_KATEGORI" && effects.eliminated?.includes(String(item.item_number))),
  );
  const questionView = q ? {
    ...q,
    ...(visibleOptions.length !== (q.options || []).length || visibleStatements.length !== (q.category_items || []).length
      ? { options: visibleOptions, category_items: visibleStatements }
      : {}),
  } : q;
  return (
    <Modal
      title={`${STAGES.find((s) => s.id === view.stage)?.name || "Sesi tersimpan"} · Soal ${view.index + 1}/${view.total}`}
      subtitle={STAGES.find((s) => s.id === view.stage)?.requirement}
      onClose={game.busy || unsaved ? undefined : game.closeQuiz}
      closeOnBackdrop
      bodyClass="pt-1! px-5! pb-5! sm:pt-1! sm:px-7! sm:pb-7!"
    >
      {timed && <div className="mb-3">
        <p role="timer" className="mb-2 font-bold">Sisa waktu: {seconds ?? 0} detik</p>
        <div role="progressbar" aria-label="Sisa waktu Misi Sampingan" aria-valuemin={0} aria-valuemax={totalSeconds} aria-valuenow={Math.min(totalSeconds, seconds ?? 0)} aria-valuetext={`${seconds ?? 0} dari ${totalSeconds} detik tersisa`} className="h-2 overflow-hidden rounded-full bg-slate-200 dark:bg-slate-700">
          <div style={{ width: `${percent}%` }} className="h-full bg-indigo-600" />
        </div>
      </div>}
      {q && (
        <>
          {q.stimulus && (
            <aside className="mb-4 rounded-2xl bg-sky-50 p-4 dark:bg-slate-800">
              {q.stimulus.title && <strong>{q.stimulus.title}</strong>}
              {q.stimulus.content_text && <LearningMaterial value={q.stimulus.content_text} />}
              {q.stimulus.media_description && <p>{q.stimulus.media_description}</p>}
              {safeMaterialUrl(q.stimulus.file_url) && (
                <a
                  className="text-indigo-600 underline"
                  href={safeMaterialUrl(q.stimulus.file_url).href}
                  target="_blank"
                  rel="noopener noreferrer"
                >
                  Buka stimulus ↗
                </a>
              )}
            </aside>
          )}
          <div className="mb-5 text-lg font-bold">
            <LearningMaterial value={q.text} />
          </div>
          <fieldset disabled={readOnly || navigating || persistence.toolPending} className="space-y-3">
            <legend className="sr-only">Jawaban soal</legend>
            <BossFightChoices
              showInstructions={false}
              question={{
                ...questionView,
                optionDetails: visibleOptions,
                options: visibleOptions.map((option) => option.option_text),
              }}
              selection={visibleOptions.flatMap((option, i) =>
                answerDraft.option_codes?.includes(option.option_code)
                  ? [i]
                  : [],
              )}
              selected={visibleOptions.findIndex((option) =>
                answerDraft.option_codes?.includes(option.option_code),
              )}
              categories={answerDraft.category_answers || {}}
              disabled={readOnly || navigating || persistence.toolPending}
              onSelect={(i) => {
                const code = visibleOptions[i].option_code;
                void changeDraft({
                  option_codes:
                    q.type === "PG_TUNGGAL"
                      ? [code]
                      : draft.option_codes?.includes(code)
                        ? draft.option_codes.filter(
                            (value) => value !== code,
                          )
                        : [
                            ...(draft.option_codes || []).filter(
                              (value) => !effects.eliminated?.includes(value),
                            ),
                            code,
                          ],
                });
              }}
              onCategory={(number, value) => {
                void changeDraft({
                  category_answers: {
                    ...draft.category_answers,
                    [number]: value,
                  },
                });
              }}
            />
          </fieldset>
          {!readOnly && (
            <>
              {effects.clue && (
                <p className="mt-4 whitespace-pre-wrap rounded-xl bg-amber-100 p-4 text-amber-900">
                  💡 {effects.clue}
                </p>
              )}
            </>
          )}
          {visibleTools.length > 0 && (
            <>
              <div className="my-5 flex flex-wrap gap-2">
                {visibleTools.map((tool) => {
                  const used = persistence.tools.some(
                    (t) =>
                      t.tool === tool.id &&
                      (t.question_id === q.id ||
                        t.question_index === view.index),
                  );
                  const stock = persistence.inventory[tool.id] || 0;
                  const fiftySupported = persistence.local
                    ? ["PG_TUNGGAL", "PGK_MA", "PGK_KATEGORI"].includes(q.type)
                    : q.type === "PG_TUNGGAL";
                  const description = `${tool.name} · Stok: ${stock}${used ? " · Sudah digunakan" : ""}${tool.timedOnly && !timed ? " · Hanya tersedia pada soal bertimer" : ""}${persistence.local && !used ? " · Pengurangan stok saat sesi dikirim" : ""}`;
                  return (
                    <span
                      key={tool.id}
                      className="group relative inline-flex"
                      tabIndex={0}
                      aria-label={description}
                    >
                      <button
                        className="rounded-xl border px-3 py-2 text-sm disabled:opacity-40"
                        aria-label={description}
                        aria-describedby={`map-tool-${tool.id}`}
                        disabled={
                          game.busy || unsaved || readOnly || persistence.toolPending ||
                          (tool.timedOnly && !timed) ||
                          used ||
                          !(stock > 0) ||
                          (tool.id === "fiftyfifty" && !fiftySupported)
                        }
                        onClick={() =>
                          persistence.local
                            ? void persistence.applyTool(tool.id, q.id)
                            : game.run("use_tool", {
                                attempt_id: view.attempt_id,
                                question_id: q.id,
                                tool: tool.id,
                              })
                        }
                      >
                        <span aria-hidden="true">
                          {tool.symbol} {stock}
                        </span>
                      </button>
                      <span
                        id={`map-tool-${tool.id}`}
                        role="tooltip"
                        className="pointer-events-none absolute bottom-full left-0 z-10 mb-2 hidden w-48 rounded-lg bg-slate-950 p-2 text-xs text-white group-hover:block group-focus-within:block"
                      >
                        {description}
                      </span>
                    </span>
                  );
                })}
              </div>
            </>
          )}
        </>
      )}
      <div className="mt-5 space-y-3">
        {(game.error || game.notice) && (
          <p
            role={game.error ? "alert" : "status"}
            className="rounded-xl bg-amber-50 p-3 text-sm text-amber-900"
          >
            {game.error || game.notice}
          </p>
        )}
        {readOnly && <p role="status" className="rounded-xl bg-amber-100 p-3 text-sm text-slate-900">Waktu habis. Jawaban tersimpan sudah dikunci; hasil tersedia setelah sesi selesai.</p>}
        {saveStatus && <p role="status" className="text-sm text-amber-700">{saveStatus}</p>}
        <nav
          aria-label="Navigasi soal"
          className="flex flex-nowrap items-center gap-2"
        >
          <div className="ml-auto flex flex-nowrap items-center gap-2">
            <button
              aria-label="Sebelumnya"
              className={`${button} px-3! sm:px-5!`}
              disabled={game.busy || !q || view.index <= 0}
              onClick={() =>
                navigate("previous", {
                  attempt_id: view.attempt_id,
                  question_id: q.id,
                })
              }
            >
              <ArrowLeft size={18} className="sm:hidden" />
              <span className="hidden sm:inline">Sebelumnya</span>
            </button>
            {hasNext ? (
              <button
                aria-label="Berikutnya"
                className={`${button} px-3! sm:px-5!`}
                disabled={game.busy || !q}
                onClick={() =>
                  navigate("next", {
                    attempt_id: view.attempt_id,
                    question_id: q.id,
                  })
                }
              >
                <ArrowRight size={18} className="sm:hidden" />
                <span className="hidden sm:inline">Berikutnya</span>
              </button>
            ) : (
              <button
                aria-label="Selesaikan sesi"
                className={`${button} px-3! sm:px-5!`}
                disabled={game.busy || !q}
                onClick={() =>
                  navigate("complete_node", {
                    nodeId: view.nodeId,
                    attempt_id: view.attempt_id,
                  })
                }
              >
                <span className="sm:hidden">Selesaikan</span>
                <span className="hidden sm:inline">Selesaikan sesi</span>
              </button>
            )}
          </div>
        </nav>
      </div>
    </Modal>
  );
}
function AdventureResult({ result, onClose }) {
  const [reviewing, setReviewing] = useState(false);
  const stage = STAGES.find((item) => item.id === result.stage);
  return (
    <Modal
      title={
        reviewing
          ? "Review Petualangan"
          : result.passed
            ? "🏆 Tahap selesai!"
            : "🌱 Terus bertumbuh"
      }
      onClose={onClose}
      hideHeader={reviewing}
    >
      {reviewing ? (
        <>
          <div className="mb-4">
            <button
              type="button"
              onClick={() => setReviewing(false)}
              className="inline-flex items-center gap-1.5 text-sm font-bold text-indigo-600 hover:underline dark:text-indigo-400"
            >
              <span aria-hidden="true">←</span> Kembali ke hasil
            </button>
          </div>
          <BossFightReview
            records={mapadventureReviewRecords(result.review)}
            pvp={false}
            title="Review Hasil Petualangan"
            navigationId="mapadventure-review-navigation"
          />
          <div className="mt-5 flex justify-end">
            <button className={`${button} w-full sm:w-auto`} onClick={() => setReviewing(false)}>
              Kembali ke hasil
            </button>
          </div>
        </>
      ) : (
        <>
          <div className="overflow-hidden rounded-3xl bg-gradient-to-br from-indigo-600 via-violet-600 to-fuchsia-500 p-7 text-center text-white shadow-lg">
            <p className="mt-4 text-sm font-bold uppercase tracking-widest text-indigo-100">
              {stage?.name}
            </p>
            <p className="my-3 text-5xl font-black">
              {result.score}
              <span className="text-lg"> / 100</span>
            </p>
            <p className="font-bold">
              {result.correct} / {result.total} jawaban benar
            </p>
            <div
              className="mt-5 flex justify-center gap-2"
              aria-label={`${result.stars} bintang percobaan`}
            >
              {[1, 2, 3].map((value) => (
                <Star
                  key={value}
                  size={34}
                  className={
                    value <= result.stars
                      ? "fill-amber-300 text-amber-300"
                      : "text-white/30"
                  }
                />
              ))}
            </div>
          </div>
          <div className="my-5 grid grid-cols-3 gap-3 text-center">
            {[
              [`+${result.points}`, "Poin"],
              [`+${result.xp}`, "XP"],
              [result.best_stars ?? result.stars, "Bintang terbaik"],
            ].map(([value, label]) => (
              <div
                key={label}
                className="rounded-2xl bg-slate-100 p-4 dark:bg-slate-800"
              >
                <p className="text-xl font-black">{value}</p>
                <p className="mt-1 text-xs text-slate-500">{label}</p>
              </div>
            ))}
          </div>
          <p className="mb-5 text-sm leading-relaxed text-slate-500">
            {result.passed
              ? "Hebat! Progresmu tersimpan. Mainkan ulang untuk memperbaiki bintang terbaik; poin dan XP hanya diberikan pada penyelesaian pertama."
              : "Belum lulus kali ini, tetapi setiap percobaan membantumu berkembang. Tinjau jawabanmu lalu coba lagi!"}
          </p>
          <div className="flex flex-col gap-3 sm:flex-row sm:justify-end">
            <button
              className={`${button} w-full sm:w-auto`}
              disabled={!result.review?.length}
              onClick={() => setReviewing(true)}
            >
              Review jawaban
            </button>
            <button
              className="w-full rounded-2xl border px-5 py-3 font-bold sm:w-auto"
              onClick={onClose}
            >
              Kembali ke peta
            </button>
          </div>
          {!result.review?.length && (
            <p className="mt-3 text-xs text-slate-500">
              Review belum tersedia untuk hasil lama ini. Mulai percobaan baru
              setelah migrasi diterapkan.
            </p>
          )}
        </>
      )}
    </Modal>
  );
}
function TopicTrail({ node, game }) {
  const [replayStage, setReplayStage] = useState(null);
  const height = 760;
  // Tata letak asimetris versi impor: cabang samping di kiri, penjaga di kanan bawah.
  const coordinates = [
    [68, 92],
    [50, 235],
    [20, 365],
    [20, 540],
    [78, 645],
  ];
  const edges = [
    [0, 1],
    [1, 2],
    [2, 3],
    [1, 4],
  ];
  async function activate(stage) {
    if (stage === "material") return game.run("material", { nodeId: node.id });
    if (stage === "mysterychest") return game.openGachaChest(node.id);
    const attemptId = node[`${stage}_attempt_id`];
    const unfinished =
      Boolean(attemptId) &&
      game.state.sessions?.some(
        (session) =>
          session.attempt_id === attemptId ||
          (session.nodeId === node.id && session.stage === stage),
      );
    if (node[`${stage}_status`] === "COMPLETED" && !unfinished) {
      setReplayStage(stage);
      return;
    }
    return game.run("start", { nodeId: node.id, stage });
  }
  return (
    <div className="relative mx-auto max-w-md" style={{ height }}>
      {replayStage && (
        <Modal title="Jelajahi lagi?" onClose={() => setReplayStage(null)}>
          <p className="mb-5">Kamu sudah melewati ini. Mau explore lagi?</p>
          <div className="flex flex-col gap-3 sm:flex-row sm:justify-end">
            <button className="rounded-2xl border px-5 py-3 font-bold" disabled={game.busy}
              onClick={async () => {
                const attemptId = node[`${replayStage}_attempt_id`];
                if (!attemptId) {
                  setReplayStage(null);
                  return game.reportError("Hasil attempt terakhir belum tersedia.");
                }
                const saved = await game.run("bootstrap", { attempt_id: attemptId });
                if (saved) setReplayStage(null);
              }}>Tidak, tampilkan hasil</button>
            <button className={button} disabled={game.busy}
              onClick={async () => {
                const saved = await game.run("start", { nodeId: node.id, stage: replayStage });
                if (saved) setReplayStage(null);
              }}>Iya, explore lagi</button>
          </div>
        </Modal>
      )}
      <svg
        className="pointer-events-none absolute h-full w-full"
        viewBox={`0 0 100 ${height}`}
        preserveAspectRatio="none"
        aria-hidden="true"
      >
        {edges.map(([from, to]) => {
          const [x, y] = coordinates[from];
          const [nx, ny] = coordinates[to];
          const midY = (y + ny) / 2;
          const bend = from === 1 && to === 4 ? 14 : from === 2 ? -12 : 0;
          return (
            <path
              key={`${from}-${to}`}
              d={`M ${x} ${y + 34} C ${x + bend} ${midY}, ${nx + bend} ${midY}, ${nx} ${ny - 34}`}
              fill="none"
              stroke={
                node[`${STAGES[from].id}_status`] === "COMPLETED"
                  ? "#818cf8"
                  : "#cbd5e1"
              }
              strokeWidth="4"
              strokeLinecap="round"
              strokeDasharray="2 10"
              vectorEffect="non-scaling-stroke"
            />
          );
        })}
      </svg>
      {STAGES.map((stage, i) => {
        const status = node[`${stage.id}_status`];
        const [x, y] = coordinates[i];
        return (
          <div
            key={stage.id}
            className="absolute flex w-[40%] -translate-x-1/2 flex-col items-center text-center"
            style={{ left: `${x}%`, top: y - 34 }}
          >
            <motion.button
              whileHover={{ scale: status !== "LOCKED" ? 1.08 : 1 }}
              whileTap={{ scale: 0.96 }}
              aria-label={`${stage.name}: ${statusText[status]}${status === "COMPLETED" ? ", mainkan ulang" : ""}`}
              disabled={game.busy || status === "LOCKED"}
              onClick={() => activate(stage.id)}
              className={`relative flex h-20 w-20 items-center justify-center rounded-3xl border-4 text-3xl shadow-lg disabled:cursor-default ${status === "COMPLETED" ? "border-emerald-200 bg-emerald-100" : status === "UNLOCKED" ? "border-amber-200 bg-gradient-to-br from-amber-50 to-amber-200" : "border-slate-200 bg-slate-100 grayscale"}`}
              style={
                status === "UNLOCKED"
                  ? { animation: "mapadventure-node-pulse 2s infinite" }
                  : undefined
              }
            >
              {stage.symbol}
              {status === "COMPLETED" && (
                <Check
                  size={20}
                  className="absolute -right-2 -top-2 rounded-full bg-emerald-500 p-0.5 text-white"
                />
              )}
            </motion.button>
            <span className="mt-1 text-sm font-extrabold">{stage.name}</span>
            <span className="text-xs text-slate-500">{statusText[status]}</span>
            {stage.id !== "mysterychest" && (
              <Stars value={node[`${stage.id}_stars`]} />
            )}
          </div>
        );
      })}
    </div>
  );
}
export default function MapAdventure() {
  const game = useMapAdventure();
  const { theme, toggleTheme } = useTheme();
  const dark = theme === "dark";
  const { selection, setSelection } = game;
  const [bag, setBag] = useState(false);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [backToast, setBackToast] = useState("");
  const backToastTimerRef = useRef(null);
  function showBackToast(message) {
    setBackToast(message);
    if (backToastTimerRef.current) clearTimeout(backToastTimerRef.current);
    backToastTimerRef.current = setTimeout(() => setBackToast(""), 3500);
  }
  useEffect(() => () => {
    if (backToastTimerRef.current) clearTimeout(backToastTimerRef.current);
  }, []);
  const mapView = useRef(null);
  const [floatingTop, setFloatingTop] = useState(null);
  const state = game.state;
  const island =
    state?.islands.find((i) => i.id === selection?.island) ||
    state?.islands.find((i) => i.status !== "LOCKED");
  const node = state?.nodes.find(
    (n) => n.id === selection?.node && n.theme_id === island?.id,
  );
  const topics = state?.nodes.filter((n) => n.theme_id === island?.id) || [];
  useBackNavigationLock(
    Boolean(node || game.quizOpen || game.material || game.chest),
    {
      lockKey: "mapadventure",
      onBlocked: () => showBackToast("Tutup peta aktif sebelum menekan tombol Kembali"),
      beforeUnloadMessage: "Aktivitas node masih berlangsung.",
    },
  );
  useEffect(() => {
    const element = mapView.current;
    if (!element) return;
    function updatePosition() {
      const bounds = element.getBoundingClientRect();
      // Ukur header portal yang melekat agar kontrol tidak tertutup pada mobile/desktop.
      let headerBottom = 0;
      document.querySelectorAll("header").forEach((header) => {
        const style = window.getComputedStyle(header);
        const rect = header.getBoundingClientRect();
        if (
          ["sticky", "fixed"].includes(style.position) &&
          rect.top <= 1 &&
          rect.bottom > 0
        ) {
          headerBottom = Math.max(headerBottom, rect.bottom);
        }
      });
      const top = Math.max(headerBottom + 16, bounds.top + 16);
      setFloatingTop(
        top < window.innerHeight - 80 && bounds.bottom > top + 80 ? top : null,
      );
    }
    const frame = requestAnimationFrame(updatePosition);
    const observer = new ResizeObserver(updatePosition);
    observer.observe(element);
    document
      .querySelectorAll("header")
      .forEach((header) => observer.observe(header));
    window.addEventListener("scroll", updatePosition, { passive: true });
    window.addEventListener("resize", updatePosition);
    return () => {
      cancelAnimationFrame(frame);
      observer.disconnect();
      window.removeEventListener("scroll", updatePosition);
      window.removeEventListener("resize", updatePosition);
    };
  }, [island?.id, node?.id]);
  return (
    <div className={`mapadventure-scope ${dark ? "dark" : ""}`}>
      <main className="relative min-h-dvh bg-slate-50 px-3 py-8 text-slate-900 selection:bg-indigo-200 dark:bg-[#090e19] dark:text-slate-100 sm:px-6">
        <div
          aria-hidden="true"
          className="pointer-events-none absolute inset-x-0 top-0 h-[650px] bg-[radial-gradient(ellipse_at_top,rgba(99,102,241,0.09),transparent_65%)]"
        />
        <div className="relative mx-auto max-w-4xl">
          <DashboardBreadcrumb current="Petualangan Peta" />
          <header className="mb-8 flex items-center justify-between gap-3">
            <div className="flex items-center gap-3">
              <span className="rounded-2xl bg-indigo-500 p-2.5 text-white shadow-lg shadow-indigo-500/20">
                <Map size={24} />
              </span>
              <div>
                <h1 className="text-xl font-black tracking-tight sm:text-2xl">
                  Petualangan Peta
                </h1>
                <p className="text-[10px] font-extrabold uppercase tracking-[0.25em] text-indigo-600 dark:text-indigo-400">
                  Jelajahi pulau materi.
                </p>
              </div>
            </div>
            <div className="flex shrink-0 items-center gap-2">
              <button
                type="button"
                aria-label="Pengaturan"
                aria-haspopup="dialog"
                onClick={() => { game.closeFeedback(); setSettingsOpen(true); }}
                className="rounded-xl border border-slate-200 bg-white p-3 transition hover:border-indigo-400 disabled:opacity-40 dark:border-slate-700 dark:bg-slate-900"
              >
                <Settings size={19} />
              </button>
            </div>
          </header>
          <div className="space-y-5">
            {!state ? (
              <section className={`${panel} py-16 text-center`}>
                <span className="text-5xl">🧭</span>
                <p role="status" className="mt-5">
                  {game.busy
                    ? "Menyiapkan peta petualanganmu…"
                    : "Peta belum dapat dimuat."}
                </p>
                {!game.busy && (
                  <button
                    className={`${button} mt-4`}
                    onClick={() => game.run("bootstrap")}
                  >
                    Coba lagi
                  </button>
                )}
              </section>
            ) : (
              <>
                <IslandNavigation
                  islands={state.islands}
                  nodes={state.nodes}
                  selectedId={island?.id}
                  busy={game.busy}
                  onSelect={(id) => setSelection({ island: id })}
                />
                {island ? (
                  <section
                    ref={mapView}
                    className={`${panel} relative pt-24!`}
                    aria-label={node ? "Peta petualangan topik" : "Peta pulau"}
                  >
                    <div
                      className="pointer-events-none fixed inset-x-0 z-30"
                      style={{
                        top: floatingTop ?? 16,
                        visibility: floatingTop === null ? "hidden" : "visible",
                      }}
                    >
                      <div className="mx-auto flex max-w-4xl items-start justify-between gap-3 px-8 sm:px-12">
                        {node ? (
                          <button
                            type="button"
                            aria-label="Kembali ke map pulau"
                            onClick={() => setSelection({ island: island.id })}
                            className="pointer-events-auto flex max-w-[75%] items-center gap-2 rounded-2xl border border-indigo-200 bg-white/95 px-3 py-2 text-left shadow-lg dark:border-slate-700 dark:bg-slate-900/95"
                          >
                            <ChevronLeft
                              size={18}
                              className="shrink-0 text-indigo-500"
                            />
                            <span className="min-w-0">
                              <span className="block break-words text-xs font-bold text-indigo-500 sm:text-sm">
                                {island.theme}
                              </span>
                              <span className="block break-words text-xs font-extrabold">
                                {node.topic}
                              </span>
                            </span>
                          </button>
                        ) : (
                          <div
                            aria-label="Saldo dan bintang"
                            className="flex flex-wrap items-center gap-2"
                          >
                            <span
                              aria-label={`${state.wallet.points} poin`}
                              className="flex items-center gap-2 rounded-2xl border border-amber-200 bg-white/95 px-3 py-3 font-bold shadow-sm dark:border-slate-700 dark:bg-slate-900"
                            >
                              <Coins size={20} className="text-amber-500" />
                              {state.wallet.points}
                            </span>
                            <span className="rounded-2xl border border-amber-200 bg-white/95 px-3 py-3 font-bold shadow-sm dark:border-slate-700 dark:bg-slate-900">
                              <Stars value={state.status.stars} />
                            </span>
                          </div>
                        )}
                        <button
                          type="button"
                          aria-label="Buka tas perlengkapan"
                          onClick={() => setBag(true)}
                          className="pointer-events-auto flex h-14 w-14 shrink-0 items-center justify-center rounded-full bg-gradient-to-br from-indigo-500 to-violet-600 text-white shadow-xl ring-4 ring-white/70 transition hover:scale-105 dark:ring-slate-800"
                        >
                          <Backpack size={27} />
                        </button>
                      </div>
                    </div>
                    {node ? (
                      <TopicTrail node={node} game={game} />
                    ) : (
                      <TopicMap
                        topics={topics}
                        busy={game.busy}
                        onSelect={(id) =>
                          setSelection({ island: island.id, node: id })
                        }
                      />
                    )}
                    {!topics.length && (
                      <p className="py-8 text-center text-slate-500">
                        Belum ada topik untuk pulau ini.
                      </p>
                    )}
                    {island.status === "COMPLETED" && (
                      <button
                        disabled={game.busy}
                        className="mt-5 text-sm text-indigo-500 underline"
                        onClick={() =>
                          game.run("complete_island", { islandId: island.id })
                        }
                      >
                        Konfirmasi pulau selesai (tanpa hadiah tambahan)
                      </button>
                    )}
                  </section>
                ) : (
                  <p className={panel}>
                    Belum ada pulau yang terbuka untuk mata pelajaran ini.
                    Hubungi pengelola materi atau pilih mata pelajaran lain.
                  </p>
                )}
              </>
            )}
          </div>
          {state?.session &&
            game.quizOpen &&
            !game.tips &&
            !game.material &&
            !game.result &&
            !game.reward &&
            !settingsOpen &&
            !bag && (
              <Quiz
                key={`${state.session.attempt_id}:${state.session.question?.id || "finish"}`}
                session={state.session}
                game={game}
              />
            )}
          {settingsOpen && (
            <Modal title="Pengaturan" onClose={() => setSettingsOpen(false)}>
              {!state ? <RecoverySettings game={game} /> : <label className="block text-sm font-bold">
                Mata pelajaran
                <select
                  aria-label="Mata pelajaran"
                  className="mt-2 block w-full rounded-xl border bg-white px-3 py-3 text-sm font-bold text-slate-800 dark:border-slate-700 dark:bg-slate-900 dark:text-slate-100"
                  value={state.settings.SUBJECT}
                  disabled={game.busy}
                  onChange={(event) =>
                    game.run("settings", {
                      settings: { SUBJECT: event.target.value },
                    })
                  }
                >
                  {state.subjects.map((subject) => (
                    <option key={subject.subject_code} value={subject.name}>
                      {subject.name}
                    </option>
                  ))}
                </select>
              </label>}
              <p className="mt-3 text-sm text-slate-500">
                Progres dan posisi peta tersimpan per mata pelajaran.
              </p>

              <button
                type="button"
                className={`${button} mt-5`}
                disabled={game.busy}
                onClick={() => setSettingsOpen(false)}
              >
                Simpan
              </button>
            </Modal>
          )}
          {state && game.material && (
            <MaterialReader
              key={game.material.readToken}
              material={game.material}
              game={game}
            />
          )}
          {state && game.tips && (
            <Modal title="💡 Bekal petualangan" onClose={game.closeTips}>
              <p className="mb-5 whitespace-pre-wrap leading-relaxed">
                {game.tips.message}
              </p>
              <label className="mb-5 flex items-center gap-3 text-sm">
                <input
                  type="checkbox"
                  checked={game.hideTips}
                  disabled={game.busy}
                  onChange={(event) => game.updateTips(event.target.checked)}
                />
                Jangan tampilkan lagi
              </label>
              <button
                className={`${button} mt-4`}
                disabled={game.busy}
                onClick={game.closeTips}
              >
                Mulai jelajah
              </button>
            </Modal>
          )}
          {state && bag && (
            <Modal
              title="Tas Alat"
              headerBadge={
                <span
                  aria-label={`${state.wallet.points} poin`}
                  className="ml-auto inline-flex shrink-0 items-center gap-2 rounded-2xl border border-amber-200 bg-amber-50 px-3 py-2 font-bold text-amber-700 dark:border-amber-800 dark:bg-amber-950 dark:text-amber-300"
                >
                  <Coins size={20} aria-hidden="true" />
                  {state.wallet.points}
                </span>
              }
              onClose={() => setBag(false)}
            >
              <div className="space-y-3">
                {TOOLS.map((tool) => (
                  <div
                    key={tool.id}
                    className="flex items-center gap-3 rounded-2xl border p-4"
                  >
                    <span className="flex h-12 w-12 shrink-0 items-center justify-center whitespace-nowrap rounded-xl bg-indigo-50 text-xl leading-none dark:bg-slate-800">
                      {tool.symbol}
                    </span>
                    <div className="min-w-0 flex-1">
                      <b>{tool.name}</b>
                      <p className="text-sm text-slate-500">
                        Stok: {state.inventory[tool.id]} · {tool.price} poin /
                        item
                        {tool.timedOnly
                          ? " · hanya soal bertimer (+30 detik)"
                          : ""}
                      </p>
                    </div>
                    <button
                      className={button}
                      disabled={game.busy || state.wallet.points < tool.price}
                      onClick={() => game.run("buy", { tool: tool.id })}
                    >
                      Beli
                    </button>
                  </div>
                ))}
              </div>
              <p className="mt-4 text-xs text-slate-500">
                Pembelian diproses atomik di server. Bila koneksi putus, periksa
                saldo dan stok sebelum membeli lagi.
              </p>
            </Modal>
          )}
          {state && game.result && (
            <AdventureResult
              key={game.result.attempt_id}
              result={game.result}
              onClose={game.closeResult}
            />
          )}
          {state && game.reward && (
            <Modal title="🎁 Peti Misteri terbuka" onClose={game.closeReward}>
              <motion.div
                initial={{ scale: 0.5, rotate: -8 }}
                animate={{ scale: 1, rotate: 0 }}
                className="py-5 text-center"
              >
                <span className="text-7xl">🎁</span>
                <p className="mt-5 text-lg font-black">
                  Peti {game.reward.tier}
                </p>
                <p className="mt-3">{game.reward.points} poin</p>
                {Object.entries(game.reward.tools).map(([tool, count]) => (
                  <p key={tool}>
                    {TOOLS.find((t) => t.id === tool)?.name || tool} +{count}
                  </p>
                ))}
              </motion.div>
              <p className="mb-5 text-sm text-slate-500">
                Ini hadiah tersimpan dari server. Membuka peti yang sama tidak
                mengundi atau membayar ulang.
              </p>
              <button className={button} onClick={game.closeReward}>
                Lanjutkan perjalanan
              </button>
            </Modal>
          )}
          <Feedback game={game} onSettings={() => { game.closeFeedback(); setSettingsOpen(true); }} />
          {backToast && (
            <div
              role="status"
              aria-live="polite"
              className="pointer-events-none fixed inset-x-0 bottom-6 z-[80] flex justify-center px-4"
            >
              <div className="rounded-2xl border border-amber-200 bg-white/95 px-5 py-3 text-center text-sm font-bold text-amber-800 shadow-xl backdrop-blur-sm dark:border-amber-700 dark:bg-slate-900/95 dark:text-amber-200">
                {backToast}
              </div>
            </div>
          )}
          {state && game.busy && (
            <div
              role="status"
              aria-live="polite"
              className="pointer-events-none fixed inset-x-0 bottom-6 z-[60] flex justify-center px-4"
            >
              <div className="inline-flex items-center gap-3 rounded-2xl border border-indigo-200 bg-white/95 px-5 py-3 text-sm font-bold text-indigo-700 shadow-xl backdrop-blur-sm dark:border-indigo-700 dark:bg-slate-900/95 dark:text-indigo-200">
                <span
                  aria-hidden="true"
                  className="h-4 w-4 animate-spin rounded-full border-2 border-indigo-600 border-t-transparent dark:border-indigo-400 dark:border-t-transparent"
                />
                <span>Sedang memuat data…</span>
              </div>
            </div>
          )}
        </div>
      </main>
    </div>
  );
}
