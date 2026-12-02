import 'dart:async';

import 'package:cloud_board/src/app/core/services/firebase_account_scope.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/cue_volume.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_sound.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final cuePreviewSourceProvider = Provider.autoDispose((ref) {
  final auth = ref.watch(firebaseClientAuthProvider);
  final owner = ref.watch(accountOwnerIdProvider).requireValue;
  if (owner == null) throw StateError('센터 연결을 확인해 주세요.');
  return CuePreviewDataSource(
    FirebaseDatabase.instanceFor(
      app: auth.app,
      databaseURL: cloudBoardRealtimeDatabaseUrl,
    ),
    owner,
  );
});

class CuePreview {
  const CuePreview(
    this.id,
    this.connection,
    this.sound,
    this.volume,
    this.expiresAt,
  );
  final String id, connection;
  final WorkoutSound sound;
  final double volume;
  final int expiresAt;

  static CuePreview? pending(Object? data, String connection) {
    if (data is! Map ||
        data['status'] != 'pending' ||
        data['connection'] != connection ||
        data['id'] is! String ||
        data['expiresAt'] is! int ||
        data['volume'] is! num) {
      return null;
    }
    final sound = WorkoutSound.values
        .where((s) => s.name == data['sound'])
        .firstOrNull;
    final volume = (data['volume'] as num).toDouble();
    if (sound == null ||
        !volume.isFinite ||
        volume < 0 ||
        volume > CueVolume.max) {
      return null;
    }
    return CuePreview(data['id'], connection, sound, volume, data['expiresAt']);
  }
}

class CuePreviewDataSource {
  const CuePreviewDataSource(this.database, this.owner);
  final FirebaseDatabase database;
  final String owner;
  DatabaseReference _ref(String deviceId) =>
      database.ref('users/$owner/cuePreviews/$deviceId');

  Future<bool> request(
    String deviceId,
    String connection,
    WorkoutSound sound,
    double volume,
    int serverNowMs,
  ) async {
    final target = _ref(deviceId);
    final id = target.push().key!;
    const lifetime = Duration(seconds: 8);
    // Absolute expiry is fixed at the button press; an offline queued write
    // cannot turn into a fresh cue after reconnecting.
    await target
        .set({
          'id': id,
          'connection': connection,
          'sound': sound.name,
          'volume': volume,
          'status': 'pending',
          'expiresAt': serverNowMs + lifetime.inMilliseconds,
        })
        .timeout(lifetime);
    final result = await target.onValue
        .timeout(lifetime)
        .map((event) => event.snapshot.value)
        .firstWhere(
          (value) =>
              value is! Map ||
              value['id'] != id ||
              ['played', 'failed'].contains(value['status']),
        );
    return result is Map && result['id'] == id && result['status'] == 'played';
  }

  Stream<CuePreview?> watch(String deviceId, String connection) =>
      _ref(deviceId).onValue
          .map((event) => CuePreview.pending(event.snapshot.value, connection));

  Future<bool> advance(
    String deviceId,
    CuePreview cue,
    String from,
    String to,
  ) async {
    final result = await _ref(deviceId).runTransaction((value) {
      // The first CAS callback can see an empty local cache. A null proposal
      // lets the SDK compare with the server and retry against the current ID.
      if (value == null) return Transaction.success(null);
      if (value is! Map ||
          value['id'] != cue.id ||
          value['connection'] != cue.connection ||
          value['status'] != from) {
        return Transaction.abort();
      }
      return Transaction.success({...value, 'status': to});
    }, applyLocally: false);
    return result.committed;
  }
}
