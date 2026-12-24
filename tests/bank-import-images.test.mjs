import test from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { extractStoragePathsFromRows, rewriteBankImportImages } from '../src/lib/server/bank-import-images.mjs';

test('rewriteBankImportImages uploads local <img> files to Supabase Storage and rewrites src', async () => {
  const uploads = [];
  const supabase = {
    storage: {
      from(bucket) {
        return {
          async upload(objectPath, bytes, opts) {
            uploads.push({ bucket, objectPath, bytes, opts });
            return { error: null };
          },
          getPublicUrl(objectPath) {
            return { data: { publicUrl: `https://cdn.example.test/storage/v1/object/public/${bucket}/${objectPath}` } };
          },
        };
      },
    },
  };

  const rows = [
    {
      question_text: '<p>Perhatikan gambar:</p>\n<img src="/media/bank-soal-bi-sd/AI-20261223-SD-0083_vis_1.png" alt="Diagram soal" width="800">',
      stimulus_text: '<img src="/media/bank-soal-bi-sd/AI-20261223-SD-0083_vis_1.png">',
      options: [
        { option_code: 'A', option_text: '<img src="/media/bank-soal-bi-sd/opt.png">' },
        { option_code: 'B', option_text: '<img src="https://external.example.test/diagram.webp">' },
      ],
    },
  ];

  const rewritten = await rewriteBankImportImages(rows, {
    supabase,
    userId: 'admin-1',
    publicDir: path.resolve('public'),
    readLocalFile: async (absPath) => Buffer.from(`img:${path.basename(absPath)}`),
    fetcher: async () => ({
      ok: true,
      headers: new Headers({ 'content-type': 'image/webp' }),
      arrayBuffer: async () => Buffer.from('ext-webp'),
    }),
  });

  // Same image referenced twice is uploaded once (cached); external URL is also uploaded.
  assert.equal(uploads.length, 3);
  assert.equal(uploads[0].bucket, 'avatars');
  assert.match(uploads[0].objectPath, /^admin-1\/bank-soal-images\/.+\.png$/);
  assert.match(uploads[2].objectPath, /^admin-1\/bank-soal-images\/.+\.webp$/);
  assert.match(
    rewritten[0].question_text,
    /<\/p><br><img src="https:\/\/cdn\.example\.test\/storage\/v1\/object\/public\/avatars\/admin-1\/bank-soal-images\/.+\.png" alt="Diagram soal" width="800"/,
  );
  assert.match(
    rewritten[0].options[0].option_text,
    /src="https:\/\/cdn\.example\.test\/storage\/v1\/object\/public\/avatars\/admin-1\/bank-soal-images\/.+\.png"/,
  );

  const extracted = extractStoragePathsFromRows(rewritten, { bucket: 'avatars' });
  assert.equal(extracted.length, 3);
  assert.ok(extracted.every((p) => p.startsWith('admin-1/bank-soal-images/')));
});
