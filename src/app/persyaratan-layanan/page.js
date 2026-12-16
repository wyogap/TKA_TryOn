import TermsOfService from "@/components/legal/terms-of-service";

// Versi Bahasa Indonesia dari URL persyaratan layanan; isi identik dengan /terms.
export const metadata = {
  title: "Persyaratan Layanan",
  description:
    "Persyaratan Layanan TKA TryOut: ketentuan akun, layanan, langganan, aturan penggunaan, integritas ujian, dan tanggung jawab masing-masing pihak.",
};

export default function PersyaratanLayananPage() {
  return <TermsOfService />;
}
