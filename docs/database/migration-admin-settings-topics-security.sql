-- MANUAL ONLY. Apply before the updated migration-admin-master-data.sql.
-- Requires settings, subject_topics, private.is_super_admin() and existing storage avatars.
-- Additive: no live data rewrite, no media deletion, no new uniqueness assumption.
BEGIN;

ALTER TABLE public.subject_topics
  ADD COLUMN IF NOT EXISTS icon text,
  ADD COLUMN IF NOT EXISTS learning_material text,
  ADD COLUMN IF NOT EXISTS learning_material_url text;

-- Rich-text storage contract (independent of the older attribute-free client filter):
-- only the tags below; a[href], img[src,alt,width,height], sup/sub,
-- span[data-math,data-display]. Rendered KaTeX/MathML/SVG is NEVER stored/trusted.
-- URLs: ASCII http(s) with a DNS/IPv4-shaped host and optional 1-5 digit port,
-- or a single-leading-slash path (including '/'). Only the ASCII URL alphabet
-- below is accepted: no whitespace/controls, backslash, credentials/@, entities/&,
-- percent escapes of ANY kind (including nested encodings), or protocol-relative URLs.
-- This intentionally rejects even benign encoded URLs and '&' query separators;
-- callers must not decode/unescape rejected input or rely on client validation.
CREATE OR REPLACE FUNCTION private.learning_material_url_is_safe(p_value text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = pg_catalog AS $$
  SELECT coalesce(
    p_value ~* '^[a-z0-9._~:/?#=+!$(),;-]+$' AND (
      (left(p_value, 1) = '/' AND left(p_value, 2) <> '//') OR
      p_value ~* '^https?://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?([/?#][a-z0-9._~:/?#=+!$(),;-]*)?$'
    ), false)
$$;
REVOKE ALL ON FUNCTION private.learning_material_url_is_safe(text) FROM PUBLIC, anon, authenticated;

-- Escape both text and attribute values. Preserve ONLY these six canonical
-- references, without decoding or recursively interpreting any entity. All other
-- ampersands become the canonical amp reference (unknown entities stay literal).
-- Quotes are escaped even in text; C0 except TAB/LF/CR and C1 controls are dropped.
-- Canonical references make the reconstructed HTML idempotent on subsequent edits.
CREATE OR REPLACE FUNCTION private.escape_learning_material_html(p_value text)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog AS $$
DECLARE
  s text := coalesce(p_value, ''); result text := ''; i integer := 1;
  c text; entity text; matched boolean;
BEGIN
  -- No markup/entity/quote/control can occur on this common path. Besides
  -- avoiding needless work, this keeps a maximum-sized plain lesson cheap.
  IF s !~ '[&<>"''[:cntrl:]]' AND s !~ U&'[\007F-\009F]' THEN RETURN s; END IF;
  WHILE i <= length(s) LOOP
    c := substr(s, i, 1);
    IF c = '&' THEN
      matched := false;
      FOREACH entity IN ARRAY ARRAY['&' || 'amp;', '&' || 'lt;', '&' || 'gt;',
        '&' || 'quot;', '&' || '#39;', '&' || 'nbsp;'] LOOP
        IF substr(s, i, length(entity)) = entity THEN
          result := result || entity; i := i + length(entity); matched := true; EXIT;
        END IF;
      END LOOP;
      IF matched THEN CONTINUE; END IF;
      result := result || '&' || 'amp;';
    ELSIF c = '<' THEN result := result || '&' || 'lt;';
    ELSIF c = '>' THEN result := result || '&' || 'gt;';
    ELSIF c = '"' THEN result := result || '&' || 'quot;';
    ELSIF c = '''' THEN result := result || '&' || '#39;';
    ELSIF ascii(c) >= 32 AND ascii(c) NOT BETWEEN 127 AND 159 OR c IN (E'\t', E'\n', E'\r') THEN
      result := result || c;
    END IF;
    i := i + 1;
  END LOOP;
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION private.escape_learning_material_html(text) FROM PUBLIC, anon, authenticated;

-- Keep vocabulary and limits in lockstep with learning-material.mjs.
CREATE OR REPLACE FUNCTION private.learning_material_math_is_safe(p_value text)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog AS $$
DECLARE
  commands constant text := 'frac|dfrac|tfrac|sqrt|pm|mp|times|div|cdot|le|ge|leq|geq|ne|neq|approx|equiv|infty|pi|theta|alpha|beta|gamma|delta|Delta|sigma|Sigma|omega|Omega|lambda|mu|rho|phi|varphi|sin|cos|tan|log|ln|exp|lim|sum|prod|int|left|right|big|Big|langle|rangle|lvert|rvert|lceil|rceil|lfloor|rfloor|overline|underline|vec|hat|bar|text|textasciicircum|mathrm|mathbf|mathit|mathbb|quad|qquad|begin|end|in|notin|subset|cup|cap|emptyset|forall|exists|rightarrow|Rightarrow|degree';
BEGIN
  RETURN coalesce(length(btrim(p_value)) > 0 AND length(p_value) <= 4096 AND octet_length(p_value) <= 8192
    AND p_value !~ '[<>[:cntrl:]]' AND p_value !~ U&'[\007F-\009F]'
    AND regexp_replace(p_value, '&(amp;|lt;|gt;|quot;|#39;|nbsp;)', '', 'g') !~ '&'
    AND regexp_replace(p_value, E'\\\\(' || commands || ')(?![A-Za-z])', '', 'g') !~ E'\\\\[A-Za-z]+', false);
END $$;
REVOKE ALL ON FUNCTION private.learning_material_math_is_safe(text) FROM PUBLIC, anon, authenticated;

-- Quote-aware tokenizer, not HTML regex replacement. Unterminated tags/quotes
-- discard the remaining input. Structurally malformed tags are dropped whole;
-- unknown tags are unwrapped. Comments and raw/foreign subtrees are discarded,
-- including their contents; an unclosed subtree discards the remaining input.
-- Every emitted tag/attribute is reconstructed; input markup is never copied.
CREATE OR REPLACE FUNCTION private.sanitize_learning_material(p_value text)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog AS $$
DECLARE
  s text := coalesce(p_value, ''); n integer := length(s); i integer := 1;
  j integer; k integer; start_at integer; finish integer; c text; quote_char text;
  tag text; attr text; val text; result text := ''; attrs jsonb;
  closing boolean; self_closing boolean; valid boolean; spaced boolean;
  seen text[]; drop_tag text := ''; drop_depth integer := 0;
  allowed constant text[] := ARRAY['p','br','b','strong','i','em','u','ul','ol','li',
    'h1','h2','h3','h4','h5','h6','blockquote','div','table','thead','tbody','tfoot','tr','th','td','a','img','sup','sub','span'];
  raw_tags constant text[] := ARRAY['script','style','svg','math','iframe','object','embed',
    'template','textarea','title','xmp','noembed','noframes','noscript','plaintext'];
BEGIN
  WHILE i <= n LOOP
    IF substr(s, i, 1) <> '<' THEN
      j := strpos(substr(s, i), '<');
      IF j = 0 THEN j := n + 1; ELSE j := i + j - 1; END IF;
      IF drop_depth = 0 THEN
        result := result || private.escape_learning_material_html(substr(s, i, j - i));
      END IF;
      i := j; CONTINUE;
    END IF;
    IF substr(s, i, 4) = '<!--' THEN
      j := strpos(substr(s, i + 4), '-->');
      IF j = 0 THEN EXIT; END IF;
      i := i + 4 + j + 2; CONTINUE;
    END IF;

    -- Find '>' only outside quotes. Backslashes do NOT escape HTML quotes.
    j := i + 1; quote_char := ''; valid := true;
    WHILE j <= n LOOP
      c := substr(s, j, 1);
      IF quote_char <> '' THEN
        IF c = quote_char THEN quote_char := ''; END IF;
      ELSIF c IN ('"', '''') THEN quote_char := c;
      ELSIF c = '>' THEN EXIT;
      ELSIF c = '<' THEN valid := false;
      END IF;
      j := j + 1;
    END LOOP;
    IF j > n THEN EXIT; END IF;
    finish := j; k := i + 1; i := j + 1;
    closing := substr(s, k, 1) = '/';
    IF closing THEN k := k + 1; END IF;
    start_at := k;
    WHILE k < finish AND substr(s, k, 1) ~ '^[A-Za-z0-9]$' LOOP k := k + 1; END LOOP;
    tag := lower(substr(s, start_at, k - start_at));
    IF tag = '' OR substr(tag, 1, 1) !~ '^[a-z]$'
       OR (k < finish AND substr(s, k, 1) NOT IN (' ', E'\t', E'\n', E'\r', E'\f', '/')) THEN
      CONTINUE;
    END IF;

    -- Recognize raw names before attribute validation: even <script/bad> drops
    -- its contents. Nested same-name subtrees are counted conservatively.
    IF drop_depth > 0 THEN
      IF tag = drop_tag THEN
        IF closing THEN drop_depth := drop_depth - 1;
        ELSE drop_depth := drop_depth + 1; END IF;
      END IF;
      CONTINUE;
    END IF;
    IF NOT closing AND tag = ANY(raw_tags) THEN
      drop_tag := tag; drop_depth := 1; CONTINUE;
    END IF;
    IF NOT (tag = ANY(allowed)) THEN CONTINUE; END IF;
    attrs := '{}'::jsonb; seen := ARRAY[]::text[]; self_closing := false;
    WHILE k < finish LOOP
      start_at := k;
      WHILE k < finish AND substr(s, k, 1) IN (' ', E'\t', E'\n', E'\r', E'\f') LOOP k := k + 1; END LOOP;
      spaced := k > start_at;
      IF k = finish THEN EXIT; END IF;
      IF substr(s, k, 1) = '/' AND k = finish - 1 THEN self_closing := true; k := finish; EXIT; END IF;
      IF closing OR NOT spaced THEN valid := false; EXIT; END IF;
      start_at := k;
      WHILE k < finish AND substr(s, k, 1) ~ '^[A-Za-z0-9_:-]$' LOOP k := k + 1; END LOOP;
      attr := lower(substr(s, start_at, k - start_at));
      IF attr = '' OR attr = ANY(seen) THEN valid := false; EXIT; END IF;
      seen := array_append(seen, attr);
      WHILE k < finish AND substr(s, k, 1) IN (' ', E'\t', E'\n', E'\r', E'\f') LOOP k := k + 1; END LOOP;
      IF substr(s, k, 1) <> '=' THEN
        -- Boolean attributes are not part of the output vocabulary. Restore the
        -- delimiter so the next attribute still has to be whitespace-separated.
        k := start_at + length(attr); CONTINUE;
      END IF;
      k := k + 1;
      WHILE k < finish AND substr(s, k, 1) IN (' ', E'\t', E'\n', E'\r', E'\f') LOOP k := k + 1; END LOOP;
      IF k >= finish THEN valid := false; EXIT; END IF;
      quote_char := substr(s, k, 1);
      IF quote_char IN ('"', '''') THEN
        k := k + 1; start_at := k;
        WHILE k < finish AND substr(s, k, 1) <> quote_char LOOP k := k + 1; END LOOP;
        IF k >= finish THEN valid := false; EXIT; END IF;
        val := substr(s, start_at, k - start_at); k := k + 1;
      ELSE
        start_at := k;
        WHILE k < finish AND substr(s, k, 1) NOT IN (' ', E'\t', E'\n', E'\r', E'\f') LOOP
          IF substr(s, k, 1) IN ('"', '''', '<', '=', '`') THEN valid := false; END IF;
          k := k + 1;
        END LOOP;
        val := substr(s, start_at, k - start_at);
      END IF;
      IF (tag = 'a' AND attr = 'href') OR (tag = 'img' AND attr = 'src') THEN
        IF private.learning_material_url_is_safe(val) THEN attrs := attrs || jsonb_build_object(attr, val); END IF;
      ELSIF tag = 'span' AND attr = 'data-math' AND private.learning_material_math_is_safe(val) THEN
        attrs := attrs || jsonb_build_object(attr, private.escape_learning_material_html(val));
      ELSIF tag = 'span' AND attr = 'data-display' AND val IN ('inline', 'display') THEN
        attrs := attrs || jsonb_build_object(attr, val);
      ELSIF tag = 'img' AND attr = 'alt' THEN
        attrs := attrs || jsonb_build_object(attr, private.escape_learning_material_html(val));
      ELSIF tag = 'img' AND attr IN ('width', 'height') AND val ~ '^[1-9][0-9]{0,3}$' THEN
        attrs := attrs || jsonb_build_object(attr, val);
      END IF;
    END LOOP;
    IF NOT valid THEN CONTINUE; END IF;
    IF closing THEN
      IF tag NOT IN ('br', 'img') AND NOT self_closing THEN result := result || '</' || tag || '>'; END IF;
      CONTINUE;
    END IF;
    IF tag = 'img' AND NOT (attrs ? 'src') THEN CONTINUE; END IF;
    result := result || '<' || tag;
    IF tag = 'span' AND NOT (attrs ? 'data-math' AND attrs ? 'data-display') THEN
      attrs := attrs - 'data-math' - 'data-display';
    END IF;
    FOREACH attr IN ARRAY ARRAY['href','src','alt','width','height','data-math','data-display'] LOOP
      -- URL/dimension alphabets need no escaping; alt was escaped above.
      IF attrs ? attr THEN result := result || ' ' || attr || '="' || (attrs ->> attr) || '"'; END IF;
    END LOOP;
    result := result || '>';
    IF self_closing AND tag NOT IN ('br', 'img') THEN result := result || '</' || tag || '>'; END IF;
  END LOOP;
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION private.sanitize_learning_material(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.master_topic_material_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  -- Only touched material is normalized; editing other fields retains existing values.
  IF TG_OP = 'INSERT' OR NEW.learning_material IS DISTINCT FROM OLD.learning_material THEN
    IF octet_length(coalesce(NEW.learning_material, '')) > 262144 THEN
      RAISE EXCEPTION 'Materi maksimal 256 KiB.' USING ERRCODE = '22023';
    END IF;
    NEW.learning_material := private.sanitize_learning_material(NEW.learning_material);
  END IF;
  NEW.learning_material_url := coalesce(NEW.learning_material_url, '');
  IF NEW.icon IS DISTINCT FROM OLD.icon AND coalesce(NEW.icon, '') <> ''
     AND NEW.icon !~* '^(https?://[^[:space:]\\]+|/[^/\\[:space:]][^\\[:space:]]*)$' THEN
    RAISE EXCEPTION 'URL ikon tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF NEW.learning_material_url IS DISTINCT FROM OLD.learning_material_url AND NEW.learning_material_url <> ''
     AND NEW.learning_material_url !~* '^(https?://[^[:space:]\\]+|/[^/\\[:space:]][^\\[:space:]]*)$' THEN
    RAISE EXCEPTION 'URL materi tidak valid.' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.master_topic_material_guard() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS master_topic_material_guard ON public.subject_topics;
CREATE TRIGGER master_topic_material_guard BEFORE INSERT OR UPDATE ON public.subject_topics
FOR EACH ROW EXECUTE FUNCTION private.master_topic_material_guard();

CREATE OR REPLACE FUNCTION private.master_setting_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  IF NEW.id IS DISTINCT FROM OLD.id AND TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'UUID settings tidak dapat diubah.' USING ERRCODE = '22023';
  END IF;
  IF nullif(btrim(NEW."group"), '') IS NULL OR nullif(btrim(NEW.name), '') IS NULL
    OR NEW.value IS NULL OR NEW.options IS NULL OR NEW.description IS NULL
    OR NEW.type IS NULL OR NEW.type NOT IN ('BOOL', 'TEXT', 'OPTIONS') THEN
    RAISE EXCEPTION 'Grup/nama wajib diisi dan tipe harus BOOL, TEXT, atau OPTIONS.' USING ERRCODE = '22023';
  END IF;
  IF NEW.type = 'BOOL' AND NEW.value NOT IN ('0', '1') THEN
    RAISE EXCEPTION 'Nilai BOOL harus berupa teks 0 atau 1.' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.master_setting_guard() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS master_setting_guard ON public.settings;
CREATE TRIGGER master_setting_guard BEFORE INSERT OR UPDATE ON public.settings
FOR EACH ROW EXECUTE FUNCTION private.master_setting_guard();

ALTER TABLE public.settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.settings FROM PUBLIC, anon, authenticated;

-- Existing subscription UI needs only these published, non-secret SYSTEM keys.
-- AUTO_CALC_COMPETENCY is also consumed by existing SECURITY DEFINER submit RPCs.
CREATE OR REPLACE FUNCTION public.get_setting(p_name text, p_group text DEFAULT 'SYSTEM')
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE grp text := coalesce(nullif(btrim(p_group), ''), 'SYSTEM'); result text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF NOT coalesce(private.is_super_admin(), false) AND NOT (
    grp = 'SYSTEM' AND btrim(p_name) IN ('WA_NUMBER', 'WA_MSG_SISWA', 'WA_MSG_SEKOLAH', 'AUTO_CALC_COMPETENCY', 'TRIAL_TRYOUT_COUNTER', 'TRIAL_GAMIFICATION_COUNTER')
  ) THEN
    RAISE EXCEPTION 'Setting restricted to super admin' USING ERRCODE = '42501';
  END IF;
  SELECT value INTO result FROM public.settings WHERE "group" = grp AND name = btrim(p_name) ORDER BY id LIMIT 1;
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.get_setting(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_setting(text, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
