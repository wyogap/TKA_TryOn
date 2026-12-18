import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { HISTORY_ALL_LIMIT, HISTORY_PAGE_SIZE, filterCompletedHistoryRows, getHistoryPage, getHistoryTypeLabel } from '../src/lib/student/history.mjs';
const read = (path) => readFile(new URL(`../${path}`, import.meta.url), 'utf8');

test('label gamifikasi berdasarkan aplikasi, termasuk casing database VirtualPet', () => {
  for (const [app, label] of [['VIRTUALPET', 'Sahabat Virtual'], ['VirtualPet', 'Sahabat Virtual'], ['BOSSFIGHT', 'Boss Fight'], ['MAPADVENTURE', 'Petualangan Peta'], ['unknown', 'Gamifikasi'], [null, 'Gamifikasi']]) {
    assert.equal(getHistoryTypeLabel({ attempt_type: 'GAMIFICATION', app }), label);
  }
  assert.equal(getHistoryTypeLabel({ attempt_type: 'GAMIFICATION', gamification_app: 'VirtualPet' }), 'Sahabat Virtual');
  for (const [attempt_type, label] of [['TRYOUT', 'Simulasi TKA'], ['ASSIGNMENT', 'Tugas Sekolah'], ['EXERCISE', 'Latihan Soal']]) assert.equal(getHistoryTypeLabel({ attempt_type, app: 'BOSSFIGHT' }), label);
});

test('paging 10 baris: kosong, batas tepat, halaman akhir, dan clamp perubahan data', () => {
  assert.equal(HISTORY_PAGE_SIZE, 10);
  for (const total of [0, 1, 9, 10, 11, 20, 21, 499, 500]) {
    const rows = Array.from({ length: total }, (_, i) => i);
    const last = getHistoryPage(rows, 999);
    assert.equal(last.page, Math.max(1, Math.ceil(total / 10)));
    assert.equal(last.total, total);
    assert.ok(last.rows.length <= 10);
    assert.deepEqual(last.rows, rows.slice(last.offset, last.offset + 10));
    assert.equal(getHistoryPage(rows, -5).page, 1);
    assert.equal(getHistoryPage(rows, NaN).page, 1);
    assert.deepEqual(Array.from({ length: last.totalPages }, (_, i) => getHistoryPage(rows, i + 1).rows).flat(), rows);
  }
  assert.equal(getHistoryPage([1], 50).page, 1);
});

test('mode semua mengirim limit server 500, ringkas/badge tetap, reset dan aksesibilitas paging', async () => {
  assert.equal(HISTORY_ALL_LIMIT, 500);
  const source = await read('src/app/student/page.js');
  assert.match(source, /p_limit: nextShowAll \? HISTORY_ALL_LIMIT : 5/);
  assert.match(source, /setHistoryPage\(1\)/);
  assert.match(source, /showAllHistory \? historyPaging.rows : history/);
  assert.match(source, /showAllHistory && \(\s*<nav aria-label="Paginasi riwayat"/);
  assert.match(source, /aria-live="polite"/);
  assert.match(source, /disabled=\{historyLoading \|\| historyPaging.page <= 1\}/);
  assert.match(source, /disabled=\{historyLoading \|\| historyPaging.page >= historyPaging.totalPages\}/);
  assert.match(source, /get_student_history", \{ p_limit: 0 \}/); // badge aktivitas tidak berubah
  assert.match(source, /get_student_history", \{ p_limit: 5 \}/);
});

test('migrasi app mempertahankan query terbatas di server, ownership, signature dan ACL', async () => {
  const sql = await read('docs/database/migration-student-history-app.sql');
  for (const fragment of ['BEGIN;', 'CREATE OR REPLACE FUNCTION public.get_student_history("p_limit" integer DEFAULT 10, "p_type" text DEFAULT NULL)', 'a.gamification_app AS app', 'WHERE a.user_id = v_user_id', 'LIMIT NULLIF("p_limit", 0)', 'ORDER BY a.started_at DESC, a.id DESC', 'SECURITY DEFINER', 'SET search_path = pg_catalog', "NOTIFY pgrst, 'reload schema';", 'COMMIT;']) assert.ok(sql.includes(fragment), fragment);
  assert.doesNotMatch(sql, /DROP FUNCTION|GRANT |REVOKE |ALTER TABLE/);
});

test('riwayat hanya menampilkan exam_attempt berstatus SUBMITTED atau EXPIRED di UI dan migrasi SQL', async () => {
  const rows = [
    { attempt_id: '1', attempt_status: 'SUBMITTED' },
    { attempt_id: '2', attempt_status: 'IN_PROGRESS' },
    { attempt_id: '3', attempt_status: 'EXPIRED' },
    { attempt_id: '4', attempt_status: 'NOT_STARTED' },
    { attempt_id: '5', status: 'submitted' },
    { attempt_id: '6' },
  ];
  assert.deepEqual(
    filterCompletedHistoryRows(rows).map((row) => row.attempt_id),
    ['1', '3', '5', '6'],
  );

  const sql = await read('docs/database/migration-student-history-status-filter.sql');
  for (const fragment of [
    'BEGIN;',
    'CREATE OR REPLACE FUNCTION public.get_student_history("p_limit" integer DEFAULT 10, "p_type" text DEFAULT NULL)',
    'a.attempt_status',
    "AND a.attempt_status IN ('SUBMITTED', 'EXPIRED')",
    'SECURITY DEFINER',
    'SET search_path = pg_catalog',
    "NOTIFY pgrst, 'reload schema';",
    'COMMIT;',
  ]) assert.ok(sql.includes(fragment), fragment);
  assert.doesNotMatch(sql, /DROP FUNCTION|GRANT |REVOKE |ALTER TABLE/);
});
