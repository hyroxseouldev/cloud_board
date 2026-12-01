import 'package:cloud_board/src/app/feature/workouts/data/datasources/slide_design_renderer.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/starter_workouts.dart';

import 'dart:async';

import 'package:cloud_board/src/app/feature/workouts/domain/workout_timeline.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/repositories/workout_repository.dart';
import 'package:cloud_board/src/app/feature/workouts/data/datasources/workout_firestore_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/datasources/workout_local_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/datasources/workout_storage_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/models/workout_model.dart';

import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_summary.dart';

import 'package:cloud_board/src/app/core/utils/async_value_cache.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_catalog_page.dart';
part 'workout_repository_impl.g.dart';

class WorkoutRepositoryImpl
    implements WorkoutRepository, PagedWorkoutCatalog, StarterWorkoutImporter {
  WorkoutRepositoryImpl(
    this._auth,
    this._firestore,
    this._storage,
    this._local,
  );

  final FirebaseAuth _auth;
  final WorkoutFirestoreDataSource _firestore;
  final WorkoutStorageDataSource _storage;
  final WorkoutLocalDataSource _local;

  final _details = AsyncValueCache<({String owner, String id}), Workout?>();
  final _versions = <String, DateTime>{};
  final _openedWorkoutIds = <String>{};
  String? _cacheOwner;

  String _owner() {
    final uid = _requireUser().uid;
    if (_cacheOwner != uid) {
      _cacheOwner = uid;
      _details.clear();
      _versions.clear();
      _openedWorkoutIds.clear();
    }
    return uid;
  }

  void _rememberVersions(
    String uid,
    Iterable<WorkoutSummary> items, {
    Set<String>? completeIds,
  }) {
    if (_cacheOwner != uid || _auth.currentUser?.uid != uid) return;
    if (completeIds != null) {
      final ids = completeIds;
      // Include details opened before their first catalog read, and pending
      // reads for records that have since been deleted.
      for (final key in _details.keys) {
        if (key.owner == uid && !ids.contains(key.id)) {
          _details.invalidate(key);
        }
      }
      _versions.removeWhere((id, _) => !ids.contains(id));
    }
    for (final item in items) {
      if (_versions[item.id] != item.updatedAt) {
        _details.invalidate((owner: uid, id: item.id));
        _versions[item.id] = item.updatedAt;
      }
    }
  }

  @override
  Future<Workout?> loadOne(String workoutId) {
    final uid = _owner();
    return _details.load((owner: uid, id: workoutId), () async {
      final workout = (await _firestore.loadOne(uid, workoutId))?.toEntity();
      if (workout != null &&
          _cacheOwner == uid &&
          _auth.currentUser?.uid == uid) {
        _versions[workoutId] = workout.updatedAt;
        _openedWorkoutIds.add(workoutId);
      }
      return workout;
    });
  }

  @override
  Stream<List<WorkoutSummary>> watchSummaries({bool requireServer = false}) =>
      watchCatalog(requireServer: requireServer).map((page) => page.items);

  @override
  Stream<WorkoutCatalogPage> watchCatalog({bool requireServer = false}) async* {
    final userId = _owner();
    // Retain full cached details already used by earlier app versions for offline
    // playback. Do not download every detail just to construct this catalog.
    final cache = WorkoutSummaryAccumulator();
    final catalog = WorkoutSummaryAccumulator();
    final cached = await _firestore.loadCachedSummaries(userId);
    cache.add(
      cached,
      (item) => item.id,
      (item) => item.updatedAt,
      (item) => item.toEntity(),
      server: false,
    );
    if (cache.items.isNotEmpty) {
      yield WorkoutCatalogPage(cache.items, cached: true, ordered: true);
    }
    try {
      if (!await _firestore.hasSummaryCatalog(userId)) {
        // Legacy accounts use the same incremental summary boundary. Never
        // summarize all earlier detail pages again when the next page arrives.
        // During migration the summary disk cache can be partial. Merge the
        // older detail cache as well so offline accounts retain every known row.
        final cachedDetails = await _firestore.loadCached(
          userId,
          firstPageOnly: true,
        );
        if (cachedDetails.isNotEmpty) {
          cache.add(
            cachedDetails,
            (item) => item.id,
            (item) => item.updatedAt,
            (item) => summarizeWorkout(item.toEntity()),
            server: false,
          );
          if (cache.items.isNotEmpty) {
            yield WorkoutCatalogPage(
              cache.items.take(workoutCatalogPageSize).toList(),
              cached: true,
              ordered: true,
            );
          }
        }
        await for (final page in _legacyPages(userId)) {
          if (_auth.currentUser?.uid != userId) return;
          final changed = catalog.add(
            page.items,
            (item) => item.id,
            (item) => item.updatedAt,
            (item) => summarizeWorkout(item.toEntity()),
            complete: page.complete,
            cursorOrdered: true,
          );
          _rememberVersions(
            userId,
            changed,
            completeIds: page.complete ? catalog.serverIds : null,
          );
          yield WorkoutCatalogPage(
            catalog.items,
            complete: page.complete,
            ordered: true,
          );
        }
        return;
      }
      var warmed = false;
      await for (final page in _firestore.loadSummaryPages(userId)) {
        if (_auth.currentUser?.uid != userId) return;
        final changed = catalog.add(
          page.items,
          (item) => item.id,
          (item) => item.updatedAt,
          (item) => item.toEntity(),
          complete: page.complete,
          cursorOrdered: true,
        );
        _rememberVersions(
          userId,
          changed,
          completeIds: page.complete ? catalog.serverIds : null,
        );
        if (!warmed) {
          warmed = true;
          unawaited(
            _warmOfflineDetails(userId, catalog.items.take(2).toList()),
          );
        }
        yield WorkoutCatalogPage(
          catalog.items,
          complete: page.complete,
          ordered: true,
        );
      }
    } catch (error) {
      if (_auth.currentUser?.uid != userId) return;
      if (error is FirebaseException &&
          (error.code == 'unavailable' || error.code == 'deadline-exceeded')) {
        // Older cached pages remain browsable offline. A failed server request
        // never establishes server completeness or removes locally known rows.
        await for (final page in _offlinePages(userId, catalog, error)) {
          if (_auth.currentUser?.uid != userId) return;
          yield page;
        }
      }
      if (requireServer || cache.items.isEmpty && catalog.items.isEmpty) {
        rethrow;
      }
    }
  }

  Stream<({List<WorkoutModel> items, bool complete})> _legacyPages(
    String userId,
  ) async* {
    var first = true;
    await for (final page in _firestore.loadPages(userId)) {
      if (_auth.currentUser?.uid != userId) return;
      if (first && page.complete && page.items.isEmpty) {
        final legacy = _local.load();
        if (legacy.isNotEmpty) {
          for (final workout in legacy) {
            if (_auth.currentUser?.uid != userId) return;
            await _saveForUser(workout.toEntity(), _requireUser());
          }
          await _local.clear();
          yield* _firestore.loadPages(userId);
          return;
        }
      }
      first = false;
      yield page;
    }
  }

  Stream<WorkoutCatalogPage> _offlinePages(
    String owner,
    WorkoutSummaryAccumulator catalog,
    Object error,
  ) async* {
    // Merge the two ordered disk indexes. Older installs may have a detail but
    // no summary, and an overlapping document must occupy only one page slot.
    final seen = {...catalog.serverIds};
    final summaries = StreamIterator(
      _firestore
          .offlineSummaries(owner)
          .expand((rows) => rows.map((row) => row.toEntity())),
    );
    final details = StreamIterator(
      _firestore
          .offlineDetails(owner)
          .expand(
            (rows) => rows.map((row) => summarizeWorkout(row.toEntity())),
          ),
    );
    try {
      var hasSummary = await summaries.moveNext();
      var hasDetail = await details.moveNext();
      while (hasSummary || hasDetail) {
        final batch = <WorkoutSummary>[];
        while ((hasSummary || hasDetail) &&
            batch.length < workoutCatalogPageSize) {
          if (_auth.currentUser?.uid != owner) return;
          final useSummary =
              hasSummary &&
              (!hasDetail ||
                  compareWorkoutSummaries(summaries.current, details.current) <=
                      0);
          final item = useSummary ? summaries.current : details.current;
          if (seen.add(item.id)) batch.add(item);
          if (useSummary) {
            hasSummary = await summaries.moveNext();
          } else {
            hasDetail = await details.moveNext();
          }
        }
        catalog.add(
          batch,
          (row) => row.id,
          (row) => row.updatedAt,
          (row) => row,
          server: false,
        );
        yield WorkoutCatalogPage(
          catalog.items,
          cached: true,
          ordered: true,
          offlineError: error,
          complete: !hasSummary && !hasDetail,
        );
      }
    } finally {
      await summaries.cancel();
      await details.cancel();
    }
  }

  int _warmGeneration = 0;
  Future<void> _warmOfflineDetails(
    String uid,
    List<WorkoutSummary> items,
  ) async {
    final generation = ++_warmGeneration;
    var next = 0;
    Future<void> worker() async {
      while (next < items.length &&
          generation == _warmGeneration &&
          _auth.currentUser?.uid == uid) {
        final item = items[next++];
        try {
          await loadOne(item.id);
        } catch (_) {
          return;
        } // Offline: existing cached details remain usable.
      }
    }

    await Future.wait([worker(), worker()]);
  }

  @override
  Future<List<Workout>> load() => watch().last;

  @override
  Stream<List<Workout>> watch() => _watch();

  Stream<List<Workout>> _watch({
    bool requireServer = false,
    void Function(bool complete)? onServerPage,
  }) async* {
    final user = _requireUser();
    final cached = await _firestore.loadCached(user.uid);
    final visible = {for (final item in cached) item.id: item.toEntity()};
    if (visible.isNotEmpty) yield _sorted(visible.values);
    final serverIds = <String>{};
    try {
      await for (final page in _firestore.loadPages(user.uid)) {
        if (page.complete && page.items.isEmpty && serverIds.isEmpty) {
          final legacy = _local.load();
          if (legacy.isNotEmpty) {
            for (final workout in legacy) {
              await _saveForUser(workout.toEntity(), user);
            }
            await _local.clear();
            onServerPage?.call(true);
            yield (await _firestore.load(user.uid))
                .map((item) => item.toEntity())
                .toList();
            return;
          }
        }
        // Retain cached rows while later pages are still arriving. A complete
        // server result removes rows deleted on other devices.
        serverIds.addAll(page.items.map((item) => item.id));
        if (page.complete) {
          visible.removeWhere((id, _) => !serverIds.contains(id));
        }
        for (final item in page.items) {
          final previous = visible[item.id];
          visible[item.id] =
              previous != null && previous.updatedAt == item.updatedAt
              ? previous
              : item.toEntity();
        }
        onServerPage?.call(page.complete);
        yield _sorted(visible.values);
      }
    } catch (error, stack) {
      if (requireServer) rethrow;
      if (visible.isEmpty) rethrow;
      // Cached workouts remain usable offline, including search and schedules.
      debugPrint(
        'Workout refresh failed; retaining available data: $error\n$stack',
      );
    }
  }

  List<Workout> _sorted(Iterable<Workout> values) =>
      values.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  @override
  Future<Workout> save(
    Workout workout, {
    void Function(int completed, int total)? onProgress,
  }) => _saveForUser(workout, _requireUser(), onProgress: onProgress);

  @override
  Future<Workout> importStarter(Workout workout) async {
    if (!StarterWorkout.values.any(
      (t) => workout.id == t.workoutId || workout.id == t.ownedWorkoutId,
    )) {
      throw ArgumentError('Invalid starter ID');
    }
    final user = _requireUser();
    // Avoid rendering/uploading assets again on a retry. The create transaction
    // below still arbitrates simultaneous imports from two controllers.
    final existing = await _firestore.loadOne(
      user.uid,
      workout.id,
      requireServer: true,
    );
    if (existing != null) return existing.toEntity();
    final modules = <WorkoutModule>[];
    for (final module in workout.modules) {
      modules.add(await prepareSlideDesign(module));
    }
    if (_auth.currentUser?.uid != user.uid) {
      throw StateError('로그인 계정이 변경되었습니다.');
    }
    return _saveForUser(
      workout.copyWith(modules: modules),
      user,
      ifAbsent: true,
    );
  }

  Future<Workout> _saveForUser(
    Workout workout,
    User user, {
    bool ifAbsent = false,
    void Function(int completed, int total)? onProgress,
  }) async {
    for (final module in workout.modules) {
      final error = timingValidationError(module);
      if (error != null) throw FormatException(error);
    }
    final author = WorkoutAuthor(
      id: user.uid,
      displayName: user.displayName ?? '사용자',
      photoUrl: user.photoURL,
    );
    final ownedWorkout = workout.copyWith(
      ownerId: user.uid,
      author: author,
      updatedAt: DateTime.now(),
    );
    final uploaded = await _storage.syncImages(
      user.uid,
      ownedWorkout,
      onProgress: onProgress,
    );
    if (_auth.currentUser?.uid != user.uid) {
      throw StateError('로그인 계정이 변경되었습니다. 편집 내용은 원래 계정의 임시저장에 남아 있어요.');
    }
    // A save can be the first operation after signing into another account.
    // Keep cached details and saved-ID bookkeeping scoped to that account.
    _owner();
    final stored = await _firestore.save(
      user.uid,
      WorkoutModel.fromEntity(uploaded),
      ifAbsent: ifAbsent,
      expectedUpdatedAt: ifAbsent ? null : workout.updatedAt,
      requireExisting: !ifAbsent && _openedWorkoutIds.contains(workout.id),
    );
    final saved = stored.toEntity();
    if (_auth.currentUser?.uid == user.uid) {
      _owner();
      // Reopening this detail hits the cache, so record its saved ID here too.
      // Explicit saves can recreate it if another device later deletes it.
      _openedWorkoutIds.add(saved.id);
      _details.put((owner: user.uid, id: saved.id), saved);
      _versions[saved.id] = saved.updatedAt;
    }
    return saved;
  }

  @override
  Future<void> delete(String workoutId) async {
    final user = _requireUser();
    // Images may also belong to copied workouts or active playback snapshots.
    // Delete only the document; assets require reference-aware garbage collection.
    await _firestore.delete(user.uid, workoutId);
    _details.invalidate((owner: user.uid, id: workoutId));
    _versions.remove(workoutId);
  }

  User _requireUser() {
    final user = _auth.currentUser;
    if (user == null) throw StateError('로그인이 필요합니다.');
    return user;
  }
}

