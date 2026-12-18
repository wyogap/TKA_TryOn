-- Manajemen daftar stimulus (public.question_stimuli) khusus SUPER ADMIN.
-- Mengizinkan edit stimulus in-place tanpa membuat versi question baru.
-- Jalankan secara manual melalui Supabase SQL Editor.

BEGIN;
SET LOCAL lock_timeout = '5s';

CREATE OR REPLACE FUNCTION private.a02_freeze_shared() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE frozen boolean;
BEGIN
 IF TG_TABLE_NAME='questions' THEN
  IF current_setting('app.allow_import_update', true)='1' AND TG_OP='UPDATE' THEN
   RETURN NEW;
  END IF;
  SELECT EXISTS(SELECT 1 FROM public.question_versions v WHERE v.question_id=OLD.id AND
  (v.version_status NOT IN('DRAFT','NEEDS_REVISION') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions aq WHERE aq.question_version_id=v.id) OR EXISTS(SELECT 1 FROM public.school_assignment_questions sq WHERE sq.question_version_id=v.id))) INTO frozen;
  IF frozen AND (TG_OP='DELETE' OR (to_jsonb(NEW)-ARRAY['question_status','updated_at']) IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['question_status','updated_at'])) THEN RAISE EXCEPTION 'A02_SHARED_METADATA_FROZEN'; END IF;
 ELSE
  IF current_setting('app.allow_stimulus_edit', true)='1' AND TG_OP='UPDATE' THEN
   RETURN NEW;
  END IF;
  SELECT EXISTS(SELECT 1 FROM public.question_versions v WHERE v.stimulus_id=OLD.id AND
  (v.version_status NOT IN('DRAFT','NEEDS_REVISION') OR EXISTS(SELECT 1 FROM public.exam_attempt_questions aq WHERE aq.question_version_id=v.id) OR EXISTS(SELECT 1 FROM public.school_assignment_questions sq WHERE sq.question_version_id=v.id))) INTO frozen;
  IF frozen THEN RAISE EXCEPTION 'A02_STIMULUS_FROZEN'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;

