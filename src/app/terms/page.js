import TermsOfService from "@/components/legal/terms-of-service";

// URL persyaratan layanan resmi (dipakai tautan Play Store dan footer situs).
export const metadata = {
  title: "Persyaratan Layanan",
  description:
    "Persyaratan Layanan TKA TryOut: ketentuan akun, layanan, langganan, aturan penggunaan, integritas ujian, dan tanggung jawab masing-masing pihak.",
};

export default function TermsPage() {
  return <TermsOfService />;
}
