import {prepareSupportAttachment, submitSupportTicket, deliverSupportNotification, retrySupportNotifications, cleanupSupportUploads, deleteSupportData, supportSecretBindings, sendResendEmail} from './support-tickets.js';
import {firebaseProject} from './firebase-environment.js';
import {developmentProject, developmentOnboardingSecret, onboardingSecretBindings} from './development-backend-config.js';
import {assertDevelopmentSmsTester, sendDevelopmentOnboardingSms} from './development-onboarding.js';
import {setGlobalOptions} from 'firebase-functions/v2';
import {cleanupSnapshots, cleanupOnboarding, runDailyMaintenance, refreshDueEntitlements, schedulePolicy} from './scheduled-maintenance.js';
import {onDocumentWritten, onDocumentCreated} from 'firebase-functions/v2/firestore';
import {onValueWritten} from 'firebase-functions/v2/database';
import {syncWorkoutSummary, backfillCatalog, setWorkoutPin as saveWorkoutPin} from './workout-catalog.js';
import {initializeApp} from 'firebase-admin/app';
import {getAuth} from 'firebase-admin/auth';
import {getDatabase} from 'firebase-admin/database';
import {getFirestore, Timestamp} from 'firebase-admin/firestore';
import {getStorage} from 'firebase-admin/storage';
import {onCall, onRequest, HttpsError} from 'firebase-functions/v2/https';
import {onSchedule} from 'firebase-functions/v2/scheduler';
import {onMessagePublished} from 'firebase-functions/v2/pubsub';
import {eraseAccount, requireDeletionIdentity} from './delete-account.js';
import {appleApiReady, appleSecretBindings} from './apple-billing-config.js';

const projectId=firebaseProject();
if (projectId === developmentProject) setGlobalOptions({
  serviceAccount: 'development-runtime@cloud-board-development.iam.gserviceaccount.com',
  minInstances: 0,
});
initializeApp({projectId,databaseURL:`https://${projectId}-default-rtdb.asia-southeast1.firebasedatabase.app`,storageBucket:`${projectId}.firebasestorage.app`});
const db=getFirestore(), realtime=getDatabase(), auth=getAuth(), bucket=getStorage().bucket();
const jobs=db.collection('accountDeletions');
const region='asia-northeast3';
const userRef=uid=>realtime.ref(`users/${uid}`);

// Usage enforcement is an explicit development-only enrollment. Existing
// production endpoints and non-enrolled playback retain their current paths.
const usageRuntimeAvailable = projectId === developmentProject || /^demo-[a-z0-9-]+$/.test(projectId);
const usageEmulator = /^demo-[a-z0-9-]+$/.test(projectId) && process.env.FUNCTIONS_EMULATOR === 'true';
const usageContext = {
  db, realtime, auth, bucket, projectId, clock: Date.now, emulator: usageEmulator,
  mediaBaseUrl: usageEmulator && process.env.CLOUDBOARD_MEDIA_EMULATOR_BASE_URL
    ? process.env.CLOUDBOARD_MEDIA_EMULATOR_BASE_URL
    : `https://${region}-${projectId}.cloudfunctions.net/cloudboardMedia`,
  allowedOrigins: (process.env.CLOUDBOARD_MEDIA_ALLOWED_ORIGINS ?? '').split(',')
    .map(value => value.trim()).filter(Boolean),
};
async function verifiedUsageCall(request, module, handler) {
  const {invokeUsageCallable} = await import('./image-usage-runtime.js');
  const endpoint = (await import(module))[handler];
  return invokeUsageCallable(usageContext, request, endpoint);
}
const usageCallOptions = {region, timeoutSeconds: 60, memory: '512MiB',
  concurrency: 4, maxInstances: 3, omit: !usageRuntimeAvailable};
export const cloudboardImageUsage = onCall(usageCallOptions, request =>
  verifiedUsageCall(request, './image-usage-ledger.js', 'handleImageUsage'));
export const cloudboardClassAdmission = onCall(usageCallOptions, request =>
  verifiedUsageCall(request, './class-admission.js', 'handleClassAdmission'));
export const cloudboardUsageGrant = onCall(usageCallOptions, request =>
  verifiedUsageCall(request, './usage-grants.js', 'handleUsageGrant'));
export const cloudboardMediaLease = onCall(usageCallOptions, request =>
  verifiedUsageCall(request, './media-gateway.js', 'handleMediaLease'));
export const cloudboardImageUpload = onCall(usageCallOptions, request =>
  verifiedUsageCall(request, './image-upload.js', 'handleImageUpload'));
