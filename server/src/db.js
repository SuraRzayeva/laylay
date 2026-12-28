//
// Storage. Schema is SPEC's "Data shapes" section, plus one column noted below.
// Devices, pairings and pairing tokens only — no media, ever.
//

import Database from 'better-sqlite3';
import { mkdirSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { randomBytes, randomUUID } from 'node:crypto';

/** A pairing token is valid for this long once issued. */
export const TOKEN_TTL_MS = 60_000;
/** The baby device asks for a fresh one this often, superseding the last. */
export const TOKEN_ROTATE_MS = 30_000;

const DB_PATH = resolve(process.env.DB_PATH ?? 'data/monitor.sqlite');
mkdirSync(dirname(DB_PATH), { recursive: true });

const db = new Database(DB_PATH);
db.pragma('journal_mode = WAL');
db.pragma('foreign_keys = ON');

// `replaced_parent_id` is the one addition to SPEC's column list: the baby device
// has to be able to say "previous parent device disconnected" on its pairing
// screen, and it learns that by polling — so the fact has to outlive the request
// that created it.
db.exec(`
  CREATE TABLE IF NOT EXISTS devices (
    id          TEXT PRIMARY KEY,
    role        TEXT NOT NULL CHECK (role IN ('baby', 'parent')),
    created_at  INTEGER NOT NULL
  );

  CREATE TABLE IF NOT EXISTS pairings (
    id                  TEXT PRIMARY KEY,
    baby_id             TEXT NOT NULL UNIQUE REFERENCES devices(id),
    parent_id           TEXT NOT NULL UNIQUE REFERENCES devices(id),
    replaced_parent_id  TEXT,
    created_at          INTEGER NOT NULL
  );

  CREATE TABLE IF NOT EXISTS pairing_tokens (
    token       TEXT PRIMARY KEY,
    baby_id     TEXT NOT NULL REFERENCES devices(id),
    expires_at  INTEGER NOT NULL,
    superseded  INTEGER NOT NULL DEFAULT 0
  );

  CREATE INDEX IF NOT EXISTS pairing_tokens_baby ON pairing_tokens(baby_id);
`);

const statements = {
  upsertDevice: db.prepare(`
    INSERT INTO devices (id, role, created_at) VALUES (?, ?, ?)
    ON CONFLICT(id) DO UPDATE SET role = excluded.role
  `),
  getDevice: db.prepare('SELECT * FROM devices WHERE id = ?'),

  supersedeTokens: db.prepare('UPDATE pairing_tokens SET superseded = 1 WHERE baby_id = ?'),
  insertToken: db.prepare('INSERT INTO pairing_tokens (token, baby_id, expires_at) VALUES (?, ?, ?)'),
  getToken: db.prepare('SELECT * FROM pairing_tokens WHERE token = ?'),
  pruneTokens: db.prepare('DELETE FROM pairing_tokens WHERE expires_at < ?'),

  pairingForBaby: db.prepare('SELECT * FROM pairings WHERE baby_id = ?'),
  pairingForDevice: db.prepare('SELECT * FROM pairings WHERE baby_id = ? OR parent_id = ?'),
  deleteConflicting: db.prepare('DELETE FROM pairings WHERE baby_id = ? OR parent_id = ?'),
  insertPairing: db.prepare(`
    INSERT INTO pairings (id, baby_id, parent_id, replaced_parent_id, created_at)
    VALUES (?, ?, ?, ?, ?)
  `),
  clearReplacedParent: db.prepare('UPDATE pairings SET replaced_parent_id = NULL WHERE id = ?'),

  countDevices: db.prepare('SELECT COUNT(*) AS n FROM devices'),
  countPairings: db.prepare('SELECT COUNT(*) AS n FROM pairings'),
};

/**
 * Row counts for /health. The configured DB *path* proves nothing about storage —
 * only that rows outlive a redeploy proves the volume is real rather than
 * ephemeral. This is what makes that testable from a terminal.
 */
export function counts() {
  return {
    devices: statements.countDevices.get().n,
    pairings: statements.countPairings.get().n,
  };
}

export function registerDevice(id, role) {
  statements.upsertDevice.run(id, role, Date.now());
  return statements.getDevice.get(id);
}

export function getDevice(id) {
  return statements.getDevice.get(id);
}

/**
 * Issue a pairing token for a baby device, killing every older one.
 *
 * SPEC: a new token every 30s, each valid 60s, only the most recently issued one
 * valid — so superseding on issue *is* the rule, not an optimisation. The 60s
 * expiry is the backstop for the token still on screen when rotation stops
 * (screen closed, app backgrounded, network dropped).
 */
export const issuePairingToken = db.transaction((babyId) => {
  statements.pruneTokens.run(Date.now() - 3_600_000);
  statements.supersedeTokens.run(babyId);

  // 16 random bytes, base64url — short enough to keep the QR sparse and readable
  // across a dim nursery, far too large to guess inside a 60s window.
  const token = randomBytes(16).toString('base64url');
  const expiresAt = Date.now() + TOKEN_TTL_MS;
  statements.insertToken.run(token, babyId, expiresAt);
  return { token, expiresAt };
});

/**
 * Redeem a scanned token. Returns `{ ok: false, reason }` for anything the parent
 * should be told about — the caller maps reasons to HTTP, not this module.
 */
export const redeemPairingToken = db.transaction((token, parentId) => {
  const row = statements.getToken.get(token);
  if (!row) return { ok: false, reason: 'invalid_token' };
  // A superseded token is a stale code still on someone's screen: same story for
  // the parent as an expired one.
  if (row.superseded === 1) return { ok: false, reason: 'expired' };
  if (row.expires_at <= Date.now()) return { ok: false, reason: 'expired' };

  const babyId = row.baby_id;
  const existing = statements.pairingForBaby.get(babyId);
  statements.supersedeTokens.run(babyId);

  // Every successful pair mints a *new* pairing id, even when the same parent
  // re-scans. The baby's pairing screen has no other way to tell "a pairing
  // exists" from "a pairing just happened" — and when you re-pair from the
  // nursery, one already exists by definition.
  //
  // Only a different parent taking over counts as a replacement.
  const replacedParent = existing && existing.parent_id !== parentId ? existing.parent_id : null;

  // Clears both the baby's old pairing and any pairing this parent had elsewhere.
  statements.deleteConflicting.run(babyId, parentId);

  const id = randomUUID();
  statements.insertPairing.run(id, babyId, parentId, replacedParent, Date.now());
  return { ok: true, pairingId: id, replacedParent };
});

export function pairingForDevice(deviceId) {
  return statements.pairingForDevice.get(deviceId, deviceId);
}

/**
 * Deliberate unpair from Settings. The row goes outright — not a soft flag —
 * and both devices then fall back to their unpaired screens through the 403
 * "unpaired" path a replacement already uses.
 *
 * Idempotent: a device that holds no pairing has already got what it asked for.
 * Returns the deleted pairing, or null if there was none.
 */
export const deletePairingForDevice = db.transaction((deviceId) => {
  const pairing = statements.pairingForDevice.get(deviceId, deviceId);
  if (!pairing) return null;
  statements.deleteConflicting.run(deviceId, deviceId);
  return pairing;
});

/**
 * Pairing state for the baby's pairing screen. `replacedPrevious` is reported
 * once and then cleared — it drives a one-off "previous parent device
 * disconnected" line, not a permanent property of the pairing.
 */
export function consumePairingStatus(babyId) {
  const pairing = statements.pairingForBaby.get(babyId);
  if (!pairing) return { paired: false, replacedPrevious: false };

  const replacedPrevious = pairing.replaced_parent_id !== null;
  if (replacedPrevious) statements.clearReplacedParent.run(pairing.id);

  return {
    paired: true,
    pairingId: pairing.id,
    pairedAt: pairing.created_at,
    replacedPrevious,
  };
}

export const dbPath = DB_PATH;
