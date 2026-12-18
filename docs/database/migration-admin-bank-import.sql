-- Import Bank Soal (.xlsx template v2) untuk halaman /admin/bank/import.
-- Menambahkan kolom batch_code pada public.questions serta RPC public.admin_bank_import.
-- Jalankan di Supabase SQL Editor.

BEGIN;
SET LOCAL lock_timeout = '5s';

ALTER TABLE public.questions
  ADD COLUMN IF NOT EXISTS batch_code text;

ALTER TABLE public.question_import_batches
  ADD COLUMN IF NOT EXISTS update_existing boolean NOT NULL DEFAULT false;

CREATE INDEX IF NOT EXISTS idx_questions_batch_code
  ON public.questions (batch_code)
  WHERE batch_code IS NOT NULL;

CREATE OR REPLACE FUNCTION public.admin_bank_import(
  p_action text,
  p_payload jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
SET lock_timeout = '5s'
SET statement_timeout = '120s'
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_batch_id uuid;
  v_batch_code text;
  v_file_name text;
  v_rows jsonb;
  v_row jsonb;
  v_opt jsonb;
  v_cat jsonb;
  v_total integer := 0;
  v_valid integer := 0;
  v_errors integer := 0;
  v_imported integer := 0;
  v_row_num integer := 0;
  v_subject public.subjects%ROWTYPE;
  v_stimulus_id uuid;
  v_stimulus_code text;
  v_stimulus_type text;
  v_question_id uuid;
  v_version_id uuid;
  v_status text;
  v_type text;
  v_difficulty text;
  v_level text;
  v_grade smallint;
  v_school_type text;
  v_estimate numeric;
  v_fingerprint text;
  v_available boolean;
  v_subjects jsonb;
  v_batches jsonb;
  v_batch_rows jsonb;
  v_deleted_questions integer := 0;
  v_update_existing boolean := false;
  v_existing_question public.questions%ROWTYPE;
  v_prev_stimulus_id uuid;
  v_next_version integer := 1;
BEGIN
  IF v_user IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.profiles pr
    JOIN auth.users u ON u.id = pr.id
    WHERE pr.id = v_user
      AND pr.account_type = 'ADMIN'
      AND pr.account_status = 'active'
      AND u.email_confirmed_at IS NOT NULL
      AND u.deleted_at IS NULL
      AND (u.banned_until IS NULL OR u.banned_until <= now())
  ) THEN
    RAISE EXCEPTION 'Hanya akun ADMIN aktif yang dapat mengakses import bank soal.' USING ERRCODE = '42501';
  END IF;

  IF NOT (
    coalesce(private.is_super_admin(), false)
    OR coalesce(private.has_admin_permission('bank_soal.import'), false)
    OR coalesce(private.has_admin_permission('bank_soal.edit'), false)
  ) THEN
    RAISE EXCEPTION 'Izin bank_soal.import diperlukan.' USING ERRCODE = '42501';
  END IF;

  IF p_action = 'metadata' THEN
    SELECT coalesce(jsonb_agg(
      jsonb_build_object(
        'id', s.id,
        'subject_code', s.subject_code,
        'name', s.name,
        'education_level_id', s.education_level_id,
        'grade', e.grade
      ) ORDER BY s.education_level_id, s.name
    ), '[]'::jsonb)
    INTO v_subjects
    FROM public.subjects s
    LEFT JOIN public.education_levels e ON lower(e.id) = lower(s.education_level_id)
    WHERE s.is_active = true;

    SELECT coalesce(jsonb_agg(
      jsonb_build_object(
        'id', b.id,
        'batch_code', b.batch_code,
        'file_name', b.file_name,
        'source_type', b.source_type,
        'total_rows', b.total_rows,
        'valid_rows', b.valid_rows,
        'error_rows', b.error_rows,
        'imported_rows', b.imported_rows,
        'batch_status', b.batch_status,
        'update_existing', b.update_existing,
        'notes', b.notes,
        'template_version', b.template_version,
        'started_at', b.started_at,
        'completed_at', b.completed_at,
        'created_at', b.created_at
      ) ORDER BY b.created_at DESC
    ), '[]'::jsonb)
    INTO v_batches
    FROM (
      SELECT *
      FROM public.question_import_batches
      ORDER BY created_at DESC
      LIMIT 30
    ) b;

    RETURN jsonb_build_object(
      'subjects', v_subjects,
      'batches', v_batches
    );
  END IF;

  IF p_action = 'check_batch' THEN
    v_batch_code := nullif(btrim(coalesce(p_payload->>'batch_code', '')), '');
    IF v_batch_code IS NULL THEN
      RETURN jsonb_build_object('batch_code', '', 'available', false, 'message', 'batch_code wajib diisi.');
    END IF;

    v_available := NOT EXISTS (
      SELECT 1 FROM public.question_import_batches WHERE lower(batch_code) = lower(v_batch_code)
    ) AND NOT EXISTS (
      SELECT 1 FROM public.questions WHERE lower(batch_code) = lower(v_batch_code)
    );

    RETURN jsonb_build_object(
      'batch_code', v_batch_code,
      'available', v_available,
      'message', CASE WHEN v_available THEN 'batch_code tersedia.' ELSE 'batch_code sudah digunakan.' END
    );
  END IF;

  IF p_action = 'batch_rows' THEN
    v_batch_id := (p_payload->>'batch_id')::uuid;
    SELECT coalesce(jsonb_agg(
      jsonb_build_object(
        'id', r.id,
        'source_row_number', r.source_row_number,
        'source_key', r.source_key,
        'validation_status', r.validation_status,
        'error_message', coalesce(
          to_jsonb(r)->>'error_message',
          to_jsonb(r)->>'validation_errors',
          r.normalized_data->>'_error'
        ),
        'imported_record_id', r.imported_record_id,
        'sheet', r.raw_data->>'_sheet',
        'question_code', coalesce(r.normalized_data->>'question_code', r.source_key),
        'subject_code', r.normalized_data->>'subject_code'
      ) ORDER BY r.source_row_number
    ), '[]'::jsonb)
    INTO v_batch_rows
    FROM (
      SELECT *
      FROM public.question_import_rows
      WHERE batch_id = v_batch_id
      ORDER BY source_row_number
      LIMIT 500
    ) r;

    RETURN jsonb_build_object('rows', v_batch_rows);
  END IF;

  IF p_action = 'import' THEN
    v_batch_code := nullif(btrim(coalesce(p_payload->>'batch_code', '')), '');
    IF v_batch_code IS NULL OR length(v_batch_code) < 2 OR length(v_batch_code) > 80 THEN
      RAISE EXCEPTION 'batch_code wajib diisi (2–80 karakter).' USING ERRCODE = '22023';
    END IF;

    IF EXISTS (SELECT 1 FROM public.question_import_batches WHERE lower(batch_code) = lower(v_batch_code))
       OR EXISTS (SELECT 1 FROM public.questions WHERE lower(batch_code) = lower(v_batch_code)) THEN
      RAISE EXCEPTION 'batch_code "%" sudah digunakan. Gunakan batch_code lain yang unik.', v_batch_code USING ERRCODE = '23505';
    END IF;

    v_rows := p_payload->'rows';
    IF jsonb_typeof(v_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(v_rows) = 0 THEN
      RAISE EXCEPTION 'Tidak ada baris soal untuk diimport.' USING ERRCODE = '22023';
    END IF;

    v_total := jsonb_array_length(v_rows);
    v_file_name := coalesce(nullif(btrim(p_payload->>'file_name'), ''), 'import-bank-soal.xlsx');
    v_update_existing := coalesce((p_payload->>'update_existing')::boolean, false);
    v_batch_id := gen_random_uuid();

    INSERT INTO public.question_import_batches (
      id, batch_code, file_name, source_type,
      total_rows, valid_rows, error_rows, imported_rows,
      batch_status, update_existing, notes, created_by, template_version, started_at
    )
    VALUES (
      v_batch_id, v_batch_code, v_file_name, 'IMPORT',
      v_total, 0, 0, 0,
      'PROCESSING', v_update_existing, coalesce(nullif(btrim(p_payload->>'notes'), ''), 'Import Bank Soal XLSX'),
      v_user, 'BANK_SOAL_V2', now()
    );

    FOR v_row IN SELECT value FROM jsonb_array_elements(v_rows) LOOP
      v_row_num := v_row_num + 1;
      BEGIN
        v_level := lower(btrim(coalesce(v_row->>'education_level_id', '')));
        v_type := upper(btrim(coalesce(v_row->>'question_type', '')));
        v_difficulty := upper(btrim(coalesce(v_row->>'difficulty', '')));
        v_status := upper(btrim(coalesce(v_row->>'question_status', 'DRAFT')));

        IF nullif(btrim(coalesce(v_row->>'question_code', '')), '') IS NULL THEN
          RAISE EXCEPTION 'ID Soal wajib diisi.';
        END IF;
        IF nullif(btrim(coalesce(v_row->>'question_text', '')), '') IS NULL THEN
          RAISE EXCEPTION 'Pertanyaan wajib diisi.';
        END IF;
        IF v_type NOT IN ('PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI') THEN
          RAISE EXCEPTION 'Bentuk soal "%" tidak valid.', v_type;
        END IF;
        IF v_difficulty NOT IN ('MUDAH', 'SEDANG', 'SULIT') THEN
          RAISE EXCEPTION 'Tingkat kesulitan "%" tidak valid.', v_difficulty;
        END IF;
        IF v_status NOT IN ('DRAFT', 'PENDING_REVIEW', 'PUBLISHED') THEN
          RAISE EXCEPTION 'Status "%" tidak valid.', v_status;
        END IF;

        SELECT s.*
        INTO v_subject
        FROM public.subjects s
        WHERE s.is_active = true
          AND lower(s.education_level_id) = v_level
          AND lower(btrim(s.name)) = lower(btrim(coalesce(v_row->>'subject_name', '')))
        LIMIT 1;

        IF NOT FOUND THEN
          RAISE EXCEPTION 'Mata pelajaran aktif tidak ditemukan untuk jenjang "%" dan mapel "%".',
            coalesce(v_row->>'education_level_id', ''), coalesce(v_row->>'subject_name', '');
        END IF;

        SELECT e.grade INTO v_grade
        FROM public.education_levels e
        WHERE lower(e.id) = lower(v_subject.education_level_id)
        LIMIT 1;

        v_grade := coalesce(
          nullif((v_row->>'grade')::smallint, 0),
          v_grade,
          CASE WHEN v_level = 'sd' THEN 6 WHEN v_level = 'smp' THEN 9 ELSE 12 END
        );
        v_school_type := coalesce(
          nullif(btrim(v_row->>'school_type'), ''),
          CASE WHEN v_level = 'sd' THEN 'SD/MI' WHEN v_level = 'smp' THEN 'SMP/MTs' ELSE 'SMA/MA' END
        );
        v_estimate := coalesce(nullif((v_row->>'estimate_minutes')::numeric, 0), 2);

        SELECT * INTO v_existing_question
        FROM public.questions
        WHERE question_code = btrim(v_row->>'question_code')
        FOR UPDATE;

        IF FOUND AND NOT v_update_existing THEN
          RAISE EXCEPTION 'ID Soal "%" sudah ada di database.', btrim(v_row->>'question_code');
        END IF;

        v_stimulus_id := NULL;
        IF nullif(btrim(coalesce(v_row->>'stimulus_text', '')), '') IS NOT NULL THEN
          v_stimulus_type := CASE
            WHEN upper(coalesce(v_row->>'stimulus_type', '')) LIKE '%TABEL%' THEN 'TABEL'
            WHEN upper(coalesce(v_row->>'stimulus_type', '')) LIKE '%GAMBAR%' THEN 'GAMBAR'
            WHEN upper(coalesce(v_row->>'stimulus_type', '')) LIKE '%CAMPURAN%' THEN 'CAMPURAN'
            ELSE 'TEKS'
          END;

          v_prev_stimulus_id := NULL;
          IF v_existing_question.id IS NOT NULL AND v_update_existing THEN
            PERFORM set_config('app.allow_stimulus_edit', '1', true);
            PERFORM set_config('app.allow_import_update', '1', true);
            SELECT qv.stimulus_id INTO v_prev_stimulus_id
            FROM public.question_versions qv
            WHERE qv.question_id = v_existing_question.id
              AND qv.stimulus_id IS NOT NULL
            ORDER BY qv.version_number DESC
            LIMIT 1;
          END IF;

          IF v_prev_stimulus_id IS NOT NULL AND v_update_existing THEN
            UPDATE public.question_stimuli
            SET stimulus_type = v_stimulus_type,
                title = coalesce(nullif(btrim(coalesce(v_row->>'stimulus_code', '')), ''), title),
                content_text = v_row->>'stimulus_text',
                source_reference = v_batch_code
            WHERE id = v_prev_stimulus_id;
            v_stimulus_id := v_prev_stimulus_id;
          ELSIF nullif(btrim(coalesce(v_row->>'stimulus_code', '')), '') IS NOT NULL THEN
            v_stimulus_code := 'IMP-' || md5(btrim(v_row->>'stimulus_code'));
            INSERT INTO public.question_stimuli (
              stimulus_code, stimulus_type, title, content_text,
              source_reference, usage_rights, stimulus_status, created_by
            )
            VALUES (
              v_stimulus_code, v_stimulus_type,
              btrim(v_row->>'stimulus_code'),
              v_row->>'stimulus_text',
              v_batch_code,
              'ORISINAL',
              'DRAFT',
              v_user
            )
            ON CONFLICT (stimulus_code) DO UPDATE
            SET stimulus_type = CASE WHEN v_update_existing THEN EXCLUDED.stimulus_type ELSE public.question_stimuli.stimulus_type END,
                title = CASE WHEN v_update_existing THEN EXCLUDED.title ELSE public.question_stimuli.title END,
                content_text = CASE WHEN v_update_existing THEN EXCLUDED.content_text ELSE public.question_stimuli.content_text END,
                source_reference = CASE WHEN v_update_existing THEN EXCLUDED.source_reference ELSE public.question_stimuli.source_reference END;

            SELECT id INTO v_stimulus_id
            FROM public.question_stimuli
            WHERE stimulus_code = v_stimulus_code;
          ELSE
            v_stimulus_code := 'IMP-' || md5('|' || (v_row->>'stimulus_text'));
            INSERT INTO public.question_stimuli (
              stimulus_code, stimulus_type, title, content_text,
              source_reference, usage_rights, stimulus_status, created_by
            )
            VALUES (
              v_stimulus_code, v_stimulus_type,
              null,
              v_row->>'stimulus_text',
              v_batch_code,
              'ORISINAL',
              'DRAFT',
              v_user
            )
            ON CONFLICT (stimulus_code) DO UPDATE
            SET content_text = CASE WHEN v_update_existing THEN EXCLUDED.content_text ELSE public.question_stimuli.content_text END;

            SELECT id INTO v_stimulus_id
            FROM public.question_stimuli
            WHERE stimulus_code = v_stimulus_code;
          END IF;
        END IF;

        IF v_existing_question.id IS NOT NULL THEN
          PERFORM set_config('app.allow_import_update', '1', true);

          UPDATE public.questions
          SET education_level_id = v_subject.education_level_id,
              grade = v_grade,
              school_type = v_school_type,
              subject_code = v_subject.subject_code,
              subject_name = v_subject.name,
              subject_category = 'WAJIB',
              theme = nullif(btrim(coalesce(v_row->>'theme', '')), ''),
              topic = nullif(btrim(coalesce(v_row->>'topic', '')), ''),
              material = nullif(btrim(coalesce(v_row->>'material', '')), ''),
              sub_material = nullif(btrim(coalesce(v_row->>'sub_material', '')), ''),
              competency = nullif(btrim(coalesce(v_row->>'competency', '')), ''),
              indicator = nullif(btrim(coalesce(v_row->>'indicator', '')), ''),
              element = nullif(btrim(coalesce(v_row->>'element', '')), ''),
              difficulty = v_difficulty,
              question_structure = CASE WHEN v_stimulus_id IS NULL THEN 'SOAL_TUNGGAL' ELSE 'SOAL_GRUP' END,
              question_type = v_type,
              question_status = v_status,
              import_batch_id = v_batch_id,
              batch_code = v_batch_code,
              source_type = 'IMPORT',
              source_reference = v_batch_code
          WHERE id = v_existing_question.id;

          v_question_id := v_existing_question.id;

          SELECT coalesce(max(version_number), 0) + 1
          INTO v_next_version
          FROM public.question_versions
          WHERE question_id = v_question_id;

          IF v_status = 'PUBLISHED' THEN
            UPDATE public.question_versions
            SET is_current = false
            WHERE question_id = v_question_id AND is_current = true;
          END IF;
        ELSE
          v_next_version := 1;
          INSERT INTO public.questions (
            question_code, education_level_id, grade, school_type,
            subject_code, subject_name, subject_category,
            theme, topic, material, sub_material,
            competency, indicator, element,
            difficulty, question_structure, question_type, question_status,
            import_batch_id, batch_code, source_type, source_reference, created_by
          )
          VALUES (
            btrim(v_row->>'question_code'),
            v_subject.education_level_id,
            v_grade,
            v_school_type,
            v_subject.subject_code,
            v_subject.name,
            'WAJIB',
            nullif(btrim(coalesce(v_row->>'theme', '')), ''),
            nullif(btrim(coalesce(v_row->>'topic', '')), ''),
            nullif(btrim(coalesce(v_row->>'material', '')), ''),
            nullif(btrim(coalesce(v_row->>'sub_material', '')), ''),
            nullif(btrim(coalesce(v_row->>'competency', '')), ''),
            nullif(btrim(coalesce(v_row->>'indicator', '')), ''),
            nullif(btrim(coalesce(v_row->>'element', '')), ''),
            v_difficulty,
            CASE WHEN v_stimulus_id IS NULL THEN 'SOAL_TUNGGAL' ELSE 'SOAL_GRUP' END,
            v_type,
            v_status,
            v_batch_id,
            v_batch_code,
            'IMPORT',
            v_batch_code,
            v_user
          )
          RETURNING id INTO v_question_id;
        END IF;

        v_fingerprint := md5(v_row::text);

        INSERT INTO public.question_versions (
          question_id, version_number, stimulus_id,
          question_text, explanation, clue, estimate_minutes,
          scoring_rule, content_hash, version_status, is_current, created_by
        )
        VALUES (
          v_question_id,
          v_next_version,
          v_stimulus_id,
          v_row->>'question_text',
          coalesce(v_row->>'explanation', ''),
          nullif(btrim(coalesce(v_row->>'clue', '')), ''),
          v_estimate,
          jsonb_build_object(
            'type', v_type,
            'batch_code', v_batch_code,
            'import_fingerprint', v_fingerprint
          ),
          v_fingerprint,
          v_status,
          (v_status = 'PUBLISHED'),
          v_user
        )
        RETURNING id INTO v_version_id;

        IF v_type IN ('PG_TUNGGAL', 'PGK_MA') THEN
          FOR v_opt IN SELECT value FROM jsonb_array_elements(coalesce(v_row->'options', '[]'::jsonb)) LOOP
            INSERT INTO public.question_options (
              question_version_id, option_code, option_text, option_order, is_correct
            )
            VALUES (
              v_version_id,
              v_opt->>'option_code',
              v_opt->>'option_text',
              (v_opt->>'option_order')::integer,
              coalesce((v_opt->>'is_correct')::boolean, false)
            );
          END LOOP;
        ELSE
          FOR v_cat IN SELECT value FROM jsonb_array_elements(coalesce(v_row->'category_items', '[]'::jsonb)) LOOP
            INSERT INTO public.question_category_items (
              question_version_id, item_number, item_text, category_label, correct_category
            )
            VALUES (
              v_version_id,
              (v_cat->>'item_number')::integer,
              v_cat->>'item_text',
              v_cat->>'category_label',
              v_cat->>'correct_category'
            );
          END LOOP;
        END IF;

        INSERT INTO public.question_import_rows (
          batch_id, sheet_name, source_row_number, source_key,
          raw_data, normalized_data, validation_status, imported_record_id
        )
        VALUES (
          v_batch_id,
          'SOAL',
          v_row_num,
          btrim(v_row->>'question_code'),
          coalesce(v_row->'raw', '{}'::jsonb),
          v_row - 'raw',
          'IMPORTED',
          v_question_id
        );

        v_valid := v_valid + 1;
        v_imported := v_imported + 1;
      EXCEPTION WHEN OTHERS THEN
        v_errors := v_errors + 1;
        INSERT INTO public.question_import_rows (
          batch_id, sheet_name, source_row_number, source_key,
          raw_data, normalized_data, validation_status
        )
        VALUES (
          v_batch_id,
          'SOAL',
          v_row_num,
          nullif(btrim(coalesce(v_row->>'question_code', '')), ''),
          coalesce(v_row->'raw', '{}'::jsonb),
          jsonb_set(coalesce(v_row - 'raw', '{}'::jsonb), '{_error}', to_jsonb(SQLERRM)),
          'ERROR'
        );
      END;
    END LOOP;

    UPDATE public.question_import_batches
    SET valid_rows = v_valid,
        error_rows = v_errors,
        imported_rows = v_imported,
        batch_status = CASE WHEN v_imported > 0 THEN 'COMPLETED' ELSE 'FAILED' END,
        completed_at = now(),
        notes = CASE
          WHEN nullif(btrim(coalesce(p_payload->>'notes', '')), '') IS NOT NULL
            THEN btrim(p_payload->>'notes') || format(' (%s berhasil, %s gagal dari %s baris)', v_imported, v_errors, v_total)
          ELSE format('Batch %s: %s berhasil, %s gagal dari %s baris.', v_batch_code, v_imported, v_errors, v_total)
        END
    WHERE id = v_batch_id;

    RETURN jsonb_build_object(
      'success', v_imported > 0,
      'batch_id', v_batch_id,
      'batch_code', v_batch_code,
      'total_rows', v_total,
      'valid_rows', v_valid,
      'error_rows', v_errors,
      'imported_rows', v_imported,
      'batch_status', CASE WHEN v_imported > 0 THEN 'COMPLETED' ELSE 'FAILED' END
    );
  END IF;

  IF p_action = 'delete_batch' THEN
    v_batch_id := (p_payload->>'batch_id')::uuid;
    IF v_batch_id IS NULL THEN
      RAISE EXCEPTION 'batch_id wajib diisi.' USING ERRCODE = '22023';
    END IF;

    SELECT batch_code INTO v_batch_code
    FROM public.question_import_batches
    WHERE id = v_batch_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Batch import tidak ditemukan.' USING ERRCODE = 'P0002';
    END IF;

    DELETE FROM public.question_options
    WHERE question_version_id IN (
      SELECT qv.id
      FROM public.question_versions qv
      JOIN public.questions q ON q.id = qv.question_id
      WHERE q.import_batch_id = v_batch_id
    );

    DELETE FROM public.question_category_items
    WHERE question_version_id IN (
      SELECT qv.id
      FROM public.question_versions qv
      JOIN public.questions q ON q.id = qv.question_id
      WHERE q.import_batch_id = v_batch_id
    );

    IF to_regclass('public.question_reviews') IS NOT NULL THEN
      DELETE FROM public.question_reviews
      WHERE question_id IN (SELECT id FROM public.questions WHERE import_batch_id = v_batch_id)
         OR question_version_id IN (
           SELECT qv.id FROM public.question_versions qv JOIN public.questions q ON q.id = qv.question_id WHERE q.import_batch_id = v_batch_id
         );
    END IF;

    IF to_regclass('public.question_workflow_audit') IS NOT NULL THEN
      DELETE FROM public.question_workflow_audit
      WHERE question_id IN (SELECT id FROM public.questions WHERE import_batch_id = v_batch_id)
         OR question_version_id IN (
           SELECT qv.id FROM public.question_versions qv JOIN public.questions q ON q.id = qv.question_id WHERE q.import_batch_id = v_batch_id
         );
    END IF;

    IF to_regclass('public.admin_question_bank_audit') IS NOT NULL THEN
      DELETE FROM public.admin_question_bank_audit
      WHERE question_id IN (SELECT id FROM public.questions WHERE import_batch_id = v_batch_id)
         OR version_id IN (
           SELECT qv.id FROM public.question_versions qv JOIN public.questions q ON q.id = qv.question_id WHERE q.import_batch_id = v_batch_id
         );
    END IF;

    DELETE FROM public.question_versions
    WHERE question_id IN (
      SELECT id FROM public.questions WHERE import_batch_id = v_batch_id
    );

    DELETE FROM public.questions
    WHERE import_batch_id = v_batch_id;
    GET DIAGNOSTICS v_deleted_questions = ROW_COUNT;

    DELETE FROM public.question_import_rows
    WHERE batch_id = v_batch_id;

    UPDATE public.question_import_batches
    SET imported_rows = 0,
        notes = coalesce(notes, '') || format(' [Data dihapus: %s soal]', v_deleted_questions)
    WHERE id = v_batch_id;

    RETURN jsonb_build_object(
      'success', true,
      'batch_id', v_batch_id,
      'batch_code', v_batch_code,
      'deleted_questions', v_deleted_questions
    );
  END IF;

  RAISE EXCEPTION 'Tindakan "%" tidak dikenali.', p_action USING ERRCODE = '22023';
END;
$$;

REVOKE ALL ON FUNCTION public.admin_bank_import(text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_bank_import(text, jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