/// Converts each new/changed DTO once per sync, including on the legacy path.
/// Snapshots are still immutable, but previously ordered rows are never sorted
/// again just because another network page arrived.
class WorkoutSummaryAccumulator {
  final _versions = <String, DateTime>{};
  final _values = <String, WorkoutSummary>{};
  final serverIds = <String>{};
  List<WorkoutSummary> items = const [];

  List<WorkoutSummary> add<T>(
    Iterable<T> page,
    String Function(T) idOf,
    DateTime Function(T) versionOf,
    WorkoutSummary Function(T) decode, {
    bool server = true,
    bool complete = false,
    bool cursorOrdered = false,
  }) {
    final changed = <String, WorkoutSummary>{};
    final observed = <WorkoutSummary>[];
    for (final model in page) {
      final id = idOf(model);
      if (server) serverIds.add(id);
      final version = versionOf(model);
      if (_versions[id] != version) {
        changed[id] = decode(model);
        _values[id] = changed[id]!;
        _versions[id] = version;
      }
      observed.add(_values[id]!);
    }
    final removed = complete
        ? _versions.keys.where((id) => !serverIds.contains(id)).toSet()
        : const <String>{};
    for (final id in removed) {
      _versions.remove(id);
      _values.remove(id);
    }
    // Preserve the database cursor's order even on clients whose DateTime
    // rounds a sub-millisecond timestamp. Re-sorting later pages could move
    // unseen rows onto pages the user already visited.
    items = cursorOrdered
        ? List.unmodifiable(serverIds.map((id) => _values[id]!))
        : mergeWorkoutSummaries(items, changed, removed: removed);
    return observed;
  }
}

@riverpod
Future<WorkoutRepository> workoutRepository(Ref ref) async =>
    WorkoutRepositoryImpl(
      FirebaseAuth.instance,
      WorkoutFirestoreDataSource(FirebaseFirestore.instance),
      WorkoutStorageDataSource(FirebaseStorage.instance),
      await ref.watch(workoutLocalDataSourceProvider.future),
    );
