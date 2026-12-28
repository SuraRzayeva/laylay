//
// The only place the LiveKit API secret is ever touched. It reaches the app as a
// signed, scoped, expiring JWT and in no other form.
//

import { AccessToken } from 'livekit-server-sdk';

// Trimmed, because these are pasted into a dashboard by hand. A trailing newline
// on the secret produces a token LiveKit rejects with "invalid token" — which
// reads as a code bug and is nothing of the sort.
const LIVEKIT_URL = process.env.LIVEKIT_URL?.trim();
const LIVEKIT_API_KEY = process.env.LIVEKIT_API_KEY?.trim();
const LIVEKIT_API_SECRET = process.env.LIVEKIT_API_SECRET?.trim();

/** Fail at boot rather than at 3am on a device. */
export function assertLiveKitConfig() {
  const missing = ['LIVEKIT_URL', 'LIVEKIT_API_KEY', 'LIVEKIT_API_SECRET'].filter(
    (name) => !process.env[name]?.trim()
  );
  if (missing.length > 0) {
    throw new Error(`missing environment variables: ${missing.join(', ')}`);
  }

  // Logged at boot so a mismatch is visible in the deploy log without anyone
  // having to decode a JWT. The secret's length only — never the secret.
  console.log(
    `livekit: key ${LIVEKIT_API_KEY} · secret ${LIVEKIT_API_SECRET.length} chars · ${LIVEKIT_URL}`
  );
}

/**
 * A session token is deliberately long-lived (decisions.md): a monitor has to
 * survive the whole night, and a token expiring at 3am is a self-inflicted false
 * alarm. The grant is narrow instead — one room, which is the pairing id.
 */
export const SESSION_TOKEN_TTL_SECONDS = 24 * 60 * 60;

export async function mintSessionToken({ deviceId, role, room }) {
  const accessToken = new AccessToken(LIVEKIT_API_KEY, LIVEKIT_API_SECRET, {
    identity: deviceId,
    name: role,
    ttl: SESSION_TOKEN_TTL_SECONDS,
  });

  accessToken.addGrant({
    roomJoin: true,
    room,
    canPublish: true,
    canSubscribe: true,
    canPublishData: true,
  });

  return {
    url: LIVEKIT_URL,
    token: await accessToken.toJwt(),
    room,
    expiresIn: SESSION_TOKEN_TTL_SECONDS,
  };
}
