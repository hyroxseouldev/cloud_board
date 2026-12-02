import 'dart:async';

import 'package:cloud_board/src/app/core/services/beep_player.dart';
import 'package:cloud_board/src/app/feature/device/data/datasources/cue_preview_data_source.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/playback_session_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/cue_volume.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_sound.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void useCuePreview(
  WidgetRef ref, {
  required bool standby,
  required String? deviceId,
  required String? connection,
  bool Function()? stillStandby,
}) {
  final standbyGuard = useRef(stillStandby)..value = stillStandby;
  final lifecycle = useAppLifecycleState();
  final enabled =
      standby &&
      lifecycle == AppLifecycleState.resumed &&
      deviceId != null &&
      connection != null;
  final source = enabled ? ref.watch(cuePreviewSourceProvider) : null;
  useEffect(() {
    if (source == null || deviceId == null || connection == null) return null;
    var current = true;
    BeepPlayer? output;
    String? latestId;

    Future<void> receive(CuePreview? cue) async {
      int offset() => ref.read(serverTimeOffsetProvider).value ?? 0;
      if (!current ||
          cue == null ||
          latestId == cue.id ||
          DateTime.now().millisecondsSinceEpoch + offset() >= cue.expiresAt) {
        return;
      }
      latestId = cue.id;
      bool allowed() =>
          current &&
          latestId == cue.id &&
          (standbyGuard.value?.call() ?? true) &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          DateTime.now().millisecondsSinceEpoch + offset() < cue.expiresAt;
      if (!allowed()) return;
      if (!await source.advance(deviceId, cue, 'pending', 'claimed')) return;
      if (!allowed()) return;
      var played = false;
      try {
        if (cue.volume > 0 && cue.sound != WorkoutSound.silent) {
          final android = ref.read(androidCueAudioProvider);
          if (android != null) {
            final boost = CueVolume.boost(cue.volume);
            await prepareAndroidCue(android, cue.sound, boost: boost);
            if (!allowed()) return;
            await android.preview(
              cueSampleKey(cue.sound, false, boost),
              cue.volume,
              cue.expiresAt - offset(),
            );
          } else {
            await output?.dispose();
            if (!allowed()) return;
            final player = BeepPlayer(previewAllowed: allowed);
            output = player;
            final remainingMs =
                cue.expiresAt -
                offset() -
                DateTime.now().millisecondsSinceEpoch;
            try {
              await player
                  .play(cue.sound, cue.volume)
                  .timeout(Duration(milliseconds: remainingMs));
            } on TimeoutException {
              await player.dispose();
              rethrow;
            }
          }
        }
        played = allowed();
      } finally {
        if (allowed()) {
          await source.advance(
            deviceId,
            cue,
            'claimed',
            played ? 'played' : 'failed',
          );
        }
      }
    }

    final subscription = source.watch(deviceId, connection).listen((cue) {
      // Superseded, expired or revoked requests cannot advance at the server.
      unawaited(
        receive(cue).catchError((Object error) {
          if (kDebugMode) debugPrint('TV cue preview: $error');
        }),
      );
    }, onError: (Object _) {});
    return () {
      current = false;
      unawaited(subscription.cancel());
      unawaited(output?.dispose());
    };
  }, [source, deviceId, connection]);
}
