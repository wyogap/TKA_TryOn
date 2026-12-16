"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import AdminWorkspace, {
  AdminTableCard,
  inputClass,
  labelClass,
  primaryButtonClass,
  secondaryButtonClass,
  tableClass,
  tableHeadClass,
} from "@/components/admin/admin-workspace";
import QuestionBankModal from "@/components/admin/question-bank-modal";
import { useAdminToast } from "@/components/admin/admin-toast";
import MasterRichTextEditor from "@/components/admin/master-rich-text-editor";
import LearningMaterial from "@/components/learning-material";
import { sanitizeLearningMaterial } from "@/lib/admin/learning-material.mjs";
import { hydrateLegacyMath, hydrateMaterialMath, serializeMaterialEditor } from "@/lib/admin/material-math.mjs";
import { BANK_PAGE_SIZE } from "@/lib/admin/question-bank.mjs";
import { supabase } from "@/lib/supabase";

const STIMULUS_TYPES = ["TEKS", "GAMBAR", "TABEL", "CAMPURAN"];
const USAGE_RIGHTS = ["ORISINAL", "BERLISENSI", "IZIN_TERTULIS", "DOMAIN_PUBLIK"];

function canonicalHtml(value) {
  const node = document.createElement("div");
  node.innerHTML = sanitizeLearningMaterial(value);
  hydrateMaterialMath(node, true);
  hydrateLegacyMath(node, true);
  return serializeMaterialEditor(node).trim();
}

function formSnapshot(form) {
  if (!form) return "";
  return JSON.stringify({
    id: form.id,
    stimulus_type: form.stimulus_type || "TEKS",
    title: String(form.title || "").trim(),
    content_text: canonicalHtml(form.content_text || ""),
    file_url: String(form.file_url || "").trim(),
    media_description: String(form.media_description || "").trim(),
    source_reference: String(form.source_reference || "").trim(),
    usage_rights: form.usage_rights || "ORISINAL",
  });
}

