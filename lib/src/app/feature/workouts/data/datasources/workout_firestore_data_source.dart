import 'package:cloud_board/src/app/feature/workouts/data/models/workout_document.dart';
import 'package:cloud_board/src/app/feature/workouts/data/models/workout_save_documents.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_catalog_page.dart';
import 'package:cloud_functions/cloud_functions.dart';

import 'package:cloud_board/src/app/feature/workouts/data/models/workout_model.dart';

import 'package:cloud_board/src/app/feature/workouts/data/models/workout_summary_model.dart';

class WorkoutFirestoreDataSource {
  WorkoutFirestoreDataSource(this._firestore, {FirebaseFunctions? functions})
    : _functions = functions; // ignore: prefer_initializing_formals

  final FirebaseFirestore _firestore;
  final FirebaseFunctions? _functions;

  CollectionReference<Map<String, dynamic>> _workouts(String userId) =>
      _firestore.collection('users').doc(userId).collection('workouts');

  static const pageSize = workoutCatalogPageSize;

  CollectionReference<Map<String, dynamic>> _summaries(String userId) =>
      _firestore.collection('users').doc(userId).collection('workoutSummaries');

  // Marker is set only after a complete, verified backfill. Older accounts and
  // cached installs can safely fall back to full documents during rollout.
  Future<bool> hasSummaryCatalog(String userId) async {
    final marker = await _firestore.doc('users/$userId/catalog/schema').get();
    return marker.data()?['version'] == 2 &&
        marker.data()?['restPolicyVersion'] == 1;
  }

  List<WorkoutSummaryModel> _summaryModels(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> documents,
  ) => documents
      .map((doc) => WorkoutSummaryModel.fromJson({...doc.data(), 'id': doc.id}))
      .toList(growable: false);

  Future<List<WorkoutSummaryModel>> loadCachedSummaries(String userId) async {
    try {
      final snapshot = await _summaries(userId)
          .orderBy('updatedAt', descending: true)
          .limit(pageSize)
          .get(const GetOptions(source: Source.cache));
      return _summaryModels(snapshot.docs);
    } on FirebaseException {
      return [];
    }
  }

  /// Keep the lookahead document for the next page. Each document is read once,
  /// including when the final page is exactly full. startAfterDocument includes
  /// Firestore's document ID tie breaker as well as the exact stored timestamp.
  Stream<
    ({List<QueryDocumentSnapshot<Map<String, dynamic>>> docs, bool complete})
  >
  _documentPages(
    CollectionReference<Map<String, dynamic>> collection, {
    Source source = Source.server,
  }) async* {
    QueryDocumentSnapshot<Map<String, dynamic>>? lookahead;
    while (true) {
      final ordered = collection.orderBy('updatedAt', descending: true);
      final query = lookahead == null
          ? ordered.limit(pageSize + 1)
          : ordered.startAfterDocument(lookahead).limit(pageSize);
      final result = await query.get(GetOptions(source: source));
      final docs = [?lookahead, ...result.docs];
      final complete = docs.length <= pageSize;
      yield (
        docs: docs.take(pageSize).toList(growable: false),
        complete: complete,
      );
      if (complete) return;
      lookahead = docs.last;
    }
  }

  Stream<({List<WorkoutSummaryModel> items, bool complete})> loadSummaryPages(
    String userId,
  ) => _documentPages(
    _summaries(userId),
  ).map((page) => (items: _summaryModels(page.docs), complete: page.complete));

  Future<void> ensureOfflineDetail(
    String userId,
    String id,
    DateTime version,
  ) async {
    try {
      final cached = await _workouts(userId)
          .doc(id)
          .get(const GetOptions(source: Source.cache));
      final timestamp = cached.data()?['updatedAt'];
      if (timestamp is Timestamp && timestamp.toDate() == version) return;
    } on FirebaseException {
      /* Not cached yet. */
    }
    await _workouts(userId)
        .doc(id)
        .get(const GetOptions(source: Source.server));
  }

  Future<WorkoutModel?> loadOne(
    String userId,
    String workoutId, {
    bool requireServer = false,
  }) async {
    // Default SDK source refreshes online and retains existing detail cache offline.
    final snapshot = await _workouts(userId)
        .doc(workoutId)
        .get(
          GetOptions(
            source: requireServer ? Source.server : Source.serverAndCache,
          ),
        );
    return snapshot.exists
        ? WorkoutDocument.decode({...snapshot.data()!, 'id': snapshot.id})
        : null;
  }