const usageHttpOptions = {...usageCallOptions, cors: false};
export const cloudboardMedia = onRequest(usageHttpOptions, async (request, response) => {
  const {handleMediaRequest} = await import('./media-gateway.js');
  return handleMediaRequest({...usageContext, request, response});
});
export const cloudboardImageUploadBody = onRequest(usageHttpOptions, async (request, response) => {
  const {handleImageUploadRequest} = await import('./image-upload.js');
  return handleImageUploadRequest({...usageContext, request, response});
});
export const retryImageUsageOutbox = onDocumentWritten({
  region, document: 'imageUsageAccounts/{ownerId}/outbox/{admissionId}',
  retry: true, timeoutSeconds: 120, maxInstances: 3, omit: !usageRuntimeAvailable,
}, async event => {
  if (!event.data?.after.exists || event.data.after.data()?.status === 'done') return;
  const {processUsageOutbox} = await import('./class-admission.js');
  await processUsageOutbox(usageContext, event.params);
});
export const retryImageUsageEnrollment = onValueWritten({
  region: 'asia-southeast1', instance: `${projectId}-default-rtdb`,
  ref: '/users/{ownerId}/usageGate', retry: true, timeoutSeconds: 120,
  maxInstances: 3, omit: !usageRuntimeAvailable,
}, async event => {
  const before = event.data.before.val(), after = event.data.after.val();
  if (!after?.enrollmentRequestId ||
      (after.mode !== 'enrolling' && before?.mode !== 'enrolling')) return;
  const {reconcileUsageEnrollment} = await import('./class-admission.js');
  await reconcileUsageEnrollment(usageContext, event.params);
});
export const reconcileImageUsageSession = onValueWritten({
  region: 'asia-southeast1', instance: `${projectId}-default-rtdb`,
  ref: '/users/{ownerId}/activeSession', retry: true, timeoutSeconds: 60,
  maxInstances: 3, omit: !usageRuntimeAvailable,
}, async event => {
  // Only explicit completion is terminal evidence. Offline/TTL is not completion.
  if (event.data.after.val()?.status !== 'completed') return;
  const {reconcileUsageSession} = await import('./class-admission.js');
  await reconcileUsageSession(usageContext, event.params);
});
async function ignoreMissingAuth(action) {
  try { await action(); } catch(error) { if(error.code!=='auth/user-not-found') throw error; }
}
const services={
  async lock(uid) {
    await jobs.doc(uid).set({status:'processing',updatedAt:Timestamp.now()}, {merge:true});
    await realtime.ref(`accountDeletions/${uid}`).set(true);
  },
  async stopAndDetach(uid) {
    const session=userRef(uid).child('activeSession');
    const value=(await session.get()).val();
    if(value) await session.update({status:'completed',remainingMs:0,briefing:false,revision:(value.revision||0)+1,anchorServerMs:Date.now()});
    // Query global references by owner, not by an untrusted client-provided list.
    for(const name of ['displayAccess','pairingCodes','displayVerifiedOwners']) {
      const matches=await realtime.ref(name).orderByChild('ownerId').equalTo(uid).get();
      // Compare inside the transaction: never remove a mapping that another
      // owner acquired between the query and this cleanup.
      for(const key of Object.keys(matches.val()||{})) {
        await realtime.ref(`${name}/${key}`).transaction(current=>
          current===null || current.ownerId===uid ? null : undefined);
      }
    }
  },
  async disableAuth(uid) {
    const {revokeAccountSessions} = await import('./auth-access.js');
    await ignoreMissingAuth(()=>revokeAccountSessions({database:realtime, auth, uid, disable:true}));
  },
  async deleteFiles(uid) { await bucket.deleteFiles({prefix:`users/${uid}/`}); },
  async deleteDocuments(uid) {
    const {deleteBillingData}=await import('./billing.js');
    await deleteBillingData(db,uid);
    const {deleteOnboardingData}=await import('./onboarding.js');
    await deleteOnboardingData(db,uid);
    await deleteSupportData(db, uid);
    await db.recursiveDelete(db.doc(`users/${uid}`));
    await db.doc(`clientDiagnosticLimits/${uid}`).delete();
    await db.doc(`operationTelemetryLimits/${uid}`).delete();
    if (projectId === developmentProject) await db.doc(`developmentSmsOutbox/${uid}`).delete();
  },
  async deleteRealtime(uid) {
    await userRef(uid).remove();
    await realtime.ref(`subscriptionAccess/${uid}`).remove();
  },
  async verifyEmpty(uid) {
    const [files, user, live, access, codes, verifiedOwners]=await Promise.all([
      bucket.getFiles({prefix:`users/${uid}/`,maxResults:1,autoPaginate:false}),
      db.doc(`users/${uid}`).get(), userRef(uid).get(),
      realtime.ref('displayAccess').orderByChild('ownerId').equalTo(uid).get(),
      realtime.ref('pairingCodes').orderByChild('ownerId').equalTo(uid).get(),
      realtime.ref('displayVerifiedOwners').orderByChild('ownerId').equalTo(uid).get(),
    ]);
    if(files[0].length||user.exists||live.exists()||access.exists()||codes.exists()||verifiedOwners.exists()) throw new Error('cleanup-incomplete');
    if (!(await db.collection('supportNotificationOutbox').where('ownerId', '==', uid).limit(1).get()).empty ||
        (await db.doc(`supportRateLimits/${uid}`).get()).exists) throw new Error('cleanup-incomplete');
    const collections=await db.doc(`users/${uid}`).listCollections();
    for(const collection of collections) if(!(await collection.limit(1).get()).empty) throw new Error('cleanup-incomplete');
  },
  async deleteAuth(uid) { await ignoreMissingAuth(()=>auth.deleteUser(uid)); },
  async complete(uid) {
    await jobs.doc(uid).set({status:'completed',completedAt:Timestamp.now(),updatedAt:Timestamp.now(),leaseUntil:Timestamp.fromMillis(0)}, {merge:true});
  },
};

