import 'package:cloud_board/src/app/feature/device/data/datasources/cue_preview_data_source.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/device_pairing_controller.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/playback_session_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_sound.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class TvCuePreviewDialog extends HookConsumerWidget {
  const TvCuePreviewDialog({
    super.key,
    required this.sound,
    required this.volume,
  });
  final WorkoutSound sound;
  final double volume;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devices = ref.watch(displayDevicesProvider);
    final offset = ref.watch(serverTimeOffsetProvider);
    final now = DateTime.now().millisecondsSinceEpoch + (offset.value ?? 0);
    final online = (devices.value ?? [])
        .where((d) => d.paired && d.connectionId != null && d.recentlySeen(now))
        .toList();
    final selected = useState<String?>(null);
    final target = online.where((d) => d.id == selected.value).firstOrNull;
    final busy = useState(false);
    final message = useState<String?>(null);
    return AlertDialog(
      title: const Text('TV에서 신호음 미리 듣기'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('수업 전에 대기 중인 TV 한 대를 선택하세요.'),
          const SizedBox(height: 16),
          if (devices.isLoading)
            const LinearProgressIndicator()
          else if (devices.hasError)
            const Text('TV 목록을 불러오지 못했어요.')
          else if (online.isEmpty)
            const Text('연결된 TV가 없어요.')
          else
            DropdownButton<String>(
              isExpanded: true,
              value: target?.id,
              hint: const Text('출력할 TV 선택'),
              items: [
                for (final d in online)
                  DropdownMenuItem(value: d.id, child: Text(d.name)),
              ],
              onChanged: busy.value
                  ? null
                  : (id) {
                      selected.value = id;
                      message.value = null;
                    },
            ),
          if (message.value != null) Text(message.value!),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('닫기'),
        ),
        FilledButton(
          onPressed:
              target == null ||
                  busy.value ||
                  !offset.hasValue ||
                  offset.hasError
              ? null
              : () async {
                  busy.value = true;
                  message.value = null;
                  try {
                    final heard = await ref
                        .read(cuePreviewSourceProvider)
                        .request(
                          target.id,
                          target.connectionId!,
                          sound,
                          volume,
                          DateTime.now().millisecondsSinceEpoch +
                              (ref.read(serverTimeOffsetProvider).value ?? 0),
                        );
                    if (context.mounted) {
                      message.value = heard
                          ? (volume == 0 || sound == WorkoutSound.silent
                                ? '선택한 TV에서 무음으로 확인했어요.'
                                : '선택한 TV가 신호음을 재생했어요.')
                          : 'TV가 재생을 확인하지 못했어요.';
                    }
                  } catch (_) {
                    if (context.mounted) {
                      message.value = 'TV의 연결과 앱 업데이트, 수업 종료 여부를 확인해 주세요.';
                    }
                  } finally {
                    if (context.mounted) busy.value = false;
                  }
                },
          child: Text(busy.value ? 'TV 응답 대기 중…' : '한 번 재생'),
        ),
      ],
    );
  }
}
