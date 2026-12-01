import {tvInstallationPatch, verifyDisplayBatch} from './display-recovery.js';
import {getApps, initializeApp} from 'firebase-admin/app';
import {getDatabase} from 'firebase-admin/database';

const validId = value => typeof value === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(value);
const enrollmentQueues = new WeakMap();

function writer(database) {
  const name = database.app.name + '-display-verifier';
  const app = getApps().find(candidate => candidate.name === name) || initializeApp({
    ...database.app.options,
    databaseAuthVariableOverride: {uid: 'server-display-verifier', token: {displayVerifier: true}},
  }, name);
  return getDatabase(app);
}

// Mixed-version deployments can still use the old verifier. Enroll only
// while the rules that protect newly certified registrations are installed.
async function rulesSupportEnrollment(database) {
  try {
    await writer(database).ref('displayVerificationCapability').get();
    return true;
  } catch (error) {
    if (String(error.code || error.message).toLowerCase().includes('permission_denied') ||
        String(error.message).toLowerCase().includes('permission denied')) return false;
    throw error;
  }
}

async function writeProof(database, auth, data, options) {
  const {ownerId, requestStartedAtMs} = options;
  const {deviceId, operationId, connectionId} = data;
  const verifiedAtMs = Date.now();
  const recoveryProtocol = auth.token.firebase?.sign_in_provider === 'anonymous' ? 1 : 0;
  const result = {ownerId, deviceId, status: 'verified', verifiedAtMs, recoveryProtocol};
  const proof = {connectionId, operationId, verifiedAtMs, requestStartedAtMs, protocol: 1};
  const receipt = {action: 'verify', actorUid: auth.uid, deviceId, connectionId, result, serverAtMs: verifiedAtMs};
  // The restricted identity makes RTDB check the live binding, revocation,
  // request ordering and operation uniqueness at the commit of both leaves.
  try {
    await writer(database).ref().update({
      [`users/${ownerId}/devices/${deviceId}/connectionVerification`]: proof,
      [`displayConnectionOperations/${ownerId}/${operationId}`]: receipt,
    });
  } catch (error) {
    if (error.code !== 'PERMISSION_DENIED') throw error;
    return null;
  }
  if (recoveryProtocol === 1 && data.appVersion && data.appBuild) {
    // Use the normal device scope after the restricted writer accepted the
    // proof. If another connection or pairing won the race, leave it alone.
    try {
      await database.ref(`users/${ownerId}/devices/${deviceId}`).transaction(device => {
        if (device === null) return null;
        const current = device.connectionVerification;
        if (current?.operationId !== operationId || current.connectionId !== connectionId ||
            current.requestStartedAtMs !== requestStartedAtMs) return;
        const patch = tvInstallationPatch(device, data, auth.uid, requestStartedAtMs);
        if (patch) return {...device, ...patch};
      }, undefined, false);
    } catch {
      // Presence publication can still report the same package independently.
      console.warn('Verified TV installation metadata was not recorded');
    }
  }
  return result;
}

// A burst of first connections must share one root snapshot. A new burst arriving
// during a retry waits until the current database transaction has finished.
function enqueue(database, request, batch) {
  return new Promise((resolve, reject) => {
    const pending = enrollmentQueues.get(database);
    const entry = {request, resolve, reject};
    if (pending) { pending.push(entry); return; }
    const queue = [entry];
    enrollmentQueues.set(database, queue);
    setTimeout(async () => {
      try {
        while (queue.length) {
          const group = queue.splice(0, 10);
          try {
            const enroll = await rulesSupportEnrollment(database);
            const outcomes = await batch(database, group.map(item => item.request), enroll);
            group.forEach(({resolve, reject}, i) => {
              if (outcomes[i].error) reject(outcomes[i].error);
              else resolve(outcomes[i].result);
            });
          } catch (error) { group.forEach(item => item.reject(error)); }
        }
      } finally { enrollmentQueues.delete(database); }
    }, 25);
  });
}

export async function verifyDisplayRegistration(database, auth, data, options, batch = verifyDisplayBatch) {
  if (validId(options.ownerId) && validId(auth.uid) && validId(data?.deviceId) &&
      validId(data?.operationId) && validId(data?.connectionId)) {
    const result = await writeProof(database, auth, data, options);
    if (result) return result;
  }
  return enqueue(database, {auth, data, options}, batch);
}
