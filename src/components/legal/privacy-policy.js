// Halaman statis Kebijakan Privasi TKA TryOut (dipakai /privacy dan /kebijakan-privasi).
// Dokumen hukum: memakai ragam formal "Anda" (pengecualian sapaan pada tests/ui-copy.test.mjs
// untuk seluruh isi src/components/legal/).
// Konten ditulis sesuai perilaku aplikasi saat ini: tanpa iklan, tanpa penjualan data,
// tanpa pembayaran di dalam aplikasi, dan tanpa pemrosesan AI.
// Kebijakan penulisan: tanpa tanggal berlaku (versi terbaru selalu berlaku pada halaman ini)
// dan tanpa menyebut merek vendor infrastruktur; cukup peran generiknya saja.
// Ganti PRIVACY_CONTACT_EMAIL dengan alamat resmi yang aktif sebelum dipublikasikan ke Play Store.
const PRIVACY_CONTACT_EMAIL = "privacy@temansiswa.com";

const sections = [
  {
    id: "ringkasan",
    title: "Ringkasan singkat",
    paragraphs: [
      "TKA TryOut adalah platform simulasi, latihan, dan evaluasi Tes Kemampuan Akademik untuk jenjang SD/MI, SMP/MTs, dan SMA/MA/SMK, yang tersedia melalui situs web dan aplikasi Android.",
      "Kami hanya mengumpulkan data yang dibutuhkan agar layanan belajar berjalan: identitas akun, hasil belajar, dan catatan integritas ujian. Kami tidak menampilkan iklan, tidak menjual data pribadi, dan tidak membagikan data untuk keperluan pemasaran pihak ketiga.",
    ],
  },
  {
    id: "data-akun",
    title: "Data akun yang kami kumpulkan",
    list: [
      "Alamat email dan kata sandi. Kata sandi tidak pernah disimpan sebagai teks biasa; proses autentikasi ditangani oleh penyedia layanan autentikasi kami.",
      "Nama lengkap, nama panggilan, dan foto profil (bila Anda mengunggahnya).",
      "Jenis akun (siswa, sekolah/operator, atau admin) serta status akun.",
      "Jenjang pendidikan, sekolah, kelas, tahun ajaran, NISN atau nomor induk siswa, dan nomor WhatsApp. Nomor WhatsApp digunakan untuk keperluan aktivasi langganan dan notifikasi layanan, bukan untuk iklan.",
    ],
  },
  {
    id: "data-belajar",
    title: "Data aktivitas belajar",
    list: [
      "Sesi ujian, simulasi, latihan, tugas sekolah, dan permainan edukatif yang Anda kerjakan, beserta waktu mulai dan waktu pengiriman.",
      "Jawaban per butir soal, jumlah jawaban benar, skor, dan status pengerjaan.",
      "Ringkasan kompetensi per mata pelajaran, tema, dan topik; poin pengalaman (XP) serta progres pada fitur permainan edukatif.",
      "Data ini digunakan untuk menampilkan hasil, rekomendasi topik yang perlu didalami, laporan untuk sekolah, serta perhitungan langganan yang Anda beli.",
    ],
  },
  {
    id: "integritas-ujian",
    title: "Catatan integritas ujian",
    paragraphs: [
      "Pada mode ujian dengan pengamanan (mode Ringan), aplikasi dapat mencatat peristiwa teknis yang diperlukan untuk menjaga keadilan tes, misalnya aplikasi dipindahkan ke latar, upaya mengambil tangkapan layar atau merekam layar, dan penguncian sesi.",
      "Kami tidak mengaktifkan kamera, mikrofon, lokasi, atau kontak untuk keperluan pengawasan. Aplikasi Android juga dapat mencegah tangkapan layar selama sesi berlangsung.",
      "Catatan ini dapat dilihat oleh operator sekolah atau admin yang berwenang atas akun Anda sebagai bagian dari proses evaluasi.",
    ],
  },
  {
    id: "data-teknis",
    title: "Data teknis dan pengukuran performa",
    paragraphs: [
      "Seperti umumnya layanan web, penyedia hosting kami dapat mencatat informasi teknis seperti alamat IP, jenis perangkat, dan waktu akses demi keamanan dan keandalan layanan.",
      "Kami memakai alat pengukuran performa untuk mengetahui kecepatan dan keandalan halaman. Data tersebut bersifat agregat dan tidak digunakan untuk membangun profil iklan.",
      "Tidak ada cookie pelacakan pihak ketiga dan tidak ada pixel iklan di dalam layanan ini.",
    ],
  },
  {
    id: "penyimpanan",
    title: "Penyimpanan dan pihak yang memproses data",
    paragraphs: [
      "Data akun dan hasil belajar disimpan pada basis data terkelola serta dilindungi oleh kebijakan akses tingkat baris, sehingga setiap pengguna hanya dapat membaca datanya sendiri dan operator sekolah hanya dapat membaca data siswa pada sekolahnya.",
      "Situs web disajikan melalui platform hosting publik. Aplikasi Android dimuat dari domain resmi kami dan hanya berpindah ke alamat yang diizinkan.",
      "Bila Anda menekan tombol aktivasi langganan, aplikasi menyiapkan pesan lalu membuka WhatsApp Anda. Pesan tersebut dikirim oleh Anda sendiri; kami tidak menerima maupun menyimpan isi percakapan WhatsApp Anda.",
      "Kami tidak membagikan data pribadi kepada pihak ketiga untuk tujuan iklan atau penjualan.",
    ],
  },
  {
    id: "hak-anda",
    title: "Hak Anda atas data pribadi",
    paragraphs: [
      "Sejalan dengan Undang-Undang No. 27 Tahun 2022 tentang Pelindungan Data Pribadi, Anda berhak meminta akses terhadap data Anda, memperbaiki data yang keliru, mencabut persetujuan, serta meminta penghapusan data pribadi dan akun Anda.",
      "Sebagian besar data profil dapat Anda perbaiki sendiri melalui halaman profil pada aplikasi.",
      "Saat ini penghapusan akun belum tersedia sebagai tombol di dalam aplikasi. Sampaikan permintaan penghapusan melalui kontak di bawah, dan kami akan memprosesnya serta mengonfirmasi hasilnya. Data hasil belajar yang menjadi bagian dari catatan akademik sekolah dapat disimpan selama kewajiban hukum atau perjanjian layanan sekolah berlaku.",
    ],
  },
  {
    id: "anak",
    title: "Pengguna anak dan peran sekolah",
    paragraphs: [
      "Layanan ini dirancang untuk peserta didik, termasuk jenjang SD dan SMP. Sekolah yang mengelola akun siswanya berperan sebagai pihak yang berwenang melihat progres akademik siswa tersebut.",
      "Kami menganjurkan orang tua atau wali membaca kebijakan ini bersama anak sebelum pendaftaran, serta menghubungi sekolah atau kami bila terdapat pertanyaan mengenai data anak.",
      "Kami tidak mengumpulkan data di luar kebutuhan layanan belajar, dan tidak menggunakan data siswa untuk iklan.",
    ],
  },
  {
    id: "keamanan",
    title: "Keamanan",
    list: [
      "Seluruh lalu lintas memakai HTTPS; aplikasi Android menolak koneksi teks polos (HTTP) pada lingkungan produksi.",
      "Pencadangan dan pemulihan cadangan aplikasi dinonaktifkan pada Android agar data tidak tersalin ke cadangan yang tidak kami kendalikan.",
      "Autentikasi, otorisasi berbasis peran, dan pembatasan akses per baris diterapkan di sisi server, bukan hanya pada tampilan.",
      "Tidak ada sistem yang benar-benar bebas risiko. Apabila terjadi insiden yang berdampak pada data Anda, kami akan memberitahukannya sesuai ketentuan hukum yang berlaku.",
    ],
  },
  {
    id: "jangka-simpan",
    title: "Jangka waktu penyimpanan",
    paragraphs: [
      "Data akun disimpan selama akun masih aktif. Data hasil belajar disimpan agar riwayat dan rekomendasi belajar tetap tersedia, kemudian dihapus ketika akun dihapus sesuai permintaan Anda, kecuali bagian yang wajib disimpan untuk memenuhi kewajiban hukum atau perjanjian dengan sekolah.",
      "Catatan teknis dan pengukuran performa disimpan selama periode yang diperlukan untuk menjaga keamanan dan kualitas layanan.",
    ],
  },
  {
    id: "perubahan",
    title: "Perubahan kebijakan ini",
    paragraphs: [
      "Kami dapat memperbarui kebijakan ini, misalnya ketika terdapat fitur baru atau perubahan pada penyedia layanan. Versi yang berlaku adalah versi terbaru pada halaman ini, dan perubahan penting akan diberitahukan melalui aplikasi atau email.",
    ],
  },
];

