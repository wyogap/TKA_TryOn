import PrivacyPolicy from "@/components/legal/privacy-policy";

// URL kebijakan privasi resmi (dipakai tautan Play Store dan footer situs).
export const metadata = {
  title: "Kebijakan Privasi",
  description:
    "Kebijakan Privasi TKA TryOut: data akun, hasil belajar, catatan integritas ujian, penyimpanan, hak pengguna, dan cara menghubungi kami.",
};

export default function PrivacyPage() {
  return <PrivacyPolicy />;
}
