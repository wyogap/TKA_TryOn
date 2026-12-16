export const HISTORY_ALL_LIMIT = 500;
export const HISTORY_PAGE_SIZE = 10;
export const COMPLETED_HISTORY_STATUSES = new Set(["SUBMITTED", "EXPIRED"]);

export function isCompletedHistoryAttempt(attempt) {
  const status = String(attempt?.attempt_status ?? attempt?.status ?? "").trim().toUpperCase();
  return !status || COMPLETED_HISTORY_STATUSES.has(status);
}

export function filterCompletedHistoryRows(rows) {
  if (!Array.isArray(rows)) return [];
  return rows.every(isCompletedHistoryAttempt) ? rows : rows.filter(isCompletedHistoryAttempt);
}

export function getHistoryTypeLabel(attempt) {
  if (attempt.attempt_type === "GAMIFICATION") {
    const app = String(attempt.app ?? attempt.gamification_app ?? "").trim().toUpperCase();
    return ({ VIRTUALPET: "Sahabat Virtual", BOSSFIGHT: "Boss Fight", MAPADVENTURE: "Petualangan Peta" })[app] || "Gamifikasi";
  }
  return attempt.attempt_type === "TRYOUT"
    ? "Simulasi TKA"
    : attempt.attempt_type === "ASSIGNMENT"
      ? "Tugas Sekolah"
      : attempt.attempt_type === "ASSESSMENT"
        ? "Penilaian Awal"
        : "Latihan Soal";
}

export function getHistoryPage(rows, requestedPage = 1) {
  const total = rows.length;
  const totalPages = Math.max(1, Math.ceil(total / HISTORY_PAGE_SIZE));
  const page = Math.min(totalPages, Math.max(1, Number.isSafeInteger(requestedPage) ? requestedPage : 1));
  const offset = (page - 1) * HISTORY_PAGE_SIZE;
  return { rows: rows.slice(offset, offset + HISTORY_PAGE_SIZE), page, total, totalPages, offset };
}
