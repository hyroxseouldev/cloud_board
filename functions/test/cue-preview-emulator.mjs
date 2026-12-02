import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {initializeTestEnvironment, assertSucceeds, assertFails} from '@firebase/rules-unit-testing';
import {ref, set, get, update, runTransaction} from 'firebase/database';
import {emulatorAddress} from '../../tool/firebase/common.mjs';

const env = await initializeTestEnvironment({projectId: 'demo-cloudboard-cues', database: {
  ...emulatorAddress(process.env.FIREBASE_DATABASE_EMULATOR_HOST),
  rules: readFileSync(new URL('../../database.rules.json', import.meta.url), 'utf8'),
}});
const owner = env.authenticatedContext('owner', {firebase: {sign_in_provider: 'password'}}).database();
const tv = env.authenticatedContext('tv-user', {firebase: {sign_in_provider: 'anonymous'}}).database();
const otherTv = env.authenticatedContext('other-tv', {firebase: {sign_in_provider: 'anonymous'}}).database();
const foreign = env.authenticatedContext('foreign').database();
const path = 'users/owner/cuePreviews/tv';
const seed = patch => env.withSecurityRulesDisabled(c => update(ref(c.database()), patch));
const request = (extra = {}) => ({id: 'first', connection: 'socket', volume: 1.2, expiresAt: Date.now() + 8000,
  sound: 'videoBeep', status: 'pending', ...extra});
try {
  await env.clearDatabase();
  await seed({'users/owner/devices/tv': {id:'tv', mode:'display', paired:true, displayUid:'tv-user', currentConnectionId:'socket'},
    'users/owner/devices/tv2': {id:'tv2', mode:'display', paired:true, displayUid:'other-tv', currentConnectionId:'socket2'},
    'displayAccess/tv-user': {ownerId:'owner', deviceId:'tv', pairingCode:'123456'},
    'displayAccess/other-tv': {ownerId:'owner', deviceId:'tv2', pairingCode:'654321'}});
  const first = request();
  await assertSucceeds(set(ref(owner,path), first));
  await assertSucceeds(get(ref(tv,path)));
  await assertFails(get(ref(otherTv,path)));
  await assertFails(set(ref(otherTv,path), {...first, status:'claimed'}));
  await assertFails(set(ref(foreign,path), request({id:'foreign'})));
  await assertFails(set(ref(owner,'users/owner/cuePreviews/missing'), first));
  await assertFails(set(ref(tv,path), request({id:'tv-originated'})));
  await assertFails(set(ref(owner,path), request({id:'expired', expiresAt:Date.now()-100})));
  await assertFails(set(ref(owner,path), request({id:'bad-level', volume:1.3})));
  await assertFails(set(ref(owner,path), request({id:'old-binding', connection:'old'})));
  await assertFails(set(ref(tv,path), {...first, status:'claimed', volume:0}));
  const acquire = () => runTransaction(ref(tv,path), value => value == null ? null :
    value.status === 'pending' ? {...value, status:'claimed'} : undefined);
  assert.equal((await acquire()).committed, true);
  assert.equal((await acquire()).committed, false);
  await assertSucceeds(set(ref(tv,path), {...first,status:'played'}));
  await assertFails(set(ref(tv,path), {...first,status:'claimed'}));
  await assertFails(set(ref(owner,path), first));
  const pending = request({id:'second', volume:0});
  await assertSucceeds(set(ref(owner,path), pending));
  await seed({'users/owner/activeSession': {id:'class',status:'paused',revision:7}});
  await assertFails(set(ref(owner,path), request({id:'during-class'})));
  await assertFails(set(ref(tv,path), {...pending,status:'claimed'}));
  assert.deepEqual((await get(ref(owner,'users/owner/activeSession'))).val(), {id:'class',status:'paused',revision:7});
  await seed({'users/owner/activeSession':null, [path+'/expiresAt']:Date.now()-1});
  const expired = (await get(ref(tv,path))).val();
  await assertFails(set(ref(tv,path), {...expired,status:'claimed'}));
  await seed({'users/owner/devices/tv/paired':false});
  await assertFails(set(ref(owner,path), request({id:'unpaired'})));
  await assertFails(get(ref(tv,path)));
  console.log('PASS: one paired TV/connection, single consumption, mute, expiry, paused session, payload bounds and cross-center denial');
} finally { await env.cleanup(); }

