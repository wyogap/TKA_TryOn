// Halaman statis Persyaratan Layanan TKA TryOut (dipakai /terms dan /persyaratan-layanan).
// Dokumen hukum: memakai ragam formal "Anda" (pengecualian sapaan pada tests/ui-copy.test.mjs
// untuk seluruh isi src/components/legal/).
// Kebijakan penulisan mengikuti kebijakan privasi: tanpa tanggal berlaku (versi terbaru selalu
// berlaku pada halaman ini) dan tanpa menyebut merek vendor infrastruktur.
// Ganti TERMS_CONTACT_EMAIL dengan alamat resmi yang aktif sebelum dipublikasikan ke Play Store.
const TERMS_CONTACT_EMAIL = "support@temansiswa.com";

const sections = [
  {
    id: "penerimaan",
    title: "Penerimaan ketentuan",
    paragraphs: [
      "Ketentuan ini mengatur penggunaan TKA TryOut, yaitu platform simulasi, latihan, dan evaluasi Tes Kemampuan Akademik untuk jenjang SD/MI, SMP/MTs, dan SMA/MA/SMK, yang tersedia melalui situs web dan aplikasi Android.",
      "Dengan membuat akun atau menggunakan layanan ini, Anda dianggap telah membaca, memahami, dan menyetujui ketentuan ini beserta Kebijakan Privasi yang menjadi bagian tidak terpisahkan darinya.",
    ],
  },
  {
    id: "akun",
    title: "Akun dan tanggung jawab Anda",
    list: [
      "Anda wajib memberikan data akun yang benar dan menjaga kerahasiaan email serta kata sandi Anda.",
      "Satu akun hanya untuk satu orang pengguna. Akun tidak boleh dibagikan, dijual, atau dialihkan kepada pihak lain.",
      "Semua aktivitas yang terjadi pada akun Anda menjadi tanggung jawab Anda. Segera hubungi kami bila akun Anda digunakan tanpa izin.",
      "Akun siswa yang dikelola sekolah dibuat dan diaktifkan oleh operator sekolah; sekolah dapat menautkan atau melepas akun tersebut sesuai kebijakan sekolah.",
    ],
  },
  {
    id: "layanan",
    title: "Layanan yang disediakan",
    paragraphs: [
      "Layanan ini menyediakan tryout dan simulasi ujian, latihan soal per topik, Penilaian Awal, tugas dari sekolah, pembahasan jawaban, laporan kompetensi, serta permainan edukatif pendukung belajar.",
      "Soal, pembahasan, dan materi disajikan untuk keperluan belajar. Kami dapat menambah, memperbaiki, atau menonaktifkan bagian layanan kapan pun tanpa mengurangi hak atas langganan yang masih berlaku.",
    ],
  },
  {
    id: "langganan",
    title: "Langganan, kuota, dan pembayaran",
    paragraphs: [
      "Sebagian fitur dapat dibatasi untuk akun tanpa langganan aktif atau dibatasi jumlah pemakaiannya. Aktivasi langganan dilakukan di luar aplikasi, melalui pesan WhatsApp yang Anda kirimkan sendiri kepada kami; tidak ada pembayaran atau pembelian dalam aplikasi.",
      "Langganan berlaku untuk satu akun pada periode tertentu dan tidak dapat dipindahtangankan. Ketentuan harga, paket, dan masa berlaku yang berlaku adalah yang kami informasikan pada saat aktivasi.",
      "Tidak ada pengembalian dana atas penggunaan yang telah terpakai, kecuali diwajibkan oleh peraturan perundang-undangan yang berlaku.",
    ],
  },
  {
    id: "aturan-penggunaan",
    title: "Aturan penggunaan",
    paragraphs: [
      "Anda setuju untuk tidak:",
    ],
    list: [
      "Menyalin, menerbitkan ulang, menjual, atau menyebarluaskan bank soal, pembahasan, atau materi kami tanpa izin tertulis.",
      "Mengumpulkan konten secara otomatis (scraping, bot, atau alat sejenis) atau membebani sistem melebihi penggunaan wajar.",
      "Membuat banyak akun untuk menghindari batas kuota, mencoba peretasan, atau menggunakan celah teknis untuk memperoleh nilai atau imbalan yang tidak sah.",
      "Mengunggah konten yang melanggar hukum, mengandung ujaran kebencian, pornografi, atau milik pihak lain tanpa hak.",
      "Menggunakan layanan untuk tujuan selain belajar dan evaluasi akademik yang disediakan.",
    ],
  },
  {
    id: "integritas-ujian",
    title: "Integritas ujian",
    paragraphs: [
      "Pada mode ujian dengan pengamanan, sistem dapat mengunci sesi, menghentikan pengerjaan, atau mencatat peristiwa teknis seperti aplikasi dipindahkan ke latar dan upaya mengambil tangkapan layar.",
      "Upaya curang — termasuk membagikan soal atau jawaban, memakai akun orang lain, atau memanipulasi sesi — dapat menyebabkan nilai dibatalkan dan akun ditangguhkan, serta dilaporkan kepada sekolah terkait bila akun Anda dikelola sekolah.",
    ],
  },
  {
    id: "konten",
    title: "Konten, hak kekayaan intelektual, dan data Anda",
    paragraphs: [
      "Seluruh soal, teks, desain, dan perangkat lunak pada layanan adalah milik TemanSiswa.Com atau pemberi lisensi kami dan dilindungi hukum hak cipta.",
      "Data hasil belajar Anda tetap menjadi data pribadi Anda; cara kami mengumpulkan dan memakainya dijelaskan dalam Kebijakan Privasi. Sekolah yang mengelola akun Anda dapat melihat progres akademik siswa tersebut.",
    ],
  },
  {
    id: "penangguhan",
    title: "Penangguhan dan penghentian",
    paragraphs: [
      "Kami dapat menangguhkan atau menghentikan akses akun yang melanggar ketentuan ini, menyalahgunakan layanan, atau mengganggu pengguna lain, sesuai tingkat pelanggaran.",
      "Anda dapat berhenti menggunakan layanan kapan saja dan meminta penghapusan akun sesuai prosedur pada Kebijakan Privasi. Ketentuan yang secara sifatnya tetap berlaku (seperti hak kekayaan intelektual dan pembatasan tanggung jawab) tetap berlaku setelah akun berakhir.",
    ],
  },
  {
    id: "jaminan",
    title: "Jaminan dan keterbatasan tanggung jawab",
    paragraphs: [
      "Layanan disediakan sebagaimana adanya. Kami berusaha menjaga ketersediaan dan akurasi soal, tetapi tidak menjamin layanan bebas gangguan, hasil ujian tertentu, atau kesesuaian soal dengan setiap instansi atau jalur penerimaan.",
      "Sejauh diizinkan hukum, kami tidak bertanggung jawab atas kerugian tidak langsung yang timbul dari penggunaan atau ketidakmampuan menggunakan layanan. Nilai, skor, dan laporan pada layanan bersifat alat bantu belajar, bukan penentu kelulusan resmi.",
    ],
  },
  {
    id: "perubahan",
    title: "Perubahan ketentuan ini",
    paragraphs: [
      "Kami dapat memperbarui ketentuan ini, misalnya ketika terdapat fitur baru atau perubahan kebijakan layanan. Versi yang berlaku adalah versi terbaru pada halaman ini, dan perubahan penting akan diberitahukan melalui aplikasi atau email.",
      "Dengan melanjutkan penggunaan layanan setelah perubahan, Anda dianggap menyetujui ketentuan yang diperbarui.",
    ],
  },
  {
    id: "hukum",
    title: "Hukum yang berlaku",
    paragraphs: [
      "Ketentuan ini tunduk pada hukum Republik Indonesia. Sengketa akan diupayakan diselesaikan secara musyawarah terlebih dahulu sebelum menempuh jalur yang disediakan peraturan perundang-undangan.",
    ],
  },
];

