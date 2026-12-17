const STORAGE_KEY = "tka_subject_overall_scores_v1";

/**
 * Simpan overall_score kompetensi per mapel ke sessionStorage.
 * @param {string | null | undefined} subject
 * @param {number | null | undefined} overallScore
 */
export function saveSubjectOverallScore(subject, overallScore) {
  if (typeof window === "undefined") return;
  const code = typeof subject === "string" ? subject.trim() : "";
  if (!code) return;
  try {
    const raw = window.sessionStorage.getItem(STORAGE_KEY);
    const current = raw ? JSON.parse(raw) : {};
    const next = current && typeof current === "object" ? { ...current } : {};
    next[code] = overallScore ?? null;
    window.sessionStorage.setItem(STORAGE_KEY, JSON.stringify(next));
  } catch {
    // Abaikan jika sessionStorage tidak tersedia
  }
}

/**
 * Simpan daftar overall_score dari payload get_student_competency ke sessionStorage.
 * @param {Array<{ subject?: string, overall_score?: number | null }> | null | undefined} rows
 */
export function saveCompetencyOverallScores(rows) {
  if (typeof window === "undefined" || !Array.isArray(rows)) return;
  try {
    const raw = window.sessionStorage.getItem(STORAGE_KEY);
    const current = raw ? JSON.parse(raw) : {};
    const next = current && typeof current === "object" ? { ...current } : {};
    for (const row of rows) {
      const code = typeof row?.subject === "string" ? row.subject.trim() : "";
      if (code) {
        next[code] = row.overall_score ?? null;
      }
    }
    window.sessionStorage.setItem(STORAGE_KEY, JSON.stringify(next));
  } catch {
    // Abaikan jika sessionStorage tidak tersedia
  }
}