CREATE OR REPLACE FUNCTION public.admin_stimuli(p_action text, p_payload jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
SET lock_timeout = '5s'
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_search text;
  v_level text;
  v_subject text;
  v_offset integer;
  v_limit integer := 25;
  v_locked public.question_stimuli%ROWTYPE;
  v_type text;
  v_usage text;
  v_result jsonb;
BEGIN
  IF v_actor IS NULL
     OR NOT EXISTS (
       SELECT 1
       FROM public.profiles pr
       JOIN auth.users u ON u.id = pr.id
       WHERE pr.id = v_actor
         AND pr.account_type = 'ADMIN'
         AND pr.account_status = 'active'
         AND u.email_confirmed_at IS NOT NULL
         AND u.deleted_at IS NULL
         AND (u.banned_until IS NULL OR u.banned_until <= now())
     )
     OR NOT COALESCE(private.is_super_admin(), false) THEN
    RAISE EXCEPTION 'Hanya super admin yang dapat mengakses manajemen stimulus.' USING ERRCODE = '42501';
  END IF;

  IF p_action = 'metadata' THEN
    RETURN jsonb_build_object(
      'education_levels', COALESCE((
        SELECT jsonb_agg(to_jsonb(e) ORDER BY e.grade)
        FROM public.education_levels e
      ), '[]'::jsonb),
      'subjects', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', s.id,
            'subject_code', s.subject_code,
            'subject_name', s.name,
            'education_level_id', s.education_level_id
          )
          ORDER BY s.education_level_id, s.name
        )
        FROM public.subjects s
        WHERE s.is_active
      ), '[]'::jsonb)
    );
  END IF;

  IF p_action = 'search' THEN
    IF p_payload ? 'filters' AND jsonb_typeof(p_payload->'filters') IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'Filter tidak valid.';
    END IF;
    v_search := NULLIF(btrim(coalesce(p_payload->>'search', '')), '');
    v_level := NULLIF(btrim(coalesce(p_payload->'filters'->>'education_level_id', '')), '');
    v_subject := NULLIF(btrim(coalesce(p_payload->'filters'->>'subject_code', '')), '');
    v_offset := greatest(0, coalesce((p_payload->>'offset')::integer, 0));

    WITH matched AS MATERIALIZED (
      SELECT s.id, s.stimulus_code, s.created_at
      FROM public.question_stimuli s
      WHERE (
        v_level IS NULL OR EXISTS (
          SELECT 1
          FROM public.question_versions qv
          JOIN public.questions q ON q.id = qv.question_id
          WHERE qv.stimulus_id = s.id
            AND q.question_status <> 'ARCHIVED'
            AND q.education_level_id = v_level
        )
      )
      AND (
        v_subject IS NULL OR EXISTS (
          SELECT 1
          FROM public.question_versions qv
          JOIN public.questions q ON q.id = qv.question_id
          WHERE qv.stimulus_id = s.id
            AND q.question_status <> 'ARCHIVED'
            AND q.subject_code = v_subject
        )
      )
      AND (
        v_search IS NULL
        OR strpos(lower(concat_ws(' ', s.stimulus_code, s.title, s.content_text, s.source_reference)), lower(v_search)) > 0
        OR EXISTS (
          SELECT 1
          FROM public.question_versions qv
          JOIN public.questions q ON q.id = qv.question_id
          WHERE qv.stimulus_id = s.id
            AND q.question_status <> 'ARCHIVED'
            AND strpos(lower(concat_ws(' ', q.question_code, q.subject_code, q.subject_name)), lower(v_search)) > 0
        )
      )
      ORDER BY s.created_at DESC NULLS LAST, s.stimulus_code ASC, s.id ASC
      LIMIT 501
    ),
    capped AS MATERIALIZED (
      SELECT * FROM matched LIMIT 500
    ),
    page AS (
      SELECT * FROM capped LIMIT v_limit OFFSET v_offset
    ),
    hydrated AS (
      SELECT
        to_jsonb(s) || jsonb_build_object(
          'education_levels', COALESCE((
            SELECT jsonb_agg(DISTINCT q.education_level_id ORDER BY q.education_level_id)
            FROM public.question_versions qv
            JOIN public.questions q ON q.id = qv.question_id
            WHERE qv.stimulus_id = s.id
              AND q.question_status <> 'ARCHIVED'
              AND q.education_level_id IS NOT NULL
          ), '[]'::jsonb),
          'subjects', COALESCE((
            SELECT jsonb_agg(DISTINCT q.subject_name ORDER BY q.subject_name)
            FROM public.question_versions qv
            JOIN public.questions q ON q.id = qv.question_id
            WHERE qv.stimulus_id = s.id
              AND q.question_status <> 'ARCHIVED'
              AND q.subject_name IS NOT NULL
          ), '[]'::jsonb),
          'linked_questions_count', (
            SELECT count(DISTINCT q.id)
            FROM public.question_versions qv
            JOIN public.questions q ON q.id = qv.question_id
            WHERE qv.stimulus_id = s.id
              AND q.question_status <> 'ARCHIVED'
          ),
          'question_codes', COALESCE((
            SELECT jsonb_agg(DISTINCT q.question_code ORDER BY q.question_code)
            FROM public.question_versions qv
            JOIN public.questions q ON q.id = qv.question_id
            WHERE qv.stimulus_id = s.id
              AND q.question_status <> 'ARCHIVED'
              AND q.question_code IS NOT NULL
          ), '[]'::jsonb)
        ) AS data,
        p.created_at,
        p.stimulus_code,
        p.id
      FROM page p
      JOIN public.question_stimuli s ON s.id = p.id
    )
    SELECT jsonb_build_object(
      'rows', COALESCE((
        SELECT jsonb_agg(h.data ORDER BY h.created_at DESC NULLS LAST, h.stimulus_code ASC, h.id ASC)
        FROM hydrated h
      ), '[]'::jsonb),
      'total', (SELECT count(*) FROM capped),
      'capped', (SELECT count(*) > 500 FROM matched),
      'cap', 500,
      'limit', v_limit,
      'offset', v_offset
    ) INTO v_result;

    RETURN v_result;
  END IF;

  IF p_action = 'save' THEN
    SELECT * INTO v_locked
    FROM public.question_stimuli
    WHERE id = (p_payload->>'id')::uuid
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stimulus tidak ditemukan.';
    END IF;

    v_type := upper(btrim(coalesce(p_payload->>'stimulus_type', v_locked.stimulus_type, 'TEKS')));
    IF v_type NOT IN ('TEKS', 'GAMBAR', 'TABEL', 'CAMPURAN') THEN
      RAISE EXCEPTION 'Tipe stimulus tidak valid.';
    END IF;

    v_usage := upper(btrim(coalesce(p_payload->>'usage_rights', v_locked.usage_rights, 'ORISINAL')));
    IF v_usage NOT IN ('ORISINAL', 'BERLISENSI', 'IZIN_TERTULIS', 'DOMAIN_PUBLIK') THEN
      RAISE EXCEPTION 'Hak penggunaan stimulus tidak valid.';
    END IF;

    PERFORM set_config('app.allow_stimulus_edit', '1', true);

    UPDATE public.question_stimuli
    SET
      stimulus_type = v_type,
      title = NULLIF(btrim(coalesce(p_payload->>'title', '')), ''),
      content_text = coalesce(p_payload->>'content_text', ''),
      file_url = NULLIF(btrim(coalesce(p_payload->>'file_url', '')), ''),
      media_description = NULLIF(btrim(coalesce(p_payload->>'media_description', '')), ''),
      source_reference = NULLIF(btrim(coalesce(p_payload->>'source_reference', '')), ''),
      usage_rights = v_usage
    WHERE id = v_locked.id
    RETURNING to_jsonb(question_stimuli) INTO v_result;

    RETURN jsonb_build_object('success', true, 'stimulus', v_result);
  END IF;

  RAISE EXCEPTION 'Tindakan tidak didukung.';
END;
$$;

REVOKE ALL ON FUNCTION public.admin_stimuli(text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_stimuli(text, jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
