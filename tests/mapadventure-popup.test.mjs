import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createMapadventureClient } from '../src/lib/student/mapadventure-client.js';

const ui = readFileSync(new URL('../src/components/student/mapadventure/MapAdventure.jsx', import.meta.url), 'utf8');
const quiz = ui.slice(ui.indexOf('function Quiz('), ui.indexOf('function AdventureResult('));

test('completed trail confirms replay for empty or finished attempt_id while unfinished sessions resume directly', () => {
  const trail = ui.slice(ui.indexOf('function TopicTrail('), ui.indexOf('export default function MapAdventure('));
  assert.match(trail, /Kamu sudah melewati ini\. Mau explore lagi\?/);
  assert.match(trail, /const attemptId = node\[`\$\{stage\}_attempt_id`\]/);
  assert.match(trail, /Boolean\(attemptId\)/);
  assert.match(trail, /COMPLETED[\s\S]{0,40}!unfinished/);
  assert.match(trail, /game.run\("bootstrap", \{ attempt_id: attemptId \}\)/);
  assert.doesNotMatch(trail, /replay: (true|false)/);
  assert.match(trail, /session.nodeId === node.id && session.stage === stage/);
});

test('modal header and bag balance stay outside the scrolling body', () => {
  const modal = ui.slice(ui.indexOf('function Modal('), ui.indexOf('function Feedback('));
  assert.match(modal, /flex-col overflow-hidden/);
  assert.match(modal, /header className="flex shrink-0/);
  assert.ok(modal.indexOf('{headerBadge}') < modal.indexOf('overflow-y-auto'));
  assert.match(ui, /title="Tas Alat"[\s\S]{0,48}headerBadge=/);
});

const modal = readFileSync(new URL('../src/components/student/gamification-quiz-modal.jsx', import.meta.url), 'utf8');

test('quiz has two-line attempt header via the shared modal across all stages', () => {
  assert.match(ui, /import GamificationQuizModal from "@\/components\/student\/gamification-quiz-modal"/);
  assert.match(quiz, /questionIndex=\{view\.index\}/);
  assert.match(quiz, /totalQuestions=\{view\.total\}/);
  assert.match(modal, /Soal \{questionIndex \+ 1\}\/\{totalQuestions\}/);
  assert.match(modal, /role="timer"/);
  assert.match(quiz, /useQuizPersistence\(\{[\s\S]{0,240}run: game\.run,[\s\S]{0,240}onToolUse: game\.setLocalTools,\s*\}\)/);
  // Review hasil memakai modal review bersama, bukan Modal dengan hideHeader.
  assert.match(ui, /if \(reviewing\) \{[\s\S]{0,120}<GamificationReviewModal/);
  assert.match(ui, /flex flex-col gap-3 sm:flex-row sm:justify-end/);
  assert.match(quiz, /subtitle=\{STAGES\.find/);
});

test('tool badges expose icon and stock only with keyboard accessible tooltip', () => {
  assert.match(modal, /tabIndex=\{0\}[\s\S]{0,80}aria-label=\{tool\.description\}/);
  assert.match(modal, /aria-describedby=\{`quiz-tool-\$\{tool\.id\}`\}/);
  assert.match(modal, /role="tooltip"/);
  assert.match(modal, /group-hover:block group-focus-within:block/);
  // Badge menampilkan stok EFEKTIF local session (server belum dikurangi sebelum submit).
  assert.match(quiz, /const stock = persistence\.inventory\[tool\.id\] \|\| 0;/);
  assert.match(modal, /aria-hidden="true">\s*\{tool\.symbol\} \{tool\.stock\}/);
});

test('inline feedback precedes the two-button control row without per-answer submit', () => {
  const alert = modal.indexOf('role="alert"');
  const nav = modal.indexOf('aria-label="Sebelum"');
  assert.ok(alert > 0 && nav > 0, 'feedback block and nav both found');
  assert.ok(alert < nav, 'feedback rendered before the control row');
  assert.ok(alert > modal.indexOf('<BossFightChoices'));
  assert.match(quiz, /statusMessage=\{[\s\S]{0,140}Jawaban tersimpan sudah dikunci/);
  const row = modal.slice(modal.indexOf('<div className="grid grid-cols-2 gap-2">'));
  assert.doesNotMatch(row, /onClick=\{answer\}|Kirim Jawaban/);
  const previous = row.indexOf('aria-label="Sebelum"');
  const next = row.indexOf('aria-label="Lanjut"');
  assert.ok(previous >= 0 && next > previous);
  assert.match(row, /disabled=\{!canPrev \|\| busy\}/);
  assert.match(ui, /const message = game\.quizOpen \? "" : game\.error \|\| game\.notice/);
});

test('quiz modal body uses mobile-safe padding and sits flush at mobile bottom', () => {
  assert.match(modal, /min-h-0 flex-1 overflow-y-auto overscroll-contain px-5 py-4 sm:px-7 sm:py-5/);
  assert.match(modal, /fixed inset-0 z-\[60\] flex items-end justify-center[\s\S]*?sm:items-center sm:p-5/);
  assert.match(modal, /rounded-t-3xl rounded-b-none/);
  const legacyModal = ui.slice(ui.indexOf('function Modal('), ui.indexOf('function Feedback('));
  assert.match(legacyModal, /bodyClass = ""/);
  assert.match(legacyModal, /\$\{bodyClass\}/);
  assert.match(legacyModal, /fixed inset-0 z-50 m-0! flex items-end justify-center/);
  const spaceYBlock = ui.slice(ui.indexOf('<div className="space-y-5">'), ui.indexOf('{state?.session &&'));
  assert.doesNotMatch(spaceYBlock, /<Quiz\b/, 'Quiz modal must not be a child of .space-y-5 (which adds margin-block-end in Tailwind v4)');
});

test('last question replaces Lanjut with the finish control', () => {
  assert.match(quiz, /hasNext=\{hasNext\}/);
  assert.match(quiz, /finishLabel="Selesaikan sesi"/);
  assert.match(quiz, /busy=\{game\.busy \|\| !q\}/);
  assert.match(modal, /\{hasNext \? \([\s\S]*?aria-label=\{finishLabel\}[\s\S]*?disabled=\{busy\}/);
  assert.doesNotMatch(quiz + modal, /Selesaikan sesi dan lihat hasil/);
});

test('retired secondchance/skipreplace stay hidden and clue hides without question clue', () => {
  assert.match(quiz, /TOOLS\.filter\(\s*\(tool\) => !\(tool\.id === "clue" && q\?\.has_clue === false\),?\s*\)/);
  assert.doesNotMatch(quiz, /secondchance|skipreplace|lockedWrong|retryFeedback/);
  assert.match(quiz, /const mappedTools = visibleTools\.map\(\(tool\) => \{/);
  assert.match(quiz, /tools=\{mappedTools\}/);
  assert.match(modal, /\{tools\.length > 0 && \(/);
  assert.doesNotMatch(modal, /\{TOOLS\.map\(\(tool\) => \{/);
});

test('correct, incorrect and timeout server records survive navigation without regrading or mutation', async () => {
  for (const outcome of [{ correct: true }, { correct: false }, { correct: false, is_timeout: true }]) {
    const feedback = { question_id: 'q1', accepted: true, retry: false, ...outcome };
    const answer_payload = outcome.is_timeout ? {} : { option_codes: ['B'] };
    const saved = { attempt_id: 'attempt', question: { id: 'q1' }, feedback, answer_payload };
    const request = createMapadventureClient({
      getSession: async () => ({ data: { session: { access_token: 'token', user: { id: 'user' } } } }),
      fetcher: async () => ({ ok: true, json: async () => ({ userId: 'user' }) }),
      actions: Object.fromEntries(['answer', 'timeout', 'next', 'previous'].map(action => [action, async () => ({
        ok: true, userId: 'user', data: { session: action === 'next' ? { attempt_id: 'attempt', question: { id: 'q2' } } : structuredClone(saved) },
      })])),
    });
    const first = await request(outcome.is_timeout ? 'timeout' : 'answer', { attempt_id: 'attempt', question_id: 'q1', answer_payload });
    await request('next', { attempt_id: 'attempt', question_id: 'q1' });
    const back = await request('previous', { attempt_id: 'attempt', question_id: 'q2' });
    assert.deepEqual(first.session.feedback, feedback);
    assert.deepEqual(back.session.feedback, feedback);
    assert.deepEqual(back.session.answer_payload, answer_payload);
  }
});