async function processJob(uid) {
  const claimed=await db.runTransaction(async transaction=>{
    const ref=jobs.doc(uid), snap=await transaction.get(ref), data=snap.data();
    if(!data || data.status==='completed') return false;
    if(data.leaseUntil?.toMillis()>Date.now()) return false;
    transaction.update(ref,{leaseUntil:Timestamp.fromMillis(Date.now()+600000),attempts:(data.attempts||0)+1});
    return true;
  });
  if(!claimed) return (await jobs.doc(uid).get()).data()?.status==='completed';
  try { await eraseAccount(uid, services); return true; }
  catch(error) {
    if (process.env.FIREBASE_AUTH_EMULATOR_HOST) console.error('EMULATOR deletion failure:', error);
    // No email/name/content is written to logs. Retry safely from the lock step.
    await jobs.doc(uid).set({status:'pending',updatedAt:Timestamp.now(),leaseUntil:Timestamp.fromMillis(0)}, {merge:true});
    return false;
  }
}

export const deleteMyAccount=onCall({region,timeoutSeconds:540,memory:'512MiB',maxInstances:3},async request=>{
  let uid;
  try { uid=requireDeletionIdentity(request.auth,Date.now()/1000); }
  catch(error) { throw new HttpsError(error.message==='reauthentication-required'?'failed-precondition':'unauthenticated','로그인 계정으로 다시 본인 확인해 주세요.'); }
  if(request.data?.confirm!==true) throw new HttpsError('invalid-argument','삭제 확인이 필요합니다.');
  // Verify revocation/disabled status before creating a new destructive job.
  const existing=await jobs.doc(uid).get();
  if(!existing.exists) {
    const bearer=request.rawRequest.headers.authorization?.replace(/^Bearer /i,'');
    try { const verified=await auth.verifyIdToken(bearer||'',true); if(verified.uid!==uid) throw new Error('identity-mismatch'); }
    catch { throw new HttpsError('unauthenticated','다시 로그인해 주세요.'); }
    await db.runTransaction(async tx=>{
      const ref=jobs.doc(uid);
      if(!(await tx.get(ref)).exists) tx.create(ref,{status:'pending',requestedAt:Timestamp.now(),updatedAt:Timestamp.now(),attempts:0});
    });
  }
  const completed=await processJob(uid);
  return {status:completed?'completed':'processing'};
});

// Recover partial failures after the client closes or loses its connection.
export const retryAccountDeletions=onSchedule({region,schedule:'every 15 minutes',timeoutSeconds:540,memory:'512MiB',maxInstances:1},async()=>{
  const pending=await jobs.where('status','in',['pending','processing']).orderBy('updatedAt').limit(10).get();
  for(const job of pending.docs) await processJob(job.id);
  // Processing records follow the published 30-day retention. Locks also prevent
  // still-valid pre-deletion tokens from recreating content during their lifetime.
  const completed=await jobs.where('status','==','completed').where('completedAt','<',Timestamp.fromMillis(Date.now()-30*86400000)).limit(100).get();
  for(const job of completed.docs) {
    if(job.data().completedAt.toMillis()<Date.now()-30*86400000) {
      await realtime.ref(`accountDeletions/${job.id}`).remove();
      const billing = db.doc(`billingAccounts/${job.id}`);
      if ((await billing.get()).data()?.deleted === true) await billing.delete();
      await job.ref.delete();
    }
  }
});

// Compatibility bridge for old installed apps that only write workout details.
// New apps batch-write both documents; matching projections are a no-op here.
export const syncWorkoutCatalog = onDocumentWritten(
  {document: 'users/{uid}/workouts/{workoutId}', region, retry: true, maxInstances: 3},
  async event => {
    const {uid, workoutId} = event.params;
    await syncWorkoutSummary(db, uid, workoutId);
    if (!(await db.doc(`users/${uid}/catalog/schema`).get()).exists) {
      await backfillCatalog(db, uid);
    }
  },
);

// Support profile-setting writes from installed clients while the canonical
// document is rolled out. Duplicate and reordered deliveries are harmless.
export const syncLegacyWorkoutSettings = onDocumentWritten(
  {document: 'users/{uid}', region, retry: true, maxInstances: 3},
  async event => {
    const {syncLegacyWorkoutSettings: synchronize} = await import('./workout-settings-compatibility.js');
    await synchronize(db, event.params.uid, event.data?.before.data(),
      event.data?.after.data(), event.data?.after.updateTime);
  },
);

