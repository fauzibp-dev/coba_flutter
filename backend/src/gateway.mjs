import { createRemoteJWKSet, importJWK, jwtVerify, SignJWT } from 'jose';

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const publicTables = new Set([
  'app_settings', 'banners', 'campaign_products', 'campaigns', 'categories',
  'inventory', 'product_images', 'product_option_values', 'product_options',
  'products', 'review_images', 'reviews', 'stores',
  'variant_option_values',
]);
const appTables = new Set([
  ...publicTables,
  'account_deletion_requests', 'addresses', 'cart_items', 'carts',
  'client_error_logs', 'conversations', 'delivery_zones',
  'manual_payment_proofs', 'messages', 'notification_preferences',
  'notifications', 'orders', 'product_views', 'profiles',
  'purchase_orders', 'return_evidence', 'returns',
  'review_helpful_votes', 'search_history', 'shipments', 'stocktake_items', 'stocktakes',
  'store_members', 'store_settings', 'suppliers', 'vouchers', 'wishlists',
]);
const appRpcs = new Set([
  'kkmp_category_save_v1','kkmp_variant_metadata_v1',
  'kkmp_product_primary_image_v1',
  'kkmp_cms_media_add_v1','kkmp_cms_media_list_v1','kkmp_cms_media_read_v1',
  'kkmp_catalog_save_v1', 'kkmp_po_create_v1', 'kkmp_po_add_item_v1', 'kkmp_po_order_v1', 'kkmp_po_receive_v2', 'kkmp_stocktake_create_v2', 'kkmp_stocktake_count_v2', 'kkmp_stocktake_cancel_v2', 'kkmp_stocktake_complete_v2',
  'kkmp_finance_journal_v1',
  'kkmp_warehouse_products_v1',
  'kkmp_cms_save_v1','kkmp_cms_admin_v1','kkmp_cms_publish_v1','kkmp_cms_unpublish_v1','kkmp_cms_public_v1','kkmp_web_catalog_v1',
  'kkmp_finance_reconciliation_v1',
  'kkmp_pos_catalog_v1', 'kkmp_pos_state_v1', 'kkmp_pos_open_v1', 'kkmp_pos_set_cost_v1', 'kkmp_pos_sale_v1', 'kkmp_pos_expense_v1', 'kkmp_pos_close_v1', 'kkmp_pos_receipt_v1', 'kkmp_pos_report_v1',
  'add_to_cart', 'admin_update_order_status',
  'archive_product', 'archive_product_variant', 'cancel_my_order',
  'capture_client_error', 'create_checkout_v2',
  'is_platform_super_admin', 'quote_checkout_v2', 
  'record_product_view', 'request_return_v2',
  'save_product_core', 'save_product_variant', 'search_products_v2',
  'set_cart_quantity', 'submit_manual_payment_proof',
  'superadmin_audit_logs', 'superadmin_commerce_analytics', 'superadmin_dashboard', 'superadmin_list_banners',
  'superadmin_list_categories', 'superadmin_list_conversations',
  'superadmin_list_integrations', 'superadmin_list_orders',
  'superadmin_list_products', 'superadmin_list_returns',
  'superadmin_list_stores', 'superadmin_list_sync_logs',
  'superadmin_list_users', 'superadmin_list_vouchers',
  'superadmin_mark_conversation_read', 'superadmin_privacy_queue',
  'superadmin_save_banner', 'superadmin_save_category',
  'superadmin_save_integration', 'superadmin_save_product',
  'superadmin_save_store', 'superadmin_save_voucher',
  'superadmin_send_notification', 'superadmin_set_platform_admin',
  'superadmin_set_store_member', 'superadmin_update_return_status',
  'update_shipment_status', 'verify_manual_payment_proof',
]);
const databaseHeaders = [
  'accept', 'content-type', 'if-match', 'if-none-match', 'prefer',
  'range', 'range-unit', 'x-client-info',
];
const responseHeaders = ['content-type', 'content-range', 'location', 'preference-applied'];
const methods = new Set(['GET', 'HEAD', 'POST', 'PATCH', 'PUT', 'DELETE']);
const issuer = 'urn:kkmp-kerten:gateway';
const audience = 'kkmp-kerten-data';

export class RequestError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

export async function readBody(request, maxBytes) {
  const contentLength = request.headers.get('content-length');
  if (contentLength !== null && Number(contentLength) > maxBytes) {
    throw new RequestError(413, 'Ukuran data melebihi batas.');
  }
  if (!request.body) return null;
  const reader = request.body.getReader();
  const chunks = [];
  let size = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > maxBytes) {
        await reader.cancel();
        throw new RequestError(413, 'Ukuran data melebihi batas.');
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  return Buffer.concat(chunks, size);
}

