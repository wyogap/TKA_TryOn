import { loadTryoutAccess, TRYOUT_LIMIT_MESSAGE } from './tryout-access.mjs';
import { getSubjectSessionConflict } from './subject-session.js';

export function groupDeepeningTopics(rows, subjects) {
  return subjects.map(subject => {
    const seen = new Set();
    const items = rows.filter(row => {
      if (row.competency_level !== 'KURANG' || row.subject !== subject.subject_code || !row.theme?.trim() || !row.topic?.trim()) return false;
      const key = JSON.stringify([row.theme, row.topic]);
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    }).sort((a, b) => a.theme.localeCompare(b.theme, 'id') || a.topic.localeCompare(b.topic, 'id'));
    return { ...subject, items };
  }).filter(subject => subject.items.length);
}

// Sumber "Perlu Pendalaman Materi" = RPC get_student_competency(): satu panggilan untuk
// daftar kompetensi siswa (dibangkitkan lebih dulu bila masih kosong) mengikuti jenjang siswa.
export async function loadDeepeningTopics(client) {
  const { data: auth, error: authError } = await client.auth.getUser();
  if (authError || !auth?.user) throw new Error('Sesi akun tidak dapat diverifikasi.');
  const { data, error } = await client.rpc('get_student_competency');
  if (error) throw error;
  const rows = (Array.isArray(data) ? data : []).flatMap((entry) => {
    if (Array.isArray(entry?.details)) {
      return entry.details.map((d) => ({
        ...d,
        subject: entry.subject,
        subject_label: entry.subject_label,
        overall_score: entry.overall_score ?? null,
        competency_level: String(d.competency_level || '').toUpperCase(),
      }));
    }
    return [{
      ...entry,
      competency_level: String(entry?.competency_level || '').toUpperCase(),
    }];
  });
  // Daftar mapel diturunkan dari baris kompetensi (subject_label), tanpa RPC tambahan.
  const subjects = [];
  const seen = new Set();
  for (const row of rows) {
    const key = String(row.subject || '').trim().toLowerCase();
    if (!key || seen.has(key)) continue;
    seen.add(key);
    subjects.push({ subject_code: row.subject, name: row.subject_label || row.subject });
  }
  return groupDeepeningTopics(rows, subjects);
}

export async function startDeepeningExercise(client, item) {
  const access = await loadTryoutAccess(client);
  if (access.status !== 'allowed') throw new Error(access.status === 'blocked' ? TRYOUT_LIMIT_MESSAGE : 'Akses fitur belum dapat diverifikasi.');
  const { data, error } = await client.rpc('start_student_exercise', {
    p_subject_code: item.subject, p_question_count: 10, p_theme: item.theme, p_topic: item.topic,
  });
  if (error) throw error;
  const conflict = getSubjectSessionConflict(data);
  if (conflict) return { conflict };
  if (!data?.attempt_id || data.attempt_type !== 'EXERCISE') throw new Error('Sesi latihan tidak tersedia.');
  const href = `/student/challenge?attemptId=${encodeURIComponent(data.attempt_id)}`;
  // RPC prioritises an existing exercise over the requested topic. Do not mislabel it.
  if (data.resumed) return { conflict: { message: 'Masih ada latihan pada mata pelajaran ini. Selesaikan sesi tersebut sebelum memulai latihan topik terpilih.', href, label: 'Lanjutkan latihan yang ada' } };
  return { href };
}