// Bound immutable session storage. The active snapshot is always retained;
// recently ended snapshots allow slow/reconnecting clients to finish loading.
// Legacy daily exports remain available to a rollback checkout, but are omitted
// from this deployment. Install and verify cleanupDailyMaintenance first.
export const cleanupPlaybackSnapshots = onSchedule(
  {region, schedule: 'every 24 hours', timeoutSeconds: 540, maxInstances: 1, omit: true},
  () => cleanupSnapshots({db, realtime}),
);
export const cleanupDailyMaintenance = onSchedule({region, schedule: 'every 24 hours',
  timeoutSeconds: 540, memory: '512MiB', maxInstances: 1, concurrency: 1,
  retryCount: 3, minBackoffSeconds: 300, maxBackoffSeconds: 3600, maxRetrySeconds: 21600,
}, () => runDailyMaintenance({db, realtime, bucket}));
export const refreshBillingEntitlements = onSchedule({region, schedule: 'every 5 minutes',
  timeoutSeconds: 540, maxInstances: 1, concurrency: 1, omit: projectId === developmentProject,
}, () => refreshDueEntitlements({db, realtime}));

export const updateSlideLibrary = onCall({region, timeoutSeconds: 60, maxInstances: 10}, async request => {
  const {mutateSlideLibrary} = await import('./slide-library.js');
  return mutateSlideLibrary(db, request.auth?.uid, request.data);
});

// An opt-in secret binding keeps existing deployments working before AI is enabled.
// Emulator loads OPENAI_API_KEY from .secret.local; production uses Secret Manager.
export const cloudboardAiTimer = onCall({
  region, timeoutSeconds: 60, memory: '512MiB', maxInstances: 3, concurrency: 10,
  secrets: process.env.AI_TIMER_SECRETS_ENABLED === 'true' ? ['OPENAI_API_KEY'] : [],
}, async request => {
  if (!request.auth || request.auth.token.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('unauthenticated', '로그인 후 이용해 주세요.');
  }
  const {handleAiTimer} = await import('./ai-timer.js');
  return handleAiTimer({db, uid: request.auth.uid, input: request.data, apiKey: process.env.OPENAI_API_KEY});
});

export const cloudboardAiSlides = onCall({
  region, timeoutSeconds: 60, memory: '512MiB', maxInstances: 3, concurrency: 10,
  secrets: process.env.AI_TIMER_SECRETS_ENABLED === 'true' ? ['OPENAI_API_KEY'] : [],
}, async request => {
  if (!request.auth || request.auth.token.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('unauthenticated', '로그인 후 이용해 주세요.');
  }
  const {handleAiSlides} = await import('./ai-slides.js');
  return handleAiSlides({db, uid: request.auth.uid, input: request.data, apiKey: process.env.OPENAI_API_KEY});
});

export const cloudboardAiSlideDesigns = onCall({
  region, timeoutSeconds: 60, memory: '512MiB', maxInstances: 3, concurrency: 10,
  secrets: process.env.AI_TIMER_SECRETS_ENABLED === 'true' ? ['OPENAI_API_KEY'] : [],
}, async request => {
  if (!request.auth || request.auth.token.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('unauthenticated', '로그인 후 이용해 주세요.');
  }
  const {handleAiSlideDesigns} = await import('./ai-slide-designs.js');
  return handleAiSlideDesigns({db, uid: request.auth.uid, input: request.data, apiKey: process.env.OPENAI_API_KEY});
});

// Additive endpoint. Deployment and approved center brand configuration are
// separate prerequisites; existing AI/text/theme endpoints remain unchanged.
export const cloudboardAiSlideRaster = onCall({
  region, timeoutSeconds: 240, memory: '512MiB', maxInstances: 3, concurrency: 3,
  secrets: process.env.AI_TIMER_SECRETS_ENABLED === 'true' ? ['OPENAI_API_KEY'] : [],
}, async request => {
  if (!request.auth || request.auth.token.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('unauthenticated', '로그인 후 이용해 주세요.');
  }
  const {handleAiSlideRaster} = await import('./ai-slide-raster.js');
  return handleAiSlideRaster({db, bucket, usageContext, uid: request.auth.uid, input: request.data, apiKey: process.env.OPENAI_API_KEY});
});

// STA-203 optional usage + durable request wrapper; existing endpoints unchanged.
export const cloudboardSlideStudio = onCall({
  region, timeoutSeconds: 90, memory: '512MiB', maxInstances: 3, concurrency: 3,
  secrets: process.env.AI_TIMER_SECRETS_ENABLED === 'true' ? ['OPENAI_API_KEY'] : [],
}, async request => {
  if (!request.auth || request.auth.token.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('unauthenticated', '로그인 후 이용해 주세요.');
  }
  const {handleSlideStudio} = await import('./slide-studio.js');
  return handleSlideStudio({db, uid: request.auth.uid, input: request.data, apiKey: process.env.OPENAI_API_KEY});
});