function requestHeaders(request, names) {
  return new Headers(names.flatMap((name) => {
    const value = request.headers.get(name);
    return value === null ? [] : [[name, value]];
  }));
}

export function createSessionVerifier(supabaseUrl, keys) {
  const authIssuer = new URL('/auth/v1', supabaseUrl).href;
  const keySet = keys ?? createRemoteJWKSet(new URL(authIssuer + '/.well-known/jwks.json'));
  return async (request) => {
    const authorization = request.headers.get('authorization');
    if (authorization === null) return null;
    const bearer = /^Bearer ([A-Za-z0-9._-]+)$/i.exec(authorization);
    if (!bearer || bearer[1].length > 8192) {
      throw new RequestError(401, 'Sesi tidak valid. Silakan masuk lagi.');
    }
    try {
      const { payload } = await jwtVerify(bearer[1], keySet, {
        issuer: authIssuer,
        audience: 'authenticated',
        algorithms: ['ES256'],
        requiredClaims: ['sub', 'exp', 'role'],
      });
      if (!uuid.test(payload.sub) || payload.role !== 'authenticated' || payload.is_anonymous === true) {
        throw new Error('Unexpected session claims');
      }
      return {
        id: payload.sub,
        expiresAt: payload.exp,
        email: typeof payload.email === 'string' ? payload.email : null,
        name: typeof payload.user_metadata?.full_name === 'string'
          ? payload.user_metadata.full_name.slice(0, 120)
          : null,
      };
    } catch {
      throw new RequestError(401, 'Sesi tidak valid. Silakan masuk lagi.');
    }
  };
}

