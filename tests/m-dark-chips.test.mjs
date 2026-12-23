import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const css = readFileSync(new URL("../src/app/globals.css", import.meta.url), "utf8");
const layout = readFileSync(new URL("../src/app/m/layout.js", import.meta.url), "utf8");
const review = readFileSync(new URL("../src/app/m/(app)/pembahasan/page.js", import.meta.url), "utf8");
const exam = readFileSync(new URL("../src/app/m/(exam)/ujian/page.js", import.meta.url), "utf8");
const petCard = readFileSync(new URL("../src/components/m/pet-status-card.js", import.meta.url), "utf8");
const gameShell = readFileSync(new URL("../src/components/m/game-shell.js", import.meta.url), "utf8");
const petPage = readFileSync(new URL("../src/app/m/(game)/sahabat/page.js", import.meta.url), "utf8");
const reviewPage = readFileSync(new URL("../src/app/m/(app)/review/page.js", import.meta.url), "utf8");
const examQuestion = readFileSync(new URL("../src/components/m/exam-question.js", import.meta.url), "utf8");

test("kerangka /m menandai akarnya dengan kelas m-app", () => {
  assert.match(layout, /className="m-app /);
});

test("mode gelap mobile: teks kuning/merah/hijau dipaksa ke warna tua", () => {
  // Kuning tua (amber-800) untuk chip "Cukup"/XP/peringatan.
  assert.match(css, /html\.dark \.m-app [^{]*\.text-amber-700[^{]*\{[^}]*color: #92400e/);
  // Merah tua (rose/red-800) untuk chip "Kurang"/error/salah.
  assert.match(css, /html\.dark \.m-app [^{]*\.text-rose-700[^{]*\{[^}]*color: #991b1b/);
  // Hijau tua (emerald/green-700) untuk chip "Kuat"/benar.
  assert.match(css, /html\.dark \.m-app [^{]*\.text-emerald-700[^{]*\{[^}]*color: #065f46/);
});

test("mode gelap mobile: latar chip berwarna tetap terang agar teks tua terbaca", () => {
  assert.match(css, /html\.dark \.m-app [^{]*\.bg-amber-100 \{ background-color: #fef3c7/);
  assert.match(css, /html\.dark \.m-app [^{]*\.bg-rose-100 \{ background-color: #ffe4e6/);
  assert.match(css, /html\.dark \.m-app [^{]*\.bg-emerald-100 \{ background-color: #d1fae5/);
});

test("mode gelap mobile: kotak indigo (pilihan dipilih dan pembahasan) pakai teks gelap", () => {
  assert.match(css, /html\.dark \.m-app [^{]*\.bg-indigo-50 \{ background-color: #eef2ff; color: #1e1b4b/);
});

test("mode gelap mobile: label Kunci hijau di kotak salah tetap hijau tua terbaca", () => {
  assert.match(css, /:is\(\.bg-rose-50, \.bg-rose-100\) :is\(\.text-emerald-600, \.text-emerald-700\) \{ color: #065f46/);
});

for (const [label, source] of [
  ["pembahasan", () => review.match(/className="[^"]*">‹ Sebelum</)],
  ["ujian", () => exam.match(/className="[^"]*disabled:opacity-40[^"]*"\s*>\s*‹ Sebelum/)],
]) {
  test(`mode gelap mobile: tombol Sebelum ${label} memakai skema sama dengan Lanjut`, () => {
    const before = source();
    assert.ok(before, `tombol Sebelum ${label} tidak ditemukan`);
    assert.match(before[0], /dark:bg-indigo-600/);
    assert.match(before[0], /dark:text-white/);
  });
}

test("aturan mobile tidak menimpa scope gamifikasi (palette gelap kurasi sendiri)", () => {
  const mobileRules = css.split("\n").filter((line) => line.includes("html.dark .m-app"));
  assert.ok(mobileRules.length > 0);
  for (const line of mobileRules) {
    assert.match(line, /:not\(:is\(\.fightboss-scope, \.virtualpet-scope, \.mapadventure-scope\)/);
  }
});

test("mode gelap mobile: kartu notifikasi Sahabat dibuat redup (tint gelap, teks terang)", () => {
  assert.match(petCard, /className=\{`m-pet-alert /);
  assert.match(css, /\.m-pet-alert\.bg-rose-50 \{ background-color: #2c1620/);
  assert.match(css, /\.m-pet-alert\.bg-amber-50 \{ background-color: #2a2412/);
  assert.match(css, /\.m-pet-alert:is\(\.bg-amber-50, \.bg-rose-50\) \.text-slate-600 \{ color: #a9b7c9/);
});

test("mode gelap mobile: header kembali permainan/sahabat/boss/peta putih dengan label Permainan", () => {
  // Sahabat kini berada di group (game), jadi header "Permainan" tunggal berasal dari GameShell.
  assert.match(gameShell, /text-indigo-600 dark:text-white/);
  assert.match(gameShell, />\s*Permainan\s*<\/Link>/);
  assert.doesNotMatch(gameShell, />\s*Aktivitas\s*<\/Link>/);
  // Halaman Sahabat tidak lagi merender header kembali sendiri.
  assert.doesNotMatch(petPage, /<\/Link>/);
});

test("mode gelap mobile: header pembahasan putih, skor putih, 'kosong/dari Y soal' sewarna label tipe", () => {
  assert.match(review, /text-indigo-600 dark:text-white">\s*<ChevronLeft[\s\S]*?Pembahasan/);
  // Skor besar: indigo-600 tidak diatur palet gelap portal -> utilitas dark:text-white.
  assert.match(review, /className="text-4xl font-extrabold text-indigo-600 dark:text-white">\{summary\.score\.toFixed\(0\)\}/);
  // "X kosong" dan baris kedua (durasi dikerjakan / "dari Y soal") memakai .text-slate-500 polos,
  // sama seperti label "Latihan Soal".
  assert.match(review, /className="text-slate-500">\{summary\.counts\.unanswered\} kosong/);
  assert.match(review, /className="text-slate-500">\s*\{formatDurationHHMM\(state\.review\)/);
  assert.match(review, /`dari \$\{summary\.total\} soal`/);
  assert.doesNotMatch(review, /m-count-white/);
  assert.doesNotMatch(css, /m-count-white/);
  assert.match(examQuestion, /text-indigo-700 dark:text-slate-300">Bacaan \/ stimulus/);
});

test("mode gelap mobile: tautan Keluar di header ujian putih", () => {
  assert.match(exam, /text-\[11px\] font-bold text-indigo-600 dark:text-white">← Keluar \(jawaban tersimpan otomatis\)/);
});

test("mode gelap mobile: header mapel review putih dan judul grafik review light gray", () => {
  assert.match(reviewPage, /text-indigo-600 dark:text-white">\s*<ChevronLeft size=\{18\} aria-hidden="true" \/>\s*\{review\?\.name \|\| "Review"\}/);
  // Judul LineChart memakai inline style (aksen warna) -> kelas m-chart-title + !important yang mengalahkannya.
  assert.match(reviewPage, /className="m-chart-title text-xs font-extrabold" style=\{\{ color \}\}/);
  assert.match(css, /\.m-chart-title \{ color: #cbd5e1 !important; \}/);
});
