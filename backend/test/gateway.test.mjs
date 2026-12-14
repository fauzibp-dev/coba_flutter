import assert from 'node:assert/strict';
import test from 'node:test';
import { createLocalJWKSet, exportJWK, generateKeyPair, jwtVerify, SignJWT } from 'jose';
import { parseTriggerInvocation } from '@neon/functions/triggers';
import { createGateway, createSessionVerifier } from '../src/gateway.mjs';

const source = 'https://source.example';
const database = 'https://database.example/neondb/rest/v1';
const endpoint = 'https://gateway.example';
const userId = '2daf7a41-6704-4817-b31f-466cb0b07969';
const sourceKeys = await generateKeyPair('ES256', { extractable: true });
const sourceJwk = { ...await exportJWK(sourceKeys.publicKey), kid: 'auth-key' };
const gatewayKeys = await generateKeyPair('ES256', { extractable: true });
const gatewayJwk = { ...await exportJWK(gatewayKeys.privateKey), kid: 'gateway-key' };
const slug = 'kkmp-expire-orders';

function userToken({ issuer = source + '/auth/v1', role = 'authenticated' } = {}) {
  return new SignJWT({ email: 'tester@example.test', role, user_metadata: { full_name: 'QA' } })
    .setProtectedHeader({ alg: 'ES256', kid: 'auth-key' })
    .setIssuer(issuer)
    .setAudience('authenticated')
    .setSubject(userId)
    .setExpirationTime('2m')
    .sign(sourceKeys.privateKey);
}

function fixture() {
  const requests = [];
  const gateway = createGateway({
    signingJwk: gatewayJwk,
    dataApiUrl: database,
    verifySession: createSessionVerifier(source, createLocalJWKSet({ keys: [sourceJwk] })),
    media: { configured: false },
    parseSchedule: parseTriggerInvocation,
    fetcher: async (url, init) => {
      const token = init.headers.get('authorization').slice('Bearer '.length);
      const { payload } = await jwtVerify(token, gatewayKeys.publicKey, { audience: 'kkmp-kerten-data' });
      requests.push({ url: new URL(url), init, payload });
      if (String(url).endsWith('/kkmp_sync_identity_v1')) return new Response(null, { status: 204 });
      if (String(url).endsWith('/expire_unpaid_orders')) return Response.json(2);
      return Response.json([], { headers: { 'content-range': '0-0/0' } });
    },
  });
  return { requests, send: (path, init) => gateway.fetch(new Request(endpoint + path, init)) };
}

test('guest browsing runs as anon and keeps the database signing key private', async () => {
  const { send, requests } = fixture();
  const jwks = await (await send('/.well-known/jwks.json')).json();
  assert.equal(jwks.keys[0].kid, gatewayJwk.kid);
  assert.ok(!('d' in jwks.keys[0]));
  const response = await send('/rest/v1/products?select=id%2Cname');
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('content-range'), '0-0/0');
  assert.equal(requests[0].url.searchParams.get('select'), 'id,name');
  assert.equal(requests[0].payload.role, 'anon');
  assert.ok(!('sub' in requests[0].payload));
  assert.equal((await send('/rest/v1/orders')).status, 401);
  assert.equal((await send('/rest/v1/products', { method: 'POST', body: '{}' })).status, 401);
  assert.equal(requests.length, 1);
});

test('an existing session synchronizes the same account ID before sending writes', async () => {
  const { send, requests } = fixture();
  const inputToken = await userToken();
  const headers = { authorization: 'Bearer ' + inputToken, 'content-type': 'application/json' };
  const body = '{"p_payment_method":"cod"}';
  const response = await send('/rest/v1/rpc/create_checkout_v2', { method: 'POST', headers, body });
  assert.equal(response.status, 200);
  assert.equal(requests[0].url.pathname, '/neondb/rest/v1/rpc/kkmp_sync_identity_v1');
  assert.equal(requests[1].url.pathname, '/neondb/rest/v1/rpc/create_checkout_v2');
  assert.equal(requests[1].init.body.toString(), body);
  assert.equal(requests[1].payload.sub, userId);
  assert.equal(requests[1].payload.role, 'authenticated');
  assert.notEqual(requests[1].init.headers.get('authorization'), headers.authorization);
  assert.equal((await send('/rest/v1/orders', { headers })).status, 200);
  assert.equal(requests.length, 3);
});

test('expired, malformed, wrong-issuer and privileged auth sessions cannot become guests', async () => {
  const { send, requests } = fixture();
  const expired = await new SignJWT({ role: 'authenticated' })
    .setProtectedHeader({ alg: 'ES256', kid: 'auth-key' })
    .setAudience('authenticated')
    .setIssuer(source + '/auth/v1')
    .setSubject(userId)
    .setExpirationTime('1m ago')
    .sign(sourceKeys.privateKey);
  for (const token of [
    expired, 'invalid-token', await userToken({ issuer: 'https://other.example/auth/v1' }),
    await userToken({ role: 'service_role' }),
  ]) {
    assert.equal((await send('/rest/v1/products', { headers: { authorization: 'Bearer ' + token } })).status, 401);
  }
  assert.equal(requests.length, 0);
});

test('the configured Neon trigger runs with the scheduler role and no user identity', async () => {
  const { send, requests } = fixture();
  assert.equal((await send('/jobs/expire-orders', { method: 'POST' })).status, 401);

  const response = await send('/jobs/expire-orders', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-neon-trigger-invocation-id': 'fixture' },
    body: JSON.stringify({
      version: 1, invocation_id: 'fixture',
      trigger: { type: 'schedule', id: 'trigger-fixture', name: slug },
      data: { scheduled_at: '2026-12-14T00:00:00Z' },
    }),
  });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { expired: 2 });
  assert.equal(requests[0].payload.role, 'kkmp_scheduler');
  assert.ok(!('sub' in requests[0].payload));
});
