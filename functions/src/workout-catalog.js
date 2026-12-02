import {FieldValue} from 'firebase-admin/firestore';
import {HttpsError} from 'firebase-functions/v2/https';
import {workoutTimingDuration, isOpenEndedTimer} from './workout-timing.js';
// The projection deliberately excludes modules, author and all editor content.
// Keep duration semantics identical to Dart workout_metrics.dart.
export function summarizeWorkout(data, id = data.id) {
  const modules = data.modules || [];
  const durationSeconds = modules.reduce((total, module) => total + workoutTimingDuration(module), 0);
  const summary = {
    id, name: data.name || '', folder: data.folder || '',
    // Firestore serializes WorkoutModuleModel.imageUrl. Preserve an explicit
    // empty imageUrl (image removed); imageSource is only a legacy fallback.
    imageSource: modules[0]?.imageUrl ?? modules[0]?.imageSource ?? '', moduleCount: modules.length,
    durationSeconds, updatedAt: data.updatedAt,
    durationKind: modules.some(isOpenEndedTimer) ? 'open' : modules.some(m => m.timerMode === 'forTime') ? 'maximum' : 'fixed',
  };
  if (!summary.updatedAt || !Number.isFinite(durationSeconds)) {
    throw new Error('invalid-workout-projection');
  }
  return summary;
}

// Pins are a center-owned projection, independent of catalog pagination and
// installed clients which replace complete workout/summary documents.
function recreatedSincePin(workout, pin) {
  // Firestore createTime changes on delete+restore even when a legacy client
  // restores identical data before the delete event reaches our trigger.
  return pin.exists && workout.createTime && workout.createTime > pin.data().pinnedAt;
}

export async function setWorkoutPin(db, request) {
  const uid = request.auth?.uid;
  if (!uid || request.auth.token?.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('unauthenticated', '센터 계정으로 로그인해 주세요.');
  }
  const {ownerId, workoutId, pinned} = request.data ?? {};
  if (uid !== ownerId) throw new HttpsError('permission-denied', '센터 계정을 확인해 주세요.');
  if (typeof workoutId !== 'string' || !workoutId.length || workoutId.includes('/') ||
      workoutId === '.' || workoutId === '..' || Buffer.byteLength(workoutId) > 1500 || typeof pinned !== 'boolean') {
    throw new HttpsError('invalid-argument', '워크아웃을 확인해 주세요.');
  }
  const root = db.doc(`users/${uid}`);
  const pin = root.collection('workoutPins').doc(workoutId);
  await db.runTransaction(async tx => {
    const [lock, workout, current] = await tx.getAll(db.doc(`accountDeletions/${uid}`),
      root.collection('workouts').doc(workoutId), pin);
    if (lock.exists) throw new HttpsError('permission-denied', '탈퇴 처리 중인 계정입니다.');
    if (pinned && !workout.exists) throw new HttpsError('not-found', '워크아웃을 찾을 수 없습니다.');
    if (pinned && (!current.exists || recreatedSincePin(workout, current))) tx.set(pin, {
      ...summarizeWorkout(workout.data(), workoutId), pinnedAt: FieldValue.serverTimestamp(),
    });
    if (!pinned && current.exists) tx.delete(pin);
  });
  return {pinned};
}

function equivalent(a, b) {
  if (!a || !b) return a === b;
  return Object.keys(b).length === Object.keys(a).length && Object.keys(b).every(key =>
    key === 'updatedAt' ? a[key]?.isEqual?.(b[key]) === true : a[key] === b[key]);
}

// Read the CURRENT document in a transaction, not a trigger's possibly stale
// event body. Retries/out-of-order delivery and concurrent edits are safe.
export async function syncWorkoutSummary(db, uid, id) {
  const workout = db.doc(`users/${uid}/workouts/${id}`);
  const summary = db.doc(`users/${uid}/workoutSummaries/${id}`);
  return db.runTransaction(async tx => {
    const pin = db.doc(`users/${uid}/workoutPins/${id}`);
    const [source, target, deleting, pinned] = await Promise.all([
      tx.get(workout), tx.get(summary), tx.get(db.doc(`accountDeletions/${uid}`)), tx.get(pin),
    ]);
    if (deleting.exists) return false;
    if (!source.exists) {
      if (target.exists) tx.delete(summary);
      if (pinned.exists) tx.delete(pin);
      return target.exists;
    }
    const value = summarizeWorkout(source.data(), id);
    if (recreatedSincePin(source, pinned)) {
      tx.delete(pin);
    } else if (pinned.exists) {
      const {pinnedAt, ...oldSummary} = pinned.data();
      if (!equivalent(oldSummary, value)) tx.set(pin, {...value, pinnedAt});
    }
    if (equivalent(target.data(), value)) return false;
    tx.set(summary, value);
    return true;
  });
}

export async function backfillCatalog(db, uid) {
  const marker = db.doc(`users/${uid}/catalog/schema`);
  const workouts = db.collection(`users/${uid}/workouts`);
  let cursor;
  let checked = 0;
  do {
    let query = workouts.orderBy('__name__').limit(100);
    if (cursor) query = query.startAfter(cursor);
    const page = await query.get();
    // Bounded work; no unbounded fan-out for large catalogs.
    for (const doc of page.docs) { await syncWorkoutSummary(db, uid, doc.id); checked++; }
    cursor = page.docs.at(-1);
    if (page.size < 100) break;
  } while (cursor);
  // Remove stale summaries via the same transactional current-source check.
  cursor = undefined;
  do {
    let query = db.collection(`users/${uid}/workoutSummaries`).orderBy('__name__').limit(100);
    if (cursor) query = query.startAfter(cursor);
    const page = await query.get();
    for (const doc of page.docs) await syncWorkoutSummary(db, uid, doc.id);
    cursor = page.docs.at(-1);
    if (page.size < 100) break;
  } while (cursor);
  await db.runTransaction(async tx => {
    if (!(await tx.get(db.doc(`accountDeletions/${uid}`))).exists) {
      tx.set(marker, {version: 2, restPolicyVersion: 1});
    }
  });
  return checked;
}
