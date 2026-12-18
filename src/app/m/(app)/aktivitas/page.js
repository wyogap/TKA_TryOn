"use client";

import { useEffect, useMemo, useState } from "react";
import Link from "next/link";
import { ChevronRight, PawPrint } from "lucide-react";
import { supabase } from "@/lib/supabase";
import { buildSubjectScores, weakTopicsWithFallback } from "@/lib/m/student-data.mjs";
import { PRELOAD_KEYS, getPreload, loadCached } from "@/lib/m/preload.mjs";
import useStartExercise from "@/components/m/use-start-exercise";
import { Card, Notice, SectionTitle, Toast } from "@/components/m/ui";

// Sementara memakai halaman web yang sudah ada; layar mobile native menyusul bertahap.
const GAMES = [
  { href: "/m/peta", title: "🗺️ Petualangan Peta", text: "Jelajahi pulau materi.", className: "col-span-2 from-[#2563eb] via-[#3b4cca] to-[#5b21b6] shadow-lg shadow-indigo-900/20" },
  { href: "/m/sahabat", icon: <PawPrint size={16} className="inline-block text-white" aria-hidden="true" />, title: "Sahabat Virtual", text: "Rawat sahabat belajarmu.", className: "from-[#1d8a78] via-[#1b8d63] to-[#15803d] shadow-lg shadow-emerald-950/20" },
  { href: "/m/boss", title: "👹 Boss Fight", text: "Learn. Battle. Level up.", className: "from-[#f97316] via-[#dc2626] to-[#581c87] shadow-lg shadow-rose-950/25" },
];

const STUDY = [
  { href: "/m/simulasi", icon: "⏱️", title: "Simulasi TKA", text: "Mode ujian · timer · terkunci ringan" },
  { href: "/m/latihan", icon: "✏️", title: "Latihan Soal", text: "Pilih mapel & jumlah soal" },
];

