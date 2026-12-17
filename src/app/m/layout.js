import NativeShell from "@/components/m/native-shell";
import RouteLoadingToast from "@/components/m/route-loading-toast";

// Layout aplikasi mobile siswa (/m). Menutupi layar penuh agar footer situs tidak tampil di dalam app.
export const metadata = { title: "TKA TryOut Mobile" };

export const viewport = {
  width: "device-width",
  initialScale: 1,
  viewportFit: "cover",
  themeColor: "#4F46E5",
};

export default function MobileLayout({ children }) {
  return (
    <div className="m-app fixed inset-0 z-40 flex flex-col overflow-hidden bg-[#F8F7FF] text-slate-900 dark:bg-[#0b1220] dark:text-slate-100">
      <NativeShell />
      <RouteLoadingToast />
      {children}
    </div>
  );
}
