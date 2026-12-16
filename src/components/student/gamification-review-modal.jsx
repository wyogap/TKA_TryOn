"use client";

import { ArrowLeft } from "lucide-react";
import { useBackNavigationLock } from "@/lib/use-back-navigation-lock";

/**
 * Isi standar pop-up review hasil gamifikasi: tombol "Kembali ke hasil" di atas
 * dan bawah, serta konten review di tengah. Dipakai oleh BossFight, VirtualPet,
 * dan MapAdventure.
 */
export function GamificationReviewBody({
  onBack,
  backLabel = "Kembali ke hasil",
  children,
}) {
  return (
    <>
      <button
        autoFocus
        type="button"
        onClick={onBack}
        className="mb-5 flex items-center gap-2 text-sm font-bold text-emerald-600 hover:underline dark:text-emerald-400"
      >
        <ArrowLeft size={16} aria-hidden="true" />
        {backLabel}
      </button>
      <div className="space-y-4">{children}</div>
      <div className="mt-5 flex justify-end">
        <button
          type="button"
          onClick={onBack}
          className="flex w-full items-center justify-center gap-2 rounded-xl bg-emerald-600 px-5 py-3 text-sm font-bold text-white transition hover:bg-emerald-700 sm:w-auto"
        >
          {backLabel}
        </button>
      </div>
    </>
  );
}

/**
 * Wrapper dialog full-height di mobile (dengan safe-area Android top/bottom)
 * dan modal terpusat di desktop untuk pop-up review hasil gamifikasi.
 */
export default function GamificationReviewModal({
  ariaLabel = "Review Hasil",
  onBack,
  backLabel = "Kembali ke hasil",
  children,
}) {
  useBackNavigationLock(true, {
    lockKey: "gamification-review-modal",
  });
  return (
    <div className="fixed inset-0 z-[60] flex items-center justify-center bg-slate-950/75 p-0 backdrop-blur-sm sm:p-4">
      <section
        role="dialog"
        aria-modal="true"
        aria-label={ariaLabel}
        className="h-dvh max-h-dvh w-full max-w-3xl overflow-y-auto overscroll-contain rounded-none border border-slate-200 bg-white px-4 pt-[max(1.5rem,env(safe-area-inset-top))] pb-[max(1.5rem,env(safe-area-inset-bottom))] text-slate-900 shadow-2xl dark:border-slate-700 dark:bg-slate-900 dark:text-slate-100 sm:h-auto sm:max-h-[90dvh] sm:rounded-3xl sm:p-8"
      >
        <GamificationReviewBody onBack={onBack} backLabel={backLabel}>
          {children}
        </GamificationReviewBody>
      </section>
    </div>
  );
}
