import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {getApps, initializeApp, deleteApp} from 'firebase-admin/app';
import {getDatabase} from 'firebase-admin/database';
import {initializeTestEnvironment, assertFails, assertSucceeds} from '@firebase/rules-unit-testing';
import {ref, update, set} from 'firebase/database';
import {verifyDisplayRegistration} from '../src/display-verification.js';
import {auditDisplayBindingChange, verifyDisplayBatch} from '../src/display-recovery.js';

const address = process.env.FIREBASE_DATABASE_EMULATOR_HOST || '';
assert.match(address, /^(localhost|127\.0\.0\.1):[0-9]+$/, 'Local RTDB emulator required');
const [host, port] = address.split(':');
const projectId = 'demo-cloudboard-verify-scoped';
const rules = await readFile(new URL('../../database.rules.json', import.meta.url), 'utf8');
const env = await initializeTestEnvironment({projectId, database: {host, port: Number(port), rules}});
const admin = getDatabase(initializeApp({projectId, databaseURL: `https://${projectId}.firebaseio.com`}));
const owner = {uid: 'owner', token: {firebase: {sign_in_provider: 'password'}}};
const tv = {uid: 'screen-uid', token: {firebase: {sign_in_provider: 'anonymous'}}};
const records = {owner: {uid: 'owner'}, 'screen-uid': {uid: 'screen-uid'}};
const device = {id: 'screen', mode: 'display', online: true, lastSeenAtMs: 1, paired: true,
  pairedAtMs: 1, pairingCode: '123456', displayUid: tv.uid};