export function createGateway({
  signingJwk,
  dataApiUrl,
  verifySession,
  media,
  fetcher = fetch,
  webOrigins = [],
  parseSchedule,
}) {
  const { d, ...publicJwk } = signingJwk;
  const key = importJWK(signingJwk, 'ES256');
  const endpoint = dataApiUrl ? new URL(dataApiUrl.replace(/\/$/, '') + '/') : null;
  const synchronized = new Map();

  async function dataToken(session, role = session ? 'authenticated' : 'anon') {
    const now = Math.floor(Date.now() / 1000);
    const expiresAt = Math.min(now + 120, session?.expiresAt ?? now + 120);
    const claims = session
      ? { role, sub: session.id, email: session.email, name: session.name }
      : { role };
    return new SignJWT(claims)
      .setProtectedHeader({ alg: 'ES256', kid: publicJwk.kid, typ: 'JWT' })
      .setIssuer(issuer)
      .setAudience(audience)
      .setIssuedAt(now)
      .setExpirationTime(expiresAt)
      .sign(await key);
  }

  async function sendData(route, jwt, init = {}) {
    if (!endpoint) throw new RequestError(503, 'Layanan database belum tersedia.');
    const headers = new Headers(init.headers);
    headers.set('authorization', 'Bearer ' + jwt);
    return fetcher(new URL(route, endpoint), {
      ...init,
      headers,
      redirect: 'manual',
      signal: AbortSignal.timeout(12000),
    });
  }

  async function rpc(name, jwt, args = {}) {
    const response = await sendData('rpc/' + name, jwt, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(args),
    });
    if (!response.ok) {
      await response.body?.cancel();
      throw new RequestError(503, 'Layanan database belum dapat memproses permintaan.');
    }
    return response;
  }

  async function prepareSession(session, jwt) {
    if (!session) return;
    const lookup = session.id + ':' + (session.email ?? '');
    const entry = synchronized.get(lookup);
    if (entry && entry.until > Date.now()) return entry.ready;
    if (synchronized.size >= 256) synchronized.delete(synchronized.keys().next().value);
    const ready = rpc('kkmp_sync_identity_v1', jwt).then((response) => response.body?.cancel());
    synchronized.set(lookup, { ready, until: Date.now() + 60000 });
    try {
      await ready;
    } catch (error) {
      if (synchronized.get(lookup)?.ready === ready) synchronized.delete(lookup);
      throw error;
    }
  }

  async function dataRoute(request, url) {
    const match = /^\/rest\/v1\/(rpc\/)?([a-z][a-z0-9_]*)$/.exec(url.pathname);
    if (!match || !methods.has(request.method)) throw new RequestError(404, 'Rute tidak tersedia.');
    const [, isRpc, name] = match;
    if (!(isRpc ? appRpcs : appTables).has(name)) throw new RequestError(404, 'Rute tidak tersedia.');
    const session = await verifySession(request);
    if (!session) {
      const allowed = isRpc
        ? ['search_products_v2','kkmp_cms_public_v1','kkmp_web_catalog_v1','kkmp_cms_media_read_v1'].includes(name) && request.method === 'POST'
        : publicTables.has(name) && ['GET', 'HEAD'].includes(request.method);
      if (!allowed) throw new RequestError(401, 'Silakan masuk terlebih dahulu.');
    }
    const jwt = await dataToken(session);
    await prepareSession(session, jwt);
    const headers = requestHeaders(request, databaseHeaders);
    const body = await readBody(request, 512 * 1024);
    const response = await sendData((isRpc ? 'rpc/' : '') + name + url.search, jwt, {
      method: request.method,
      headers,
      body,
    });
    if (response.status >= 500 || (response.status >= 300 && response.status < 400 && response.status !== 304)) {
      await response.body?.cancel();
      throw new RequestError(503, 'Database belum dapat dihubungi.');
    }
    const outgoing = requestHeaders(response, responseHeaders);
    outgoing.set('cache-control', 'no-store');
    return new Response(response.body, { status: response.status, headers: outgoing });
  }

  async function route(request, url) {
    if (url.pathname === '/.well-known/jwks.json' && request.method === 'GET') {
      return Response.json({ keys: [publicJwk] }, { headers: { 'cache-control': 'public, max-age=60' } });
    }
    if (url.pathname === '/kkmp/health' && request.method === 'GET') {
      const token = await dataToken(null);
      const response = await sendData('products?select=id&limit=1', token);
      await response.body?.cancel();
      return Response.json({ database: response.ok ? 'ready' : 'unavailable', storage: media.configured },
        { status: response.ok ? 200 : 503 });
    }
    if (url.pathname === '/jobs/expire-orders' && request.method === 'POST' && parseSchedule) {
      const parsed = await parseSchedule(request);
      if (!parsed.ok || parsed.invocation.trigger.name !== 'kkmp-expire-orders') {
        throw new RequestError(401, 'Pemicu jadwal tidak valid.');
      }
      const response = await rpc('expire_unpaid_orders', await dataToken(null, 'kkmp_scheduler'));
      const expired = await response.json();
      console.info(JSON.stringify({ job: 'kkmp-expire-orders', expired }));
      return Response.json({ expired });
    }
    if (url.pathname.startsWith('/rest/v1/')) return dataRoute(request, url);
    if (url.pathname.startsWith('/media/v1/')) {
      const authorize = async (bucket, objectKey, operation) => {
        const session = await verifySession(request);
        if (!session) throw new RequestError(401, 'Silakan masuk terlebih dahulu.');
        const jwt = await dataToken(session);
        await prepareSession(session, jwt);
        const response = await rpc('kkmp_media_allowed_v1', jwt, {
          p_bucket: bucket,
          p_object_key: objectKey,
          p_operation: operation,
        });
        if (await response.json() !== true) throw new RequestError(403, 'Akses berkas ditolak.');
      };
      const visibleReviewImage = async (objectKey) => {
        const response = await rpc('kkmp_review_image_visible_v1', await dataToken(null), {
          p_object_key: objectKey,
        });
        return (await response.json()) === true;
      };
      return media.handle(request, url, authorize, visibleReviewImage);
    }
    throw new RequestError(404, 'Rute tidak tersedia.');
  }

  return {
    async fetch(request) {
      const url = new URL(request.url);
      const origin = request.headers.get('origin');
      const cors = origin && webOrigins.includes(origin)
        ? {
            'access-control-allow-origin': origin,
            'access-control-allow-methods': 'GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS',
            'access-control-allow-headers': 'authorization, ' + databaseHeaders.join(', '),
            'access-control-expose-headers': 'content-range, preference-applied',
            vary: 'Origin',
          }
        : {};
      try {
        const response = request.method === 'OPTIONS'
          ? new Response(null, { status: 204 })
          : await route(request, url);
        for (const [name, value] of Object.entries(cors)) response.headers.set(name, value);
        return response;
      } catch (error) {
        const safe = error instanceof RequestError
          ? error
          : new RequestError(503, 'Layanan belum dapat dihubungi.');
        if (!(error instanceof RequestError)) console.error('Gateway request failed', error?.name);
        return Response.json({ message: safe.message }, {
          status: safe.status,
          headers: { 'cache-control': 'no-store', ...cors },
        });
      }
    },
  };
}
