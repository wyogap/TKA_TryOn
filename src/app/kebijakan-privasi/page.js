import PrivacyPolicy from "@/components/legal/privacy-policy";

// Versi Bahasa Indonesia dari URL kebijakan privasi; isi identik dengan /privacy.
export const metadata = {
  title: "Kebijakan Privasi",
  description:
    "Kebijakan Privasi TKA TryOut: data akun, hasil belajar, catatan integritas ujian, penyimpanan, hak pengguna, dan cara menghubungi kami.",
};

export default function KebijakanPrivasiPage() {
  return <PrivacyPolicy />;
}