const access = {deviceId: device.id, ownerId: owner.uid, pairedAtMs: 1, pairingCode: '123456'};
const devicePath = 'users/owner/devices/screen';
const dbOwner = env.authenticatedContext('owner', owner.token).database();
let batches = 0;
const batch = (...args) => { batches++; return verifyDisplayBatch(...args); };
function verify(id, at, actor = tv, deviceId = device.id) {
  return verifyDisplayRegistration(admin, actor, {deviceId, operationId: id, connectionId: id,
    appVersion: id === 'second' ? '2.2.1' : '2.1.0', appBuild: id === 'second' ? '101' : '80'},
    {ownerId: owner.uid, requestStartedAtMs: at, authRecords: records}, batch);
}
const code = expected => e => e.details?.code === expected;
try {
  await admin.ref().set({users: {owner: {devices: {screen: device}}},
    displayAccess: {[tv.uid]: access}, legacyPilotAccess: {owner: {validUntilMs: Date.now() + 600_000}}});
  assert.equal((await verify('first', 1)).status, 'verified');
  assert.equal(batches, 1);
  const fresh = await verify('second', 2);
  assert.equal(fresh.status, 'verified');
  assert.equal(batches, 1, 'reconnect must not read or transact on the root');
  assert.deepEqual((await admin.ref('displayConnectionOperations/owner/second/result').get()).val(), fresh);
  assert.equal((await admin.ref(devicePath + '/connectionVerification/connectionId').get()).val(), 'second');
  assert.equal((await admin.ref(devicePath + '/appVersion').get()).val(), '2.2.1');
  assert.equal((await admin.ref(devicePath + '/appBuild').get()).val(), '101');
  assert.equal((await admin.ref(devicePath + '/currentConnectionId').get()).exists(), false);
  assert.deepEqual(await verify('second', 2), fresh);
  await assert.rejects(verify('older', 1), code('request_superseded'));
  assert.equal((await admin.ref('displayConnectionOperations/owner/older').get()).exists(), false);
  // An installed client can still update ordinary device fields after enrollment.
  await assertSucceeds(update(ref(dbOwner, devicePath), {name: 'Class TV'}));
  await assertFails(update(ref(dbOwner, devicePath + '/verifiedRegistration'), {actorUid: 'other'}));
  await admin.ref('displayAccess/other').set({deviceId: 'screen', pairingCode: '654321'});
  await assertFails(update(ref(dbOwner, 'displayAccess/other'), {ownerId: 'owner'}));
  await admin.ref('displayConnectionRevocations/screen-uid/123456').set(true);
  await assert.rejects(verify('revoked', 3), code('device_unpaired'));
  assert.equal((await admin.ref(devicePath + '/connectionVerification/connectionId').get()).val(), 'second');
  await admin.ref('displayConnectionRevocations').remove();
  await admin.ref('accountDeletions/owner').set(true);
  await assert.rejects(verify('deleted', 4), code('account_unavailable'));
  await admin.ref('accountDeletions').remove();

  // A failed member of a batch must not leak its tentative UID repair.
  await admin.ref(devicePath + '/displayUid').remove();
  await admin.ref('authAccess/owner').set({disabled: true});
  await admin.ref('displayResumePolicy/authoritativeAuthMirror').set(true);
  await assert.rejects(verify('blocked', 5), code('account_unavailable'));
  assert.equal((await admin.ref(devicePath + '/displayUid').get()).exists(), false);
  await admin.ref('authAccess').remove();
  assert.equal((await verify('repaired', 6)).status, 'repaired');
  assert.equal((await admin.ref('displayResumeGrants/screen-uid/deviceId').get()).val(), 'screen');

  const legacy = {...device, id: 'legacy'}; delete legacy.displayUid;
  await admin.ref('displayResumePolicy').remove();
  await admin.ref('users/owner/devices/legacy').set(legacy);
  assert.equal((await verify('legacy-enroll', 7, owner, 'legacy')).recoveryProtocol, 0);
  const prior = batches;
  assert.equal((await verify('legacy-connect', 8, owner, 'legacy')).recoveryProtocol, 0);
  assert.equal(batches, prior);
  await admin.ref('displayAccess/other').set({deviceId: 'legacy', pairingCode: '654321'});
  await assertFails(update(ref(dbOwner, 'displayAccess/other'), {ownerId: 'owner'}));
  await assertFails(set(ref(dbOwner, 'displayVerifiedOwners/screen-uid'), {ownerId: 'owner', deviceId: 'legacy'}));

  // Re-enrollment validates pre-existing duplicate mappings and still refuses the request.
  await admin.ref('displayAccess/duplicate').set(access);
  await auditDisplayBindingChange(admin, {id: 'late-import', time: new Date().toISOString(),
    params: {displayUid: 'duplicate'}, data: {before: {val: () => null}, after: {val: () => access}}}, 'access');
  assert.equal((await admin.ref(devicePath + '/verifiedRegistration').get()).exists(), false);
  await assert.rejects(verify('duplicate', 9), code('connection_conflict'));
  // All retries in one batch see earlier accepted mutations, but failed
  // requests must not publish a partial repair alongside a valid request.
  await admin.ref('displayAccess/duplicate').remove();
  await admin.ref(devicePath + '/displayUid').remove();
  const priorBatches = batches;
  const mixed = await Promise.allSettled([verify('old-connection', 1), verify('new-connection', 11)]);
  assert.equal(mixed[0].status, 'rejected');
  assert.equal(mixed[1].value.status, 'repaired');
  assert.equal((await admin.ref('displayConnectionOperations/owner/old-connection').get()).exists(), false);
  assert.equal(batches, priorBatches + 1);
  // While old rules are still serving, fallback can verify a TV but must
  // not certify its uniqueness before the binding guards exist.
  const compat = JSON.parse(rules);
  delete compat.rules.displayVerificationCapability;
  delete compat.rules.displayConnectionOperations.$ownerId;
  const reload = await fetch(`http://${host}:${port}/.settings/rules.json?ns=${projectId}`,
    {method: 'PUT', headers: {authorization: 'Bearer owner'}, body: JSON.stringify(compat)});
  assert.equal(reload.ok, true);
  await admin.ref(devicePath + '/verifiedRegistration').remove();
  assert.equal((await verify('mixed-deploy', 12)).status, 'verified');
  assert.equal((await admin.ref(devicePath + '/verifiedRegistration').get()).exists(), false);
  console.log('PASS: scoped anonymous and owner reconnect, receipt replay, ordering, enrollment, revocation, repair and legacy writes');
} finally {
  await Promise.all(getApps().map(deleteApp));
  await env.cleanup();
}