export default function AdminStimuliPage() {
  const router = useRouter();
  const toast = useAdminToast();

  const [authChecked, setAuthChecked] = useState(false);
  const [allowed, setAllowed] = useState(false);

  const [metadata, setMetadata] = useState({ education_levels: [], subjects: [] });
  const [metadataReady, setMetadataReady] = useState(false);
  const [search, setSearch] = useState("");
  const [filters, setFilters] = useState({ education_level_id: "", subject_code: "" });
  const [active, setActive] = useState(null);

  const [rows, setRows] = useState([]);
  const [total, setTotal] = useState(0);
  const [offset, setOffset] = useState(0);

  const [form, setForm] = useState(null);
  const [busy, setBusy] = useState(false);
  const [uploads, setUploads] = useState({});
  const [saveToast, setSaveToast] = useState(null);

  const lock = useRef(false);
  const uploadLock = useRef({});
  const baseline = useRef("");
  const uploading = Object.values(uploads).some(Boolean);
  const disabled = busy || uploading;

  const api = useCallback(async (body) => {
    const { data, error } = await supabase.auth.getSession();
    if (error || !data.session) throw new Error("Silakan masuk kembali.");
    const response = await fetch("/api/admin/stimuli", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${data.session.access_token}`,
      },
      body: JSON.stringify(body),
      cache: "no-store",
    });
    const result = await response.json();
    if (!response.ok) throw new Error(result.message || "Permintaan gagal.");
    return result;
  }, []);

  useEffect(() => {
    let live = true;
    async function verifyAndInit() {
      try {
        const { data: userData } = await supabase.auth.getUser();
        const userId = userData?.user?.id;
        if (!userId) {
          if (live) {
            setAuthChecked(true);
            setAllowed(false);
            router.replace("/");
          }
          return;
        }
        const [{ data: profile }, { data: roleRow }] = await Promise.all([
          supabase.from("profiles").select("account_type,account_status").eq("id", userId).maybeSingle(),
          supabase.from("user_global_roles").select("role").eq("user_id", userId).eq("role", "super_admin").maybeSingle(),
        ]);
        const isSuper =
          profile?.account_type === "ADMIN" &&
          profile?.account_status === "active" &&
          Boolean(roleRow);
        if (!live) return;
        setAuthChecked(true);
        setAllowed(isSuper);
        if (!isSuper) {
          router.replace("/admin");
          return;
        }
        const meta = await api({ action: "metadata" });
        if (!live) return;
        setMetadata({
          education_levels: Array.isArray(meta?.education_levels) ? meta.education_levels : [],
          subjects: Array.isArray(meta?.subjects) ? meta.subjects : [],
        });
        setMetadataReady(true);
      } catch (err) {
        if (live) {
          setAuthChecked(true);
          toast.error(err.message || "Gagal memuat data stimulus.");
        }
      }
    }
    void verifyAndInit();
    return () => {
      live = false;
    };
  }, [api, router, toast]);

  useEffect(() => {
    if (!saveToast) return undefined;
    const timer = window.setTimeout(() => setSaveToast(null), saveToast.type === "error" ? 7000 : 5000);
    return () => window.clearTimeout(timer);
  }, [saveToast]);

  const subjectOptions = useMemo(() => {
    const level = filters.education_level_id;
    const list = level
      ? metadata.subjects.filter((s) => s.education_level_id === level)
      : metadata.subjects;
    const seen = new Set();
    return list.filter((s) => {
      if (!s.subject_code || seen.has(s.subject_code)) return false;
      seen.add(s.subject_code);
      return true;
    });
  }, [metadata.subjects, filters.education_level_id]);

  async function load(criteria, start = 0) {
    const result = await api({ action: "search", ...criteria, offset: start });
    setRows(result.rows || []);
    setTotal(result.total || 0);
    setOffset(start);
    setActive(criteria);
    if (result.capped) {
      toast.warning("Hasil dibatasi 500 stimulus. Persempit filter untuk menemukan stimulus lainnya.");
    }
    return result;
  }

  async function run(action) {
    if (lock.current || Object.values(uploadLock.current).some(Boolean)) return;
    lock.current = true;
    setBusy(true);
    try {
      await action();
    } catch (error) {
      toast.error(error.message);
    } finally {
      lock.current = false;
      setBusy(false);
    }
  }

  function confirmLeave() {
    return (
      !form ||
      formSnapshot(form) === baseline.current ||
      window.confirm("Buang perubahan stimulus yang belum disimpan?")
    );
  }

  function open(item) {
    const nextForm = {
      ...item,
      stimulus_type: item.stimulus_type || "TEKS",
      title: item.title || "",
      content_text: item.content_text || "",
      file_url: item.file_url || "",
      media_description: item.media_description || "",
      source_reference: item.source_reference || "",
      usage_rights: item.usage_rights || "ORISINAL",
    };
    baseline.current = formSnapshot(nextForm);
    setForm(nextForm);
  }

  function closeModal() {
    if (lock.current || Object.values(uploadLock.current).some(Boolean)) return;
    if (confirmLeave()) setForm(null);
  }

  const index = form ? rows.findIndex((r) => r.id === form.id) : -1;

  async function paginate(start) {
    if (!confirmLeave()) return;
    await load(active, start);
    setForm(null);
  }

  async function navigate(direction) {
    const count = Math.min(total, 500);
    const current = index < 0 ? -1 : offset + index;
    const target =
      direction === "first"
        ? 0
        : direction === "last"
          ? count - 1
          : current + direction;
    if (!active || current < 0 || target < 0 || target >= count || target === current) return;
    if (!confirmLeave()) return;
    const start = Math.floor(target / BANK_PAGE_SIZE) * BANK_PAGE_SIZE;
    if (start === offset) {
      open(rows[target - start]);
      return;
    }
    const result = await api({ action: "search", ...active, offset: start });
    const item = (result.rows || [])[target - start];
    if (!item || target >= Math.min(result.total || 0, 500)) {
      throw new Error("Hasil berubah. Jalankan Cari ulang.");
    }
    open(item);
    setRows(result.rows || []);
    setTotal(result.total || 0);
    setOffset(start);
  }

  async function save() {
    setSaveToast(null);
    try {
      await api({
        action: "save",
        id: form.id,
        stimulus_type: form.stimulus_type,
        title: form.title,
        content_text: form.content_text,
        file_url: form.file_url,
        media_description: form.media_description,
        source_reference: form.source_reference,
        usage_rights: form.usage_rights,
      });
      const refreshed = await load(active, offset);
      const updated = (refreshed?.rows || []).find((row) => row.id === form.id);
      if (updated) {
        open(updated);
      } else {
        baseline.current = formSnapshot(form);
      }
      setSaveToast({
        type: "success",
        text: "Stimulus berhasil diperbarui tanpa membuat versi soal baru.",
      });
    } catch (error) {
      setSaveToast({
        type: "error",
        text: error.message || "Gagal menyimpan stimulus.",
      });
    }
  }

  function reviewNav(ariaLabel = "Navigasi stimulus") {
    return (
      <nav aria-label={ariaLabel} className="flex flex-wrap items-center gap-2 sm:gap-3">
        <span aria-live="polite" className="text-sm font-semibold text-slate-600">
          # {index < 0 ? 0 : offset + index + 1} / {Math.min(total, 500)}
        </span>
        <button
          type="button"
          aria-label="Pertama"
          className={secondaryButtonClass}
          disabled={disabled || index < 0 || offset + index <= 0}
          onClick={() => run(() => navigate("first"))}
        >
          <span className="sm:hidden" aria-hidden="true">&lt;&lt;</span>
          <span className="hidden sm:inline">Pertama</span>
        </button>
        <button
          type="button"
          aria-label="Sebelum"
          className={secondaryButtonClass}
          disabled={disabled || index < 0 || offset + index <= 0}
          onClick={() => run(() => navigate(-1))}
        >
          <span className="sm:hidden" aria-hidden="true">&lt;</span>
          <span className="hidden sm:inline">Sebelum</span>
        </button>
        <button
          type="button"
          aria-label="Setelah"
          className={secondaryButtonClass}
          disabled={disabled || index < 0 || offset + index >= Math.min(total, 500) - 1}
          onClick={() => run(() => navigate(1))}
        >
          <span className="sm:hidden" aria-hidden="true">&gt;</span>
          <span className="hidden sm:inline">Setelah</span>
        </button>
        <button
          type="button"
          aria-label="Terakhir"
          className={secondaryButtonClass}
          disabled={disabled || index < 0 || offset + index >= Math.min(total, 500) - 1}
          onClick={() => run(() => navigate("last"))}
        >
          <span className="sm:hidden" aria-hidden="true">&gt;&gt;</span>
          <span className="hidden sm:inline">Terakhir</span>
        </button>
      </nav>
    );
  }

  if (!authChecked || !allowed) {
    return (
      <main className="grid min-h-screen place-items-center bg-slate-50">
        <p role="status" className="text-sm font-semibold text-slate-600">
          {!authChecked ? "Memeriksa akses super admin…" : "Mengalihkan…"}
        </p>
      </main>
    );
  }

  return (
    <AdminWorkspace
      active="Stimulus"
      title="Stimulus"
      breadcrumb="DASHBOARD / KONTEN AKADEMIK / STIMULUS"
      contentClassName="!mx-0 !max-w-none"
    >
      <p className="text-sm text-slate-600">
        Kelola daftar stimulus pada <code>question_stimuli</code> secara langsung tanpa membuat versi soal baru. Khusus Super Admin.
      </p>

      <form
        className="grid items-end gap-4 rounded-2xl border border-slate-200 bg-white p-5 shadow-sm sm:grid-cols-2 xl:grid-cols-4"
        onSubmit={(e) => {
          e.preventDefault();
          if (disabled || !confirmLeave()) return;
          run(async () => {
            await load({ search, filters });
            setForm(null);
          });
        }}
      >
        <label className={`${labelClass} sm:col-span-2 xl:col-span-2`}>
          Pencarian Bebas
          <input
            type="search"
            className={inputClass}
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Kode stimulus, judul, isi stimulus, atau kode soal"
          />
        </label>

        <label className={labelClass}>
          Jenjang
          <select
            className={inputClass}
            value={filters.education_level_id}
            disabled={!metadataReady || disabled}
            onChange={(e) =>
              setFilters({ education_level_id: e.target.value, subject_code: "" })
            }
          >
            <option value="">Semua Jenjang</option>
            {metadata.education_levels.map((level) => (
              <option key={level.id} value={level.id}>
                {level.name || String(level.id).toUpperCase()}
              </option>
            ))}
          </select>
        </label>

        <label className={labelClass}>
          Mata Pelajaran
          <select
            className={inputClass}
            value={filters.subject_code}
            disabled={!metadataReady || disabled}
            onChange={(e) =>
              setFilters((prev) => ({ ...prev, subject_code: e.target.value }))
            }
          >
            <option value="">Semua Mata Pelajaran</option>
            {subjectOptions.map((subject) => (
              <option key={subject.subject_code} value={subject.subject_code}>
                {subject.subject_name} ({subject.subject_code})
              </option>
            ))}
          </select>
        </label>

        <div className="flex flex-wrap gap-2 sm:col-span-2 xl:col-span-4">
          <button type="submit" className={primaryButtonClass} disabled={disabled}>
            Cari
          </button>
        </div>
      </form>

      <AdminTableCard>
        <table className={tableClass}>
          <thead className={tableHeadClass}>
            <tr>
              {["#", "Kode Stimulus", "Jenjang & Mapel", "Isi Stimulus", "Kode Pertanyaan", "Aksi"].map((v) => (
                <th scope="col" className="px-4 py-3" key={v}>
                  {v}
                </th>
              ))}
            </tr>
          </thead>
          <tbody className="divide-y divide-slate-100">
            {rows.map((item, i) => (
              <tr key={item.id} className="align-top text-slate-700 hover:bg-slate-50 [&>td]:px-4 [&>td]:py-3">
                <td>{offset + i + 1}</td>
                <td className="whitespace-nowrap font-semibold">{item.stimulus_code}</td>
                <td>
                  <p className="text-xs font-semibold uppercase text-slate-700">
                    {Array.isArray(item.education_levels) && item.education_levels.length
                      ? item.education_levels.join(", ")
                      : "-"}
                  </p>
                  <p className="text-xs text-slate-500">
                    {Array.isArray(item.subjects) && item.subjects.length
                      ? item.subjects.join(", ")
                      : "-"}
                  </p>
                  <p className="mt-1 text-[11px] text-slate-400">
                    {item.linked_questions_count ?? 0} soal terhubung
                  </p>
                </td>
                <td className="min-w-64 max-w-lg break-words">
                  <LearningMaterial value={item.content_text || ""} />
                </td>
                <td className="whitespace-nowrap font-mono text-xs text-slate-700">
                  {Array.isArray(item.question_codes) && item.question_codes.length ? (
                    <div className="space-y-1">
                      {item.question_codes.map((code) => (
                        <div key={code}>{code}</div>
                      ))}
                    </div>
                  ) : (
                    "-"
                  )}
                </td>
                <td className="text-right">
                  <button
                    type="button"
                    disabled={disabled}
                    className="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-xs font-bold text-slate-700 hover:bg-slate-50 disabled:opacity-60"
                    onClick={() => open(item)}
                  >
                    Edit
                  </button>
                </td>
              </tr>
            ))}
            {!rows.length && (
              <tr>
                <td colSpan={6} className="p-8 text-center">
                  {busy
                    ? "Memuat…"
                    : active
                      ? "Tidak ada stimulus yang cocok."
                      : "Belum ada pencarian. Isi filter lalu klik Cari."}
                </td>
              </tr>
            )}
          </tbody>
        </table>
      </AdminTableCard>

      {active && (
        <nav aria-label="Paging Stimulus" className="flex flex-wrap items-center justify-between gap-3 text-sm">
          <button
            type="button"
            className={secondaryButtonClass}
            disabled={disabled || offset === 0}
            onClick={() => run(() => paginate(Math.max(0, offset - BANK_PAGE_SIZE)))}
          >
            Halaman sebelumnya
          </button>
          <span className="text-slate-600">
            {total} hasil · halaman {offset / BANK_PAGE_SIZE + 1}
          </span>
          <button
            type="button"
            className={secondaryButtonClass}
            disabled={disabled || offset + BANK_PAGE_SIZE >= total}
            onClick={() => run(() => paginate(offset + BANK_PAGE_SIZE))}
          >
            Halaman berikutnya
          </button>
        </nav>
      )}

      {form && (
        <QuestionBankModal onClose={closeModal}>
          <div className="flex justify-between gap-4">
            <h2 id="bank-review-title" className="text-xl font-bold">
              Edit Stimulus {form.stimulus_code}
            </h2>
            <button type="button" aria-label="Tutup editor stimulus" disabled={disabled} onClick={closeModal}>
              Tutup
            </button>
          </div>

          {reviewNav("Navigasi stimulus atas")}

          <fieldset disabled={disabled} className="grid gap-3 md:grid-cols-2">
            <label className={labelClass}>
              Judul Stimulus
              <input
                className={inputClass}
                value={form.title}
                onChange={(e) => setForm((prev) => ({ ...prev, title: e.target.value }))}
              />
            </label>
            <label className={labelClass}>
              Tipe Stimulus
              <select
                className={inputClass}
                value={form.stimulus_type}
                onChange={(e) => setForm((prev) => ({ ...prev, stimulus_type: e.target.value }))}
              >
                {STIMULUS_TYPES.map((t) => (
                  <option key={t} value={t}>
                    {t}
                  </option>
                ))}
              </select>
            </label>
            <label className={labelClass}>
              Sumber Referensi
              <input
                className={inputClass}
                value={form.source_reference}
                onChange={(e) => setForm((prev) => ({ ...prev, source_reference: e.target.value }))}
              />
            </label>
            <label className={labelClass}>
              Hak Penggunaan
              <select
                className={inputClass}
                value={form.usage_rights}
                onChange={(e) => setForm((prev) => ({ ...prev, usage_rights: e.target.value }))}
              >
                {USAGE_RIGHTS.map((u) => (
                  <option key={u} value={u}>
                    {u}
                  </option>
                ))}
              </select>
            </label>
          </fieldset>

          <div className="w-full min-w-0">
            <p className="mb-1 font-semibold">Isi Stimulus</p>
            <MasterRichTextEditor
              key={`stimulus-${form.id}`}
              label="Isi Stimulus"
              value={form.content_text || ""}
              onChange={(value) => setForm((prev) => ({ ...prev, content_text: value }))}
              disabled={busy}
              onBusy={(value) => {
                uploadLock.current = { ...uploadLock.current, content_text: value };
                setUploads((prev) => ({ ...prev, content_text: value }));
              }}
            />
          </div>

          <div className="flex flex-wrap items-center justify-between gap-3 border-t border-slate-200 pt-5">
            {reviewNav("Navigasi stimulus bawah")}
            <div className="ml-auto flex flex-wrap justify-end gap-3">
              <button type="button" disabled={disabled} className={primaryButtonClass} onClick={() => run(save)}>
                Save
              </button>
              <button type="button" className={secondaryButtonClass} disabled={disabled} onClick={closeModal}>
                Batal
              </button>
            </div>
          </div>
        </QuestionBankModal>
      )}

      {saveToast && (
        <div
          role={saveToast.type === "error" ? "alert" : "status"}
          aria-live={saveToast.type === "error" ? "assertive" : "polite"}
          className={`fixed bottom-4 left-1/2 z-[110] flex w-[calc(100%-2rem)] max-w-md -translate-x-1/2 items-start justify-between gap-3 rounded-xl border px-4 py-3 text-sm shadow-lg ${
            saveToast.type === "error"
              ? "border-red-300 bg-red-50 text-red-800"
              : "border-emerald-300 bg-emerald-50 text-emerald-800"
          }`}
        >
          <p className="min-w-0 flex-1 font-medium">{saveToast.text}</p>
          <button
            type="button"
            aria-label="Tutup notifikasi"
            onClick={() => setSaveToast(null)}
            className="shrink-0 rounded-md px-1.5 py-0.5 text-base font-bold leading-none opacity-70 hover:opacity-100"
          >
            ×
          </button>
        </div>
      )}
    </AdminWorkspace>
  );
}
