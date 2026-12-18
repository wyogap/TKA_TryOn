import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';

const source = await readFile(new URL('../src/app/student/page.js', import.meta.url), 'utf8');
// Jalankan loader asli dengan auth/RPC palsu; tidak mengakses database.
const loader = source.slice(source.indexOf('    async function loadDashboard() {'), source.indexOf('    void loadDashboard();'));

async function load({ subscribed = false, authenticated = true, independent = false, managed = false } = {}) {
  const calls = [];
  const state = {};
  const profile = { account_type: 'STUDENT', is_managed: managed, is_subscribed: subscribed, full_name: 'Siswa Uji' };
  const rows = [{ attempt_id: 'attempt-1', started_at: '2026-12-01', score: 80 }];
  // Kontrak get_student_activity (migration-get-student-activity.sql): baris { active, date }.
  const activityRows = [{ active: true, date: '2026-12-10' }, { active: false, date: '2026-12-11' }];
  const context = {
    mounted: true,
    requireIndependentStudent: independent,
    router: { replace: (path) => { state.redirect = path; } },
    supabase: {
      auth: { getUser: async () => ({ data: { user: authenticated ? { id: 'student-1' } : null } }) },
      from: () => ({ select: () => ({ eq: () => ({ maybeSingle: async () => ({ data: profile }) }) }) }),
      rpc: async (name, params) => {
        calls.push([name, params?.p_limit]);
        return { data: name === 'get_student_activity' ? activityRows : rows };
      },
    },
  };
  for (const name of ['Profile', 'Unsubscribed', 'ActiveAttempts', 'History', 'ActivityAttempts', 'AssessmentSubjects', 'Error', 'Loading', 'Redirecting']) {
    context[`set${name}`] = (value) => { state[name] = value; };
  }
  await vm.runInNewContext(`${loader}\nloadDashboard()`, context);
  return { calls, state, profile, rows };
}

for (const subscribed of [false, true]) {
  test(`dashboard memuat data untuk is_subscribed=${subscribed}`, async () => {
    const { calls, state, profile, rows } = await load({ subscribed });
    assert.deepEqual(calls, [['get_student_active_attempts', undefined], ['get_student_history', 5], ['get_student_activity', undefined], ['get_student_assessment_subjects', undefined]]);
    assert.equal(state.AssessmentSubjects, rows);
    assert.equal(state.Unsubscribed, !subscribed);
    assert.equal(state.Profile, profile);
    for (const key of ['ActiveAttempts', 'History']) assert.equal(state[key], rows);
    // ActivityAttempts dipetakan dari baris { active, date } menjadi entri riwayat per hari.
    // Perbandingan via JSON: objek dibuat di dalam context vm (realm berbeda).
    assert.equal(JSON.stringify(state.ActivityAttempts), JSON.stringify([{ submitted_at: '2026-12-10T12:00:00+07:00', status: 'SUBMITTED' }]));
    assert.equal(state.Loading, false);
    assert.equal(state.Error, undefined);
    assert.equal(state.redirect, undefined);
  });
}

test('auth dan independent student guards tetap menghentikan fetch sebelum akses ditolak', async () => {
  for (const [options, redirect] of [[{ authenticated: false }, '/'], [{ independent: true, managed: true }, '/home']]) {
    const { calls, state } = await load(options);
    assert.deepEqual(calls, []);
    assert.equal(state.redirect, redirect);
    assert.equal(state.Redirecting, true);
    assert.equal(state.Profile, undefined);
  }
});

test('struktur render mempertahankan penawaran saja sebagai kondisional, bukan badge/layanan/riwayat', () => {
  assert.match(source, /\{unsubscribed && \([\s\S]*?<SubscriptionPlans \/>\s*<\/section>\s*\)\}\s*<ActivityBadge attempts=\{activityAttempts\} \/>/);
  assert.doesNotMatch(source, /\{unsubscribed \? \(/);
  const content = source.slice(source.indexOf('<ActivityBadge attempts={activityAttempts} />'));
  assert.match(content, /<section id="layanan"/);
  assert.match(content, /services\.map\(\(service\)/);
  assert.match(content, /<section id="riwayat"/);
  assert.match(content, /visibleHistory\.map/);
  assert.doesNotMatch(content, /unsubscribed|is_subscribed|SubscriptionPlans/);
});
