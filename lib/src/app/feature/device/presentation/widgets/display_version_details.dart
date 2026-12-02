import 'package:cloud_board/src/app/feature/device/domain/entities/device_pairing.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_version_check.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/display_version_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class DisplayVersionDetails extends HookConsumerWidget {
  const DisplayVersionDetails({
    super.key,
    required this.device,
    required this.nowMs,
  });
  final DisplayDevice device;
  final int nowMs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = ref.watch(
      displayVersionCheckProvider((device.id, device.pairedAtMs)),
    );
    final check = result.value ?? const DisplayVersionCheck();
    final online = device.recentlySeen(nowMs);
    final current =
        !result.hasError &&
        !result.isLoading &&
        check.currentReport(device, nowMs);
    final report = check.report;
    final pending = check.pending(device.connectionId, nowMs);
    final sending = useState(false);
    final failed = useState(false);
    String timestamp(int ms) {
      final time = DateTime.fromMillisecondsSinceEpoch(ms);
      String two(int value) => value.toString().padLeft(2, '0');
      return '${time.year}.${two(time.month)}.${two(time.day)} ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
    }

    final historical = report != null
        ? '${report.version}(${report.build}) · ${timestamp(report.confirmedAtMs)}'
        : device.appVersion.isNotEmpty && device.appBuild.isNotEmpty
        ? '${device.installedVersion} · 버전 확인 시각 없음'
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${device.name} · TV 번호 ${device.registrationNumber}'),
        Text(
          '${online ? "연결됨" : "오프라인"} · 마지막 접속 ${device.lastSeenAtMs > 0 ? timestamp(device.lastSeenAtMs) : "이력 없음"}',
        ),
        if (current && report != null) ...[
          Text('실행 버전 ${report.version}(${report.build})'),
          Text('버전 확인 · ${timestamp(report.confirmedAtMs)}'),
        ] else
          Text(historical == null ? '아직 확인된 버전 없음' : '마지막 보고 · $historical'),
        if (!online)
          const Text('TV에서 CloudBoard를 열고 다시 조회하세요.')
        else if (pending || sending.value)
          const Text('조회 중')
        else if (check.unanswered(device.connectionId))
          const Text('응답 없음')
        else if (failed.value || result.hasError || device.connectionId == null)
          const Text('이 TV의 버전 조회를 사용할 수 없어요.'),
        TextButton.icon(
          icon: const Icon(Icons.refresh),
          label: const Text('이 TV 다시 조회'),
          onPressed:
              !online ||
                  device.connectionId == null ||
                  !result.hasValue ||
                  result.hasError ||
                  pending ||
                  sending.value
              ? null
              : () async {
                  if (sending.value) return;
                  sending.value = true;
                  failed.value = false;
                  try {
                    await ref
                        .read(displayVersionSourceProvider)
                        .request(device, nowMs);
                  } catch (_) {
                    if (context.mounted) failed.value = true;
                  } finally {
                    if (context.mounted) sending.value = false;
                  }
                },
        ),
      ],
    );
  }
}
