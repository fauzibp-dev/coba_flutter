import {
  DeleteObjectCommand, GetObjectCommand, HeadObjectCommand, PutObjectCommand, S3Client,
} from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';
import { readBody, RequestError } from './gateway.mjs';

const images = new Map([
  ['jpg', 'image/jpeg'], ['jpeg', 'image/jpeg'], ['png', 'image/png'], ['webp', 'image/webp'],
]);
const policies = new Map([
  ['product-images', { public: true, extensions: images, size: 5 }],
  ['review-images', { public: true, extensions: images, size: 5 }],
  ['payment-proofs', { public: false, extensions: new Map([...images, ['pdf', 'application/pdf']]), size: 5 }],
  ['return-evidence', {
    public: false, extensions: new Map([...images, ['pdf', 'application/pdf'], ['mp4', 'video/mp4']]), size: 8,
  }],
  ['chat-attachments', { public: false, extensions: images, size: 5 }],
]);
const uuid = '[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}';
const keyFormat = new RegExp('^' + uuid + '/' + uuid + '/[a-z0-9_-]+[.][a-z0-9]+$', 'i');

export function createStorage(env) {
  const endpoint = env.AWS_ENDPOINT_URL_S3 ?? env.KKMP_STORAGE_ENDPOINT;
  const configured = Boolean(endpoint && (env.AWS_REGION || env.KKMP_STORAGE_REGION)
    && env.AWS_ACCESS_KEY_ID && env.AWS_SECRET_ACCESS_KEY);
  const client = configured ? new S3Client({
    endpoint,
    region: env.AWS_REGION ?? env.KKMP_STORAGE_REGION,
    forcePathStyle: true,
    requestChecksumCalculation: 'WHEN_REQUIRED',
    responseChecksumValidation: 'WHEN_REQUIRED',
  }) : null;
  return {
    configured,
    publicUrl(bucket, key) {
      return new URL(bucket + '/' + key, endpoint + '/').href;
    },
    async exists(bucket, key) {
      try {
        await client.send(new HeadObjectCommand({ Bucket: bucket, Key: key }));
        return true;
      } catch (error) {
        if (error.$metadata?.httpStatusCode === 404) return false;
        throw error;
      }
    },
    async upload(bucket, key, body, mime) {
      await client.send(new PutObjectCommand({
        Bucket: bucket, Key: key, Body: body, ContentType: mime, IfNoneMatch: '*',
      }));
    },
    sign(bucket, key) {
      return getSignedUrl(client, new GetObjectCommand({ Bucket: bucket, Key: key }), { expiresIn: 900 });
    },
    async remove(bucket, key) {
      await client.send(new DeleteObjectCommand({ Bucket: bucket, Key: key }));
    },
  };
}

export function createMediaHandler(storage, supabaseUrl, supabasePublicKey, fetcher = fetch) {
  async function copyLegacyObject(request, bucket, key, policy) {
    if (!storage.configured || !supabasePublicKey) return false;
    const legacyUrl = new URL('/storage/v1/object/authenticated/' + bucket + '/' + key, supabaseUrl);
    try {
      const response = await fetcher(legacyUrl, {
        headers: {
          authorization: request.headers.get('authorization'),
          apikey: supabasePublicKey,
        },
        redirect: 'manual',
        signal: AbortSignal.timeout(8000),
      });
      if (!response.ok) {
        await response.body?.cancel();
        return false;
      }
      const mime = policy.extensions.get(key.split('.').at(-1).toLowerCase());
      const body = await readBody(response, policy.size * 1024 * 1024);
      if (!mime || !body?.length) return false;
      try {
        await storage.upload(bucket, key, body, mime);
      } catch (error) {
        if (error.$metadata?.httpStatusCode !== 412) return false;
      }
      return true;
    } catch {
      return false;
    }
  }

  return {
    configured: storage.configured,
    async handle(request, url, authorize, visibleReviewImage) {
      const [, , , route, bucket, ...path] = url.pathname.split('/');
      const key = path.join('/');
      const policy = policies.get(bucket);
      if (!policy || !keyFormat.test(key)) throw new RequestError(404, 'Berkas tidak ditemukan.');

      if (route === 'public' && request.method === 'GET' && policy.public) {
        if (bucket === 'review-images') {
          if (!storage.configured || !await visibleReviewImage(key) || !await storage.exists(bucket, key)) {
            throw new RequestError(404, 'Foto ulasan tidak ditemukan.');
          }
          return new Response(null, {
            status: 302,
            headers: { location: await storage.sign(bucket, key), 'cache-control': 'no-store' },
          });
        }
        const target = storage.configured && await storage.exists(bucket, key)
          ? storage.publicUrl(bucket, key)
          : new URL('/storage/v1/object/public/' + bucket + '/' + key, supabaseUrl).href;
        return new Response(null, {
          status: 302,
          headers: { location: target, 'cache-control': 'public, max-age=60' },
        });
      }

      if (route === 'sign' && request.method === 'GET' && !policy.public) {
        await authorize(bucket, key, 'read');
        if (!storage.configured || (!await storage.exists(bucket, key) &&
            !await copyLegacyObject(request, bucket, key, policy))) {
          // The mobile client can ask legacy Storage for a signed URL under its own session.
          return Response.json({ code: 'LEGACY_MEDIA' }, { status: 404 });
        }
        return Response.json({ url: await storage.sign(bucket, key) },
          { headers: { 'cache-control': 'private, no-store' } });
      }

      if (route === 'object' && request.method === 'PUT') {
        await authorize(bucket, key, 'upload');
        if (!storage.configured) throw new RequestError(503, 'Penyimpanan berkas belum tersedia.');
        const extension = key.split('.').at(-1).toLowerCase();
        const mime = policy.extensions.get(extension);
        if (!mime || request.headers.get('content-type') !== mime) {
          throw new RequestError(415, 'Format berkas tidak didukung.');
        }
        const body = await readBody(request, policy.size * 1024 * 1024);
        if (!body?.length) throw new RequestError(400, 'Berkas kosong.');
        try {
          await storage.upload(bucket, key, body, mime);
        } catch (error) {
          if (error.$metadata?.httpStatusCode === 412) {
            throw new RequestError(409, 'Nama berkas sudah dipakai.');
          }
          throw error;
        }
        return Response.json({ path: key }, { status: 201 });
      }

      if (route === 'object' && request.method === 'DELETE') {
        await authorize(bucket, key, 'delete');
        if (!storage.configured) throw new RequestError(503, 'Penyimpanan berkas belum tersedia.');
        await storage.remove(bucket, key);
        return new Response(null, { status: 204 });
      }

      throw new RequestError(404, 'Rute berkas tidak tersedia.');
    },
  };
}
