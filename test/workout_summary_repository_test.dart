import 'package:cloud_board/src/app/feature/workouts/domain/starter_workouts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:cloud_board/src/app/feature/auth/domain/entities/auth_user.dart';
import 'package:cloud_board/src/app/feature/auth/presentation/controllers/auth_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/repositories/workout_repository.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/usecases/workout_actions.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/workout_controller.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_board/src/app/feature/workouts/data/models/workout_summary_model.dart';
import 'package:cloud_board/src/app/feature/workouts/data/models/workout_model.dart';
import 'package:cloud_board/src/app/feature/workouts/data/datasources/workout_firestore_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/datasources/workout_storage_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/datasources/workout_local_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/repositories/workout_repository_impl.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_summary.dart';

Workout workout(String id) =>
    Workout.empty(
      id,
      const WorkoutAuthor(id: 'u', displayName: '', photoUrl: null),
    ).copyWith(
      name: '검색 대상 $id',
      folder: '폴더 $id',
      modules: [
        WorkoutModule.empty('m')
            .copyWith(workSeconds: 30, sets: 3, restSeconds: 10),
      ],
    );
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('one-shot detail loads survive unobserved frames and duplicate actions are suppressed', () async {
    final repo = _PendingDetail();
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          (ref) => Stream.value(
            const AuthUser(id: 'u', email: '', displayName: '', photoUrl: null),
          ),
        ),
        loadWorkoutsProvider.overrideWith((ref) async => LoadWorkouts(repo)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(workoutActionControllerProvider, (_, _) {});
    final actions = container.read(workoutActionControllerProvider.notifier);
    final first = actions.prepare('w');
    await Future<void>.delayed(Duration.zero);
    await container.pump();
    await container.pump();
    expect(await actions.prepare('w'), isNull);
    expect(repo.reads, 1);
    repo.gate.complete(workout('w'));
    expect((await first)?.id, 'w');
    expect(container.read(workoutActionControllerProvider).hasError, isFalse);
  });
  test('offline home reads the next cached window only on demand and merges older detail-only rows', () async {
    final source = _OfflineSource();
    final repo = WorkoutRepositoryImpl(
      _Auth(),
      source,
      _Storage(),
      WorkoutLocalDataSource(await SharedPreferences.getInstance()),
    );
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          (_) => Stream.value(
            const AuthUser(id: 'u', email: '', displayName: '', photoUrl: null),
          ),
        ),
        loadWorkoutsProvider.overrideWith((_) async => LoadWorkouts(repo)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(workoutControllerProvider, (_, _) {});
    final first = await container.read(workoutControllerProvider.future);
    expect(first.length, 12);
    expect(source.cacheReads, lessThanOrEqualTo(3));
    final controller = container.read(workoutControllerProvider.notifier);
    for (var page = 1; page < 7; page++) {
      await controller.loadMore();
    }
    final rows = container.read(workoutControllerProvider).requireValue;
    expect(rows.map((row) => row.id), source.all.map((workout) => workout.id));
    expect(
      container.read(workoutCatalogStatusProvider).error,
      isA<FirebaseException>(),
    );
    await expectLater(controller.refresh(), throwsA(isA<FirebaseException>()));
  });

  test('legacy summary image fields preserve explicit removals and tolerate missing images', () {
    final json = WorkoutSummaryModel.fromEntity(
      summarizeWorkout(workout('old')),
    ).toJson()..remove('imageSource');
    expect(WorkoutSummaryModel.fromJson(json).imageSource, '');
    json['imageUrl'] = 'gs://legacy/path';
    expect(WorkoutSummaryModel.fromJson(json).imageSource, 'gs://legacy/path');
    json['imageSource'] = '';
    expect(WorkoutSummaryModel.fromJson(json).imageSource, '');
  });

  test(
    'starter retry returns edited server copy without another upload/save',
    () async {
      final starter = StarterWorkout.basics.create(
        const WorkoutAuthor(id: 'u', displayName: '', photoUrl: null),
      );
      final source = _Source()
        ..server.add(starter.copyWith(name: 'My edited class'));
      final repo = WorkoutRepositoryImpl(
        _Auth(),
        source,
        _Storage(),
        WorkoutLocalDataSource(await SharedPreferences.getInstance()),
      );
      final copy = await repo.importStarter(starter);
      expect(copy.name, 'My edited class');
      expect(source.requiredServerReads, 1);
      expect(source.server.where((w) => w.id == starter.id).length, 1);
    },
  );

  test(
    'owned starter retry preserves edits and demo IDs cannot be imported',
    () async {
      final owned = StarterWorkout.interval.createOwned(
        const WorkoutAuthor(id: 'u', displayName: '', photoUrl: null),
      );
      final edited = owned.copyWith(
        name: 'Edited owned class',
        modules: [owned.modules.first.copyWith(workSeconds: 72)],
      );
      final source = _Source()..server.add(edited);
      final repo = WorkoutRepositoryImpl(
        _Auth(),
        source,
        _Storage(),
        WorkoutLocalDataSource(await SharedPreferences.getInstance()),
      );
      expect(await repo.importStarter(owned), edited);
      expect(source.requiredServerReads, 1);
      await expectLater(
        repo.importStarter(StarterWorkout.interval.createDemo()),
        throwsArgumentError,
      );
      expect(source.requiredServerReads, 1);
    },
  );

  test(
    'catalog warms only recent details and repeated opens reuse those reads',
    () async {
      final source = _Source();
      final repo = WorkoutRepositoryImpl(
        _Auth(),
        source,
        _Storage(),
        WorkoutLocalDataSource(await SharedPreferences.getInstance()),
      );
      final result = await repo.watchSummaries().toList();
      expect(result.last.length, 30);
      expect(result.last.any((w) => w.name.contains('w29')), isTrue);
      expect(result.last.first.durationSeconds, 120);
      await Future<void>.delayed(Duration.zero);
      expect(source.detailReads, 2);
      expect((await repo.loadOne('w29'))?.id, 'w29');
      final reads = source.detailReads;
      await repo.loadOne('w29');
      expect(source.detailReads, reads);
      expect(source.detailReads, lessThanOrEqualTo(3));
    },
  );
  test('legacy account retains complete detail cache alongside partial summaries offline', () async {
    final source = _LegacyCachedSource();
    final repository = WorkoutRepositoryImpl(
      _Auth(),
      source,
      _Storage(),
      WorkoutLocalDataSource(await SharedPreferences.getInstance()),
    );
    final pages = await repository.watchSummaries().toList();
    expect(pages.first.map((item) => item.id), ['w0']);
    expect(pages.last.map((item) => item.id).toSet(), {'w0', 'w1', 'w2'});
  });

  test('summary cache survives failed refresh without querying full server documents', () async {
    final source = _Source()
      ..cached = [
        WorkoutSummaryModel.fromEntity(summarizeWorkout(workout('cached'))),
      ]
      ..fail = true;
    final repo = WorkoutRepositoryImpl(
      _Auth(),
      source,
      _Storage(),
      WorkoutLocalDataSource(await SharedPreferences.getInstance()),
    );
    final result = await repo.watchSummaries().toList();
    expect(result.last.single.id, 'cached');
    expect(source.detailReads, 0);
    expect(source.offlineChecks, 0);
    await expectLater(
      repo.watchSummaries(requireServer: true).toList(),
      throwsA(isA<StateError>()),
    );
    expect(source.detailReads, 0);
  });

  test('warm and foreground reads share a request; changed versions and accounts invalidate details', () async {
    final source = _Source()..detailGate = Completer<void>();
    final auth = _Auth();
    final repo = WorkoutRepositoryImpl(
      auth,
      source,
      _Storage(),
      WorkoutLocalDataSource(await SharedPreferences.getInstance()),
    );
    await repo.watchSummaries().toList();
    await Future<void>.delayed(Duration.zero);
    expect(source.detailReads, 2);
    final opening = repo.loadOne('w0');
    final secondOpening = repo.loadOne('w0');
    expect(identical(opening, secondOpening), isTrue);
    expect(source.detailReads, 2);
    source.detailGate!.complete();
    expect((await opening)?.ownerId, 'u');
    source.server[0] = source.server[0].copyWith(
      name: 'Updated elsewhere',
      updatedAt: DateTime(2030),
    );
    await repo.watchSummaries().toList();
    expect((await repo.loadOne('w0'))?.name, 'Updated elsewhere');
    expect(source.detailReads, 3);
    auth.uid = 'other';
    expect((await repo.loadOne('w0'))?.ownerId, 'other');
    expect(source.detailReads, 4);
    source.server.removeAt(0);
    await repo.watchSummaries().toList();
    expect(await repo.loadOne('w0'), isNull);
  });
}