export default function TermsOfService() {
  return (
    <main className="min-h-full bg-white text-slate-900 dark:bg-[#0b1220] dark:text-slate-100">
      <div className="mx-auto max-w-3xl px-5 py-10 md:py-14 lg:px-8">
        <p className="text-xs font-bold uppercase tracking-wide text-indigo-600 dark:text-indigo-300">TKA TryOut by TemanSiswa.Com</p>
        <h1 className="mt-2 text-3xl font-extrabold md:text-4xl">Persyaratan Layanan</h1>
        <p className="mt-2 text-sm text-slate-600 dark:text-slate-300">
          Halaman ini menjelaskan aturan yang berlaku saat Anda menggunakan TKA TryOut, mulai dari akun, langganan, integritas ujian, hingga hak dan tanggung jawab masing-masing pihak.
        </p>

        <nav aria-label="Daftar isi persyaratan layanan" className="mt-8 rounded-2xl border border-slate-200 bg-slate-50 p-4">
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
          <h2 id="kontak-title" className="text-lg font-extrabold text-indigo-900">Kontak</h2>
          <p className="mt-2 text-sm leading-relaxed text-slate-700">
            Untuk pertanyaan mengenai ketentuan ini, kendala akun, atau sengketa layanan, hubungi kami melalui email
            {" "}
            <a href={`mailto:${TERMS_CONTACT_EMAIL}`} className="font-bold text-indigo-700 underline underline-offset-2">
              {TERMS_CONTACT_EMAIL}
            </a>
            {" "}
            atau melalui sekolah yang mengelola akun Anda.
          </p>
        </section>

        <p className="mt-8 text-xs text-slate-500 dark:text-slate-400">
          Ketentuan ini dibaca bersama <a href="/privacy" className="underline underline-offset-2">Kebijakan Privasi</a> TKA TryOut dan berlaku untuk layanan di <a href="https://tka.temansiswa.com" className="underline underline-offset-2">tka.temansiswa.com</a> serta aplikasi Android TKA TryOut.
        </p>
      </div>
    </main>
  );
}
