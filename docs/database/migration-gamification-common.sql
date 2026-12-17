-- Common gamification question selection and attempt submission RPCs.
-- Run in Supabase SQL Editor AFTER migration-gamification-foundation.sql,
-- migration-stage-1.sql, and migration-category-answer-case-insensitive.sql,
-- and BEFORE migration-bossfight.sql, migration-virtualpet.sql, and migration-mapadventure.sql.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

CREATE SCHEMA IF NOT EXISTS private;

ALTER TABLE public.exam_attempts
  ALTER COLUMN attempt_type TYPE varchar(20);

ALTER TABLE public.exam_attempt_answers
  ADD COLUMN IF NOT EXISTS is_timeout boolean NOT NULL DEFAULT false;

-- Snapshot-safe grading helper used when a game stores a frozen pool in private.*_sessions.
CREATE OR REPLACE FUNCTION private.gamification_grade_frozen(p_question jsonb, p_answer jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog
AS $$
DECLARE
  v_codes jsonb;
  v_cats jsonb;
  v_keys jsonb := coalesce(p_question->'answer_keys', '{}'::jsonb);
  v_expected_codes jsonb := coalesce(v_keys->'option_codes', v_keys->'options', '[]'::jsonb);
  v_expected_cats jsonb := coalesce(v_keys->'category_answers', v_keys->'categories', '{}'::jsonb);
  v_type text := coalesce(p_question->>'type', p_question->>'question_type');
  v_item jsonb;
  v_k text;
  v_val text;
  v_ok boolean := true;
BEGIN
  IF p_answer IS NULL OR jsonb_typeof(p_answer) <> 'object' THEN
    RETURN false;
  END IF;
  v_codes := coalesce(p_answer->'option_codes', '[]'::jsonb);
  v_cats := coalesce(p_answer->'category_answers', '{}'::jsonb);
  IF jsonb_typeof(v_codes) <> 'array' OR jsonb_typeof(v_cats) <> 'object' THEN
    RETURN false;
  END IF;

  IF v_type IN ('PG_TUNGGAL', 'PGK_MA') THEN
    IF v_cats <> '{}'::jsonb
       OR (v_type = 'PG_TUNGGAL' AND jsonb_array_length(v_codes) <> 1)
       OR jsonb_array_length(v_expected_codes) = 0 THEN
      RETURN false;
    END IF;
    RETURN (
      SELECT coalesce(jsonb_agg(x ORDER BY x), '[]'::jsonb)
      FROM jsonb_array_elements_text(v_codes) AS x
    ) = (
      SELECT coalesce(jsonb_agg(x ORDER BY x), '[]'::jsonb)
      FROM jsonb_array_elements_text(v_expected_codes) AS x
    );
  ELSIF v_type = 'PGK_KATEGORI' THEN
    IF v_codes <> '[]'::jsonb
       OR jsonb_array_length(coalesce(p_question->'category_items', '[]'::jsonb)) = 0 THEN
      RETURN false;
    END IF;
    FOR v_item IN SELECT value FROM jsonb_array_elements(p_question->'category_items') LOOP
      v_k := v_item->>'item_number';
      v_val := v_cats->>v_k;
      IF v_val IS NULL
         OR upper(btrim(v_val)) IS DISTINCT FROM upper(btrim(coalesce(v_expected_cats->>v_k, ''))) THEN
        v_ok := false;
      END IF;
    END LOOP;
    RETURN v_ok;
  END IF;
  RETURN false;
END;
$$;

CREATE OR REPLACE FUNCTION private.gamification_payload_is_valid_frozen(p_question jsonb, p_answer jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog
AS $$
DECLARE
  v_codes jsonb := coalesce(p_answer->'option_codes', '[]'::jsonb);
  v_cats jsonb := coalesce(p_answer->'category_answers', '{}'::jsonb);
  v_type text := coalesce(p_question->>'type', p_question->>'question_type');
  v_key text;
  v_val text;
BEGIN
  IF p_answer IS NULL OR jsonb_typeof(p_answer) <> 'object'
     OR jsonb_typeof(v_codes) <> 'array'
     OR jsonb_typeof(v_cats) <> 'object' THEN
    RETURN false;
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_object_keys(p_answer) AS k
    WHERE k NOT IN ('option_codes', 'category_answers')
  ) THEN
    RETURN false;
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_codes) AS x(val)
    WHERE jsonb_typeof(x.val) <> 'string' OR btrim(x.val #>> '{}') = ''
  ) THEN
    RETURN false;
  END IF;
  IF (SELECT count(*) FROM jsonb_array_elements_text(v_codes))
     <> (SELECT count(DISTINCT x) FROM jsonb_array_elements_text(v_codes) AS x) THEN
    RETURN false;
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements_text(v_codes) AS x(code)
    WHERE NOT EXISTS (
      SELECT 1 FROM jsonb_array_elements(coalesce(p_question->'options', '[]'::jsonb)) AS o
      WHERE o->>'option_code' = x.code
    )
  ) THEN
    RETURN false;
  END IF;
  IF v_type IN ('PG_TUNGGAL', 'PGK_MA') AND v_cats <> '{}'::jsonb THEN
    RETURN false;
  END IF;
  IF v_type = 'PG_TUNGGAL' AND jsonb_array_length(v_codes) <> 1 THEN
    RETURN false;
  END IF;
  IF v_type = 'PGK_KATEGORI' THEN
    IF jsonb_array_length(v_codes) <> 0 THEN
      RETURN false;
    END IF;
    IF EXISTS (
      SELECT 1 FROM jsonb_each(v_cats) AS item(k, v)
      WHERE jsonb_typeof(item.v) <> 'string'
    ) THEN
      RETURN false;
    END IF;
    FOR v_key, v_val IN SELECT key, value FROM jsonb_each_text(v_cats) LOOP
      IF btrim(v_key) = '' OR btrim(v_val) = ''
         OR NOT EXISTS (
           SELECT 1
           FROM jsonb_array_elements(coalesce(p_question->'category_items', '[]'::jsonb)) AS ci
           WHERE ci->>'item_number' = v_key
             AND EXISTS (
               SELECT 1
               FROM regexp_split_to_table(coalesce(ci->>'category_label', ''), '\s*/\s*') AS allowed
               WHERE upper(btrim(allowed)) = upper(btrim(v_val))
             )
         ) THEN
        RETURN false;
      END IF;
    END LOOP;
  END IF;
  RETURN v_type IN ('PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI');