class _Source extends WorkoutFirestoreDataSource {
  _Source() : super(_Firestore());
  List<WorkoutSummaryModel> cached = [];
  final server = List.generate(
    30,
    (i) =>
        workout('w$i')
            .copyWith(updatedAt: DateTime(2026).subtract(Duration(minutes: i))),
  );
  Completer<void>? detailGate;
  bool fail = false;
  int detailReads = 0, offlineChecks = 0, requiredServerReads = 0;
  final offlineGate = Completer<void>();
  @override
  Future<bool> hasSummaryCatalog(String id) async => true;
  @override
  Future<List<WorkoutSummaryModel>> loadCachedSummaries(String id) async =>
      cached;
  @override
  Stream<({List<WorkoutSummaryModel> items, bool complete})> loadSummaryPages(
    String id,
  ) async* {
    if (fail) throw StateError('offline');
    final items = server
        .map((w) => WorkoutSummaryModel.fromEntity(summarizeWorkout(w)))
        .toList();
    yield (items: items.take(24).toList(), complete: false);
    yield (items: items, complete: true);
  }

  @override
  Future<void> ensureOfflineDetail(
    String uid,
    String id,
    DateTime version,
  ) async {
    offlineChecks++;
    await offlineGate.future;
  }

  @override
  Future<WorkoutModel?> loadOne(
    String uid,
    String id, {
    bool requireServer = false,
  }) async {
    detailReads++;
    if (requireServer) requiredServerReads++;
    await detailGate?.future;
    final detail = server.where((w) => w.id == id).firstOrNull;
    return detail == null
        ? null
        : WorkoutModel.fromEntity(detail.copyWith(ownerId: uid));
  }

