import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {setTimeout as delay} from 'node:timers/promises';
import {initializeApp, deleteApp} from 'firebase-admin/app';
import {getFirestore, Timestamp} from 'firebase-admin/firestore';
import {getDatabase} from 'firebase-admin/database';
import {planAccess} from '../src/plan-policy.js';

const project = process.env.GCLOUD_PROJECT;
assert.match(project ?? '', /^demo-[a-z0-9-]+$/);
function local(name) {
  const host = process.env[name];
  assert.match(host ?? '', /^(127\.0\.0\.1|localhost):\d+$/);
  return 'http://' + host;
}
const auth = local('FIREBASE_AUTH_EMULATOR_HOST'), firestore = local('FIRESTORE_EMULATOR_HOST');
const database = local('FIREBASE_DATABASE_EMULATOR_HOST'), functions = local('FUNCTIONS_EMULATOR_HOST');
const app = initializeApp({projectId: project, databaseURL: `https://${project}-default-rtdb.firebaseio.com`});
const db = getFirestore(app), rt = getDatabase(app);
const headers = {'content-type':'application/json'};
async function signUp(anonymous = false) {
  const body = anonymous ? {} : {email:`${randomUUID()}@example.test`, password:'local-demo-only'};
  const response = await fetch(`${auth}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=demo`, {
    method:'POST', headers, body:JSON.stringify({...body,returnSecureToken:true}),
  });
  assert.equal(response.status,200);
  return response.json();
}
async function call(name, token, data, status = 200) {
  const response = await fetch(`${functions}/${project}/asia-northeast3/${name}`, {
    method:'POST', headers:{...headers,authorization:`Bearer ${token}`}, body:JSON.stringify({data}),
  });
  assert.equal(response.status,status, name);
}
try {
  const owner = await signUp(), other = await signUp();
  const tvs = await Promise.all(Array.from({length:3}, () => signUp(true)));
  const uid = owner.localId, root = db.doc(`users/${uid}`);
  await root.collection('catalog').doc('schema').set({version:2,restPolicyVersion:1});
  await Promise.all(['a','b'].map(id => root.collection('workouts').doc(id).set({
    id,ownerId:uid,name:id,updatedAt:Timestamp.now(),modules:[],
  })));
  const pin = (id,pinned = true,token = owner.idToken,status = 200) =>
    call('setWorkoutPin',token,{ownerId:uid,workoutId:id,pinned},status);
  await pin('a'); await pin('b'); await pin('a');
  const pins = root.collection('workoutPins');
  assert.deepEqual((await pins.orderBy('pinnedAt','desc').get()).docs.map(d=>d.id),['b','a']);
  async function readPin(token) {
    return (await fetch(`${firestore}/v1/projects/${project}/databases/(default)/documents/users/${uid}/workoutPins/a`,
      {headers:{authorization:`Bearer ${token}`}})).status;
  }
  assert.equal(await readPin(owner.idToken),200);
  assert.equal(await readPin(other.idToken),403);
  assert.equal(await readPin(tvs[0].idToken),403);
  await pin('a',false,other.idToken,403); await pin('a',false,tvs[0].idToken,401);
  await pin('missing',true,owner.idToken,404); await pin('b',false);
  assert.equal((await pins.doc('b').get()).exists,false);
  await root.collection('workouts').doc('a').delete();
  for (let i=0; i<100 && (await pins.doc('a').get()).exists;i++) await delay(150);
  assert.equal((await pins.doc('a').get()).exists,false);

  const grant = {...planAccess('premium'),plan:'premium',status:'active',validUntilMs:Date.now()+3600000,revision:1};
  await db.doc(`subscriptionEntitlements/${uid}`).set(grant);
  await rt.ref(`subscriptionAccess/${uid}`).set(grant);
  for (const [i,tv] of tvs.entries()) {
    await rt.ref().update({[`displayAccess/${tv.localId}`]:{ownerId:uid,deviceId:'tv'+i},
      [`users/${uid}/devices/tv${i}`]:{id:'tv'+i,displayUid:tv.localId,paired:true}});
  }
  const urls = ['https://example.invalid/welcome','https://example.invalid/event'];
  const brand = {promotionImageUrls:urls,promotionDurationMinutes:[2,3],promotionEnabled:[true,false],promotionDurationSeconds:8};
  const save = (token, status) => call('cloudboardSaveBrandConfig',token,{ownerId:uid,brand},status);
  await save(owner.idToken,200); await save(other.idToken,403); await save(tvs[0].idToken,401);
  async function readBrand(field, token, allowed = true) {
    const uri = new URL(`/users/${uid}/operations/${field}.json`,database);
    uri.searchParams.set('ns',project+'-default-rtdb');
    uri.searchParams.set('auth',token);
    const response = await fetch(uri);
    if (allowed) {assert.equal(response.status,200); return response.json();}
    assert.ok([401,403].includes(response.status));
  }
  for (const tv of tvs) {
    const effective = await readBrand('brand',tv.idToken);
    assert.deepEqual(effective.promotionImageUrls,[urls[0]]);
    assert.equal(effective.promotionDurationSeconds,8);
    await readBrand('brandConfig',tv.idToken,false);
  }
  const original = await readBrand('brandConfig',owner.idToken);
  assert.deepEqual(original.promotionImageUrls,urls);
  assert.deepEqual(original.promotionDurationMinutes,[2,3]);
  await readBrand('brand',other.idToken,false);
  console.log('PASS real callable and rules: two center identities, three paired displays, pin order/retry/removal/deletion, original and effective standby, common seconds');
} finally {
  await deleteApp(app);
}