  Future<List<WorkoutModel>> loadCached(
    String userId, {
    bool firstPageOnly = false,
  }) async {
    try {
      final ordered = _workouts(userId).orderBy('updatedAt', descending: true);
      final snapshot = await (firstPageOnly ? ordered.limit(pageSize) : ordered)
          .get(const GetOptions(source: Source.cache));
      return _decode(snapshot.docs);
    } on FirebaseException {
      return const [];
    }
  }

  Stream<({List<WorkoutModel> items, bool complete})> loadPages(
    String userId,
  ) =>
      _documentPages(_workouts(userId))
          .map((page) => (items: _decode(page.docs), complete: page.complete));

  // Only an unavailable server needs older offline rows. Read the disk indexes
  // in pages as well, including details left by installs predating summaries.
  Stream<List<WorkoutSummaryModel>> offlineSummaries(String userId) async* {
    await for (final page in _documentPages(
      _summaries(userId),
      source: Source.cache,
    )) {
      yield _summaryModels(page.docs);
    }
  }

  Stream<List<WorkoutModel>> offlineDetails(String userId) async* {
    await for (final page in _documentPages(
      _workouts(userId),
      source: Source.cache,
    )) {
      yield _decode(page.docs);
    }
  }

  Future<List<WorkoutModel>> load(String userId) async {
    final items = <String, WorkoutModel>{};
    await for (final page in loadPages(userId)) {
      for (final item in page.items) {
        items[item.id] = item;
      }
    }
    return List.unmodifiable(items.values);
  }

  List<WorkoutModel> _decode(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> documents,
  ) => documents
      .map(
        (document) =>
            WorkoutDocument.decode({...document.data(), 'id': document.id}),
      )
      .toList();

  Future<WorkoutModel> save(
    String userId,
    WorkoutModel workout, {
    bool ifAbsent = false,
    DateTime? expectedUpdatedAt,
    bool requireExisting = false,
  }) async {
    // Explicit saves overwrite the same workout, even when its editor revision
    // is stale or another device deleted it. Read the latest document only to
    // preserve unknown fields and legacy settings; the server still enforces
    // account access and quota in its atomic commit.
    final reference = _workouts(userId).doc(workout.id);
    final snapshots = await Future.wait([
      _firestore
          .doc('users/$userId/settings/workout')
          .get(const GetOptions(source: Source.server)),
      reference.get(const GetOptions(source: Source.server)),
    ]);
    final settings = snapshots[0].data();
    final previous = snapshots[1].data();
    if (ifAbsent && previous != null) {
      return WorkoutDocument.decode({...previous, 'id': workout.id});
    }
    final documents = WorkoutSaveDocuments(
      workout,
      contentOnly: settings?['contentOnly'] == true,
      previous: previous,
    );
    final result =
        await (_functions ??
                FirebaseFunctions.instanceFor(region: 'asia-northeast3'))
            .httpsCallable('saveWorkout')
            .call({
              'ownerId': userId,
              'workout': {
                ..._callableValue(documents.workout) as Map<String, dynamic>,
                'createdAt': workout.createdAt.millisecondsSinceEpoch,
                'updatedAt': workout.updatedAt.millisecondsSinceEpoch,
              },
              'ifAbsent': ifAbsent,
              'requireExisting': requireExisting,
              'settingsContentOnly': settings?['contentOnly'] == true,
              'expectedUpdatedAt': previous == null
                  ? null
                  : const FirestoreTimestampConverter()
                        .fromJson(previous['updatedAt'])
                        .millisecondsSinceEpoch,
            });
    return WorkoutDocument.decode(
      _documentValue((result.data as Map)['workout']) as Map<String, dynamic>,
    );
  }

  Future<void> delete(String userId, String workoutId) async {
    final batch = _firestore.batch();
    batch.delete(_workouts(userId).doc(workoutId));
    batch.delete(_summaries(userId).doc(workoutId));
    await batch.commit();
  }
}

Object? _callableValue(Object? value) => switch (value) {
  Timestamp timestamp => {
    '__timestampMillis': timestamp.millisecondsSinceEpoch,
  },
  Map map => <String, dynamic>{
    for (final entry in map.entries)
      entry.key as String: _callableValue(entry.value),
  },
  List list => list.map(_callableValue).toList(),
  _ => value,
};

Object? _documentValue(Object? value) => switch (value) {
  Map map when map.length == 1 && map['__timestampMillis'] is int =>
    Timestamp.fromMillisecondsSinceEpoch(map['__timestampMillis'] as int),
  Map map => <String, dynamic>{
    for (final entry in map.entries)
      entry.key as String: _documentValue(entry.value),
  },
  List list => list.map(_documentValue).toList(),
  _ => value,
};
