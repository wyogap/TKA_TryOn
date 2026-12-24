"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import * as XLSX from "xlsx";
import AdminWorkspace, {
  AdminTableCard,
  buttonClass,
  inputClass,
  labelClass,
  primaryButtonClass,
  secondaryButtonClass,
  tableClass,
  tableHeadClass,
} from "@/components/admin/admin-workspace";
import { useAdminToast } from "@/components/admin/admin-toast";
import { supabase } from "@/lib/supabase";
import { parseBankImportWorkbook } from "@/lib/admin/question-import.mjs";

const PAGE_SIZE = 25;

export default function AdminBankImportPage() {
  const toast = useAdminToast();
  const [subjects, setSubjects] = useState([]);
  const [batches, setBatches] = useState([]);
  const [search, setSearch] = useState("");
  const [loadingMeta, setLoadingMeta] = useState(true);

  const [showImportModal, setShowImportModal] = useState(false);
  const [batchCode, setBatchCode] = useState("");
  const [notes, setNotes] = useState("");
  const [updateExisting, setUpdateExisting] = useState(false);
  const [batchCheck, setBatchCheck] = useState(null); // { available, message }
  const [checkingBatch, setCheckingBatch] = useState(false);

  const [fileName, setFileName] = useState("");
  const [parsed, setParsed] = useState(null); // { sheets, rows, summary }
  const [filterMode, setFilterMode] = useState("ALL"); // ALL | VALID | INVALID
  const [page, setPage] = useState(0);

  const [importing, setImporting] = useState(false);
  const [deletingBatchId, setDeletingBatchId] = useState(null);

  const [selectedBatch, setSelectedBatch] = useState(null);
  const [batchRows, setBatchRows] = useState([]);
  const [loadingRows, setLoadingRows] = useState(false);

  const callApi = useCallback(async (body) => {
    const { data, error } = await supabase.auth.getSession();
    if (error || !data.session) {
      throw new Error("Sesi berakhir. Silakan masuk kembali.");
    }
    const res = await fetch("/api/admin/bank/import", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${data.session.access_token}`,
      },
      body: JSON.stringify(body),
      cache: "no-store",
    });
    const json = await res.json();
    if (!res.ok) {
      throw new Error(json.message || "Permintaan gagal.");
    }
    return json;
  }, []);

  const loadMetadata = useCallback(async () => {
    setLoadingMeta(true);
    try {
      const data = await callApi({ action: "metadata" });
      setSubjects(data.subjects || []);
      setBatches(data.batches || []);
    } catch (err) {
      toast.error(err.message);
    } finally {
      setLoadingMeta(false);
    }
  }, [callApi, toast]);

  useEffect(() => {
    let active = true;
    callApi({ action: "metadata" })
      .then((data) => {
        if (!active) return;
        setSubjects(data.subjects || []);
        setBatches(data.batches || []);
      })
      .catch((err) => {
        if (active) toast.error(err.message);
      })
      .finally(() => {
        if (active) setLoadingMeta(false);
      });
    return () => {
      active = false;
    };
  }, [callApi, toast]);

  function openImportModal() {
    setBatchCode("");
    setNotes("");
    setUpdateExisting(false);
    setBatchCheck(null);
    setFileName("");
    setParsed(null);
    setFilterMode("ALL");
    setPage(0);
    setShowImportModal(true);
  }

  function closeImportModal() {
    if (importing) return;
    setShowImportModal(false);
  }

  async function handleCheckBatch(codeValue = batchCode) {
    const trimmed = codeValue.trim();
    if (!trimmed) {
      setBatchCheck({ available: false, message: "batch_code wajib diisi." });
      return false;
    }
    setCheckingBatch(true);
    try {
      const res = await callApi({ action: "check_batch", batch_code: trimmed });
      setBatchCheck(res);
      return Boolean(res.available);
    } catch (err) {
      setBatchCheck({ available: false, message: err.message });
      toast.error(err.message);
      return false;
    } finally {
      setCheckingBatch(false);
    }
  }

  async function handleFileChange(event) {
    const file = event.target.files?.[0];
    if (!file) return;
    setFileName(file.name);

    try {
      const buffer = await file.arrayBuffer();
      const workbook = XLSX.read(buffer, { type: "array" });
      const result = parseBankImportWorkbook(workbook, subjects);
      if (result.rows.length === 0) {
        throw new Error(
          "Tidak ditemukan sheet soal dengan kolom 'ID Soal' dan 'Pertanyaan'."
        );
      }
      setParsed(result);
      setFilterMode("ALL");
      setPage(0);
    } catch (err) {
      setParsed(null);
      toast.error(err.message || "Gagal membaca file XLSX.");
    }
  }

  async function handleImport() {
    const trimmedCode = batchCode.trim();
    if (!trimmedCode) {
      toast.error("Masukkan batch_code yang unik terlebih dahulu.");
      return;
    }
    const isAvailable = await handleCheckBatch(trimmedCode);
    if (!isAvailable) {
      toast.error("batch_code sudah digunakan atau tidak valid.");
      return;
    }

    const validRows = (parsed?.rows || []).filter((r) => r.valid);
    if (validRows.length === 0) {
      toast.error("Tidak ada baris valid untuk diimport.");
      return;
    }

    setImporting(true);

    try {
      const result = await callApi({
        action: "import",
        batch_code: trimmedCode,
        file_name: fileName || "import-bank-soal.xlsx",
        notes: notes.trim(),
        update_existing: updateExisting,
        rows: validRows,
      });
      toast.success(
        `Import selesai — Batch ${result.batch_code}: ${result.imported_rows} berhasil, ${result.error_rows} gagal dari ${result.total_rows} baris (${result.batch_status}).`
      );
      setShowImportModal(false);
      await loadMetadata();
    } catch (err) {
      toast.error(err.message || "Proses import gagal.");
    } finally {
      setImporting(false);
    }
  }

  async function handleDeleteBatch(batch) {
    const confirmed = window.confirm(
      `Hapus semua data soal untuk batch "${batch.batch_code}"? Tindakan ini tidak dapat dibatalkan.`
    );
    if (!confirmed) return;

    setDeletingBatchId(batch.id);
    try {
      const res = await callApi({ action: "delete_batch", batch_id: batch.id });
      if (selectedBatch?.id === batch.id) {
        setSelectedBatch(null);
        setBatchRows([]);
      }
      toast.success(
        `Data soal untuk batch ${res.batch_code} berhasil dihapus (${res.deleted_questions} soal).`
      );
      await loadMetadata();
    } catch (err) {
      toast.error(err.message || "Gagal menghapus data batch.");
    } finally {
      setDeletingBatchId(null);
    }
  }

  async function handleInspectBatch(batch) {
    setSelectedBatch(batch);
    setBatchRows([]);
    setLoadingRows(true);
    try {
      const res = await callApi({ action: "batch_rows", batch_id: batch.id });
      setBatchRows(res.rows || []);
    } catch (err) {
      toast.error(err.message);
    } finally {
      setLoadingRows(false);
    }
  }

  const filteredBatches = useMemo(() => {
    const q = search.trim().toLowerCase();
    if (!q) return batches;
    return batches.filter((b) =>
      [b.batch_code, b.file_name, b.batch_status, b.notes]
        .filter(Boolean)
        .some((val) => String(val).toLowerCase().includes(q))
    );
  }, [batches, search]);

  const filteredRows = useMemo(() => {
    if (!parsed?.rows) return [];
    if (filterMode === "VALID") return parsed.rows.filter((r) => r.valid);
    if (filterMode === "INVALID") return parsed.rows.filter((r) => !r.valid);
    return parsed.rows;
  }, [parsed, filterMode]);

  const pagedRows = useMemo(() => {
    const start = page * PAGE_SIZE;
    return filteredRows.slice(start, start + PAGE_SIZE);
  }, [filteredRows, page]);

  const totalPages = Math.max(1, Math.ceil(filteredRows.length / PAGE_SIZE));

  const importOverlay = showImportModal ? (
    <div
      role="dialog"
      aria-modal="true"
      aria-labelledby="import-modal-title"
      className="fixed inset-0 z-50 grid place-items-center overflow-y-auto bg-slate-950/60 px-4 py-8 backdrop-blur-sm"
      onMouseDown={(event) => {
        if (event.target === event.currentTarget && !importing) closeImportModal();
      }}
    >
      <section className="relative max-h-[90vh] w-full max-w-5xl overflow-y-auto rounded-2xl border border-slate-200 bg-white shadow-2xl">
        <div className="flex items-center justify-between border-b border-slate-200 px-6 py-4">
          <div>
            <h2 id="import-modal-title" className="text-lg font-bold text-slate-900">
              Pengaturan Batch &amp; Upload Template XLSX
            </h2>
            <p className="mt-0.5 text-xs text-slate-500">
              Masukkan <code className="rounded bg-slate-100 px-1 py-0.5">batch_code</code> unik dan pilih file XLSX untuk dipreview sebelum disimpan.
            </p>
          </div>
          <button
            type="button"
            onClick={closeImportModal}
            disabled={importing}
            className={secondaryButtonClass}
          >
            Tutup
          </button>
        </div>

        <div className="space-y-5 p-6">
          <div className="grid gap-4 md:grid-cols-2">
            <div>
              <label className={labelClass}>
                Batch Code (Unik) <span className="text-rose-600">*</span>
              </label>
              <div className="mt-1 flex gap-2">
                <input
                  type="text"
                  value={batchCode}
                  onChange={(e) => {
                    setBatchCode(e.target.value);
                    setBatchCheck(null);
                  }}
                  placeholder="Contoh: BATCH-20261205-01"
                  className={inputClass}
                  disabled={importing}
                />
                <button
                  type="button"
                  onClick={() => handleCheckBatch()}
                  disabled={checkingBatch || importing || !batchCode.trim()}
                  className={`${secondaryButtonClass} mt-1 shrink-0`}
                >
                  {checkingBatch ? "Mengecek..." : "Cek Unik"}
                </button>
              </div>
              {batchCheck && (
                <p
                  className={`mt-1.5 text-xs font-semibold ${
                    batchCheck.available ? "text-emerald-700" : "text-red-600"
                  }`}
                >
                  {batchCheck.message}
                </p>
              )}
            </div>

            <div>
              <label className={labelClass}>
                File Template XLSX <span className="text-rose-600">*</span>
              </label>
              <input
                type="file"
                accept=".xlsx,.xls"
                onChange={handleFileChange}
                disabled={importing}
                className="mt-1 block w-full rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-sm text-slate-700 file:mr-3 file:rounded-md file:border-0 file:bg-blue-50 file:px-3 file:py-1.5 file:text-xs file:font-semibold file:text-blue-700 hover:file:bg-blue-100"
              />
              {fileName && (
                <p className="mt-1.5 text-xs text-slate-500">
                  File dipilih: <span className="font-medium">{fileName}</span>
                </p>
              )}
            </div>

            <div className="md:col-span-2">
              <label className={labelClass} htmlFor="import-notes">
                Notes
              </label>
              <textarea
                id="import-notes"
                rows={2}
                value={notes}
                onChange={(e) => setNotes(e.target.value)}
                placeholder="Catatan opsional untuk batch import ini..."
                className={inputClass}
                disabled={importing}
              />
            </div>

            <div className="md:col-span-2">
              <label className="inline-flex items-center gap-2 text-sm font-semibold text-slate-800">
                <input
                  type="checkbox"
                  checked={updateExisting}
                  onChange={(e) => setUpdateExisting(e.target.checked)}
                  disabled={importing}
                  className="h-4 w-4 rounded border-slate-300"
                />
                Perbaharui data yang sudah ada
              </label>
            </div>
          </div>

          {parsed && (
            <div className="space-y-4 border-t border-slate-200 pt-5">
              <div className="flex flex-wrap items-center justify-between gap-3">
                <div>
                  <h3 className="text-sm font-bold text-slate-900">
                    Preview &amp; Validasi Data ({parsed.summary.total} baris)
                  </h3>
                  <p className="mt-0.5 text-xs text-slate-500">
                    Sheet:{" "}
                    {parsed.sheets.map((s) => `${s.name} (${s.count})`).join(", ")}
                  </p>
                </div>

                <div className="flex flex-wrap items-center gap-2">
                  <span className="rounded-full bg-emerald-100 px-3 py-1 text-xs font-bold text-emerald-800">
                    Valid: {parsed.summary.valid}
                  </span>
                  <span className="rounded-full bg-red-100 px-3 py-1 text-xs font-bold text-red-800">
                    Error: {parsed.summary.invalid}
                  </span>
                </div>
              </div>

              <div className="flex flex-wrap items-center gap-2">
                {[
                  { key: "ALL", label: `Semua (${parsed.summary.total})` },
                  { key: "VALID", label: `Valid (${parsed.summary.valid})` },
                  { key: "INVALID", label: `Bermasalah (${parsed.summary.invalid})` },
                ].map((tab) => (
                  <button
                    key={tab.key}
                    type="button"
                    onClick={() => {
                      setFilterMode(tab.key);
                      setPage(0);
                    }}
                    className={`rounded-lg px-3 py-1.5 text-xs font-semibold transition ${
                      filterMode === tab.key
                        ? "bg-slate-900 text-white"
                        : "border border-slate-300 bg-white text-slate-700 hover:bg-slate-50"
                    }`}
                  >
                    {tab.label}
                  </button>
                ))}
              </div>

              <div className="max-h-72 overflow-auto rounded-xl border border-slate-200">
                <table className={tableClass}>
                  <thead className={`sticky top-0 ${tableHeadClass}`}>
                    <tr>
                      <th className="px-3 py-2">Sheet / Baris</th>
                      <th className="px-3 py-2">ID Soal</th>
                      <th className="px-3 py-2">Jenjang / Mapel</th>
                      <th className="px-3 py-2">Tema / Topik</th>
                      <th className="px-3 py-2">Tipe / Kesulitan</th>
                      <th className="px-3 py-2">Status</th>
                      <th className="px-3 py-2">Validasi</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100 text-xs">
                    {pagedRows.map((row, idx) => (
                      <tr
                        key={`${row.sheet}-${row.rowNumber}-${idx}`}
                        className="align-top hover:bg-slate-50"
                      >
                        <td className="px-3 py-2 text-slate-500">
                          <div className="font-medium text-slate-700">{row.sheet}</div>
                          <div>Baris {row.rowNumber}</div>
                        </td>
                        <td className="px-3 py-2 font-mono text-slate-800">
                          {row.question_code || "-"}
                        </td>
                        <td className="px-3 py-2">
                          <div className="font-semibold text-slate-800">
                            {row.education_level_id?.toUpperCase()} · {row.subject_name}
                          </div>
                          <div className="font-mono text-[11px] text-slate-500">
                            {row.subject_code || "subject_code tidak ditemukan"}
                          </div>
                        </td>
                        <td className="px-3 py-2">
                          <div className="font-medium text-slate-800">
                            {row.theme || "-"}
                          </div>
                          <div className="text-slate-500">{row.topic || "-"}</div>
                        </td>
                        <td className="px-3 py-2">
                          <div>{row.question_type}</div>
                          <div className="text-slate-500">{row.difficulty}</div>
                        </td>
                        <td className="px-3 py-2">{row.question_status}</td>
                        <td className="px-3 py-2">
                          {row.valid ? (
                            <span className="inline-block rounded bg-emerald-100 px-2 py-0.5 font-semibold text-emerald-700">
                              Valid
                            </span>
                          ) : (
                            <span className="inline-block rounded bg-red-100 px-2 py-0.5 font-semibold text-red-700">
                              {row.error}
                            </span>
                          )}
                        </td>
                      </tr>
                    ))}
                    {pagedRows.length === 0 && (
                      <tr>
                        <td colSpan={7} className="px-3 py-6 text-center text-slate-500">
                          Tidak ada baris pada filter ini.
                        </td>
                      </tr>
                    )}
                  </tbody>
                </table>
              </div>

              <div className="flex items-center justify-between text-xs text-slate-600">
                <span>
                  Halaman {page + 1} dari {totalPages} ({filteredRows.length} baris)
                </span>
                <div className="flex gap-2">
                  <button
                    type="button"
                    disabled={page === 0}
                    onClick={() => setPage((p) => Math.max(0, p - 1))}
                    className="rounded border border-slate-300 px-3 py-1 font-semibold disabled:opacity-40"
                  >
                    Sebelumnya
                  </button>
                  <button
                    type="button"
                    disabled={page + 1 >= totalPages}
                    onClick={() => setPage((p) => p + 1)}
                    className="rounded border border-slate-300 px-3 py-1 font-semibold disabled:opacity-40"
                  >
                    Berikutnya
                  </button>
                </div>
              </div>
            </div>
          )}
        </div>

        <div className="flex items-center justify-end gap-3 border-t border-slate-200 px-6 py-4">
          <button
            type="button"
            onClick={closeImportModal}
            disabled={importing}
            className={secondaryButtonClass}
          >
            Batal
          </button>
          <button
            type="button"
            onClick={handleImport}
            disabled={
              importing ||
              !batchCode.trim() ||
              !parsed ||
              parsed.summary.valid === 0 ||
              batchCheck?.available === false
            }
            className={primaryButtonClass}
          >
            {importing
              ? "Mengimport..."
              : parsed
                ? `Import ${parsed.summary.valid} Soal Valid`
                : "Import ke Database"}
          </button>
        </div>
      </section>
    </div>
  ) : null;

  return (
    <AdminWorkspace
      active="Import Bank Soal"
      title="Import Bank Soal"
      breadcrumb="DASHBOARD / KONTEN AKADEMIK / IMPORT BANK SOAL"
      contentClassName="!mx-0 max-w-none"
      overlays={importOverlay}
    >
      <p className="text-sm text-slate-600">
        Import bank soal dari daftar di XLSX file. Untuk format XLSX file yang bisa diterima, gunakan tombol Export di halaman Bank Soal.
      </p>
      <div className="flex flex-wrap items-center gap-3">
        <div className="min-w-60 flex-1">
          <input
            type="search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Cari batch code, nama file, status, atau notes…"
            aria-label="Pencarian riwayat import"
            className={`${inputClass} mt-0`}
          />
        </div>
        <div className="flex shrink-0 flex-wrap items-center gap-3">
          <button
            type="button"
            onClick={openImportModal}
            disabled={loadingMeta}
            className={primaryButtonClass}
          >
            + Import File
          </button>
          <button
            type="button"
            onClick={loadMetadata}
            disabled={loadingMeta}
            className={secondaryButtonClass}
          >
            Muat ulang
          </button>
        </div>
      </div>

      <AdminTableCard>
        <table className={tableClass}>
          <thead className={tableHeadClass}>
            <tr>
              <th scope="col" className="px-4 py-3">#</th>
              <th scope="col" className="px-4 py-3">Batch Code</th>
              <th scope="col" className="px-4 py-3">File / Notes</th>
              <th scope="col" className="px-4 py-3">Total</th>
              <th scope="col" className="px-4 py-3">Berhasil</th>
              <th scope="col" className="px-4 py-3">Gagal</th>
              <th scope="col" className="px-4 py-3">Status</th>
              <th scope="col" className="px-4 py-3">Waktu</th>
              <th scope="col" className="px-4 py-3 text-right">Aksi</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-slate-100">
            {loadingMeta ? (
              <tr>
                <td colSpan={9} className="px-4 py-10 text-center font-semibold text-slate-500">
                  Memuat data…
                </td>
              </tr>
            ) : filteredBatches.length === 0 ? (
              <tr>
                <td colSpan={9} className="px-4 py-10 text-center text-slate-500">
                  Tidak ada data.
                </td>
              </tr>
            ) : (
              filteredBatches.map((b, index) => (
                <tr key={b.id} className="hover:bg-slate-50">
                  <td className="px-4 py-3 align-top text-slate-500">{index + 1}</td>
                  <td className="px-4 py-3 align-top font-semibold text-slate-800">
                    {b.batch_code}
                  </td>
                  <td className="max-w-xs px-4 py-3 align-top">
                    <div className="break-words font-medium text-slate-700">
                      {b.file_name}
                    </div>
                    {b.notes && (
                      <div className="mt-0.5 break-words text-xs text-slate-500">
                        {b.notes}
                      </div>
                    )}
                  </td>
                  <td className="px-4 py-3 align-top text-slate-700">{b.total_rows}</td>
                  <td className="px-4 py-3 align-top font-semibold text-emerald-700">
                    {b.imported_rows}
                  </td>
                  <td className="px-4 py-3 align-top font-semibold text-rose-700">
                    {b.error_rows}
                  </td>
                  <td className="px-4 py-3 align-top text-slate-700">{b.batch_status}</td>
                  <td className="px-4 py-3 align-top text-slate-500">
                    {b.created_at
                      ? new Date(b.created_at).toLocaleString("id-ID")
                      : "–"}
                  </td>
                  <td className="px-4 py-3 text-right align-top">
                    <div className="flex justify-end gap-2">
                      <button
                        type="button"
                        onClick={() => handleInspectBatch(b)}
                        className="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-xs font-bold text-slate-700 hover:bg-slate-100"
                      >
                        Detail Baris
                      </button>
                      <button
                        type="button"
                        onClick={() => handleDeleteBatch(b)}
                        disabled={deletingBatchId === b.id}
                        className="rounded-lg border border-rose-300 bg-white px-3 py-1.5 text-xs font-bold text-rose-700 hover:bg-rose-50 disabled:opacity-60"
                      >
                        {deletingBatchId === b.id ? "Menghapus…" : "Hapus Data"}
                      </button>
                    </div>
                  </td>
                </tr>
              ))
            )}
          </tbody>
        </table>
      </AdminTableCard>

      {selectedBatch && (
        <div className="rounded-2xl border border-slate-200 bg-white p-5 shadow-sm space-y-3">
          <div className="flex items-center justify-between">
            <h3 className="text-sm font-bold text-slate-900">
              Detail Baris Batch: {selectedBatch.batch_code}
            </h3>
            <button
              type="button"
              onClick={() => setSelectedBatch(null)}
              className="text-xs font-semibold text-slate-600 hover:underline"
            >
              Tutup
            </button>
          </div>
          {loadingRows ? (
            <p className="text-xs text-slate-500">Memuat detail baris...</p>
          ) : (
            <div className="max-h-72 overflow-y-auto rounded-xl border border-slate-200">
              <table className={tableClass}>
                <thead className={tableHeadClass}>
                  <tr>
                    <th className="px-3 py-2">#</th>
                    <th className="px-3 py-2">Sheet</th>
                    <th className="px-3 py-2">ID Soal</th>
                    <th className="px-3 py-2">Subject Code</th>
                    <th className="px-3 py-2">Status</th>
                    <th className="px-3 py-2">Keterangan</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100 text-xs">
                  {batchRows.map((r) => (
                    <tr key={r.id} className="hover:bg-slate-50">
                      <td className="px-3 py-2">{r.source_row_number}</td>
                      <td className="px-3 py-2">{r.sheet || "–"}</td>
                      <td className="px-3 py-2 font-mono">{r.question_code || "–"}</td>
                      <td className="px-3 py-2 font-mono">{r.subject_code || "–"}</td>
                      <td className="px-3 py-2 font-semibold">{r.validation_status}</td>
                      <td className="px-3 py-2 text-rose-600">{r.error_message || "–"}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      <footer className="border-t border-slate-200 pt-5 text-center text-xs text-slate-400">
        © 2026 TKA TryOut · SKILL ON • CONFIDENCE ON
      </footer>
    </AdminWorkspace>
  );
}