// Center-only full-image generation. Acceptance is separate from provider work;
// basic templates remain local, free and never enter this queue.
export const cloudboardTemplateJobs = onCall({
  region, timeoutSeconds: 60, memory: '512MiB', maxInstances: 3, concurrency: 10,
  secrets: process.env.AI_TIMER_SECRETS_ENABLED === 'true' ? ['OPENAI_API_KEY'] : [],
}, async request => {
  if (!request.auth || request.auth.token.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('unauthenticated', '로그인 후 이용해 주세요.');
  }
  const {handleTemplateJobs} = await import('./template-jobs.js');
  return handleTemplateJobs({db, bucket, usageContext, uid: request.auth.uid, input: request.data, apiKey: process.env.OPENAI_API_KEY});
});

export const generateTemplateJob = onDocumentCreated({
  region, document: 'users/{uid}/templateGenerationCenters/{centerId}/jobs/{requestId}',
  timeoutSeconds: 540, memory: '1GiB', maxInstances: 3, concurrency: 2, retry: true,
  secrets: process.env.AI_TIMER_SECRETS_ENABLED === 'true' ? ['OPENAI_API_KEY'] : [],
}, async event => {
  const {processTemplateJob} = await import('./template-jobs.js');
  await processTemplateJob({db, bucket, usageContext, ...event.params, apiKey: process.env.OPENAI_API_KEY});
});

export const recoverTemplateJobs = onSchedule({
  region, schedule: 'every 5 minutes', timeoutSeconds: 540, memory: '1GiB', maxInstances: 1,
  secrets: process.env.AI_TIMER_SECRETS_ENABLED === 'true' ? ['OPENAI_API_KEY'] : [],
}, async () => {
  const {recoverTemplateJobs: recover} = await import('./template-jobs.js');
  await recover({db, bucket, usageContext, apiKey: process.env.OPENAI_API_KEY});
});

export const syncSlideLibraryPlan = onDocumentWritten({
  region, document: 'subscriptionEntitlements/{uid}', retry: true,
  timeoutSeconds: 120, maxInstances: 5,
}, async event => {
  const {reconcileSlideLibraryFavorites} = await import('./slide-library.js');
  await reconcileSlideLibraryFavorites(db, event.params.uid);
});

// Firebase-native app onboarding. No web login or Postgres connection required.
export const cloudboardAppOnboarding = onCall({
  region, timeoutSeconds: 60, maxInstances: 3,
  secrets: onboardingSecretBindings(projectId),
}, async request => {
  if (!request.auth) throw new HttpsError('unauthenticated', '로그인이 필요합니다.');
  const bearer=request.rawRequest.headers.authorization?.replace(/^Bearer /i,'');
  try {
    const token=await auth.verifyIdToken(bearer||'',true);
    if(token.uid!==request.auth.uid) throw new Error();
  } catch { throw new HttpsError('unauthenticated','다시 로그인해 주세요.'); }
  assertDevelopmentSmsTester(projectId, request.auth, request.data?.action);
  const {handleOnboarding}=await import('./onboarding.js');
  const {sendOnboardingSms}=await import('./onboarding-sms.js');
  return handleOnboarding({db,realtime,auth:request.auth,input:request.data,
    secret:process.env[projectId === developmentProject ? developmentOnboardingSecret : 'CLOUDBOARD_ONBOARDING_SECRET'],
    send: projectId === developmentProject
      ? (_phone, code) => sendDevelopmentOnboardingSms({projectId, db, auth: request.auth, code})
      : sendOnboardingSms});
});

// Verification can commit before the callable response or projection succeeds.
// A retried event completes activation without asking for another SMS code.
export const syncVerifiedFreeAccess = onDocumentWritten({
  region, document: 'users/{uid}/onboarding/progress', retry: true, maxInstances: 3,
}, async event => {
  const {syncVerifiedFree} = await import('./free-plan.js');
  await syncVerifiedFree(db, realtime, event.params.uid);
});

// Retrying projection repairs a dropped connection between the two Firebase stores.
export const syncAppTrialAccess = onDocumentWritten({
  region, document: 'subscriptionEntitlements/{uid}', retry: true, maxInstances: 3,
}, async event => {
  const {syncNativeTrial}=await import('./onboarding.js');
  await syncNativeTrial(db,realtime,event.params.uid);
  const {syncBillingEntitlement}=await import('./billing.js');
  await syncBillingEntitlement(db,realtime,event.params.uid);
});

const appleSecrets = appleSecretBindings();
export const cloudboardBilling = onCall({region, secrets: appleSecrets, timeoutSeconds: 120, maxInstances: 5}, async request => {
  if (!request.auth) throw new HttpsError('unauthenticated', '로그인이 필요합니다.');
  const bearer = request.rawRequest.headers.authorization?.replace(/^Bearer /i, '');
  try {
    const token = await auth.verifyIdToken(bearer || '', true);
    if (token.uid !== request.auth.uid) throw new Error();
  } catch { throw new HttpsError('unauthenticated', '다시 로그인해 주세요.'); }
  const {handleBilling} = await import('./billing.js');
  return handleBilling(db, realtime, request.auth.uid, request.data);
});

