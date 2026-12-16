"use client";

import { useEffect, useMemo, useState } from "react";
import Link from "next/link";
import { ChevronLeft } from "lucide-react";
import { supabase } from "@/lib/supabase";
import { assignmentHref, formatDue, prepareAssignments } from "@/lib/m/assignments.mjs";
import { Card, Notice } from "@/components/m/ui";

export default function MobileAssignments() {
  const [state, setState] = useState({ loading: true, items: [], error: "", now: 0 });

  useEffect(() => {
    let active = true;
    async function load() {
      const { data, error } = await supabase.rpc("get_student_assignments");
      if (!active) return;
      if (error) setState({ loading: false, items: [], error: error.message || "Tugas belum dapat dimuat.", now: Date.now() });
      else setState({ loading: false, items: Array.isArray(data) ? data : [], error: "", now: Date.now() });
    }
    void load();
    return () => {
      active = false;
    };
  }, []);

  const items = useMemo(() => prepareAssignments(state.items, state.now), [state.items, state.now]);

  return (
    <div className="space-y-4">
      <Link href="/m/beranda" className="flex min-h-11 items-center gap-1 text-sm font-bold text-indigo-600 dark:text-white">
        <ChevronLeft size={18} aria-hidden="true" />
        Tugas Sekolah
      </Link>
      <p className="text-xs text-slate-500">Setiap tugas memiliki satu kesempatan pengerjaan.</p>
      {state.loading && <p role="status" className="py-8 text-center text-sm text-slate-500">Memuat tugas…</p>}
      {state.error && <Notice tone="error">{state.error}</Notice>}
      {!state.loading && !state.error && items.length === 0 && <Notice tone="info">Belum ada tugas dari sekolah. Latihan mandiri tetap tersedia di tab Aktivitas.</Notice>}
      {items.map((item) => (
        <Card key={item.id} className="space-y-2">
          <div className="flex items-start justify-between gap-2">
            <div className="min-w-0">
              <p className="text-[11px] font-bold text-indigo-600">{[item.school_name, item.subject_name].filter(Boolean).join(" · ")}</p>
              <h2 className="break-words text-sm font-extrabold">{item.title}</h2>
            </div>
            {item.attempt_status === "SUBMITTED" && <span className="rounded-lg bg-slate-100 px-2 py-0.5 text-sm font-extrabold">{Number(item.score || 0).toFixed(0)}</span>}
          </div>
          <p className="text-xs text-slate-600">{item.question_count} soal · {item.duration_minutes} menit</p>
          <p className="text-[11px] text-slate-500">Dibuka {formatDue(item.opens_at)} · Batas akhir {formatDue(item.due_at)}</p>
          {item.availability.canStart ? (
            <Link href={assignmentHref(item)} className="inline-block rounded-full bg-indigo-600 px-4 py-2 text-xs font-bold text-white">
              {item.availability.label} →
            </Link>
          ) : (
            <span className="inline-block rounded-lg bg-slate-100 px-2.5 py-1 text-xs font-bold text-slate-600">{item.availability.label}</span>
          )}
          {item.attempt_status === "SUBMITTED" && item.attempt_id && (
            <Link href={`/m/pembahasan?attemptId=${encodeURIComponent(item.attempt_id)}`} className="block text-xs font-bold text-indigo-600">
              Lihat pembahasan
            </Link>
          )}
        </Card>
      ))}
    </div>
  );
}