  @override
  Stream<({List<WorkoutModel> items, bool complete})> loadPages(String uid) =>
      throw StateError('must not read full server catalog');
}

class _Firestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Auth implements FirebaseAuth {
  String uid = 'u';
  @override
  User get currentUser => _User(uid);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _User implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Storage implements WorkoutStorageDataSource {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _PendingDetail implements WorkoutRepository {
  final gate = Completer<Workout?>();
  int reads = 0;
  @override
  Future<Workout?> loadOne(String id) {
    reads++;
    return gate.future;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _LegacyCachedSource extends _Source {
  @override
  Future<bool> hasSummaryCatalog(String id) async => false;
  @override
  Future<List<WorkoutSummaryModel>> loadCachedSummaries(String id) async => [
    WorkoutSummaryModel.fromEntity(summarizeWorkout(server.first)),
  ];
  @override
  Future<List<WorkoutModel>> loadCached(
    String id, {
    bool firstPageOnly = false,
  }) async => server.take(3).map(WorkoutModel.fromEntity).toList();
  @override
  Stream<({List<WorkoutModel> items, bool complete})> loadPages(String id) =>
      Stream.error(StateError('offline'));
}

class _OfflineSource extends _Source {
  final all = List.generate(
    77,
    (n) =>
        workout('offline-${(77 - n).toString().padLeft(2, '0')}')
            .copyWith(updatedAt: DateTime(2026)),
  );
  int cacheReads = 0;

  @override
  Stream<({List<WorkoutSummaryModel> items, bool complete})> loadSummaryPages(
    String id,
  ) =>
      Stream.error(FirebaseException(plugin: 'firestore', code: 'unavailable'));

  Stream<List<T>> _pages<T>(List<T> rows) async* {
    for (var start = 0; start < rows.length; start += 12) {
      cacheReads++;
      yield rows.skip(start).take(12).toList();
    }
  }

  @override
  Stream<List<WorkoutSummaryModel>> offlineSummaries(String userId) => _pages([
    for (var i = 0; i < all.length; i++)
      if (i % 2 == 0) WorkoutSummaryModel.fromEntity(summarizeWorkout(all[i])),
  ]);

  @override
  Stream<List<WorkoutModel>> offlineDetails(String userId) => _pages([
    for (var i = 0; i < all.length; i++)
      if (i % 2 != 0 || i % 3 == 0) WorkoutModel.fromEntity(all[i]),
  ]);
}
