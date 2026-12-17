
"use client";

import { Suspense, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useRouter, useSearchParams } from "next/navigation";
import PageLoading from "@/components/page-loading";
import TryoutAccessGuard from "@/components/student/tryout-access-guard";

import BrandLogo from "@/components/brand-logo";
import LearningMaterial from "@/components/learning-material";
import { formatTime, getExamConfig, normalizeSubjects, normalizeGrade, normalizeType, normalizePayload, hasAnswer, getTypeLabel, getCategoryOptions, getSimulationResults } from "@/lib/student/exam";
import { supabase } from "@/lib/supabase";
import { QuestionNavigation, QuestionReviewList, RenderAnswer } from "@/components/student/question-review";
import { getSubjectSessionConflict } from "@/lib/student/subject-session";
import { saveSubjectOverallScore } from "@/lib/student/competency-session";
import { Moon, Sun } from "lucide-react";
import { useTheme } from "@/components/theme-provider";

// =====================================================
// HELPER
// =====================================================

// =====================================================
// HALAMAN CBT
// =====================================================

function ChallengeContent() {
  const router = useRouter();
  const searchParams = useSearchParams();
  const resumeAttemptId = searchParams.get("attemptId");
  const assignmentId = searchParams.get("assignmentId");
  const { theme, toggleTheme } = useTheme();

  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [saveStatus, setSaveStatus] = useState("idle");
  const [error, setError] = useState("");

  const [questions, setQuestions] = useState([]);
  const [attemptId, setAttemptId] = useState(null);

  const [current, setCurrent] = useState(0);
  const [answers, setAnswers] = useState({});
  const [marked, setMarked] = useState([]);

  const [remaining, setRemaining] = useState(3600);
  // Hanya metadata TRYOUT eksplisit dari server yang mengaktifkan timer.
  const [untimed, setUntimed] = useState(true);
  const advancingRef = useRef(false);
  const [finished, setFinished] = useState(false);
  const [showConfirm, setShowConfirm] = useState(false);
  const [navigationWarning, setNavigationWarning] = useState(false);

  const [result, setResult] = useState(null);
  const [review, setReview] = useState(null);
  const [reviewLoading, setReviewLoading] = useState(false);
  const [reviewError, setReviewError] = useState("");
  const [showReview, setShowReview] = useState(false);
  const [reviewNavigationPassed, setReviewNavigationPassed] = useState(false);

  const [isFinishing, setIsFinishing] = useState(false);

  const [examInfo, setExamInfo] = useState({
    grade: 6,
    subject: "Matematika",
    subjectIndex: 0,
    totalSubjects: 1,
    simulationId: null,
    attemptType: assignmentId ? "ASSIGNMENT" : null,
    resumed: false,
  });

  const startedRef = useRef(false);
  const finishingRef = useRef(false);
  const answersRef = useRef({});
  const pendingSavesRef = useRef(new Map());
  const confirmDialogRef = useRef(null);
  // Tipe attempt otoritatif dari server; menentukan RPC spesifik yang dipanggil.
  const attemptTypeRef = useRef(null);

  useEffect(() => {
    const dialog = confirmDialogRef.current;
    if (!showConfirm || !dialog) return;
    dialog.showModal();
    return () => { if (dialog.open) dialog.close(); };
  }, [showConfirm]);

  const question = questions[current];

  const answeredCount = useMemo(() => {
    return questions.filter((q) =>
      hasAnswer(answers[q.question_id], q.type, q.category_items?.length)
    ).length;
  }, [questions, answers]);

  const config = getExamConfig();
  const subjects = normalizeSubjects(config);
  const subjectIndex = Number(config.currentSubjectIndex || 0);
  const hasNextSubject = !assignmentId && !resumeAttemptId && subjectIndex < subjects.length - 1;

  // =====================================================
  // MEMULAI / MEMULIHKAN SESI MATA PELAJARAN
  // =====================================================

  const startExam = useCallback(async (subjectOverride = null) => {
    if (startedRef.current) return;

    startedRef.current = true;
    setLoading(true);
    setUntimed(true);
    setError("");

    try {
      const { data: sessionData, error: sessionError } =
        await supabase.auth.getSession();

      if (sessionError) throw sessionError;

      if (!sessionData?.session) {
        throw new Error(
          "Siswa harus login terlebih dahulu sebelum memulai ujian."
        );
      }

      const currentConfig = getExamConfig();
      const subjectList = normalizeSubjects(currentConfig);
      const index = Number(currentConfig.currentSubjectIndex || 0);
      const subject = subjectOverride || subjectList[index] || subjectList[0] || "Matematika";
      const grade = normalizeGrade(currentConfig);
      const duration = Math.min(240, Math.max(1, Number(currentConfig.duration) || 60));
      const questionCount = Math.min(100, Math.max(1, Number(currentConfig.questionCount || currentConfig.totalQuestions) || 20));
      const simulationId = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(currentConfig.simulationId || "") ? currentConfig.simulationId : crypto.randomUUID();

      if (!resumeAttemptId && !assignmentId) {
        currentConfig.simulationId = simulationId;
        currentConfig.currentSubjectIndex = index;
        sessionStorage.setItem("tryout-exam-config", JSON.stringify(currentConfig));
      }

      setExamInfo({
        grade,
        subject,
        subjectIndex: assignmentId ? 0 : index,
        totalSubjects: assignmentId ? 1 : subjectList.length || 1,
        simulationId,
        attemptType: assignmentId ? "ASSIGNMENT" : null,
        resumed: Boolean(resumeAttemptId),
      });

      if (!assignmentId && !resumeAttemptId && !currentConfig.exerciseAttemptId && !currentConfig.adaptiveExercise) {
        throw new Error(
          "Mode sesi latihan lama tidak lagi didukung. Mulai ulang sesi dari halaman Latihan Soal atau Tryout."
        );
      }

      // Resume lewat ID memakai dispatcher ber-guard game dan tipe otoritatif server.
      const resumeId = resumeAttemptId || currentConfig.exerciseAttemptId || null;
      const rpcName = assignmentId
        ? "start_school_assignment"
        : resumeAttemptId
          ? "resume_exam_attempt"
          : currentConfig.exerciseAttemptId
            ? "resume_student_exercise"
            : "start_student_exercise";
      const { data, error: rpcError } = await supabase.rpc(
        rpcName,
        assignmentId
          ? { p_assignment_id: assignmentId }
          : resumeId
            ? { p_attempt_id: resumeId }
            : {
                p_subject_code: currentConfig.subject_codes?.[index],
                p_question_count: questionCount,
              }
      );

      if (rpcError) throw rpcError;
      const conflict = getSubjectSessionConflict(data);
      if (conflict) throw new Error(conflict.message);

      if (
        !data?.attempt_id ||
        !Array.isArray(data.questions) ||
        data.questions.length === 0
      ) {
        throw new Error(
          `Soal untuk mata pelajaran ${subject} belum tersedia di bank soal.`
        );
      }

      // Jangan mengasumsikan resume ID selalu tryout; klasifikasi server wajib valid.
      const serverAttemptType = String(data.attempt_type || "").toUpperCase();
      if (!["TRYOUT", "EXERCISE", "ASSIGNMENT", "ASSESSMENT"].includes(serverAttemptType)) {
        throw new Error("Tipe sesi dari server tidak valid. Buka sesi melalui halaman asalnya.");
      }
      attemptTypeRef.current = serverAttemptType;
      setExamInfo((previous) => ({
        ...previous,
        grade: Number(data.grade || previous.grade),
        subject: data.subject_name || data.subject || previous.subject,
        attemptType: serverAttemptType,
        resumed: Boolean(resumeAttemptId || data.resumed),
      }));

      const effectiveSubject = data.subject_name || data.subject || subject;
      const mapped = data.questions.map((item, index) => ({
        ...item,
        number: item.question_order || index + 1,
        subject: effectiveSubject,
        type: normalizeType(item.question_type),
        question: item.question_text,
        stimulus:
          item.stimulus?.content_text ||
          item.stimulus?.title ||
          "",
        options: (item.options || []).map((option) => ({
          code: option.option_code,
          text: option.option_text,
          is_correct: option.is_correct,
          explanation: option.explanation,
        })),
        category_items: (item.category_items || []).map((category) => ({
          item_number: category.item_number,
          item_text: category.item_text,
          category_label: category.category_label,
          category_options: category.category_options,
          correct_category: category.correct_category,
          explanation: category.explanation,
        })),
      }));

      setUntimed(data.attempt_type !== "TRYOUT");
      if (currentConfig.adaptiveExercise && !assignmentId && !resumeAttemptId) {
        currentConfig.exerciseAttemptId = data.attempt_id;
        sessionStorage.setItem("tryout-exam-config", JSON.stringify(currentConfig));
      }
      setAttemptId(data.attempt_id);
      setQuestions(mapped);

      // Timer menggunakan sisa waktu dari server.
      setRemaining(
        Number.isFinite(Number(data.remaining_seconds))
          ? Math.max(0, Number(data.remaining_seconds))
          : Number(data.duration_minutes || duration) * 60
      );

      // Jawaban kosong untuk semua soal sebagai nilai awal.
      const initialAnswers = {};

      mapped.forEach((item) => {
        initialAnswers[item.question_id] = normalizePayload(item.answer_payload);
      });

      // Pulihkan jawaban yang telah tersimpan di database.
      if (data.answers && typeof data.answers === "object") {
        Object.entries(data.answers).forEach(([questionId, payload]) => {
          if (initialAnswers[questionId]) {
            initialAnswers[questionId] = normalizePayload(payload);
          }
        });
      }

      answersRef.current = initialAnswers;
      setAnswers(initialAnswers);
      setCurrent(0);
      setNavigationWarning(false);

      // Jika waktu sudah habis ketika siswa membuka kembali halaman,
      // sesi langsung diproses sebagai ujian yang telah berakhir.
      if (Number(data.remaining_seconds) <= 0) {
        setRemaining(0);
      }
    } catch (err) {
      startedRef.current = false;
      setError(err?.message?.includes("LEARNING_PACKAGE_EXPIRED") ? "Batas waktu ujian sudah berakhir. Sesi yang sudah dimulai tetap dapat dilanjutkan dari riwayat." : err?.message || "Ujian gagal dimulai.");
    } finally {
      advancingRef.current = false;
      setLoading(false);
    }
  }, [resumeAttemptId, assignmentId]);

  useEffect(() => {
    const timer = setTimeout(() => startExam(), 0);
    return () => clearTimeout(timer);
  }, [startExam]);

  // =====================================================
  // SIMPAN JAWABAN KE SUPABASE
  // =====================================================

  const persistAnswer = useCallback(
    (questionId, payload) => {
      if (!attemptId) {
        return Promise.reject(new Error("Sesi ujian belum siap."));
      }

      setSaving(true);
      setSaveStatus("saving");
      setError("");

      // Serialisasi penyimpanan per soal.
      // Jawaban terbaru tidak boleh tertimpa respons lama.
      const previousSave = pendingSavesRef.current.get(questionId);

      const savePromise = Promise.resolve(previousSave)
        .catch(() => {})
        .then(async () => {
          const saveRpc =
            attemptTypeRef.current === "TRYOUT"
              ? "save_tka_answer"
              : attemptTypeRef.current === "EXERCISE" || attemptTypeRef.current === "ASSIGNMENT" || attemptTypeRef.current === "ASSESSMENT"
                ? "save_exercise_answer"
                : "save_exam_answer";
          const { error: saveError } = await supabase.rpc(saveRpc, {
            p_attempt_id: attemptId,
            p_question_id: questionId,
            p_answer_payload: payload,
          });

          if (saveError) throw saveError;
          setSaveStatus("saved");
        })
        .catch((err) => {
          setSaveStatus("error");
          setError(
            `Jawaban belum berhasil disimpan: ${
              err?.message || "Kesalahan koneksi"
            }`
          );
          throw err;
        })
        .finally(() => {
          if (pendingSavesRef.current.get(questionId) === savePromise) {
            pendingSavesRef.current.delete(questionId);
          }

          const hasPendingSaves = pendingSavesRef.current.size > 0;
          setSaving(hasPendingSaves);
          if (hasPendingSaves) setSaveStatus("saving");
        });

      pendingSavesRef.current.set(questionId, savePromise);

      return savePromise;
    },
    [attemptId]
  );

  // =====================================================
  // UPDATE JAWABAN
  // =====================================================

  const updateAnswer = (questionId, payload) => {
    if (finishingRef.current || finished) return;

    const next = {
      ...answersRef.current,
      [questionId]: payload,
    };

    answersRef.current = next;
    setAnswers(next);

    persistAnswer(questionId, payload).catch(() => {});
  };

  const chooseSingle = (optionCode) => {
    if (!question || finished || finishingRef.current) return;

    updateAnswer(question.question_id, {
      option_codes: [optionCode],
      category_answers: {},
    });
  };

  const toggleMultiple = (optionCode) => {
    if (!question || finished || finishingRef.current) return;

    const currentPayload = normalizePayload(
      answersRef.current[question.question_id]
    );

    const selected = currentPayload.option_codes;

    const nextSelected = selected.includes(optionCode)
      ? selected.filter((code) => code !== optionCode)
      : [...selected, optionCode];

    updateAnswer(question.question_id, {
      option_codes: nextSelected,
      category_answers: {},
    });
  };

  const chooseCategory = (itemNumber, category) => {
    if (!question || finished || finishingRef.current) return;

    const currentPayload = normalizePayload(
      answersRef.current[question.question_id]
    );

    const nextCategories = {
      ...currentPayload.category_answers,
      [String(itemNumber)]: category,
    };

    updateAnswer(question.question_id, {
      option_codes: [],
      category_answers: nextCategories,
    });
  };

  // =====================================================
  // REVIEW HASIL UJIAN
  // =====================================================

  const loadReview = useCallback(async (id) => {
    if (!id) return;

    setReviewLoading(true);
    setReviewError("");

    try {
      const { data, error: reviewRpcError } = await supabase.rpc(
        "get_exam_attempt_review",
        {
          p_attempt_id: id,
        }
      );

      if (reviewRpcError) throw reviewRpcError;
      if (!data) throw new Error("Data review belum tersedia.");

      setReview(data);
      return data;
    } catch (err) {
      setReviewError(
        err?.message || "Rincian hasil ujian belum berhasil dimuat."
      );
    } finally {
      setReviewLoading(false);
    }
  }, []);

  // =====================================================
  // SIMPAN HASIL SESI
  // =====================================================

  const saveSessionResult = useCallback(
    (data, reviewData) => {
      // Hasil tugas tersimpan di database; jangan menimpa cache simulasi mandiri.
      if (assignmentId) return;
      const currentConfig = getExamConfig();
      const currentSubjects = normalizeSubjects(currentConfig);
      const index = Number(currentConfig.currentSubjectIndex || 0);

      const sessionResult = {
        simulationId:
          currentConfig.simulationId || examInfo.simulationId,
        subject: examInfo.subject,
        grade: examInfo.grade,
        subjectIndex: index,
        totalSubjects: currentSubjects.length,
        attemptId,
        score: Number(data?.score ?? 0),
        totalQuestions: Number(data?.total_questions ?? questions.length),
        correctAnswers: Number(data?.correct_answers ?? 0),
        incorrectOrUnanswered: Number(
          data?.incorrect_or_unanswered ?? 0
        ),
        answeredCount,
        result: data,
        review: reviewData || null,
        completedAt: new Date().toISOString(),
      };

      const previousResults = getSimulationResults();

      const updatedResults = [
        ...previousResults.filter(
          (item) => item.subjectIndex !== index
        ),
        sessionResult,
      ].sort((a, b) => a.subjectIndex - b.subjectIndex);

      sessionStorage.setItem(
        "tryout-simulation-results",
        JSON.stringify(updatedResults)
      );

      sessionStorage.setItem(
        "tryout-exam-result",
        JSON.stringify(data)
      );
    },
    [answeredCount, attemptId, assignmentId, examInfo, questions.length]
  );

  // Kompetensi dihitung atomik oleh RPC submit, bukan diulang di client.

  // =====================================================
  // MENYELESAIKAN SESI
  // =====================================================

  const finishExam = useCallback(async () => {
    if (!attemptId || finishingRef.current || finished) return;

    finishingRef.current = true;
    setIsFinishing(true);
    setSaving(true);
    setError("");

    try {
      // Pastikan semua jawaban yang sedang dikirim selesai
      // sebelum database menerima perintah submit.
      await Promise.all([...pendingSavesRef.current.values()]);

      const submitRpc =
        attemptTypeRef.current === "TRYOUT"
          ? "submit_tka_attempt"
          : attemptTypeRef.current === "EXERCISE" || attemptTypeRef.current === "ASSIGNMENT" || attemptTypeRef.current === "ASSESSMENT"
            ? "submit_exercise_attempt"
            : "submit_exam_attempt";
      const { data, error: submitError } = await supabase.rpc(submitRpc, {
        p_attempt_id: attemptId,
      });

      if (submitError) throw submitError;

      saveSubjectOverallScore(data?.subject, data?.overall_score);
      setResult(data);
      setFinished(true);
      setShowConfirm(false);

      const reviewData = await loadReview(attemptId);

      saveSessionResult(data, reviewData);

    } catch (err) {
      finishingRef.current = false;
      setIsFinishing(false);

      setError(
        err?.message ||
          "Ujian belum berhasil diselesaikan. Silakan coba kembali."
      );
    } finally {
      setSaving(false);
    }
  }, [attemptId, finished, loadReview, saveSessionResult]);

  // =====================================================
  // LANJUT KE MATA PELAJARAN BERIKUTNYA
  // =====================================================

  const backToDashboard = useCallback(() => {
    router.push("/student");
  }, [router]);

  const nextSubject = () => {
    if (advancingRef.current) return;
    advancingRef.current = true;
    const currentConfig = getExamConfig();
    delete currentConfig.exerciseAttemptId;
    const subjectList = normalizeSubjects(currentConfig);

    const nextIndex =
      Number(currentConfig.currentSubjectIndex || 0) + 1;

    if (nextIndex >= subjectList.length) {
      router.push("/student/results");
      return;
    }

    currentConfig.currentSubjectIndex = nextIndex;

    sessionStorage.setItem(
      "tryout-exam-config",
      JSON.stringify(currentConfig)
    );

    // Reset state sesi sebelumnya.
    startedRef.current = false;
    finishingRef.current = false;
    setIsFinishing(false);
    attemptTypeRef.current = null;
    answersRef.current = {};
    pendingSavesRef.current.clear();

    setLoading(true);
    setSaving(false);
    setSaveStatus("idle");
    setError("");
    setQuestions([]);
    setAttemptId(null);
    setCurrent(0);
    setAnswers({});
    setMarked([]);
    setRemaining(3600);
    setUntimed(true);
    setFinished(false);
    setShowConfirm(false);
    setNavigationWarning(false);
    setResult(null);
    setReview(null);
    setReviewError("");
    setShowReview(false);

    startExam(subjectList[nextIndex]);
  };

  // =====================================================
  // PENGAMAN NAVIGASI SAAT UJIAN AKTIF
  // =====================================================

  useEffect(() => {
    if (!attemptId || finished) return;

    const lockState = { tkaExamLock: attemptId };

    // Tambahkan satu entri history untuk menahan tombol Back.
    window.history.pushState(
      lockState,
      "",
      window.location.href
    );

    const handlePopState = () => {
      // Ketika tombol Back ditekan, kembalikan history ke halaman CBT.
      window.history.pushState(
        lockState,
        "",
        window.location.href
      );

      setNavigationWarning(true);
    };

    const handleBeforeUnload = (event) => {
      event.preventDefault();

      event.returnValue =
        "Ujian masih berlangsung. Jika meninggalkan halaman, sesi tetap berjalan.";

      return event.returnValue;
    };

    window.addEventListener("popstate", handlePopState);
    window.addEventListener("beforeunload", handleBeforeUnload);

    return () => {
      window.removeEventListener("popstate", handlePopState);
      window.removeEventListener("beforeunload", handleBeforeUnload);
    };
  }, [attemptId, finished]);

  // =====================================================
  // TIMER
  // =====================================================

  const isTimeExpired = !untimed && remaining <= 0;
  const timerWarning = !untimed && remaining > 0 && remaining <= 300;
  const timerCritical = !untimed && remaining > 0 && remaining <= 60;

  useEffect(() => {
    if (loading || finished || !attemptId || untimed) return;

    if (isTimeExpired) {
      const timer = setTimeout(() => finishExam(), 0);
      return () => clearTimeout(timer);
    }

    const timer = setInterval(() => {
      setRemaining((previous) => {
        if (previous <= 1) {
          clearInterval(timer);
          return 0;
        }

        return previous - 1;
      });
    }, 1000);

    return () => clearInterval(timer);
  }, [loading, finished, attemptId, isTimeExpired, finishExam, untimed]);

  // =====================================================
  // TANDA RAGU-RAGU
  // =====================================================

  const toggleMark = () => {
    if (finishingRef.current || finished) return;

    setMarked((previous) =>
      previous.includes(current)
        ? previous.filter((n) => n !== current)
        : [...previous, current]
    );
  };

  // =====================================================
  // REVIEW JAWABAN
  // =====================================================

  const reviewQuestions = review?.questions || [];
  const reviewAttemptType = String(
    review?.attempt_type || result?.attempt_type || examInfo.attemptType || (assignmentId ? "ASSIGNMENT" : "EXERCISE")
  ).toUpperCase();
  const reviewTitle =
    reviewAttemptType === "TRYOUT"
      ? "Review Hasil Simulasi TKA"
      : reviewAttemptType === "ASSIGNMENT"
        ? "Review Hasil Tugas Sekolah"
        : reviewAttemptType === "ASSESSMENT"
          ? "Review Hasil Penilaian Awal"
          : "Review Hasil Latihan Soal";

  useEffect(() => {
    const navigation = document.getElementById("review-question-navigation");
    if (!showReview || !navigation) return undefined;

    const observer = new IntersectionObserver(
      ([entry]) => setReviewNavigationPassed(!entry.isIntersecting),
      { threshold: 0.1 }
    );
    observer.observe(navigation);
    return () => observer.disconnect();
  }, [showReview, review]);


  // =====================================================
  // LOADING
  // =====================================================

  if (loading) return <PageLoading />;

  // =====================================================
  // ERROR MEMULAI UJIAN
  // =====================================================

  if (error && !questions.length) {
    return (
      <main className="min-h-screen grid place-items-center bg-slate-100 p-5 text-slate-800">
        <section className="w-full max-w-xl rounded-2xl bg-white p-7 shadow-sm">
          <h1 className="text-xl font-extrabold text-slate-900">
            Sesi ujian belum dapat dimulai
          </h1>

          <p className="mt-3 rounded-lg bg-red-50 p-4 text-sm leading-6 text-red-700">
            {error}
          </p>

          <p className="mt-3 text-sm text-slate-500">
            Periksa status akses melalui halaman utama. Untuk sesi yang sudah dimulai, buka riwayat hasil dan lanjutkan sesi yang masih berjalan.
          </p>

          <button
            onClick={() => router.push("/student")}
            className="mt-5 rounded-lg bg-blue-700 px-5 py-3 font-bold text-white"
          >
            Kembali ke Dashboard
          </button>
        </section>
      </main>
    );
  }

  // =====================================================
  // HASIL SESI MATA PELAJARAN
  // =====================================================

  if (finished) {
    return (
      <main className="min-h-screen bg-slate-100 px-4 py-8 text-slate-800">
        <div className="mx-auto max-w-4xl">
          <section className="rounded-2xl bg-white p-6 text-center shadow-sm sm:p-8">
            <div className="text-5xl text-green-600">✓</div>

            <h1 className="mt-4 text-2xl font-extrabold text-slate-900">
              Sesi Mata Pelajaran Selesai
            </h1>

            <div className="mt-5 rounded-xl bg-blue-50 p-4">
              <p className="text-sm font-bold text-blue-700">
                {examInfo.subject}
              </p>
              <p className="mt-1 text-xs text-slate-500">
                Kelas {examInfo.grade} · Sesi{" "}
                {examInfo.subjectIndex + 1} dari {examInfo.totalSubjects}
              </p>
            </div>

            <div className="mt-7 rounded-2xl bg-blue-50 p-6">
              <p className="text-sm font-semibold text-blue-700">
                NILAI AKHIR
              </p>
              <p className="mt-2 text-6xl font-black text-blue-700">
                {Number(result?.score ?? 0).toFixed(2)}
              </p>
              <p className="mt-2 text-xs text-slate-500">
                Skala nilai 0–100 · Penilaian system
              </p>
            </div>

            <div className="mt-5 grid grid-cols-2 gap-3 sm:grid-cols-4">
              <div className="rounded-xl bg-slate-50 p-4">
                <p className="text-xs text-slate-500">Total Soal</p>
                <p className="mt-1 text-2xl font-bold">
                  {result?.total_questions ?? questions.length}
                </p>
              </div>

              <div className="rounded-xl bg-green-50 p-4">
                <p className="text-xs text-green-700">Benar</p>
                <p className="mt-1 text-2xl font-bold text-green-700">
                  {result?.correct_answers ?? 0}
                </p>
              </div>

              <div className="rounded-xl bg-red-50 p-4">
                <p className="text-xs text-red-700">Salah</p>
                <p className="mt-1 text-2xl font-bold text-red-700">
                  {result?.incorrect_or_unanswered ?? 0}
                </p>
              </div>

              <div className="rounded-xl bg-slate-50 p-4">
                <p className="text-xs text-slate-500">Terjawab</p>
                <p className="mt-1 text-2xl font-bold">
                  {answeredCount}
                </p>
              </div>
            </div>

            <button
              onClick={() => {
                setReviewNavigationPassed(false);
                setShowReview((value) => !value);
              }}
              className="mt-6 w-full rounded-lg bg-green-700 px-7 py-3 font-bold text-white hover:bg-green-800"
            >
              {showReview
                ? "Tutup Rincian Jawaban"
                : "Lihat Rincian Jawaban"}
            </button>

            {reviewLoading && (
              <p className="mt-5 text-sm text-slate-500">
                Mengambil rincian jawaban…
              </p>
            )}

            {reviewError && (
              <div className="mt-5 rounded-lg bg-red-50 p-4 text-left text-sm text-red-700">
                <strong>Review belum tersedia.</strong>
                <p className="mt-1">{reviewError}</p>
                <button
                  onClick={() => loadReview(attemptId)}
                  className="mt-3 rounded-lg bg-red-700 px-4 py-2 font-bold text-white"
                >
                  Coba Muat Ulang
                </button>
              </div>
            )}
          </section>

          {showReview && review && (
            <section className="mt-6 space-y-5">
              <QuestionNavigation
                id="review-question-navigation"
                title={reviewTitle}
                questions={reviewQuestions}
                renderItem={(item, index) => (
                  <a
                    href={`#review-question-${index + 1}`}
                    className={`grid h-9 w-9 place-items-center rounded-lg border text-sm font-bold transition hover:scale-105 ${
                      item.is_correct === true ? "border-green-300 bg-green-100 text-green-700" : item.is_correct === false ? "border-red-300 bg-red-100 text-red-700" : "border-slate-200 bg-slate-100 text-slate-600"
                    }`}
                  >
                    {item.question_order || index + 1}
                  </a>
                )}
              />
              <QuestionReviewList
                questions={reviewQuestions}
                getTypeLabel={(item) => getTypeLabel(normalizeType(item.question_type))}
              />
            </section>
          )}

          {showReview && reviewQuestions.length > 0 && (
            <button
              type="button"
              aria-label="Kembali ke navigasi soal"
              disabled={!reviewNavigationPassed}
              onClick={() =>
                document
                  .getElementById("review-question-navigation")
                  ?.scrollIntoView({ behavior: "smooth", block: "start" })
              }
              className={`fixed bottom-5 left-auto right-5 z-[100] grid h-12 w-12 place-items-center rounded-full bg-blue-700 text-xl font-bold text-white shadow-lg hover:bg-blue-800 lg:left-[calc(50%+32rem+0.75rem)] lg:right-auto ${
                reviewNavigationPassed
                  ? "bg-blue-700 hover:bg-blue-800"
                  : "cursor-not-allowed bg-slate-300 opacity-50"
              }`}
            >
              ↑
            </button>
          )}

          <div className="mt-6 flex flex-col gap-3 sm:flex-row">
            {hasNextSubject ? (
              <button
                onClick={nextSubject}
                className="flex-1 rounded-lg bg-blue-700 px-7 py-3 font-bold text-white hover:bg-blue-800"
              >
                Lanjut ke Mata Pelajaran Berikutnya →
              </button>
            ) : (
              <button
                onClick={backToDashboard}
                className="flex-1 rounded-lg bg-slate-700 px-7 py-3 font-bold text-white hover:bg-slate-800"
              >
                Kembali ke Halaman Utama
              </button>
            )}
          </div>
        </div>
      </main>
    );
  }

  // =====================================================
  // HALAMAN CBT
  // =====================================================

  if (!question) return null;

  const currentPayload = normalizePayload(
    answers[question.question_id]
  );

  const categoryOptions = getCategoryOptions(
    question.category_items
  );

  return (
    <main className="min-h-screen bg-slate-100 text-slate-800">
      {navigationWarning && (
        <div className="fixed inset-0 z-[60] flex items-center justify-center bg-black/10 p-4">
          <div className="w-full max-w-lg rounded-xl border border-amber-300 bg-amber-50 p-4 text-sm text-amber-900 shadow-lg">
          <p className="font-bold">Ujian masih berlangsung</p>
          <p className="mt-1">
            Tombol Back tidak mengakhiri ujian. Sesi dan waktu ujian tetap
            berjalan. Gunakan tombol Selesai jika memang ingin mengakhiri ujian.
          </p>
          <button
            type="button"
            onClick={() => setNavigationWarning(false)}
            className="mt-3 rounded-lg bg-amber-700 px-3 py-2 text-xs font-bold text-white"
          >
            Mengerti
          </button>
          </div>
        </div>
      )}
 <header className="sticky top-0 z-40 border-b border-slate-200 bg-white">
   <div className="mx-auto grid max-w-7xl grid-cols-[1fr_auto] items-center gap-3 px-4 py-3 sm:grid-cols-[minmax(0,1fr)_auto_minmax(0,1fr)]">
          <div className="col-span-2 flex min-w-0 items-center gap-3 sm:col-span-1">
            <BrandLogo className="h-20 w-25 shrink-0" />
          <div id="logo-text">
            <h1 className="text-lg font-extrabold text-slate-900">
              TKA <span className="text-blue-700">TryOut</span>
            </h1>
            <p className="text-xs text-slate-500">
              {examInfo.subject} · Kelas {examInfo.grade}
            </p>
            <p className="text-xs text-slate-400">
              Sesi {examInfo.subjectIndex + 1} dari{" "}
              {examInfo.totalSubjects}
            </p>
          </div>
          </div>

          <div className="flex justify-start sm:justify-center" aria-live="polite">
          {!untimed ? (<div
            className={`rounded-lg border px-4 py-2 text-center ${
              timerCritical
                ? "border-red-300 bg-red-50"
                : timerWarning
                  ? "border-amber-300 bg-amber-50"
                  : "border-slate-200"
            }`}
          >
            <p className="text-[10px] font-bold uppercase text-slate-500">
              Sisa Waktu
            </p>
            <p
              role="timer"
              aria-live="off"
              aria-label="Sisa waktu ujian"
              className={`font-mono text-xl font-extrabold ${
                timerCritical
                  ? "animate-pulse text-red-700"
                  : timerWarning
                    ? "text-amber-700"
                    : "text-blue-700"
              }`}
            >
              {formatTime(remaining)}
            </p>
            {timerCritical && (
              <p
                role="status"
                aria-live="assertive"
                className="mt-1 max-w-[10rem] text-[10px] font-bold leading-4 text-red-700"
              >
                Waktu hampir habis. Ujian akan dikirim otomatis.
              </p>
            )}
            {timerWarning && !timerCritical && (
              <p
                role="status"
                aria-live="polite"
                className="mt-1 max-w-[10rem] text-[10px] font-semibold leading-4 text-amber-700"
              >
                Sisa waktu kurang dari 5 menit.
              </p>
            )}
          </div>) : (
            <div className="rounded-lg border border-slate-200 px-4 py-2 text-center">
              <p className="text-xs font-bold text-slate-600 sm:text-sm">
                Tidak Ada Timer
              </p>
            </div>
          )}
          </div>

          <div className="flex items-center justify-end gap-2">
          <button
            type="button"
            onClick={toggleTheme}
            aria-label={theme === "dark" ? "Mode Terang" : "Mode Gelap"}
            className="rounded-lg border border-slate-200 bg-white p-2 text-slate-700 hover:bg-slate-50"
          >
            {theme === "dark" ? <Sun size={18} aria-hidden="true" /> : <Moon size={18} aria-hidden="true" />}
          </button>
          <button
            onClick={() => setShowConfirm(true)}
            disabled={isFinishing || saving}
            className="rounded-lg bg-red-600 px-4 py-2 text-sm font-bold text-white hover:bg-red-700 disabled:opacity-50"
          >
            Selesai
          </button>
          </div>
        </div>
      </header>

      {examInfo.resumed && (
        <div className="mx-auto mt-4 max-w-7xl px-4 lg:px-6">
          <div className="rounded-lg border border-blue-200 bg-blue-50 px-4 py-3 text-sm text-blue-800">
            <strong>Sesi ujian dipulihkan.</strong> Kamu melanjutkan sesi ujian
            sebelumnya. Jawaban yang tersimpan dimuat kembali. Sisa waktu mengikuti batas akhir sesi.
          </div>
        </div>
      )}

      <div className="mx-auto grid max-w-7xl gap-5 p-4 lg:grid-cols-[1fr_290px] lg:p-6">
        <section className="rounded-xl border border-slate-200 bg-white p-5 shadow-sm sm:p-7">
          {error && (
            <p className="mb-4 rounded-lg bg-red-50 p-3 text-sm text-red-700">
              {error}
            </p>
          )}

          {saveStatus === "saving" && (
            <p
              role="status"
              aria-live="polite"
              className="mb-4 rounded-lg bg-blue-50 p-3 text-xs font-semibold text-blue-700"
            >
              Menyimpan jawaban ke server…
            </p>
          )}

          {saveStatus === "saved" && !saving && (
            <p
              role="status"
              aria-live="polite"
              className="mb-4 rounded-lg bg-green-50 p-3 text-xs font-semibold text-green-700"
            >
              Jawaban tersimpan.
            </p>
          )}

          {saveStatus === "error" && !saving && (
            <p
              role="status"
              aria-live="assertive"
              className="mb-4 rounded-lg bg-red-50 p-3 text-xs font-semibold text-red-700"
            >
              Jawaban gagal tersimpan. Periksa koneksi lalu pilih jawaban lagi
              untuk mencoba kembali.
            </p>
          )}

          <div className="flex flex-wrap items-center justify-between gap-3 border-b border-slate-200 pb-4">
            <div>
              <p className="text-xs font-bold uppercase tracking-wide text-blue-700">
                {question.subject}
              </p>
              <h2 className="mt-1 text-lg font-bold">
                Soal Nomor {current + 1}
              </h2>
            </div>

            <span className="rounded-md bg-blue-50 px-3 py-2 text-xs font-semibold text-blue-700">
              {getTypeLabel(question.type)}
            </span>
          </div>

          {question.stimulus && (
            <div className="mt-6 rounded-lg bg-slate-50 p-4 text-sm leading-7 text-slate-700">
              <LearningMaterial value={question.stimulus} />
            </div>
          )}

          <div className="mt-6 text-base font-semibold leading-8 text-slate-900">
            <LearningMaterial value={question.question} />
          </div>

          {/* PILIHAN GANDA TUNGGAL */}

          {question.type === "PG_TUNGGAL" && (
            <div className="mt-6 space-y-3">

              {question.options.map((option) => {
                const active =
                  currentPayload.option_codes.includes(option.code);

                return (
                  <button
                    key={option.code}
                    disabled={isFinishing}
                    onClick={() => chooseSingle(option.code)}
                    className={`flex w-full items-start gap-4 rounded-lg border p-4 text-left transition ${
                      active
                        ? "border-blue-600 bg-blue-50"
                        : "border-slate-200 hover:border-blue-300"
                    }`}
                  >
                    <span
                      className={`flex h-8 w-8 shrink-0 items-center justify-center rounded-full text-sm font-bold ${
                        active
                          ? "bg-blue-700 text-white"
                          : "bg-slate-100 text-slate-700"
                      }`}
                    >
                      {option.code}
                    </span>
                    <div className="choice-media min-w-0 flex-1 pt-1 text-sm leading-6">
                      <LearningMaterial value={option.text} />
                    </div>
                  </button>
                );
              })}
            </div>
          )}

          {/* PILIHAN GANDA KOMPLEKS */}

          {question.type === "PGK_MA" && (
            <div className="mt-6 space-y-3">

              {question.options.map((option) => {
                const active =
                  currentPayload.option_codes.includes(option.code);

                return (
                  <button
                    key={option.code}
                    disabled={isFinishing}
                    onClick={() => toggleMultiple(option.code)}
                    className={`flex w-full items-start gap-4 rounded-lg border p-4 text-left transition ${
                      active
                        ? "border-blue-600 bg-blue-50"
                        : "border-slate-200 hover:border-blue-300"
                    }`}
                  >
                    <span
                      className={`flex h-6 w-6 shrink-0 items-center justify-center rounded border text-sm font-bold ${
                        active
                          ? "border-blue-700 bg-blue-700 text-white"
                          : "border-slate-300 bg-white"
                      }`}
                    >
                      {active ? "✓" : ""}
                    </span>
                    <span className="text-sm font-bold">
                      {option.code}.
                    </span>
                    <div className="choice-media min-w-0 flex-1 text-sm leading-6">
                      <LearningMaterial value={option.text} />
                    </div>
                  </button>
                );
              })}

              <p className="text-xs text-slate-500">
                Dipilih: {currentPayload.option_codes.length} jawaban
              </p>
            </div>
          )}

          {/* PILIHAN GANDA KATEGORI */}

          {question.type === "PGK_KATEGORI" && (
            <div className="mt-6 space-y-4">

              {question.category_items.length === 0 && (
                <p className="rounded-lg bg-red-50 p-4 text-sm text-red-700">
                  Data pernyataan untuk soal kategori belum tersedia.
                </p>
              )}

              {question.category_items.map((item) => {
                const number = String(item.item_number);
                const selectedCategory =
                  currentPayload.category_answers[number] || "";
                const itemOptions = getCategoryOptions([item]);
                const optionsToRender =
                  itemOptions.length > 0
                    ? itemOptions
                    : categoryOptions.length > 0
                      ? categoryOptions
                      : ["BENAR", "SALAH"];
                const gridColsClass =
                  optionsToRender.length === 3
                    ? "grid-cols-1 sm:grid-cols-3"
                    : optionsToRender.length >= 4
                      ? "grid-cols-2 sm:grid-cols-4"
                      : "grid-cols-2";

                return (
                  <div
                    key={number}
                    className="rounded-xl border border-slate-200 bg-white p-4 transition"
                  >
                    <div className="flex items-start gap-1.5 text-sm font-semibold leading-6 text-slate-900">
                      <span className="shrink-0">{item.item_number}.</span>
                      <div className="choice-media min-w-0 flex-1">
                        <LearningMaterial value={item.item_text} />
                      </div>
                    </div>

                    <div className={`mt-4 grid gap-3 ${gridColsClass}`}>
                      {optionsToRender.map((category) => {
                        const normalizedCategory = category.trim().toUpperCase();
                        const active =
                          selectedCategory.trim().toUpperCase() ===
                          normalizedCategory;
                        const isNegative = [
                          "SALAH",
                          "TIDAK",
                          "TIDAK SESUAI",
                          "TIDAK SETUJU",
                          "FALSE",
                        ].includes(normalizedCategory);

                        return (
                          <label
                            key={category}
                            className={`flex cursor-pointer items-center justify-center gap-3 rounded-lg border px-4 py-3 transition ${
                              active
                                ? isNegative
                                  ? "border-red-500 bg-red-50 text-red-800"
                                  : "border-green-600 bg-green-50 text-green-800"
                                : "border-slate-200 bg-white text-slate-600 hover:border-slate-400"
                            }`}
                          >
                            <input
                              type="radio"
                              name={`category-${question.question_id}-${number}`}
                              value={category}
                              checked={active}
                              disabled={isFinishing}
                              onChange={() =>
                                chooseCategory(number, category)
                              }
                              className={`h-4 w-4 ${
                                isNegative
                                  ? "accent-red-600"
                                  : "accent-green-600"
                              }`}
                            />

                            <span className="text-sm font-bold">
                              {category}
                            </span>
                          </label>
                        );
                      })}
                    </div>
                  </div>
                );
              })}

              <p className="text-xs text-slate-500">
                Terisi:{" "}
                {Object.keys(currentPayload.category_answers).length} dari{" "}
                {question.category_items.length} pernyataan
              </p>
            </div>
          )}

          <div className="mt-8 flex items-center justify-between gap-2 border-t border-slate-200 pt-5 sm:gap-3">
            <button
              aria-pressed={marked.includes(current)}
              onClick={toggleMark}
              className={`whitespace-nowrap rounded-lg border px-3 py-2.5 text-xs font-semibold sm:px-4 sm:py-3 sm:text-sm ${
                marked.includes(current)
                  ? "border-amber-400 bg-amber-50 text-amber-800"
                  : "border-slate-200 text-slate-600"
              }`}
            >
              {marked.includes(current)
                ? "★ Ditandai"
                : "☆ Tandai Ragu-ragu"}
            </button>

            <div className="flex shrink-0 items-center gap-2">
              <button
                type="button"
                aria-label="Sebelumnya"
                disabled={current === 0}
                onClick={() => setCurrent((value) => value - 1)}
                className="rounded-lg bg-blue-700 px-3.5 py-2.5 text-sm font-bold text-white hover:bg-blue-800 disabled:opacity-40 sm:px-5 sm:py-3"
              >
                <span aria-hidden="true">←</span>
                <span className="hidden sm:inline"> Sebelumnya</span>
              </button>

              {current < questions.length - 1 ? (
                <button
                  type="button"
                  aria-label="Berikutnya"
                  onClick={() => setCurrent((value) => value + 1)}
                  className="rounded-lg bg-blue-700 px-3.5 py-2.5 text-sm font-bold text-white hover:bg-blue-800 sm:px-5 sm:py-3"
                >
                  <span className="hidden sm:inline">Berikutnya </span>
                  <span aria-hidden="true">→</span>
                </button>
              ) : (
                <button
                  onClick={() => setShowConfirm(true)}
                  className="whitespace-nowrap rounded-lg bg-blue-700 px-3.5 py-2.5 text-xs font-bold text-white sm:px-5 sm:py-3 sm:text-sm"
                >
                  Selesai Sesi
                </button>
              )}
            </div>
          </div>
        </section>

        {/* NAVIGASI SOAL */}

        <aside className="h-fit rounded-xl border border-slate-200 bg-white p-5 shadow-sm">
          <h3 className="font-bold text-slate-900">Navigasi Soal</h3>

          <div className="mt-4 grid grid-cols-5 gap-2">
            {questions.map((item, index) => {
              const answered = hasAnswer(
                answers[item.question_id],
                item.type,
                item.category_items?.length
              );

              return (
                <button
                  key={item.question_id}
                  aria-current={current === index ? "step" : undefined}
                  aria-label={`Soal ${index + 1}, ${answered ? "sudah dijawab" : "belum dijawab"}${marked.includes(index) ? ", ditandai ragu-ragu" : ""}`}
                  onClick={() => setCurrent(index)}
                  className={`relative h-11 rounded-lg border text-sm font-bold ${
                    current === index
                      ? "border-blue-700 bg-blue-700 text-white"
                      : answered
                      ? "border-green-300 bg-green-50 text-green-700"
                      : "border-slate-200 text-slate-600"
                  }`}
                >
                  {index + 1}
                  {marked.includes(index) && (
                    <span className="absolute -right-1 -top-1 h-3 w-3 rounded-full bg-amber-500" />
                  )}
                </button>
              );
            })}
          </div>

          <div className="mt-6 space-y-3 border-t border-slate-200 pt-5 text-xs text-slate-600">
            <div className="flex items-center gap-2">
              <span className="h-3 w-3 rounded bg-blue-700" />
              Soal aktif
            </div>
            <div className="flex items-center gap-2">
              <span className="h-3 w-3 rounded bg-green-500" />
              Sudah dijawab
            </div>
            <div className="flex items-center gap-2">
              <span className="h-3 w-3 rounded bg-amber-500" />
              Ditandai ragu-ragu
            </div>
          </div>

          <div className="mt-6 rounded-lg bg-slate-50 p-4">
            <p className="text-xs text-slate-500">Progres pengerjaan</p>
            <p className="mt-1 text-xl font-extrabold text-slate-900">
              {answeredCount}/{questions.length}
            </p>
            <p
              role="status"
              aria-live="polite"
              className={`mt-1 text-xs ${
                saveStatus === "error"
                  ? "font-semibold text-red-700"
                  : saveStatus === "saved"
                    ? "font-semibold text-green-700"
                    : "text-slate-500"
              }`}
            >
              {saveStatus === "saving"
                ? "Menyimpan jawaban…"
                : saveStatus === "error"
                  ? "Gagal tersimpan"
                  : saveStatus === "saved"
                    ? "Tersimpan"
                    : "Jawaban tersimpan otomatis"}
            </p>
          </div>
        </aside>
      </div>

      {/* KONFIRMASI AKHIR SESI */}

      {showConfirm && (
        <dialog
          ref={confirmDialogRef}
          aria-labelledby="finish-dialog-title"
          aria-describedby="finish-dialog-description"
          onCancel={(event) => {
            if (saving) event.preventDefault();
            else setShowConfirm(false);
          }}
          className="fixed inset-0 m-auto max-h-[90dvh] w-[calc(100%-2rem)] max-w-md overflow-y-auto rounded-xl bg-white p-0 shadow-xl backdrop:bg-black/50"
        >
          <div className="p-6">
            <h3 id="finish-dialog-title" className="text-xl font-extrabold text-slate-900">
              Akhiri Sesi Ujian?
            </h3>

            <p id="finish-dialog-description" className="mt-3 text-sm leading-6 text-slate-600">
              Kamu telah menjawab {answeredCount} dari{" "}
              {questions.length} soal untuk mata pelajaran{" "}
              <strong>{examInfo.subject}</strong>.
              Setelah diakhiri, jawaban tidak dapat diubah.
            </p>

            {saving && (
              <p className="mt-3 rounded-lg bg-blue-50 p-3 text-xs text-blue-700">
                Sistem sedang menyimpan jawaban. Mohon tunggu sebelum
                mengakhiri ujian.
              </p>
            )}

            <div className="mt-6 flex justify-end gap-3">
              <button
                disabled={saving}
                onClick={() => setShowConfirm(false)}
                className="rounded-lg border border-slate-200 px-4 py-2 text-sm font-bold disabled:opacity-50"
              >
                Kembali
              </button>

              <button
                disabled={saving}
                onClick={finishExam}
                className="rounded-lg bg-red-600 px-4 py-2 text-sm font-bold text-white disabled:opacity-50"
              >
                {saving ? "Memproses…" : "Ya, Akhiri"}
              </button>
            </div>
          </div>
        </dialog>
      )}
    </main>
  );
}

export default function ChallengePage() {
  return (
    <TryoutAccessGuard>
    <Suspense fallback={<PageLoading />}>
      <ChallengeContent />
    </Suspense>
    </TryoutAccessGuard>
  );
}