END;
$$;

CREATE OR REPLACE FUNCTION public.get_gamification_questions(
  p_exam_id uuid,
  p_question_count integer DEFAULT 20,
  p_theme text DEFAULT NULL,
  p_topic text DEFAULT NULL,
  p_difficulty text DEFAULT NULL,
  p_is_additional boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_profile_level text;
  v_exam_level text;
  v_theme text := nullif(btrim(coalesce(p_theme, '')), '');
  v_topic text := nullif(btrim(coalesce(p_topic, '')), '');
  v_diff text := upper(btrim(coalesce(p_difficulty, '')));
  v_excluded uuid[] := '{}'::uuid[];
  v_rel text;
  v_pool_ids uuid[];
  v_candidates jsonb;
  v_primary jsonb := '[]'::jsonb;
  v_fallback jsonb := '[]'::jsonb;
  v_selected jsonb := '[]'::jsonb;
  v_questions jsonb := '[]'::jsonb;
  v_answers jsonb := '{}'::jsonb;
  v_need integer;
BEGIN
  -- 1. Validasi & identitas (fail closed)
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_exam_id IS NULL OR p_question_count IS NULL OR p_question_count NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Invalid gamification question request' USING ERRCODE = '22023';
  END IF;

  IF v_topic IS NOT NULL AND v_theme IS NULL THEN
    RAISE EXCEPTION 'Topic requires theme' USING ERRCODE = '22023';
  END IF;

  IF v_diff <> '' AND v_diff NOT IN ('MUDAH', 'SEDANG', 'SULIT', 'HOTS') THEN
    RAISE EXCEPTION 'Invalid difficulty parameter' USING ERRCODE = '22023';
  END IF;

  -- 2. Serialisasi & idempotensi per siswa
  PERFORM pg_advisory_xact_lock(hashtextextended('learning:user:' || v_uid::text, 0));

  SELECT * INTO v_attempt
  FROM public.exam_attempts
  WHERE id = p_exam_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Exam attempt unavailable' USING ERRCODE = '22023';
  END IF;

  IF v_attempt.user_id IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'Forbidden exam attempt access' USING ERRCODE = '42501';
  END IF;

  IF v_attempt.attempt_type IS DISTINCT FROM 'GAMIFICATION'
     OR v_attempt.attempt_status IS DISTINCT FROM 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Gamification exam attempt must be IN_PROGRESS' USING ERRCODE = '22023';
  END IF;

  SELECT lower(btrim(coalesce(p.education_level, '')))
  INTO v_profile_level
  FROM public.profiles p
  WHERE p.id = v_uid;

  v_exam_level := lower(btrim(coalesce(v_attempt.education_level, '')));
  IF v_profile_level = '' OR v_profile_level NOT IN ('sd', 'smp', 'sma')
     OR v_exam_level <> v_profile_level THEN
    RAISE EXCEPTION 'Education level mismatch' USING ERRCODE = '42501';
  END IF;

  -- Jika p_is_additional = true, kecualikan soal yang sudah ada di pool sesi aktif attempt ini
  -- agar batch tambahan (mis. Fight to Death) tidak menduplikasi soal sebelumnya.
  IF coalesce(p_is_additional, false) THEN
    SELECT coalesce(array_agg(aq.question_id), '{}'::uuid[])
    INTO v_excluded
    FROM public.exam_attempt_questions aq
    WHERE aq.attempt_id = p_exam_id;

    FOREACH v_rel IN ARRAY ARRAY['private.bossfight_sessions', 'private.virtualpet_sessions', 'private.mapadventure_sessions'] LOOP
      IF to_regclass(v_rel) IS NOT NULL THEN
        EXECUTE format(
          'SELECT coalesce(array_agg((x->>''id'')::uuid), ''{}''::uuid[]) '
          || 'FROM %s s CROSS JOIN LATERAL jsonb_array_elements(coalesce(to_jsonb(s)->''pool'', ''[]''::jsonb)) x '
          || 'WHERE s.attempt_id = $1 AND (x->>''id'') ~* ''^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$''',
          v_rel
        ) INTO v_pool_ids USING p_exam_id;
        v_excluded := v_excluded || coalesce(v_pool_ids, '{}'::uuid[]);
      END IF;
    END LOOP;
  END IF;

  -- 3. Pemilihan soal: hanya PUBLISHED dengan versi PUBLISHED terbaru yang valid,
  -- sesuai subject_name, grade, jenjang, serta opsional theme/topic.
  WITH raw_candidates AS MATERIALIZED (
    SELECT
      q.id,
      q.question_type,
      CASE upper(btrim(coalesce(to_jsonb(q)->>'difficulty', '')))
        WHEN 'SUSAH' THEN 'SULIT'
        ELSE upper(btrim(coalesce(to_jsonb(q)->>'difficulty', '')))
      END AS norm_difficulty,
      jsonb_build_object(
        'id', q.id,
        'question_id', q.id,
        'version', v.id,
        'question_version_id', v.id,
        'type', q.question_type,
        'question_type', q.question_type,
        'text', v.question_text,
        'question_text', v.question_text,
        'instruction', v.instruction,
        'clue', to_jsonb(v)->>'clue',
        'explanation', to_jsonb(v)->>'explanation',
        'difficulty', to_jsonb(q)->>'difficulty',
        'estimate_minutes', coalesce((to_jsonb(v)->>'estimate_minutes')::numeric, 2),
        'subject', coalesce(nullif(btrim(coalesce(to_jsonb(q)->>'subject_name', '')), ''), v_attempt.subject_name),
        'subject_code', to_jsonb(q)->>'subject_code',
        'education_level', q.education_level_id,
        'theme', to_jsonb(q)->>'theme',
        'topic', to_jsonb(q)->>'topic',
        'stimulus', (
          SELECT jsonb_build_object(
            'title', s.title,
            'content_text', s.content_text,
            'file_url', s.file_url,
            'media_description', s.media_description
          )
          FROM public.question_stimuli s
          WHERE s.id = v.stimulus_id
        ),
        'options', coalesce((
          SELECT jsonb_agg(
            jsonb_build_object('option_code', o.option_code, 'option_text', o.option_text)
            ORDER BY o.option_order, o.option_code
          )
          FROM public.question_options o
          WHERE o.question_version_id = v.id
        ), '[]'::jsonb),
        'category_items', coalesce((
          SELECT jsonb_agg(
            jsonb_build_object('item_number', c.item_number, 'item_text', c.item_text, 'category_label', c.category_label)
            ORDER BY c.item_number
          )
          FROM public.question_category_items c
          WHERE c.question_version_id = v.id
        ), '[]'::jsonb),
        'answer_keys', jsonb_build_object(
          'option_codes', coalesce((
            SELECT jsonb_agg(o.option_code ORDER BY o.option_code)
            FROM public.question_options o
            WHERE o.question_version_id = v.id AND o.is_correct
          ), '[]'::jsonb),
          'category_answers', coalesce((
            SELECT jsonb_object_agg(c.item_number::text, c.correct_category)
            FROM public.question_category_items c
            WHERE c.question_version_id = v.id
          ), '{}'::jsonb)
        )
      ) AS doc
    FROM public.questions q
    JOIN LATERAL (
      SELECT *
      FROM public.question_versions qv
      WHERE qv.question_id = q.id AND qv.version_status = 'PUBLISHED'
      ORDER BY qv.version_number DESC, qv.id DESC
      LIMIT 1
    ) v ON true
    WHERE q.question_status = 'PUBLISHED'
      AND q.question_type IN ('PG_TUNGGAL', 'PGK_MA', 'PGK_KATEGORI')
      AND lower(btrim(coalesce(q.education_level_id, ''))) = v_exam_level
      AND (
        to_jsonb(q)->>'grade' IS NULL
        OR v_attempt.grade IS NULL
        OR (to_jsonb(q)->>'grade')::integer = v_attempt.grade
      )
      AND (
        CASE
          WHEN nullif(btrim(coalesce(to_jsonb(q)->>'subject_code', '')), '') IS NOT NULL
               AND EXISTS (
                 SELECT 1
                 FROM public.subjects sub
                 WHERE btrim(sub.name) = btrim(coalesce(v_attempt.subject_name, ''))
                   AND (
                     lower(btrim(coalesce(to_jsonb(sub)->>'education_level_id', ''))) = v_exam_level
                     OR right(lower(btrim(sub.subject_code)), length(v_exam_level) + 1) = '-' || v_exam_level
                   )
               )
          THEN EXISTS (
            SELECT 1
            FROM public.subjects sub
            WHERE btrim(sub.name) = btrim(coalesce(v_attempt.subject_name, ''))
              AND lower(btrim(sub.subject_code)) = lower(btrim(coalesce(to_jsonb(q)->>'subject_code', '')))
          )
          ELSE btrim(coalesce(to_jsonb(q)->>'subject_name', '')) = btrim(coalesce(v_attempt.subject_name, ''))
        END
      )
      AND (v_theme IS NULL OR to_jsonb(q)->>'theme' = v_theme)
      AND (v_topic IS NULL OR to_jsonb(q)->>'topic' = v_topic)
      AND NOT (q.id = ANY(v_excluded))
  ),
  usable AS (
    SELECT id, norm_difficulty, doc
    FROM raw_candidates
    WHERE CASE
      WHEN question_type IN ('PG_TUNGGAL', 'PGK_MA') THEN
        jsonb_array_length(doc->'options') >= 2
        AND (SELECT count(DISTINCT o->>'option_code') FROM jsonb_array_elements(doc->'options') o)
            = jsonb_array_length(doc->'options')
        AND NOT EXISTS (
          SELECT 1 FROM jsonb_array_elements(doc->'options') o
          WHERE nullif(btrim(coalesce(o->>'option_code', '')), '') IS NULL
        )
        AND CASE
          WHEN question_type = 'PG_TUNGGAL' THEN jsonb_array_length(doc->'answer_keys'->'option_codes') = 1
          ELSE jsonb_array_length(doc->'answer_keys'->'option_codes') >= 1
        END
      ELSE
        jsonb_array_length(doc->'category_items') > 0
        AND (SELECT count(DISTINCT c->>'item_number') FROM jsonb_array_elements(doc->'category_items') c)
            = jsonb_array_length(doc->'category_items')
        AND NOT EXISTS (
          SELECT 1 FROM jsonb_array_elements(doc->'category_items') c
          WHERE nullif(btrim(coalesce(doc->'answer_keys'->'category_answers'->>(c->>'item_number'), '')), '') IS NULL
            OR NOT EXISTS (
              SELECT 1
              FROM regexp_split_to_table(coalesce(c->>'category_label', ''), '\s*/\s*') allowed
              WHERE upper(btrim(allowed)) = upper(btrim(doc->'answer_keys'->'category_answers'->>(c->>'item_number')))
            )
        )
    END
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'norm_difficulty', norm_difficulty, 'doc', doc)), '[]'::jsonb)
  INTO v_candidates
  FROM usable;

  IF v_diff = '' THEN
    SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
    INTO v_selected
    FROM (
      SELECT cand.elem AS x
      FROM jsonb_array_elements(v_candidates) AS cand(elem)
      ORDER BY random()
      LIMIT p_question_count
    ) picked;
  ELSIF v_diff = 'MUDAH' THEN
    SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
    INTO v_primary
    FROM (
      SELECT cand.elem AS x
      FROM jsonb_array_elements(v_candidates) AS cand(elem)
      WHERE cand.elem->>'norm_difficulty' = 'MUDAH'
      ORDER BY random()
      LIMIT p_question_count
    ) p1;
    v_need := p_question_count - jsonb_array_length(v_primary);
    IF v_need > 0 THEN
      SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
      INTO v_fallback
      FROM (
        SELECT cand.elem AS x
        FROM jsonb_array_elements(v_candidates) AS cand(elem)
        WHERE cand.elem->>'norm_difficulty' IN ('SEDANG', '')
          AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_primary) AS prim(doc)
            WHERE prim.doc->>'id' = cand.elem->>'id'
          )
        ORDER BY random()
        LIMIT v_need
      ) p2;
    END IF;
    v_selected := v_primary || v_fallback;
  ELSIF v_diff = 'SEDANG' THEN
    SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
    INTO v_primary
    FROM (
      SELECT cand.elem AS x
      FROM jsonb_array_elements(v_candidates) AS cand(elem)
      WHERE cand.elem->>'norm_difficulty' = 'SEDANG'
      ORDER BY random()
      LIMIT p_question_count
    ) p1;
    v_need := p_question_count - jsonb_array_length(v_primary);
    IF v_need > 0 THEN
      SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
      INTO v_fallback
      FROM (
        SELECT cand.elem AS x
        FROM jsonb_array_elements(v_candidates) AS cand(elem)
        WHERE cand.elem->>'norm_difficulty' IN ('MUDAH', '')
          AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_primary) AS prim(doc)
            WHERE prim.doc->>'id' = cand.elem->>'id'
          )
        ORDER BY random()
        LIMIT v_need
      ) p2;
    END IF;
    v_selected := v_primary || v_fallback;
  ELSE
    -- SULIT atau HOTS: filter difficulty = SULIT, lalu fallback ke SEDANG / NULL / EMPTY bila kurang.
    SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
    INTO v_primary
    FROM (
      SELECT cand.elem AS x
      FROM jsonb_array_elements(v_candidates) AS cand(elem)
      WHERE cand.elem->>'norm_difficulty' = 'SULIT'
      ORDER BY random()
      LIMIT p_question_count
    ) p1;
    v_need := p_question_count - jsonb_array_length(v_primary);
    IF v_need > 0 THEN
      SELECT coalesce(jsonb_agg(x->'doc'), '[]'::jsonb)
      INTO v_fallback
      FROM (
        SELECT cand.elem AS x
        FROM jsonb_array_elements(v_candidates) AS cand(elem)
        WHERE cand.elem->>'norm_difficulty' IN ('SEDANG', '')
          AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_primary) AS prim(doc)
            WHERE prim.doc->>'id' = cand.elem->>'id'
          )
        ORDER BY random()
        LIMIT v_need
      ) p2;
    END IF;
    v_selected := v_primary || v_fallback;
  END IF;

  IF jsonb_array_length(v_selected) = 0 THEN
    RAISE EXCEPTION 'No published questions available' USING ERRCODE = 'P0001';
  END IF;

  -- Acak urutan tampil dengan row_number() OVER (ORDER BY random())
  SELECT coalesce(
    jsonb_agg(
      (shuffled.doc || jsonb_build_object('question_order', shuffled.ord))
      ORDER BY shuffled.ord
    ),
    '[]'::jsonb
  )
  INTO v_questions
  FROM (
    SELECT value AS doc, row_number() OVER (ORDER BY random())::integer AS ord
    FROM jsonb_array_elements(v_selected)
  ) shuffled;

  -- 4. Persistensi attempt: TIDAK menulis ke exam_attempt_questions;
  -- exam_attempts.total_questions tetap 0 sampai submit_gamification_attempt dipanggil.
  IF v_attempt.total_questions IS DISTINCT FROM 0 THEN
    UPDATE public.exam_attempts
    SET total_questions = 0
    WHERE id = p_exam_id AND attempt_status = 'IN_PROGRESS';
  END IF;

  SELECT coalesce(jsonb_object_agg(aa.question_id::text, aa.answer_payload), '{}'::jsonb)
  INTO v_answers
  FROM public.exam_attempt_answers aa
  WHERE aa.attempt_id = p_exam_id;

  -- 5. Respons lengkap dengan soal beku + kunci jawaban
  RETURN jsonb_build_object(
    'attempt_id', v_attempt.id,
    'subject_name', v_attempt.subject_name,
    'grade', v_attempt.grade,
    'education_level', v_attempt.education_level,
    'attempt_type', v_attempt.attempt_type,
    'gamification_app', v_attempt.gamification_app,
    'duration_minutes', v_attempt.duration_minutes,
    'total_questions', 0,
    'started_at', v_attempt.started_at,
    'is_additional', coalesce(p_is_additional, false),
    'questions', v_questions,
    'answers', v_answers,
    'remaining_seconds', NULL
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.submit_gamification_attempt(
  p_attempt_id uuid,
  p_answers jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_attempt public.exam_attempts%ROWTYPE;
  v_school_id uuid;
  v_exam_level text;
  v_frozen_pool jsonb;
  v_rel text;
  v_item jsonb;
  v_qid uuid;
  v_vid uuid;
  v_qtype text;
  v_frozen_q jsonb;
  v_is_timeout boolean;
  v_payload jsonb;
  v_now timestamptz := clock_timestamp();
  v_total integer := 0;
  v_correct integer := 0;
  v_score numeric(6,2) := 0;
  v_subject text;
  v_overall_score integer;
BEGIN
  -- 1. Auth
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  -- 2. Validasi bentuk payload (fail closed, 22023)
  IF p_attempt_id IS NULL
     OR p_answers IS NULL
     OR jsonb_typeof(p_answers) <> 'array'
     OR jsonb_array_length(p_answers) < 1
     OR jsonb_array_length(p_answers) > 100 THEN
    RAISE EXCEPTION 'p_answers must be a non-empty array of at most 100 items' USING ERRCODE = '22023';
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_answers) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR EXISTS (
         SELECT 1 FROM jsonb_object_keys(v_item) AS k
         WHERE k NOT IN ('question_id', 'answer_payload', 'is_timeout')
       )
       OR jsonb_typeof(v_item->'question_id') <> 'string'
       OR (v_item->>'question_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR jsonb_typeof(v_item->'answer_payload') <> 'object'
       OR (v_item ? 'is_timeout' AND jsonb_typeof(v_item->'is_timeout') <> 'boolean') THEN
      RAISE EXCEPTION 'Invalid answer item format' USING ERRCODE = '22023';
    END IF;
  END LOOP;

  IF (SELECT count(*) FROM jsonb_array_elements(p_answers))
     <> (SELECT count(DISTINCT lower(value->>'question_id')) FROM jsonb_array_elements(p_answers)) THEN
    RAISE EXCEPTION 'Duplicate question_id in batch' USING ERRCODE = '22023';
  END IF;

  -- 3. Kunci dan verifikasi kepemilikan sesi
  SELECT * INTO v_attempt
  FROM public.exam_attempts
  WHERE id = p_attempt_id
    AND user_id = v_uid
    AND attempt_type = 'GAMIFICATION'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Gamification attempt unavailable' USING ERRCODE = '42501';
  END IF;

  IF v_attempt.attempt_status IS DISTINCT FROM 'IN_PROGRESS' THEN
    RAISE EXCEPTION 'Gamification attempt is not in progress' USING ERRCODE = '22023';
  END IF;

  v_exam_level := lower(btrim(coalesce(v_attempt.education_level, '')));

  -- Cek apakah ada snapshot beku sesi pada tabel privat game (tidak dapat disentuh klien).
  FOREACH v_rel IN ARRAY ARRAY['private.virtualpet_sessions', 'private.mapadventure_sessions', 'private.bossfight_sessions'] LOOP
    IF v_frozen_pool IS NULL AND to_regclass(v_rel) IS NOT NULL THEN
      EXECUTE format('SELECT to_jsonb(s)->''pool'' FROM %s s WHERE s.attempt_id = $1', v_rel)
      INTO v_frozen_pool
      USING p_attempt_id;
    END IF;
  END LOOP;

  -- 6. Validasi membership & struktur tiap item (hanya non-timeout divalidasi payloadnya; satu invalid -> batal)
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_answers) LOOP
    v_qid := (v_item->>'question_id')::uuid;
    v_payload := v_item->'answer_payload';
    v_is_timeout := coalesce((v_item->>'is_timeout')::boolean, false);

    IF v_frozen_pool IS NOT NULL THEN
      SELECT value INTO v_frozen_q
      FROM jsonb_array_elements(v_frozen_pool)
      WHERE (value->>'id')::uuid = v_qid;

      IF v_frozen_q IS NULL THEN
        RAISE EXCEPTION 'Answer does not belong to frozen question pool' USING ERRCODE = '22023';
      END IF;

      v_vid := (coalesce(v_frozen_q->>'version', v_frozen_q->>'question_version_id'))::uuid;
      v_qtype := coalesce(v_frozen_q->>'type', v_frozen_q->>'question_type');

      IF NOT v_is_timeout AND NOT private.gamification_payload_is_valid_frozen(v_frozen_q, v_payload) THEN
        RAISE EXCEPTION 'Invalid answer_payload structure' USING ERRCODE = '22023';
      END IF;
    ELSE
      SELECT q.question_type, v.id
      INTO v_qtype, v_vid
      FROM public.questions q
      JOIN LATERAL (
        SELECT qv.id
        FROM public.question_versions qv
        WHERE qv.question_id = q.id AND qv.version_status = 'PUBLISHED'
        ORDER BY qv.version_number DESC, qv.id DESC
        LIMIT 1
      ) v ON true
      WHERE q.id = v_qid
        AND q.question_status = 'PUBLISHED'
        AND (v_exam_level = '' OR lower(btrim(coalesce(q.education_level_id, ''))) = v_exam_level);

      IF v_vid IS NULL THEN
        RAISE EXCEPTION 'Question unavailable for gamification attempt' USING ERRCODE = '22023';
      END IF;

      IF NOT v_is_timeout AND NOT coalesce(private.exam_answer_payload_is_valid(v_vid, v_qtype, v_payload), false) THEN
        RAISE EXCEPTION 'Invalid answer_payload structure' USING ERRCODE = '22023';
      END IF;
    END IF;
  END LOOP;

  -- 4. INSERT ke exam_attempt_questions
  INSERT INTO public.exam_attempt_questions (attempt_id, question_id, question_version_id, question_order)
  SELECT
    p_attempt_id,
    (elem.value->>'question_id')::uuid,
    CASE
      WHEN v_frozen_pool IS NOT NULL THEN (
        SELECT (coalesce(fq->>'version', fq->>'question_version_id'))::uuid
        FROM jsonb_array_elements(v_frozen_pool) fq
        WHERE (fq->>'id')::uuid = (elem.value->>'question_id')::uuid
        LIMIT 1
      )
      ELSE (
        SELECT qv.id
        FROM public.question_versions qv
        WHERE qv.question_id = (elem.value->>'question_id')::uuid
          AND qv.version_status = 'PUBLISHED'
        ORDER BY qv.version_number DESC, qv.id DESC
        LIMIT 1
      )
    END,
    elem.ord::integer
  FROM jsonb_array_elements(p_answers) WITH ORDINALITY AS elem(value, ord)
  ON CONFLICT (attempt_id, question_id) DO UPDATE SET
    question_version_id = EXCLUDED.question_version_id,
    question_order = EXCLUDED.question_order;

  -- 7. Upsert sekali jalan ke exam_attempt_answers dengan satu answered_at (clock_timestamp())
  INSERT INTO public.exam_attempt_answers (attempt_id, question_id, answer_payload, answered_at, is_timeout)
  SELECT
    p_attempt_id,
    (elem.value->>'question_id')::uuid,
    elem.value->'answer_payload',
    v_now,
    coalesce((elem.value->>'is_timeout')::boolean, false)
  FROM jsonb_array_elements(p_answers) AS elem(value)
  ON CONFLICT (attempt_id, question_id) DO UPDATE SET
    answer_payload = EXCLUDED.answer_payload,
    answered_at = EXCLUDED.answered_at,
    is_timeout = EXCLUDED.is_timeout;

  -- 8. Penilaian server side dari snapshot beku sesi (tidak dijawab / timeout dianggap salah)
  SELECT count(*)::integer
  INTO v_total
  FROM public.exam_attempt_questions aq
  WHERE aq.attempt_id = p_attempt_id;

  IF v_frozen_pool IS NOT NULL THEN
    SELECT count(*)::integer
    INTO v_correct
    FROM public.exam_attempt_questions aq
    LEFT JOIN public.exam_attempt_answers aa
      ON aa.attempt_id = aq.attempt_id AND aa.question_id = aq.question_id
    LEFT JOIN LATERAL (
      SELECT value AS fq
      FROM jsonb_array_elements(v_frozen_pool)
      WHERE (value->>'id')::uuid = aq.question_id
      LIMIT 1
    ) snap ON true
    WHERE aq.attempt_id = p_attempt_id
      AND aa.question_id IS NOT NULL
      AND NOT coalesce(aa.is_timeout, false)
      AND snap.fq IS NOT NULL
      AND private.gamification_grade_frozen(snap.fq, aa.answer_payload);
  ELSE
    SELECT count(*)::integer
    INTO v_correct
    FROM public.exam_attempt_questions aq
    JOIN public.questions q ON q.id = aq.question_id
    LEFT JOIN public.exam_attempt_answers aa
      ON aa.attempt_id = aq.attempt_id AND aa.question_id = aq.question_id
    WHERE aq.attempt_id = p_attempt_id
      AND aa.question_id IS NOT NULL
      AND NOT coalesce(aa.is_timeout, false)
      AND coalesce(private.exam_answer_is_correct(aq.question_version_id, q.question_type, aa.answer_payload), false);
  END IF;

  -- 9. Perhitungan skor (0 jika total = 0, selain itu ROUND(correct / total * 100, 2))
  v_score := CASE
    WHEN v_total = 0 THEN 0
    ELSE round((v_correct::numeric / v_total::numeric) * 100, 2)
  END;

  -- 10. Update exam_attempts ke SUBMITTED dengan guard double submit
  UPDATE public.exam_attempts
  SET total_questions = v_total,
      correct_answers = v_correct,
      score = v_score,
      attempt_status = 'SUBMITTED',
      submitted_at = v_now
  WHERE id = p_attempt_id
    AND attempt_status = 'IN_PROGRESS';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Gamification attempt already submitted' USING ERRCODE = '22023';
  END IF;

  -- Count the attempt owner, not the caller; no account-type exemption.
  -- The locked IN_PROGRESS transition above makes retry/concurrent debit impossible.
  UPDATE public.profiles
  SET gamification_counter = COALESCE(gamification_counter, 0) + 1
  WHERE id = v_attempt.user_id AND is_subscribed IS FALSE;

  -- Recalculate once after accounting, atomically with submission.
  IF public.get_setting('AUTO_CALC_COMPETENCY', 'SYSTEM') = '1' THEN
    PERFORM public.recalc_student_competency(v_attempt.user_id, v_attempt.id);
    SELECT p.school_id INTO v_school_id
    FROM public.profiles p WHERE p.id = v_attempt.user_id;
    IF v_school_id IS NOT NULL THEN
      PERFORM public.recalc_school_competency(v_school_id, v_attempt.id);
    END IF;
  END IF;

  SELECT q.subject_code
    INTO v_subject
  FROM public.exam_attempt_questions eaq
  JOIN public.questions q ON q.id = eaq.question_id
  WHERE eaq.attempt_id = v_attempt.id
    AND q.subject_code IS NOT NULL
  LIMIT 1;

  IF v_subject IS NOT NULL THEN
    SELECT CASE
      WHEN us.value IS NULL OR btrim(us.value) = '' THEN NULL
      ELSE us.value::integer
    END
      INTO v_overall_score
    FROM public.user_states us
    WHERE us.user_id = v_attempt.user_id
      AND us."group" = 'COMPETENCY'
      AND us.name = v_subject
    LIMIT 1;
  END IF;

  -- 11. Respons
  RETURN jsonb_build_object(
    'attempt_id', p_attempt_id,
    'total_questions', v_total,
    'correct_answers', v_correct,
    'incorrect_or_unanswered', v_total - v_correct,
    'score', v_score,
    'status', 'SUBMITTED',
    'submitted_after_deadline', false,
    'subject', v_subject,
    'overall_score', v_overall_score
  );
END;
$$;

REVOKE ALL ON FUNCTION
  private.gamification_grade_frozen(jsonb, jsonb),
  private.gamification_payload_is_valid_frozen(jsonb, jsonb)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
  public.get_gamification_questions(uuid, integer, text, text, text, boolean),
  public.submit_gamification_attempt(uuid, jsonb)
FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION
  public.get_gamification_questions(uuid, integer, text, text, text, boolean),
  public.submit_gamification_attempt(uuid, jsonb)
TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