export const appStoreNotifications = onRequest({region, timeoutSeconds: 60, maxInstances: 5}, async (request, response) => {
  if (request.method !== 'POST') { response.sendStatus(405); return; }
  const {acceptAppleNotification} = await import('./billing.js');
  try {
    await acceptAppleNotification(db, request.body?.signedPayload);
    response.sendStatus(200); // Acknowledge only after durable, verified enqueue.
  } catch (error) {
    const invalid = ['apple-signature-invalid', 'invalid-signed-payload', 'invalid-notification-id', 'environment-mismatch'].includes(error.message);
    response.sendStatus(invalid ? 400 : 503);
  }
});

export const processAppStoreNotification = onDocumentCreated({region,
  document: 'appStoreEvents/{eventId}', secrets: appleSecrets, retry: true,
  timeoutSeconds: 120, maxInstances: 5,
}, async event => {
  if (!appleApiReady()) return; // The durable queue resumes when credentials are enabled.
  const {processAppleEvent} = await import('./billing.js');
  await processAppleEvent(db, realtime, event.data.ref);
});

export const reconcileAppStoreBilling = onSchedule({region, schedule: 'every 5 minutes',
  secrets: appleSecrets, timeoutSeconds: 540, maxInstances: 1, omit: !schedulePolicy().apple,
}, async () => {
  const {refreshSubscription, processAppleEvent} = await import('./billing.js');
  const now = Date.now();
  if (appleApiReady()) {
    const events = await db.collection('appStoreEvents').where('nextAttemptAtMs', '<=', now).limit(50).get();
    for (const event of events.docs) await processAppleEvent(db, realtime, event.ref);
    const subscriptions = await db.collection('appStoreSubscriptions').where('nextCheckAtMs', '<=', now).limit(50).get();
    for (const sub of subscriptions.docs) {
      try { await refreshSubscription(db, realtime, sub.ref); }
      catch (_) { /* Keep the last VERIFIED expiry; never extend on network failure. */ }
    }
  }
  const finished = await db.collection('appStoreEvents').where('processedAtMs', '<', now - 30 * 86400000).limit(200).get();
  const batch = db.batch(); for (const event of finished.docs) batch.delete(event.ref); await batch.commit();
});

// Uses runtime Application Default Credentials. Grant this service account the
// app-scoped Play Console subscription permissions; never ship a JSON key.
export const cloudboardPlayBilling = onCall({region, timeoutSeconds: 120, maxInstances: 5}, async request => {
  if (!request.auth) throw new HttpsError('unauthenticated', '로그인이 필요합니다.');
  const bearer = request.rawRequest.headers.authorization?.replace(/^Bearer /i, '');
  try {
    if ((await auth.verifyIdToken(bearer || '', true)).uid !== request.auth.uid) throw new Error();
  } catch { throw new HttpsError('unauthenticated', '다시 로그인해 주세요.'); }
  const {handlePlayBilling} = await import('./google-play-billing.js');
  return handlePlayBilling(db, realtime, request.auth.uid, request.data);
});

export const googlePlayNotifications = onMessagePublished({region,
  topic: 'cloudboard-google-play', retry: true, timeoutSeconds: 60, maxInstances: 5,
}, async event => {
  let value;
  try { value = event.data.message.json; } catch { return; }
  const {acceptPlayNotification} = await import('./google-play-billing.js');
  await acceptPlayNotification(db, event.data.message.messageId, value);
});

export const processGooglePlayNotification = onDocumentCreated({region,
  document: 'googlePlayEvents/{eventId}', retry: true, timeoutSeconds: 120, maxInstances: 5,
}, async event => {
  const {processPlayEvent} = await import('./google-play-billing.js');
  await processPlayEvent(db, realtime, event.data.ref);
});

export const reconcileGooglePlayBilling = onSchedule({region, schedule: 'every 5 minutes',
  timeoutSeconds: 540, maxInstances: 1, omit: !schedulePolicy().google,
}, async () => {
  const {processPlayEvent, refreshPlaySubscription} = await import('./google-play-billing.js');
  const now = Date.now();
  const events = await db.collection('googlePlayEvents').where('nextAttemptAtMs', '<=', now).limit(50).get();
  for (const event of events.docs) await processPlayEvent(db, realtime, event.ref);
  const subscriptions = await db.collection('googlePlaySubscriptions').where('nextCheckAtMs', '<=', now).limit(50).get();
  for (const sub of subscriptions.docs) {
    try { await refreshPlaySubscription(db, realtime, sub.ref); }
    catch (_) { /* Retain only the verified expiry on network/permission failure. */ }
  }
  const finished = await db.collection('googlePlayEvents').where('processedAtMs', '<', now - 30 * 86400000).limit(200).get();
  const batch = db.batch(); for (const event of finished.docs) batch.delete(event.ref); await batch.commit();
});

export const cleanupOnboardingVerification = onSchedule({region, schedule: 'every 24 hours', maxInstances: 1, omit: true},
  () => cleanupOnboarding({db}));

