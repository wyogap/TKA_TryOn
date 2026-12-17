// Logika data murni untuk aplikasi mobile (/m). Tanpa dependensi browser agar dapat diuji dengan node --test.
import { calculateSummaryScore } from "../student/results-summary.mjs";

export const LEVELS = {
  KUAT: { label: "Kuat", chip: "bg-emerald-100 text-emerald-700" },
  CUKUP: { label: "Cukup", chip: "bg-amber-100 text-amber-700" },
  KURANG: { label: "Kurang", chip: "bg-rose-100 text-rose-700" },
  NA: { label: "Belum Terukur", chip: "bg-slate-100 text-slate-600" },
};

export function levelMeta(level) {
  return LEVELS[String(level || "").toUpperCase()] || LEVELS.NA;
}

export function normalizeKey(value) {
  return String(value || "").trim().toLowerCase().replace(/\s+/g, " ");
}

// Cadangan lokal; sumber kebenaran adalah RPC get_competency_level (>=80 KUAT, >=60 CUKUP, >=0 KURANG).
export function levelFromScore(score) {
  if (score === null || score === undefined || !Number.isFinite(score)) return "NA";
  if (score >= 80) return "KUAT";
  if (score >= 60) return "CUKUP";
  if (score >= 0) return "KURANG";
  return "NA";
}

/** Pakai hasil RPC bila valid, jika tidak gunakan cadangan. */
export function resolveLevel(raw, fallback) {
  const value = String(raw || "").toUpperCase();
  return Object.hasOwn(LEVELS, value) ? value : fallback;
}

/** Skor unik (bilangan terbatas) terurut, untuk memanggil RPC level sekali per skor. */
export function distinctScores(scores) {
  return [...new Set((Array.isArray(scores) ? scores : []).filter((score) => Number.isFinite(score)))].sort((a, b) => a - b);
}

function subjectEntries(subjects, competency) {
  const declared = (Array.isArray(subjects) ? subjects : []).map((subject) => ({
    code: subject.subject_code || subject.name,
    name: subject.name || subject.subject_code || "Mata pelajaran",
  }));
  if (declared.length) return declared;
  const seen = new Map();
  for (const row of competency) {
    const key = normalizeKey(row.subject);
    if (key && !seen.has(key)) seen.set(key, { code: row.subject, name: row.subject_label || row.subject });
  }
  return [...seen.values()];
}

function rowsFor(entry, competency) {
  const keys = new Set([normalizeKey(entry.code), normalizeKey(entry.name)]);
  return competency.filter((row) => keys.has(normalizeKey(row.subject)));
}

function flattenCompetency(competency) {
  const list = Array.isArray(competency) ? competency : [];
  return list.flatMap((entry) => {
    if (Array.isArray(entry?.details)) {
      return entry.details.map((d) => ({
        ...d,
        subject: entry.subject,
        subject_label: entry.subject_label,
        overall_score: entry.overall_score,
      }));
    }
    return [entry];
  });
}

/** Satu kotak skor per mata pelajaran untuk Beranda. */
export function buildSubjectScores({ subjects = [], competency = [] } = {}) {
  const rows = flattenCompetency(competency);
  return subjectEntries(subjects, rows)
    .map((entry) => {
      const own = rowsFor(entry, rows);
      const hasOverall = own.length > 0 && own[0]?.overall_score !== undefined;
      const raw = hasOverall
        ? (own[0].overall_score === null ? null : Number(own[0].overall_score))
        : calculateSummaryScore({ competency: own });
      const score = raw === null || !Number.isFinite(raw) ? null : Math.round(raw);
      return { code: entry.code, name: entry.name, score, level: levelFromScore(score), topics: own.length };
    })
    .sort((a, b) => String(a.name).localeCompare(String(b.name), "id"));
}

/** Kumpulkan baris kompetensi per level (KURANG/NA) berlabel "Tema - Topik", tanpa duplikat. */
function topicsByLevel({ subjects = [], competency = [], subjectCode = null, level }) {
  const flat = flattenCompetency(competency);
  const names = new Map();
  for (const entry of subjectEntries(subjects, flat)) {
    names.set(normalizeKey(entry.code), entry.name);
    names.set(normalizeKey(entry.name), entry.name);
  }
  const seen = new Set();
  const items = [];
  for (const row of flat) {
    if (String(row.competency_level || "").toUpperCase() !== level) continue;
    if (subjectCode && normalizeKey(row.subject) !== normalizeKey(subjectCode)) continue;
    const key = JSON.stringify([row.subject, row.theme, row.topic]);
    if (seen.has(key)) continue;
    seen.add(key);
    const raw = Number(row.score);
    items.push({
      subject: row.subject,
      subjectName: names.get(normalizeKey(row.subject)) || row.subject,
      theme: row.theme,
      topic: row.topic,
      label: `${row.theme} - ${row.topic}`,
      level,
      score: Number.isFinite(raw) ? raw : 0,
    });
  }
  return items;
}

