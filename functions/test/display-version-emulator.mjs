import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {initializeTestEnvironment, assertSucceeds, assertFails} from '@firebase/rules-unit-testing';
import {ref, set, get, update, serverTimestamp} from 'firebase/database';
import {emulatorAddress, requireDemo} from '../../tool/firebase/common.mjs';

const projectId = requireDemo('demo-cloudboard-tv-version');
const env = await initializeTestEnvironment({projectId, database: {
  ...emulatorAddress(process.env.FIREBASE_DATABASE_EMULATOR_HOST),
  rules: await readFile(new URL('../../database.rules.json', import.meta.url), 'utf8'),
}});
const owner = env.authenticatedContext('coach').database();
const tv = id => env.authenticatedContext(id, {firebase: {sign_in_provider: 'anonymous'}}).database();
const first = tv('first'), second = tv('second');
const userPath = 'users/coach';
const versionPath = id => userPath + '/displayVersionChecks/' + id;
const devicePath = id => userPath + '/devices/' + id;
const now = Date.now();
function registration(id, connectionId) {
  return {id, name: id, mode: 'display', displayUid: id, online: true, lastSeenAtMs: now,
    paired: true, pairedAtMs: now, pairingCode: id === 'first' ? '100001' : '100002',
    preparationProtocol: 2, presenceProtocol: 1, currentConnectionId: connectionId,
    presence: {[connectionId]: {online: true, lastSeenAtMs: now}},
    connectionVerification: {connectionId, verifiedAtMs: now, protocol: 1}};
}
const writeReport = (actor, id, connectionId, requestId, build, overrides = {}) => set(ref(actor, versionPath(id) + '/report'), {
  connectionId, requestId, pairedAtMs: now, confirmedAtMs: serverTimestamp(), version: build === '83' ? '2.2.3' : '2.2.2', build, ...overrides,
});
const request = (actor, id, connectionId, requestId) => set(ref(actor, versionPath(id) + '/request'), {
  connectionId, id: requestId, expiresAtMs: Date.now() + 15000, pairedAtMs: now,
});
const read = async (actor, path) => (await get(ref(actor, path))).val();
const adminUpdate = changes => env.withSecurityRulesDisabled(ctx => update(ref(ctx.database()), changes));
try {
  const session = {id: 'running', status: 'playing', targetDeviceIds: ['first', 'second'], revision: 4};
  const preparation = {request: {sessionId: 'existing'}, responses: {first: {status: 'ready'}}};
  await adminUpdate({
    [userPath + '/activeSession']: session, [userPath + '/displayPreparation']: preparation,
    [devicePath('first')]: registration('first', 'a'),
    [devicePath('second')]: registration('second', 'b'),
    'displayAccess/first': {ownerId: 'coach', deviceId: 'first', pairedAtMs: now, pairingCode: '100001'},
    'displayAccess/second': {ownerId: 'coach', deviceId: 'second', pairedAtMs: now, pairingCode: '100002'},
  });
  await assertSucceeds(writeReport(first, 'first', 'a', 'connected', '82'));
  await assertSucceeds(writeReport(second, 'second', 'b', 'connected', '82'));
  const untouched = await read(owner, versionPath('first'));
  const deviceBefore = await read(owner, devicePath('second'));
  await assertSucceeds(request(owner, 'second', 'b', 'q1'));
  await assertFails(request(owner, 'second', 'b', 'duplicate'));
  await assertFails(get(ref(first, versionPath('second'))));
  await assertFails(request(first, 'first', 'a', 'forbidden'));
  await assertFails(writeReport(owner, 'second', 'b', 'q1', '83'));
  await assertFails(writeReport(first, 'second', 'b', 'q1', '83'));
  await assertFails(writeReport(second, 'second', 'b', 'q1', '83', {build: ''}));
  await assertFails(writeReport(second, 'second', 'b', 'q1', '83', {confirmedAtMs: 10}));
  await assertSucceeds(writeReport(second, 'second', 'b', 'q1', '83'));
  assert.equal((await read(owner, versionPath('second') + '/report')).build, '83');
  assert.deepEqual(await read(owner, devicePath('second')), deviceBefore);
  assert.deepEqual(await read(owner, versionPath('first')), untouched);
  await assertSucceeds(request(owner, 'second', 'b', 'q2'));
  await assertFails(writeReport(second, 'second', 'b', 'q1', '82'));
  const history = await read(owner, versionPath('second') + '/report');
  await assertSucceeds(update(ref(second, devicePath('second')), {lastSeenAtMs: serverTimestamp(), 'presence/b/lastSeenAtMs': serverTimestamp()}));
  assert.deepEqual(await read(owner, versionPath('second') + '/report'), history);
  await adminUpdate({[versionPath('second') + '/request/expiresAtMs']: now - 1});
  await assertFails(writeReport(second, 'second', 'b', 'q2', '82'));
  await adminUpdate({[devicePath('second')]: registration('second', 'new')});
  await assertFails(writeReport(second, 'second', 'b', 'q2', '82'));
  await assertSucceeds(request(owner, 'second', 'new', 'q3'));
  await assertSucceeds(writeReport(second, 'second', 'new', 'q3', '82'));
  await assertFails(writeReport(second, 'second', 'new', 'q3', '83'));
  assert.equal((await read(owner, versionPath('second') + '/report')).build, '82');
  assert.deepEqual(await read(owner, versionPath('first')), untouched);
  assert.deepEqual(await read(owner, userPath + '/activeSession'), session);
  assert.deepEqual(await read(owner, userPath + '/displayPreparation/responses'), preparation.responses);
  await adminUpdate({[devicePath('second') + '/presence/new/online']: false});
  await assertFails(request(owner, 'second', 'new', 'offline'));
  await adminUpdate({'displayConnectionRevocations/second/100002': true});
  await assertFails(get(ref(second, versionPath('second'))));
  console.log('PASS: controller + two TVs; scoped version/build, live socket, server time, expiry, duplicate, downgrade, isolation, revoked/offline.');
} finally {
  await env.cleanup();
}
