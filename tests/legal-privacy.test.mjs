import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const policy = read('src/components/legal/privacy-policy.js');
const privacyRoute = read('src/app/privacy/page.js');
const idRoute = read('src/app/kebijakan-privasi/page.js');
const footer = read('src/components/site-footer.js');

test('kebijakan privasi tersedia pada rute /privacy dan /kebijakan-privasi', () => {
  for (const route of [privacyRoute, idRoute]) {
    assert.match(route, /import PrivacyPolicy from "@\/components\/legal\/privacy-policy"/);
    assert.match(route, /<PrivacyPolicy \/>/);
    assert.match(route, /export const metadata = \{[\s\S]*title: "Kebijakan Privasi"/);
  }
});

test('isi kebijakan mencakup poin yang dibutuhkan Google Play Data Safety', () => {
  // Data yang dikumpulkan dan tujuan pemrosesan.
  assert.match(policy, /Data akun yang kami kumpulkan/);
  assert.match(policy, /Data aktivitas belajar/);
  assert.match(policy, /Catatan integritas ujian/);
  assert.match(policy, /Data teknis dan pengukuran performa/);
  // Tidak ada iklan / tidak ada penjualan data.
  assert.match(policy, /Kami tidak menampilkan iklan, tidak menjual data pribadi/);
  assert.match(policy, /Tidak ada cookie pelacakan pihak ketiga dan tidak ada pixel iklan/);
  // Dasar hukum, hak pengguna, dan kontak.
  assert.match(policy, /Undang-Undang No\. 27 Tahun 2022/);
  assert.match(policy, /Hak Anda atas data pribadi/);
  assert.match(policy, /mailto:\$\{PRIVACY_CONTACT_EMAIL\}/);
  // Dokumen hukum memakai ragam formal "Anda" (dikecualikan dari konvensi sapaan "kamu").
  assert.match(policy, /\bAnda\b/);
  assert.doesNotMatch(policy, /\bkamu\b|-mu\b/);
  assert.match(read('tests/ui-copy.test.mjs'), /legalRegister = path\.startsWith\("src\/components\/legal\/"\)/);
  // Keamanan, jangka simpan, perubahan, dan daftar isi.
  assert.match(policy, /Seluruh lalu lintas memakai HTTPS/);
  assert.match(policy, /Jangka waktu penyimpanan/);
  assert.match(policy, /Perubahan kebijakan ini/);
  assert.match(policy, /aria-label="Daftar isi kebijakan privasi"/);
  // Tidak boleh menyisakan placeholder.
  assert.doesNotMatch(policy, /TODO|FIXME|CONTOH@|GANTI/);
});

test('kebijakan privasi tidak menampilkan tanggal berlaku dan tidak menyebut merek vendor', () => {
  // Tanggal berlaku sengaja tidak ditampilkan; versi terbaru halaman ini yang berlaku.
  assert.doesNotMatch(policy, /EFFECTIVE_DATE/);
  assert.doesNotMatch(policy, /Berlaku sejak/);
  assert.doesNotMatch(policy, /Tanggal berlaku/);
  assert.doesNotMatch(
    `${privacyRoute}\n${idRoute}\n${policy}`,
    /\b\d{1,2}\s+(Januari|Februari|Maret|April|Mei|Juni|Juli|Agustus|September|Oktober|November|Desember)\s+\d{4}\b/,
  );
  // Penyebutan penyedia layanan memakai peran generik, bukan merek dagang.
  assert.doesNotMatch(
    `${privacyRoute}\n${idRoute}\n${policy}`,
    /\b(supabase|vercel|speed\s*insights)\b/i,
  );
  assert.match(policy, /penyedia layanan autentikasi kami/);
  assert.match(policy, /basis data terkelola/);
  assert.match(policy, /platform hosting publik/);
  assert.match(policy, /alat pengukuran performa/);
});

test('halaman tidak mengklaim fitur yang tidak ada dan tidak memakai kamera/mikrofon', () => {
  assert.match(policy, /Kami tidak mengaktifkan kamera, mikrofon, lokasi, atau kontak/);
  assert.doesNotMatch(policy, /menjual data kepada/);
});

test('footer menauti kebijakan privasi', () => {
  assert.match(footer, /import Link from "next\/link"/);
  assert.match(footer, /<Link href="\/privacy"/);
  assert.match(footer, /Kebijakan Privasi/);
});