/** Topik berlevel KURANG (definisi sama dengan DeepeningTopics di web), terlemah lebih dulu. */
export function weakTopics({ subjects = [], competency = [], subjectCode = null } = {}) {
  return topicsByLevel({ subjects, competency, subjectCode, level: "KURANG" }).sort(
    (a, b) => a.score - b.score || a.theme.localeCompare(b.theme, "id") || a.topic.localeCompare(b.topic, "id"),
  );
}

/** Topik berlevel NA (skor kosong/belum dikerjakan), terurut nama mapel lalu tema/topik. */
export function pendingTopics({ subjects = [], competency = [], subjectCode = null } = {}) {
  return topicsByLevel({ subjects, competency, subjectCode, level: "NA" }).sort(
    (a, b) =>
      String(a.subjectName).localeCompare(String(b.subjectName), "id") ||
      a.theme.localeCompare(b.theme, "id") ||
      a.topic.localeCompare(b.topic, "id"),
  );
}

/**
 * Daftar "Perlu Pendalaman" per mapel (m/aktivitas): topik KURANG lebih dulu; bila jumlahnya
 * kurang dari `minKurang` (5), disusul topik NA (skor kosong) hingga maksimal `naLimit` baris.
 */
export function weakTopicsWithFallback({
  minKurang = 5,
  naLimit = 5,
  subjects = [],
  competency = [],
  subjectCode = null,
} = {}) {
  const items = weakTopics({ subjects, competency, subjectCode });
  if (items.length >= minKurang || naLimit <= 0) return items;
  const taken = new Set(items.map((item) => JSON.stringify([item.subject, item.theme, item.topic])));
  const fill = pendingTopics({ subjects, competency, subjectCode }).filter(
    (item) => !taken.has(JSON.stringify([item.subject, item.theme, item.topic])),
  );
  return [...items, ...fill.slice(0, naLimit)];
}

/**
 * Satu topik per mata pelajaran untuk Beranda, diurutkan menurut nama mapel:
 * topik KURANG terlemah; bila mapel itu tidak punya KURANG sama sekali, satu topik NA
 * (skor kosong/belum dikerjakan) sebagai cadangan. Mapel tanpa keduanya dilewati.
 */
export function weakTopicPerSubject({ subjects = [], competency = [] } = {}) {
  const rows = Array.isArray(competency) ? competency : [];
  const result = [];
  for (const entry of subjectEntries(subjects, rows)) {
    const keys = new Set([normalizeKey(entry.code), normalizeKey(entry.name)]);
    const scoped = rows.filter((row) => keys.has(normalizeKey(row.subject)));
    const weakest = weakTopics({ subjects, competency: scoped })[0]
      || pendingTopics({ subjects, competency: scoped })[0]
      || null;
    if (weakest) result.push(weakest);
  }
  return result.sort((a, b) => String(a.subjectName).localeCompare(String(b.subjectName), "id"));
}

function attemptTime(attempt) {
  return new Date(attempt?.submitted_at || attempt?.started_at || attempt?.created_at || 0).getTime();
}

function sameDay(a, b) {
  return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
}

/** Strip "api semangat": `count` hari terakhir, terlama di kiri, hari ini di kanan. */
export function buildActivityDays(attempts, now = new Date(), count = 10) {
  const today = new Date(now);
  today.setHours(0, 0, 0, 0);
  const dates = (Array.isArray(attempts) ? attempts : [])
    .map((attempt) => new Date(attempt?.started_at || attempt?.created_at || attempt?.submitted_at || NaN))
    .filter((date) => Number.isFinite(date.getTime()));
  return Array.from({ length: count }, (_, index) => {
    const date = new Date(today);
    date.setDate(today.getDate() - (count - 1 - index));
    return {
      key: date.toISOString(),
      date,
      day: date.getDate(),
      weekday: date.toLocaleDateString("id-ID", { weekday: "short" }),
      today: index === count - 1,
      active: dates.some((value) => sameDay(value, date)),
    };
  });
}

/** Hari beruntun berakhir hari ini; bila hari ini belum aktif, dihitung sampai kemarin. */
export function activityStreak(days) {
  let index = days.length - 1;
  if (index >= 0 && !days[index].active) index -= 1;
  let streak = 0;
  while (index >= 0 && days[index].active) {
    streak += 1;
    index -= 1;
  }
  return streak;
}

const SESSION_TYPES = new Set(["TRYOUT", "EXERCISE", "PRACTICE", "ASSIGNMENT", "ASSESSMENT", "GAMIFICATION"]);

/** Layar game mobile per aplikasi gamifikasi (untuk melanjutkan sesi aktif). */
const GAME_HREFS = {
  BOSSFIGHT: "/m/boss",
  VIRTUALPET: "/m/sahabat",
  MAPADVENTURE: "/m/peta",
};

/** Sesi aktif yang masih berjalan: ujian/latihan dan sesi game (GAMIFICATION). */
export function pickActiveAttempt(attempts) {
  const list = (Array.isArray(attempts) ? attempts : []).filter((attempt) => {
    const type = String(attempt?.attempt_type || "").toUpperCase();
    return attempt?.attempt_id && (!type || SESSION_TYPES.has(type));
  });
  return list.sort((a, b) => attemptTime(b) - attemptTime(a))[0] || null;
}

