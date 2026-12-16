import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const terms = read('src/components/legal/terms-of-service.js');
const termsRoute = read('src/app/terms/page.js');
const idRoute = read('src/app/persyaratan-layanan/page.js');
const footer = read('src/components/site-footer.js');

test('persyaratan layanan tersedia pada rute /terms dan /persyaratan-layanan', () => {
  for (const route of [termsRoute, idRoute]) {
    assert.match(route, /import TermsOfService from "@\/components\/legal\/terms-of-service"/);
    assert.match(route, /<TermsOfService \/>/);
    assert.match(route, /export const metadata = \{[\s\S]*title: "Persyaratan Layanan"/);
  }
});

test('isi persyaratan mencakup klausul inti layanan belajar', () => {
  assert.match(terms, /Penerimaan ketentuan/);
  assert.match(terms, /Akun dan tanggung jawab Anda/);
  assert.match(terms, /Layanan yang disediakan/);
  assert.match(terms, /Langganan, kuota, dan pembayaran/);
  assert.match(terms, /Aturan penggunaan/);
  assert.match(terms, /Integritas ujian/);
  assert.match(terms, /Konten, hak kekayaan intelektual, dan data Anda/);
  assert.match(terms, /Penangguhan dan penghentian/);
  assert.match(terms, /Jaminan dan keterbatasan tanggung jawab/);
  assert.match(terms, /Perubahan ketentuan ini/);
  assert.match(terms, /Hukum yang berlaku/);
  // Konsisten dengan realitas produk: tidak ada pembayaran dalam aplikasi, aktivasi via WhatsApp.
  assert.match(terms, /tidak ada pembayaran atau pembelian dalam aplikasi/);
  assert.match(terms, /WhatsApp/);
  // Dokumen hukum memakai ragam formal "Anda" (dikecualikan dari konvensi sapaan "kamu").
  assert.match(terms, /\bAnda\b/);
  assert.doesNotMatch(terms, /\bkamu\b|-mu\b/);
  // Tidak boleh menyisakan placeholder atau karakter non-Inggres/Indonesia.
  assert.doesNotMatch(terms, /TODO|FIXME|CONTOH@|GANTI/);
  assert.doesNotMatch(terms, /[\u3000-\u9fff]/);
});

test('persyaratan tidak menampilkan tanggal berlaku dan tidak menyebut merek vendor', () => {
  assert.doesNotMatch(terms, /EFFECTIVE_DATE/);
  assert.doesNotMatch(terms, /Berlaku sejak/);
  assert.doesNotMatch(terms, /Tanggal berlaku/);
  assert.doesNotMatch(
    `${termsRoute}\n${idRoute}\n${terms}`,
    /\b\d{1,2}\s+(Januari|Februari|Maret|April|Mei|Juni|Juli|Agustus|September|Oktober|November|Desember)\s+\d{4}\b/,
  );
  assert.doesNotMatch(`${termsRoute}\n${idRoute}\n${terms}`, /\b(supabase|vercel|speed\s*insights)\b/i);
});

test('persyaratan menauti kebijakan privasi dan kontak', () => {
  assert.match(terms, /mailto:\$\{TERMS_CONTACT_EMAIL\}/);
  assert.match(terms, /href="\/privacy"/);
  assert.match(terms, /Kebijakan Privasi/);
  assert.match(terms, /aria-label="Daftar isi persyaratan layanan"/);
});

test('footer menauti persyaratan layanan', () => {
  assert.match(footer, /<Link href="\/terms"/);
  assert.match(footer, /Persyaratan Layanan/);
});

test('kartu Kontak halaman legal terbaca di mode gelap (override tint indigo portal)', () => {
  const css = read('src/app/globals.css');
  // Kartu kontak legal memakai .bg-indigo-50 + .text-slate-700; tanpa override ini,
  // portal gelap membuat teks abu terang di atas latar indigo terang (tidak terbaca).
  for (const utility of ['bg-indigo-50', 'border-indigo-200', 'text-indigo-700', 'text-indigo-900']) {
    assert.ok(
      css.includes(`):not(.m-app, .m-app *).${utility} {`),
      `Override mode gelap portal hilang untuk .${utility}`,
    );
  }
  // .m-app sengaja dikecualikan: chip/opsi /m mempertahankan tint terang (blok aturan m-app).
  assert.match(css, /\.m-app :not\(:is\(\.fightboss-scope, \.virtualpet-scope, \.mapadventure-scope\) \*\)\.bg-indigo-50 \{ background-color: #eef2ff/);
});