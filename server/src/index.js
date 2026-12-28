//
// Token server. Three jobs: remember which phone is which, hold the pairing
// record, and mint LiveKit session tokens for paired devices. No media passes
// through here and none is stored.
//

import express from 'express';

import {
  TOKEN_ROTATE_MS,
  TOKEN_TTL_MS,
  consumePairingStatus,
  counts,
  dbPath,
  deletePairingForDevice,
  getDevice,
  issuePairingToken,
  pairingForDevice,
  redeemPairingToken,
  registerDevice,
} from './db.js';
import { assertLiveKitConfig, mintSessionToken } from './livekit.js';

assertLiveKitConfig();

const app = express();
app.use(express.json({ limit: '4kb' }));

// One line per request: with two phones in the room and no debugger attached,
// the server log is how you see what the devices actually did.
app.use((req, res, next) => {
  const started = Date.now();
  res.on('finish', () => {
    console.log(`${req.method} ${req.path} → ${res.statusCode} (${Date.now() - started}ms)`);
  });
  next();
});

const ROLES = new Set(['baby', 'parent']);

function readString(value) {
  return typeof value === 'string' && value.trim().length > 0 ? value.trim() : null;
}

app.get('/health', (req, res) => {
  res.json({ ok: true, db: dbPath, ...counts() });
});

/** Called on every launch: identity is a Keychain UUID, so this is an upsert. */
app.post('/register', (req, res) => {
  const deviceId = readString(req.body?.device_id);
  const role = readString(req.body?.role);

  if (!deviceId || !role || !ROLES.has(role)) {
    return res.status(400).json({ error: 'bad_request' });
  }

  const device = registerDevice(deviceId, role);
  res.json({ ok: true, device_id: device.id, role: device.role });
});

/** Baby device, every 30s while the pairing screen is open. */
app.post('/pairing-token', (req, res) => {
  const deviceId = readString(req.body?.device_id);
  if (!deviceId) return res.status(400).json({ error: 'bad_request' });

  const device = getDevice(deviceId);
  if (!device) return res.status(404).json({ error: 'unknown_device' });
  if (device.role !== 'baby') return res.status(403).json({ error: 'not_a_baby_device' });

  const { token, expiresAt } = issuePairingToken(deviceId);
  res.json({
    token,
    expires_at: expiresAt,
    ttl_ms: TOKEN_TTL_MS,
    rotate_after_ms: TOKEN_ROTATE_MS,
  });
});

/**
 * Baby device, polled while the pairing screen is open — it is how the nursery
 * phone learns it has been paired without the parent's phone talking to it.
 */
app.post('/pairing-status', (req, res) => {
  const deviceId = readString(req.body?.device_id);
  if (!deviceId) return res.status(400).json({ error: 'bad_request' });

  const device = getDevice(deviceId);
  if (!device) return res.status(404).json({ error: 'unknown_device' });

  const status = consumePairingStatus(deviceId);
  res.json({
    paired: status.paired,
    pairing_id: status.pairingId ?? null,
    paired_at: status.pairedAt ?? null,
    replaced_previous: status.replacedPrevious,
  });
});

/** Parent device, once, with a token it just read off the nursery screen. */
app.post('/pair', (req, res) => {
  const token = readString(req.body?.token);
  const parentId = readString(req.body?.parent_id);
  if (!token || !parentId) return res.status(400).json({ error: 'bad_request' });

  const parent = getDevice(parentId);
  if (!parent) return res.status(404).json({ error: 'unknown_device' });
  if (parent.role !== 'parent') return res.status(403).json({ error: 'not_a_parent_device' });

  const result = redeemPairingToken(token, parentId);
  if (!result.ok) {
    // Gone for a code that was real and is past it; Not Found for one that never
    // existed. The parent shows the same "scan the fresh one" either way.
    const status = result.reason === 'expired' ? 410 : 404;
    return res.status(status).json({ error: result.reason });
  }

  res.json({
    ok: true,
    pairing_id: result.pairingId,
    replaced: result.replacedParent !== null,
  });
});

/**
 * Either role, from Settings. Deletes the pairing record outright; both devices
 * then reach their unpaired screens through the 403 "unpaired" path already used
 * by a replacement — the initiator immediately, the other when it next asks.
 */
app.post('/unpair', (req, res) => {
  const deviceId = readString(req.body?.device_id);
  if (!deviceId) return res.status(400).json({ error: 'bad_request' });

  // An unknown device gets `ok` rather than an error: it holds no pairing this
  // server recognises, which is exactly the state it just asked to be in.
  const removed = deletePairingForDevice(deviceId);
  res.json({ ok: true, unpaired: removed !== null });
});

/** Either role, on launch and whenever a session starts. Room = pairing id. */
app.post('/session-token', async (req, res, next) => {
  const deviceId = readString(req.body?.device_id);
  if (!deviceId) return res.status(400).json({ error: 'bad_request' });

  const device = getDevice(deviceId);
  const pairing = device ? pairingForDevice(deviceId) : null;

  // An unknown device gets the same answer as an unpaired one: both mean "you
  // hold no pairing this server recognises", and both recover by pairing again.
  if (!device || !pairing) return res.status(403).json({ error: 'unpaired' });

  try {
    const credentials = await mintSessionToken({
      deviceId,
      role: device.role,
      room: pairing.id,
    });
    res.json({
      url: credentials.url,
      token: credentials.token,
      room: credentials.room,
      role: device.role,
      expires_in: credentials.expiresIn,
    });
  } catch (error) {
    next(error);
  }
});

app.use((req, res) => {
  res.status(404).json({ error: 'not_found' });
});

app.use((error, req, res, next) => {
  console.error('unhandled:', error);
  res.status(500).json({ error: 'server_error' });
});

const port = Number(process.env.PORT ?? 3000);
app.listen(port, '0.0.0.0', () => {
  console.log(`token server listening on :${port}`);
  console.log(`sqlite at ${dbPath}`);
});
