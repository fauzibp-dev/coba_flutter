import { parseTriggerInvocation } from '@neon/functions/triggers';
import { createGateway, createSessionVerifier } from './gateway.mjs';
import { createMediaHandler, createStorage } from './media.mjs';

const env = process.env;
const storage = createStorage(env);

export default createGateway({
  dataApiUrl: env.KKMP_DATA_API_URL ?? env.NEON_DATA_API_URL,
  signingJwk: JSON.parse(env.KKMP_DATA_SIGNING_JWK),
  verifySession: createSessionVerifier(env.KKMP_SUPABASE_AUTH_URL),
  media: createMediaHandler(storage, env.KKMP_SUPABASE_AUTH_URL, env.KKMP_SUPABASE_PUBLIC_KEY),
  webOrigins: (env.KKMP_WEB_ORIGINS ?? '').split(',').map((origin) => origin.trim()).filter(Boolean),
  parseSchedule: parseTriggerInvocation,
});