// Web has no Crashlytics SDK. Keep handled errors in authenticated structured logs.
export const reportClientDiagnostic = onCall({region, timeoutSeconds: 15, maxInstances: 3}, async request => {
  const {recordClientDiagnostic, clientDiagnosticLogEntry} = await import('./client-diagnostics.js');
  const logger = await import('firebase-functions/logger');
  return recordClientDiagnostic({db, realtime, auth: request.auth, payload: request.data,
    emit: (_message, event) => logger.write(clientDiagnosticLogEntry(event))});
});

export const listLibraryFolders = onCall({region, timeoutSeconds: 30, maxInstances: 3}, async request => {
  const {listLibraryFolders} = await import('./library-folders.js');
  return listLibraryFolders(db, request.auth?.uid, request.data);
});

export const manageLibraryFolder = onCall({region, timeoutSeconds: 30, maxInstances: 3}, async request => {
  const {manageLibraryFolder} = await import('./library-folders.js');
  return manageLibraryFolder(db, request.auth?.uid, request.data);
});

export const cleanupClientDiagnostics = onSchedule({region, schedule: 'every 24 hours', timeoutSeconds: 120, maxInstances: 1, omit: true}, async () => {
  const {cleanupDiagnosticLimits} = await import('./client-diagnostics.js');
  await cleanupDiagnosticLimits(db);
  const {cleanupOperationLimits} = await import('./operation-telemetry.js');
  await cleanupOperationLimits(db);
});

// Operational denominators are separate from error diagnostics and their alert.
export const recordOperationTelemetry = onCall({region, timeoutSeconds: 30, maxInstances: 3}, async request => {
  const {recordOperation} = await import('./operation-telemetry.js');
  const logger = await import('firebase-functions/logger');
  return recordOperation({db, realtime, auth: request.auth, payload: request.data, emit: entry => logger.write(entry)});
});

// Saves atomically commit content/summary; creates also check and update usage.
export const setWorkoutPin = onCall({region, maxInstances: 5}, request => saveWorkoutPin(db, request));
export const saveWorkout = onCall({region, timeoutSeconds: 60, maxInstances: 10}, async request => {
  const {saveWorkout: save} = await import('./workout-save.js');
  const {workoutImageBudgetChecker} = await import('./workout-image-budget.js');
  return save(db, request.auth?.uid, request.data, {
    checkImageBudget: workoutImageBudgetChecker(bucket, request.auth?.uid, {managedContext: usageContext}),
  });
});
export const syncWorkoutPlanUsage = onDocumentWritten({region, document: 'users/{uid}/workouts/{id}', retry: true, maxInstances: 3}, async event => {
  const {reconcileWorkoutPlanUsage} = await import('./plan-usage.js');
  await reconcileWorkoutPlanUsage(db, event.params.uid, event.data);
});
export const syncSlidePlanUsage = onDocumentWritten({region, document: 'users/{uid}/slideTemplates/{id}', retry: true, maxInstances: 3}, async event => {
  const {reconcilePlanUsage} = await import('./plan-usage.js');
  await reconcilePlanUsage(db, event.params.uid);
});

export const getPlanUsage = onCall({region, timeoutSeconds: 30, maxInstances: 5}, async request => {
  if (!request.auth?.uid) throw new HttpsError('unauthenticated', '로그인이 필요합니다.');
  const {reconcilePlanUsage} = await import('./plan-usage.js');
  const result = await reconcilePlanUsage(db, request.auth.uid);
  if (!result) throw new HttpsError('permission-denied', '탈퇴 처리 중인 계정입니다.');
  return result;
});
export const cloudboardSaveBrandConfig = onCall({region, timeoutSeconds: 30, maxInstances: 5}, async request => {
  const {saveBrandConfig} = await import('./standby-branding.js');
  return saveBrandConfig(db, realtime, request, Date.now(), {usageContext});
});
export const syncStandbyBranding = onDocumentWritten({region, document: 'subscriptionEntitlements/{uid}', retry: true, maxInstances: 3}, async event => {
  const {projectStandbyBranding} = await import('./standby-branding.js');
  await projectStandbyBranding(db, realtime, event.params.uid, Date.now(), {usageContext});
});

