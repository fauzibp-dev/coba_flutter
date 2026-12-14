import assert from 'node:assert/strict';
import test from 'node:test';
import { createMediaHandler } from '../src/media.mjs';

const key = 'd37f5557-3c63-4635-8327-1a5c1fcbcfad/490cb710-04ba-403c-b183-222c477939ab/file.jpg';
const source = 'https://source.example';
const app = 'https://gateway.example';
const signed = 'https://storage.example/photo?signature=test';

test('an unpublished review image remains private', async () => {
  let signedCount = 0;
  const media = createMediaHandler({
    configured: true,
    exists: async () => true,
    sign: async () => { signedCount++; return signed; },
  }, source);
  const url = new URL('/media/v1/public/review-images/' + key, app);
  await assert.rejects(media.handle(new Request(url), url, null, async () => false),
    { status: 404 });
  assert.equal(signedCount, 0);
  const response = await media.handle(new Request(url), url, null, async () => true);
  assert.equal(response.status, 302);
  assert.equal(response.headers.get('location'), signed);
});

test('an authorized legacy media read copies the bytes into the private bucket', async () => {
  const records = [];
  const image = Buffer.from([255, 216, 255, 0]);
  const media = createMediaHandler({
    configured: true,
    exists: async () => false,
    upload: async (...args) => records.push(args),
    sign: async () => signed,
  }, source, 'test-public-key', async (url, init) => {
    assert.equal(url.pathname, '/storage/v1/object/authenticated/chat-attachments/' + key);
    assert.equal(init.headers.authorization, 'Bearer signed-source-session');
    return new Response(image);
  });
  const url = new URL('/media/v1/sign/chat-attachments/' + key, app);
  let permitted = false;
  const response = await media.handle(
    new Request(url, { headers: { authorization: 'Bearer signed-source-session' } }),
    url,
    async (bucket, path, operation) => {
      assert.deepEqual([bucket, path, operation], ['chat-attachments', key, 'read']);
      permitted = true;
    },
  );
  assert.equal(permitted, true);
  assert.deepEqual(records, [['chat-attachments', key, image, 'image/jpeg']]);
  assert.deepEqual(await response.json(), { url: signed });
});
