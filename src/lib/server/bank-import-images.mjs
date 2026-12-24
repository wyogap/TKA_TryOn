import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import path from "node:path";

const MIME_BY_EXT = {
  png: "image/png",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  webp: "image/webp",
  gif: "image/gif",
  svg: "image/svg+xml",
};

const EXT_BY_MIME = {
  "image/png": "png",
  "image/jpeg": "jpg",
  "image/webp": "webp",
  "image/gif": "gif",
  "image/svg+xml": "svg",
};

const IMG_SRC_RE = /(<img\b[^>]*?\bsrc\s*=\s*)(["'])((?:https?:\/\/|\/(?!\/))[^"']+)\2/gi;

/**
 * Mengunggah gambar dari URL internal (`/media/...` di `public/`) maupun URL eksternal
 * (`http(s)://...`) yang direferensikan oleh tag `<img>` ke Supabase Storage, lalu mengganti
 * atribut `src` dengan URL publik storage.
 */
export async function rewriteBankImportImages(
  rows,
  {
    supabase,
    userId,
    publicDir = path.resolve(process.cwd(), "public"),
    bucket = "avatars",
    readLocalFile = readFile,
    fetcher = fetch,
  },
) {
  if (!Array.isArray(rows) || rows.length === 0) return rows;
  const cache = new Map();
  const rootDir = path.resolve(publicDir);

  async function resolveStorageUrl(rawSrc) {
    if (cache.has(rawSrc)) return cache.get(rawSrc);

    let bytes;
    let ext;
    let contentType;

    if (/^https?:\/\//i.test(rawSrc)) {
      if (rawSrc.includes(`/storage/v1/object/public/${bucket}/`)) {
        cache.set(rawSrc, rawSrc);
        return rawSrc;
      }
      try {
        const res = await fetcher(rawSrc);
        if (!res.ok) {
          cache.set(rawSrc, rawSrc);
          return rawSrc;
        }
        const rawMime = String(res.headers?.get?.("content-type") || "").split(";")[0].trim().toLowerCase();
        const urlExt = path.extname(new URL(rawSrc).pathname).slice(1).toLowerCase();
        ext = EXT_BY_MIME[rawMime] || (MIME_BY_EXT[urlExt] ? urlExt : "");
        contentType = MIME_BY_EXT[ext] || (EXT_BY_MIME[rawMime] ? rawMime : "");
        if (!ext || !contentType) {
          cache.set(rawSrc, rawSrc);
          return rawSrc;
        }
        bytes = Buffer.from(await res.arrayBuffer());
      } catch {
        cache.set(rawSrc, rawSrc);
        return rawSrc;
      }
    } else {
      const cleanRel = rawSrc.split(/[?#]/)[0].replace(/^\/+/, "");
      const absPath = path.resolve(rootDir, cleanRel);
      if (!absPath.startsWith(`${rootDir}${path.sep}`)) {
        cache.set(rawSrc, rawSrc);
        return rawSrc;
      }
      ext = path.extname(absPath).slice(1).toLowerCase();
      contentType = MIME_BY_EXT[ext];
      if (!contentType) {
        cache.set(rawSrc, rawSrc);
        return rawSrc;
      }
      try {
        bytes = await readLocalFile(absPath);
      } catch {
        cache.set(rawSrc, rawSrc);
        return rawSrc;
      }
    }

    const objectPath = `${userId}/bank-soal-images/${randomUUID()}.${ext}`;
    const storage = supabase.storage.from(bucket);
    const { error } = await storage.upload(objectPath, bytes, {
      contentType,
      cacheControl: "3600",
      upsert: false,
    });
    if (error) {
      throw new Error(`Gagal mengunggah gambar ${rawSrc} ke storage: ${error.message}`);
    }

    const { data } = storage.getPublicUrl(objectPath);
    const publicUrl = data?.publicUrl || rawSrc;
    cache.set(rawSrc, publicUrl);
    return publicUrl;
  }

  async function rewriteHtml(value) {
    if (typeof value !== "string" || !value.includes("<img")) return value;
    const matches = [...value.matchAll(IMG_SRC_RE)];
    let rewritten = value;
    if (matches.length > 0) {
      let result = "";
      let lastIndex = 0;
      for (const match of matches) {
        const [full, prefix, quote, src] = match;
        const replacementUrl = src.startsWith("//") ? src : await resolveStorageUrl(src);
        result += value.slice(lastIndex, match.index);
        result += `${prefix}${quote}${replacementUrl}${quote}`;
        lastIndex = match.index + full.length;
      }
      result += value.slice(lastIndex);
      rewritten = result;
    }
    return rewritten.replace(/\r?\n/g, "<br>");
  }

  const out = [];
  for (const row of rows) {
    if (!row || typeof row !== "object") {
      out.push(row);
      continue;
    }
    const next = {
      ...row,
      stimulus_text: await rewriteHtml(row.stimulus_text),
      question_text: await rewriteHtml(row.question_text),
      explanation: await rewriteHtml(row.explanation),
      clue: await rewriteHtml(row.clue),
    };
    if (Array.isArray(row.options)) {
      next.options = await Promise.all(
        row.options.map(async (opt) =>
          opt && typeof opt === "object"
            ? { ...opt, option_text: await rewriteHtml(opt.option_text) }
            : opt,
        ),
      );
    }
    if (Array.isArray(row.category_items)) {
      next.category_items = await Promise.all(
        row.category_items.map(async (item) =>
          item && typeof item === "object"
            ? { ...item, item_text: await rewriteHtml(item.item_text) }
            : item,
        ),
      );
    }
    out.push(next);
  }
  return out;
}

const STORAGE_IMG_SRC_RE = /<img\b[^>]*?\bsrc\s*=\s*(["'])(https?:\/\/[^"']+)\1/gi;

/**
 * Mengambil daftar path objek Supabase Storage (pada bucket tertentu) yang direferensikan
 * oleh tag `<img>` di dalam rows batch import.
 */
export function extractStoragePathsFromRows(rows, { bucket = "avatars" } = {}) {
  if (!Array.isArray(rows) || rows.length === 0) return [];
  const marker = `/storage/v1/object/public/${bucket}/`;
  const paths = new Set();

  const collect = (value) => {
    if (typeof value !== "string" || !value.includes("<img")) return;
    for (const match of value.matchAll(STORAGE_IMG_SRC_RE)) {
      const src = match[2];
      const idx = src.indexOf(marker);
      if (idx === -1) continue;
      const objectPath = decodeURIComponent(src.slice(idx + marker.length).split(/[?#]/)[0]);
      if (objectPath) paths.add(objectPath);
    }
  };

  for (const row of rows) {
    if (!row || typeof row !== "object") continue;
    collect(row.stimulus_text);
    collect(row.question_text);
    collect(row.explanation);
    collect(row.clue);
    if (Array.isArray(row.options)) {
      for (const opt of row.options) collect(opt?.option_text);
    }
    if (Array.isArray(row.category_items)) {
      for (const item of row.category_items) collect(item?.item_text);
    }
  }
  return [...paths];
}