async function displayConnectionCall(request, action) {
  const requestStartedAtMs = Date.now();
  if (!request.auth) throw new HttpsError('unauthenticated', '로그인 상태를 확인해 주세요.', {code: 'permission_denied'});
  // Callable token signature validation alone does not detect a disabled or
  // revoked TV identity. Recheck before any privileged binding mutation.
  const bearer = request.rawRequest.headers.authorization?.replace(/^Bearer /i, '');
  try {
    const verified = await auth.verifyIdToken(bearer || '', true);
    if (verified.uid !== request.auth.uid) throw new Error('identity-mismatch');
  } catch {
    throw new HttpsError('unauthenticated', '인증 상태를 다시 확인해 주세요.', {code: 'permission_denied'});
  }
  const {mutateDisplayConnection} = await import('./display-recovery.js');
  let authRecords;
  let verifiedOwnerId = request.auth.uid;
  if (action === 'verify' && request.auth.token.firebase?.sign_in_provider !== 'anonymous') {
    const owner = await auth.getUser(request.auth.uid);
    authRecords = {[owner.uid]: owner};
  } else if (action === 'pair' || action === 'verify') {
    if (action === 'pair' && !/^\d{6}$/.test(request.data?.code || '')) throw new HttpsError('invalid-argument', '연결 코드를 확인해 주세요.');
    const displayUid = action === 'pair'
      ? (await realtime.ref(`pairingCodes/${String(request.data?.code || '').replace(/[^0-9]/g, '')}`).get()).val()?.displayUid
      : request.auth.uid;
    const ownerId = action === 'pair' ? request.auth.uid
      : (await realtime.ref(`displayAccess/${displayUid}/ownerId`).get()).val();
    if (!displayUid || !ownerId) throw new HttpsError('failed-precondition', '등록 정보를 확인해 주세요.');
    verifiedOwnerId = ownerId;
    const records = await Promise.all([auth.getUser(displayUid), auth.getUser(ownerId)]);
    authRecords = Object.fromEntries(records.map(record => [record.uid, record]));
  }
  const options = {requestStartedAtMs, authRecords, ownerId: verifiedOwnerId};
  if (action === 'verify') {
    const {verifyDisplayRegistration} = await import('./display-verification.js');
    return verifyDisplayRegistration(realtime, request.auth, request.data, options);
  }
  return mutateDisplayConnection(realtime, request.auth, action, request.data, options);
}
const displayConnectionOptions = {region, timeoutSeconds: 30, maxInstances: 3, concurrency: 10, memory: '512MiB'};
export const verifyDisplayConnection = onCall({...displayConnectionOptions,
  memory: projectId === 'cloud-board-stationd' ? '1GiB' : displayConnectionOptions.memory},
  request => displayConnectionCall(request, 'verify'));
export const requestDisplayRecovery = onCall(displayConnectionOptions, request => displayConnectionCall(request, 'request'));
export const reportDisplayRecovery = onCall(displayConnectionOptions, request => displayConnectionCall(request, 'report'));
export const pairDisplayConnection = onCall(displayConnectionOptions, request => displayConnectionCall(request, 'pair'));
export const unpairDisplayConnection = onCall(displayConnectionOptions, request => displayConnectionCall(request, 'unpair'));

// Database audit listeners must use the RTDB's own region. They do not repair
// data or grant access; delayed/reordered deliveries retain their event time.
export const auditDisplayDeviceBinding = onValueWritten({region: 'asia-southeast1',
  instance: `${projectId}-default-rtdb`, ref: '/users/{ownerId}/devices/{deviceId}', retry: true, maxInstances: 3}, async event => {
  const {auditDisplayBindingChange} = await import('./display-recovery.js');
  await auditDisplayBindingChange(realtime, event, 'device');
});
export const auditDisplayAccessBinding = onValueWritten({region: 'asia-southeast1',
  instance: `${projectId}-default-rtdb`, ref: '/displayAccess/{displayUid}', retry: true, maxInstances: 3}, async event => {
  const {auditDisplayBindingChange} = await import('./display-recovery.js');
  await auditDisplayBindingChange(realtime, event, 'access');
});

// Support persistence does not depend on email setup or provider availability.
export const cloudboardPrepareSupportAttachment = onCall({region, maxInstances: 5}, request =>
  prepareSupportAttachment({db, auth: request.auth, payload: request.data}));
export const cloudboardSubmitSupportTicket = onCall({region, timeoutSeconds: 60, memory: '256MiB', maxInstances: 5}, request =>
  submitSupportTicket({db, realtime, bucket, auth: request.auth, payload: request.data}));
const supportSecrets = supportSecretBindings();
async function supportDeliveryOptions() {
  // Both deployment intent and private runtime config are required. Development
  // defaults to no delivery; merely deploying the module never sends mail.
  const ready = process.env.SUPPORT_EMAIL_DELIVERY_ENABLED === 'true' &&
    supportSecrets.length > 0 && !!process.env.SUPPORT_EMAIL_API_KEY;
  const config = ready ? (await db.doc('supportConfig/email').get()).data() : undefined;
  return {db, config, projectId, send: ready ? (envelope, key) =>
    sendResendEmail(envelope, key, {apiKey: process.env.SUPPORT_EMAIL_API_KEY}) : null};
}
export const notifySupportTicket = onDocumentCreated({region, document: 'supportNotificationOutbox/{id}',
  secrets: supportSecrets, retry: true, timeoutSeconds: 120, maxInstances: 5}, async event =>
  deliverSupportNotification({...await supportDeliveryOptions(), id: event.params.id}));
export const retrySupportTicketNotifications = onSchedule({region, schedule: 'every 5 minutes',
  secrets: supportSecrets, timeoutSeconds: 540, maxInstances: 1, omit: !schedulePolicy().support}, async () =>
  retrySupportNotifications(await supportDeliveryOptions()));
export const cleanupSupportTicketUploads = onSchedule({region, schedule: 'every 24 hours',
  timeoutSeconds: 540, maxInstances: 1, omit: true}, () => cleanupSupportUploads({db, bucket}));