export function attemptHref(attempt) {
  const type = String(attempt?.attempt_type || "").toUpperCase();
  if (type === "GAMIFICATION") {
    const app = String(attempt?.gamification_app ?? attempt?.app ?? "").trim().toUpperCase();
    return GAME_HREFS[app] || "/m/aktivitas";
  }
  return `/m/ujian?attemptId=${encodeURIComponent(attempt.attempt_id)}`;
}

function typeBucket(attempt) {
  const type = normalizeKey(attempt?.attempt_type);
  if (["tryout", "assessment"].includes(type)) return "tryout";
  if (["exercise", "practice", "assignment"].includes(type)) return "exam";
  return null;
}

function point(attempt) {
  const time = attemptTime(attempt);
  const date = new Date(time);
  return {
    attemptId: attempt.attempt_id,
    score: Number(attempt.score || 0),
    time,
    label: Number.isFinite(date.getTime())
      ? date.toLocaleDateString("id-ID", { day: "2-digit", month: "short" })
      : "Sesi",
  };
}

/**
 * get_student_results_v2 memisahkan attempts menjadi tryouts/exercises/gamifications.
 * Kembalikan bentuk attempts datar agar buildSubjectReview tidak perlu dua varian.
 */
export function mergeResultAttempts(payload) {
  if (!payload || typeof payload !== "object") return [];
  if (Array.isArray(payload.attempts)) return payload.attempts;
  return [
    ...(Array.isArray(payload.tryouts) ? payload.tryouts : []),
    ...(Array.isArray(payload.exercises) ? payload.exercises : []),
    ...(Array.isArray(payload.gamifications) ? payload.gamifications : []),
  ];
}

/** Data halaman Review per mapel: dua deret skor + kompetensi per tema → topik. */
export function buildSubjectReview({ subjects = [], attempts = [], competency = [] } = {}, subjectCode) {
  const entry = subjectEntries(subjects, competency).find(
    (item) => normalizeKey(item.code) === normalizeKey(subjectCode) || normalizeKey(item.name) === normalizeKey(subjectCode),
  );
  if (!entry) return null;
  const own = rowsFor(entry, Array.isArray(competency) ? competency : []);
  const keys = new Set([normalizeKey(entry.code), normalizeKey(entry.name)]);
  const ordered = (Array.isArray(attempts) ? attempts : [])
    .filter((attempt) => keys.has(normalizeKey(attempt.subject_name)) && typeBucket(attempt))
    .sort((a, b) => attemptTime(a) - attemptTime(b));
  const series = (bucket) => ordered.filter((attempt) => typeBucket(attempt) === bucket).slice(-5).map(point);

  const themes = new Map();
  for (const row of own) {
    const title = String(row.theme || "").trim() || "Tema belum tersedia";
    const key = normalizeKey(title);
    if (!themes.has(key)) themes.set(key, { title, topics: [] });
    themes.get(key).topics.push({
      subject: entry.code,
      theme: title,
      topic: row.topic,
      level: String(row.competency_level || "NA").toUpperCase(),
      answered: Number(row.no_of_questions || 0),
      correct: Number(row.correct_answers ?? 0),
    });
  }
  const grouped = [...themes.values()]
    .map((theme) => ({ ...theme, topics: theme.topics.sort((a, b) => String(a.topic).localeCompare(String(b.topic), "id")) }))
    .sort((a, b) => a.title.localeCompare(b.title, "id"));
  const raw = calculateSummaryScore({ competency: own });
  const score = raw === null ? null : Math.round(raw);
  return {
    code: entry.code,
    name: entry.name,
    score,
    level: levelFromScore(score),
    tryout: series("tryout"),
    exam: series("exam"),
    themes: grouped,
  };
}

/** Kelompokkan riwayat per tanggal (terbaru dulu) untuk tab Riwayat. */
export function groupHistoryByDay(rows, now = new Date()) {
  const today = new Date(now);
  today.setHours(0, 0, 0, 0);
  const yesterday = new Date(today);
  yesterday.setDate(today.getDate() - 1);
  const groups = [];
  const sorted = (Array.isArray(rows) ? rows : []).slice().sort((a, b) => attemptTime(b) - attemptTime(a));
  for (const row of sorted) {
    const date = new Date(attemptTime(row));
    if (!Number.isFinite(date.getTime())) continue;
    const day = new Date(date);
    day.setHours(0, 0, 0, 0);
    const key = day.toISOString();
    let title = day.toLocaleDateString("id-ID", { day: "numeric", month: "long", year: "numeric" });
    if (day.getTime() === today.getTime()) title = "Hari ini";
    else if (day.getTime() === yesterday.getTime()) title = "Kemarin";
    let group = groups[groups.length - 1];
    if (!group || group.key !== key) {
      group = { key, title, rows: [] };
      groups.push(group);
    }
    group.rows.push(row);
  }
  return groups;
}