export default function PrivacyPolicy() {
  return (
    <main className="min-h-full bg-white text-slate-900 dark:bg-[#0b1220] dark:text-slate-100">
      <div className="mx-auto max-w-3xl px-5 py-10 md:py-14 lg:px-8">
        <p className="text-xs font-bold uppercase tracking-wide text-indigo-600 dark:text-indigo-300">TKA TryOut by TemanSiswa.Com</p>
        <h1 className="mt-2 text-3xl font-extrabold md:text-4xl">Kebijakan Privasi</h1>
        <p className="mt-2 text-sm text-slate-600 dark:text-slate-300">
          Halaman ini menjelaskan data apa yang kami kumpulkan, alasan dibutuhkannya, serta bagaimana Anda dapat mengelola data tersebut.
        </p>

        <nav aria-label="Daftar isi kebijakan privasi" className="mt-8 rounded-2xl border border-slate-200 bg-slate-50 p-4">
          <p className="text-xs font-bold text-slate-500 dark:text-slate-300">Daftar isi</p>
          <ol className="mt-2 grid gap-1 text-sm sm:grid-cols-2">
            {sections.map((section, index) => (
              <li key={section.id}>
                <a href={`#${section.id}`} className="text-indigo-700 underline-offset-2 hover:underline dark:text-indigo-300">
                  {index + 1}. {section.title}
                </a>
              </li>
            ))}
          </ol>
        </nav>

        <div className="mt-10 space-y-9">
          {sections.map((section, index) => (
            <section key={section.id} id={section.id} aria-labelledby={`${section.id}-title`}>
              <h2 id={`${section.id}-title`} className="text-lg font-extrabold">
                {index + 1}. {section.title}
              </h2>
              {section.paragraphs?.map((paragraph) => (
                <p key={paragraph} className="mt-2 text-sm leading-relaxed text-slate-700 dark:text-slate-200">
                  {paragraph}
                </p>
              ))}
              {section.list && (
                <ul className="mt-2 list-disc space-y-1.5 pl-5 text-sm leading-relaxed text-slate-700 dark:text-slate-200">
                  {section.list.map((item) => <li key={item}>{item}</li>)}
                </ul>
              )}
            </section>
          ))}
        </div>

        <section id="kontak" aria-labelledby="kontak-title" className="mt-10 rounded-2xl border border-indigo-200 bg-indigo-50 p-5">
          <h2 id="kontak-title" className="text-lg font-extrabold text-indigo-900">Kontak dan permintaan data</h2>
          <p className="mt-2 text-sm leading-relaxed text-slate-700">
            Untuk pertanyaan maupun permintaan akses, perbaikan, dan penghapusan data pribadi, hubungi kami melalui email
            {" "}
            <a href={`mailto:${PRIVACY_CONTACT_EMAIL}`} className="font-bold text-indigo-700 underline underline-offset-2">
              {PRIVACY_CONTACT_EMAIL}
            </a>
            {" "}
            atau melalui sekolah yang mengelola akun Anda. Cantumkan email akun Anda agar permintaan dapat kami verifikasi.
          </p>
        </section>

        <p className="mt-8 text-xs text-slate-500 dark:text-slate-400">
          Kebijakan ini merupakan bagian dari ketentuan penggunaan layanan TKA TryOut di <a href="https://tka.temansiswa.com" className="underline underline-offset-2">tka.temansiswa.com</a> dan aplikasi Android TKA TryOut.
        </p>
      </div>
    </main>
  );
}
