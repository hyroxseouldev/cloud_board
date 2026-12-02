import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_board/src/app/core/services/beep_player.dart';
import 'package:cloud_board/src/app/feature/image_usage/data/admission_workout_wire.dart';
import 'package:cloud_board/src/app/feature/playback/data/models/playback_session_model.dart';
import 'package:cloud_board/src/app/feature/workouts/data/models/workout_model.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_sound.dart';
import 'package:flutter_test/flutter_test.dart';

({double rms, int peak, int samples}) levels(Uint8List wav) {
  final data = ByteData.sublistView(wav);
  for (int i = 12; i + 8 <= wav.length;) {
    final size = data.getUint32(i + 4, Endian.little);
    if (data.getUint32(i) == 0x64617461) {
      final n = size ~/ 2;
      var squares = 0.0, peak = 0;
      for (int j = i + 8; j < i + 8 + size; j += 2) {
        final v = data.getInt16(j, Endian.little);
        squares += v.toDouble() * v;
        peak = max(peak, v.abs());
      }
      return (rms: sqrt(squares / n), peak: peak, samples: n);
    }
    i += 8 + size + (size & 1);
  }
  throw const FormatException('missing PCM');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('all decoded masters increase RMS monotonically with headroom and unchanged duration', () async {
    final cache = WorkoutSoundSourceCache();
    for (final sound in WorkoutSound.values.where(
      (s) => s != WorkoutSound.silent,
    )) {
      for (final tick
          in sound == WorkoutSound.videoBeep ? [false, true] : [false]) {
        final original = levels(
          await cache.pcm(sound, countdown: tick, boost: 0),
        );
        var prior = original.rms;
        for (final boost in [1, 2]) {
          final master = levels(
            await cache.pcm(sound, countdown: tick, boost: boost),
          );
          expect(master.rms, greaterThan(prior), reason: sound.name);
          expect(master.peak, lessThanOrEqualTo(31785));
          expect(master.samples, original.samples);
          prior = master.rms;
          if (sound == WorkoutSound.videoBeep) {
            final gain = 20 * log(master.rms / original.rms) / ln10;
            // ignore: avoid_print
            print(
              'videoBeep tick=$tick boost=$boost peak=${original.peak}->${master.peak} rmsGain=${gain.toStringAsFixed(2)} dB',
            );
          }
        }
      }
    }
  });

  test(
    'session and admission keep legacy gain and only extend boosted playback',
    () {
      final raw = Workout.empty(
        'lesson',
        const WorkoutAuthor(id: 'owner', displayName: 'Coach', photoUrl: null),
      );
      for (final volume in [0.0, .37, 1.0, 1.1, 1.2]) {
        final workout = raw.copyWith(soundVolume: volume);
        final session = PlaybackSessionModel.fromWorkout(
          id: 'session',
          ownerId: 'owner',
          zoneId: 'main',
          targetDeviceIds: ['tv'],
          workout: workout,
          stepIndex: 0,
          durationMs: 1000,
          deviceId: 'coach',
        );
        final legacy = WorkoutModel.fromJson(session.workoutSnapshot)
            .toEntity();
        expect(legacy.soundVolume, volume.clamp(0, 1));
        expect(session.toEntity().workout.soundVolume, volume);
        final admission = admissionWorkoutWire(workout);
        expect(admission['soundVolume'], legacy.soundVolume);
        expect(admission.containsKey('cueBoost'), volume > 1);
        expect(admission['cueBoost'], session.workoutSnapshot['cueBoost']);
      }
    },
  );
}
