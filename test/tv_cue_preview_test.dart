import 'dart:async';

import 'package:cloud_board/src/app/core/services/android_cue_audio.dart';
import 'package:cloud_board/src/app/core/services/beep_player.dart';
import 'package:cloud_board/src/app/feature/device/data/datasources/cue_preview_data_source.dart';
import 'package:cloud_board/src/app/feature/device/presentation/hooks/use_cue_preview.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/playback_session_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_sound.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class _Source extends Fake implements CuePreviewDataSource {
  final requests = StreamController<CuePreview?>.broadcast(sync: true);
  final statuses = <String>[];
  @override
  Stream<CuePreview?> watch(String id, String connection) {
    expect((id, connection), ('tv', 'socket'));
    return requests.stream;
  }

  @override
  Future<bool> advance(
    String deviceId,
    CuePreview cue,
    String from,
    String to,
  ) async {
    statuses.add('${cue.id}:$to');
    return true;
  }
}

class _Audio extends AndroidCueAudio {
  final previews = <(String, double)>[];
  Completer<void>? gate;
  @override
  Future<void> prepare(String key, Future<Uint8List> Function() bytes) async {
    await gate?.future;
  }

  @override
  Future<void> preview(String key, double volume, int expires) async {
    previews.add((key, volume));
  }

  @override
  Future<void> activate(String owner, {String? terminalCueId}) async =>
      fail('Preview acquired the class queue');
}

class _Display extends HookConsumerWidget {
  const _Display(this.standby);
  final bool standby;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    useCuePreview(ref, standby: standby, deviceId: 'tv', connection: 'socket');
    return const SizedBox();
  }
}

void main() {
  testWidgets(
    'one live request uses the class master once, mute and expiry stay silent, class start cancels preparation',
    (tester) async {
      final source = _Source(), audio = _Audio();
      final idle = ValueNotifier(true);
      addTearDown(idle.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cuePreviewSourceProvider.overrideWithValue(source),
            androidCueAudioProvider.overrideWithValue(audio),
            serverTimeOffsetProvider.overrideWith((_) => Stream.value(0)),
          ],
          child: ValueListenableBuilder(
            valueListenable: idle,
            builder: (_, value, _) => _Display(value),
          ),
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      CuePreview request(String id, double volume, {bool expired = false}) =>
          CuePreview(
            id,
            'socket',
            WorkoutSound.videoBeep,
            volume,
            DateTime.now().millisecondsSinceEpoch + (expired ? -1 : 8000),
          );
      final max = request('max', 1.2);
      source.requests.add(max);
      source.requests.add(max);
      await tester.pump();
      expect(audio.previews, [('videoBeep:start2', 1.2)]);
      source.requests.add(request('mute', 0));
      source.requests.add(request('old', 1, expired: true));
      await tester.pump();
      expect(audio.previews, hasLength(1));
      expect(source.statuses, contains('mute:played'));
      expect(source.statuses, isNot(contains('old:claimed')));
      audio.gate = Completer<void>();
      source.requests.add(request('pending', 1));
      await tester.pump();
      idle.value = false;
      await tester.pump();
      audio.gate!.complete();
      await tester.pump();
      expect(audio.previews, hasLength(1));
      expect(source.statuses, isNot(contains('pending:played')));
      await tester.pumpWidget(const SizedBox());
      await source.requests.close();
    },
  );
}