function WeakSection() {
  // "Perlu Pendalaman" memakai RPC get_student_competency (kompetensi per jenjang/mapel).
  // Hasil pre-load Beranda dipakai dulu (bila masih segar) sambil tetap memuat ulang dari server.
  const [state, setState] = useState(() => {
    const cached = getPreload(PRELOAD_KEYS.weakCompetency);
    return {
      loading: cached === null,
      payload: Array.isArray(cached) ? { subjects: [], competency: cached } : null,
      error: "",
    };
  });
  const [selected, setSelected] = useState(null);
  const { start, busyKey, notice, dismiss } = useStartExercise();

  useEffect(() => {
    let active = true;
    async function load() {
      // loadCached: pakai cache Beranda yang masih segar, atau ikut permintaan yang sedang berjalan.
      const { data, error } = await loadCached(PRELOAD_KEYS.weakCompetency, () =>
        supabase.rpc("get_student_competency"),
      );
      if (!active) return;
      if (error) setState((current) => (current.payload ? current : { loading: false, payload: null, error: error.message || "Data kompetensi belum berhasil dimuat." }));
      else setState({ loading: false, payload: { subjects: [], competency: Array.isArray(data) ? data : [] }, error: "" });
    }
    void load();
    return () => {
      active = false;
    };
  }, []);

  const subjects = useMemo(() => (state.payload ? buildSubjectScores(state.payload) : []), [state.payload]);
  const current = selected ?? subjects[0]?.code ?? null;
  // KURANG diprioritaskan; bila < 5, disusul topik NA (skor kosong) hingga maksimal 5 baris.
  const items = useMemo(
    () => (state.payload && current ? weakTopicsWithFallback({ ...state.payload, subjectCode: current }) : []),
    [state.payload, current],
  );

  return (
    <section aria-label="Perlu Pendalaman" className="space-y-2">
      <SectionTitle>Perlu Pendalaman</SectionTitle>
      {state.loading && <p role="status" className="text-sm text-slate-500">Memuat…</p>}
      {state.error && (
        <Toast tone="error" onDismiss={() => setState((current) => ({ ...current, error: "" }))}>
          {state.error}
        </Toast>
      )}
      {subjects.length > 0 && (
        <div className="flex flex-wrap gap-2" role="tablist" aria-label="Mata pelajaran">
          {subjects.map((subject) => (
            <button
              key={subject.code}
              type="button"
              role="tab"
              aria-selected={current === subject.code}
              onClick={() => setSelected(subject.code)}
              className={`rounded-xl px-3 py-1.5 text-xs font-bold ${current === subject.code ? "bg-indigo-600 text-white" : "bg-indigo-100 text-indigo-700"}`}
            >
              {subject.name}
            </button>
          ))}
        </div>
      )}
      {!state.loading && !state.error && current && items.length === 0 && (
        <Notice tone="info">Tidak ada topik yang perlu pendalaman pada mata pelajaran ini. Pertahankan!</Notice>
      )}
      {items.length > 0 && (
        <Card className="divide-y divide-slate-100 !px-3.5 !py-1">
          {items.map((item) => {
            const key = `${item.subject}|${item.theme}|${item.topic}`;
            return (
              <div key={key} className="flex items-center justify-between gap-3 py-2.5">
                <div className="min-w-0">
                  <p className="break-words text-sm font-bold">{item.label}</p>
                  <span
                    className={`mt-0.5 inline-block rounded-lg px-2 py-0.5 text-[11px] font-bold ${item.level === "NA" ? "bg-slate-100 text-slate-600" : "bg-rose-100 text-rose-700"}`}
                  >
                    {item.level === "NA" ? "Belum dikerjakan" : "Kurang"}
                  </span>
                </div>
                <button
                  type="button"
                  disabled={busyKey !== null}
                  onClick={() => start(item)}
                  aria-label={`Latihan Soal: ${item.subjectName}, ${item.label}`}
                  className="shrink-0 rounded-full bg-indigo-600 px-3.5 py-2 text-xs font-bold text-white disabled:opacity-60"
                >
                  {busyKey === key ? "Memulai…" : "Latihan Soal"}
                </button>
              </div>
            );
          })}
        </Card>
      )}
      {notice && (
        <Toast tone={notice.tone} onDismiss={dismiss}>
          {notice.text}{" "}
          {notice.href && (
            <Link href={notice.href} className="font-bold underline">
              {notice.label || "Lanjutkan"}
            </Link>
          )}
        </Toast>
      )}
    </section>
  );
}

export default function MobileActivity() {
  return (
    <div className="space-y-5">
      <h1 className="text-xl font-extrabold">Aktivitas</h1>

      <section aria-label="Permainan" className="space-y-2">
        <SectionTitle>Permainan</SectionTitle>
        <div className="grid grid-cols-2 gap-3">
          {GAMES.map((game) => (
            <Link key={game.href} href={game.href} className={`rounded-3xl bg-gradient-to-br p-4 text-white ${game.className}`}>
              <p className="flex items-center gap-1.5 text-sm font-extrabold">
                {game.icon}
                <span>{game.title}</span>
              </p>
              <p className="text-xs text-white/90">{game.text}</p>
            </Link>
          ))}
        </div>
      </section>

      <section aria-label="Belajar dan ujian" className="space-y-2">
        <SectionTitle>Belajar &amp; Ujian</SectionTitle>
        {STUDY.map((item) => (
          <Link key={item.href} href={item.href} className="flex items-center gap-3 rounded-3xl border border-slate-200 bg-white p-3.5">
            <span className="grid size-10 place-items-center rounded-2xl bg-indigo-100 text-lg" aria-hidden="true">{item.icon}</span>
            <span className="min-w-0 flex-1">
              <span className="block text-sm font-extrabold">{item.title}</span>
              <span className="block text-xs text-slate-500">{item.text}</span>
            </span>
            <ChevronRight size={18} className="text-slate-400" aria-hidden="true" />
          </Link>
        ))}
      </section>

      <WeakSection />
    </div>
  );
}
