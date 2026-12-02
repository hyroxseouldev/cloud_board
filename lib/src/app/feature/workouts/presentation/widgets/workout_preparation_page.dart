import 'package:cloud_board/src/app/feature/entitlement/presentation/controllers/entitlement_controller.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/device_pairing.dart';
import 'package:cloud_board/src/app/feature/image_usage/data/image_usage_repository.dart';
import 'package:shadcn_ui/shadcn_ui.dart' as shadcn;

import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/preparation_shadcn.dart';

import 'package:cloud_board/src/app/feature/workouts/domain/usecases/workout_preferences_actions.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_preparation.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/display_preparation_controller.dart';
import 'package:cloud_board/src/app/feature/playback/domain/playback_position.dart';

import 'dart:async';

import 'package:cloud_board/src/app/feature/device/presentation/widgets/display_version_details.dart';
import 'package:cloud_board/src/app/feature/device/data/repositories/display_preparation_repository_impl.dart';

import 'package:cloud_board/src/app/core/theme/app_colors.dart';
import 'package:cloud_board/src/app/core/services/firebase_account_scope.dart';
import 'package:cloud_board/src/app/core/diagnostics/diagnostics_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'package:cloud_board/src/app/feature/device/presentation/controllers/device_pairing_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout.dart';

import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/preparation_lesson_content.dart';

import 'package:cloud_board/src/app/feature/workouts/domain/workout_readiness.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/workout_error_message.dart';

class WorkoutPreflightSelection {
  WorkoutPreflightSelection({
    required Iterable<String> targetDeviceIds,
    this.preparation,
    this.localOnly = false,
  }) : targetDeviceIds = List.unmodifiable(targetDeviceIds);

  final List<String> targetDeviceIds;
  final DisplayPreparationProof? preparation;
  final bool localOnly;
}

Future<WorkoutPreflightSelection?> showWorkoutPreflight(
  BuildContext context,
  Workout workout,
) => Navigator.of(context, rootNavigator: true).push<WorkoutPreflightSelection>(
  MaterialPageRoute(
    settings: RouteSettings(name: '/workouts/${workout.id}/prepare'),
    builder: (_) => WorkoutPreparationPage(workout: workout),
  ),
);

class WorkoutPreparationPage extends HookConsumerWidget {
  const WorkoutPreparationPage({super.key, required this.workout});

  final Workout workout;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final retry = useState(0);
    final preferences = ref.watch(workoutPreferencesActionsProvider);
    final reporter = ref.read(errorReporterProvider);
    final loading = useMemoized(
      () => Future<Workout>.sync(() => preferences.apply(workout, fresh: true))
          .catchError((Object error, StackTrace stack) {
            reporter.capture(
              error,
              stack,
              action: 'workout.preflight.preferences',
            );
            Error.throwWithStackTrace(error, stack);
          }),
      [preferences, workout, retry.value],
    );
    final resolved = useFuture(loading);
    if (resolved.connectionState == ConnectionState.done && resolved.hasData) {
      return _PreparedWorkoutPreparationPage(workout: resolved.data!);
    }
    return _PreparationLayout(
      workout: workout,
      composition: PreparationLessonComposition(workout: workout),
      children: [
        if (resolved.hasError) ...[
          _CheckTile(
            ok: false,
            title: '수업 설정을 확인하지 못했어요',
            subtitle: workoutErrorMessage(
              resolved.error,
              fallback: '연결을 확인하고 다시 시도해 주세요.',
            ),
          ),
          shadcn.ShadButton.ghost(
            expands: true,
            height: 0,
            onPressed: () => retry.value++,
            child: const Text('다시 시도'),
          ),
        ] else
          PreparationShadcnStage(
            key: ValueKey(loading),
            label: '최신 수업 설정 확인 중',
            detail: '설정을 확인하는 동안 아래 수업 구성을 살펴보세요.',
          ),
      ],
    );
  }
}

// Catch synchronous account/provider failures inside the provider boundary:
// a Widget try/catch cannot handle a later ref.watch error notification.
final _preflightScopeProvider = Provider.autoDispose
    .family<AsyncValue<(Object, DisplayPreparationState)>, String>((
      ref,
      ownerId,
    ) {
      try {
        final owner = ref.watch(accountOwnerIdProvider);
        if (owner.isLoading || owner.hasError || owner.value != ownerId) {
          throw StateError('이 수업의 매장 계정을 확인해 주세요.');
        }
        final scope = ref.watch(imageUsageSourceProvider);
        return AsyncData((
          scope,
          ref.watch(displayPreparationControllerProvider),
        ));
      } catch (error, stack) {
        return AsyncError(error, stack);
      }
    });

class _PreparedWorkoutPreparationPage extends ConsumerWidget {
  const _PreparedWorkoutPreparationPage({required this.workout});
  final Workout workout;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(_preflightScopeProvider(workout.ownerId));
    final ready = scope.value;
    if (ready != null) {
      return _WorkoutReadinessPage(
        key: ValueKey((ready.$1, workout.ownerId, workout.id)),
        workout: workout,
        accountScope: ready.$1,
        preparation: ready.$2,
      );
    }
    return _PreparationLayout(
      workout: workout,
      composition: PreparationLessonComposition(workout: workout),
      children: [
        _CheckTile(
          ok: false,
          title: '계정 연결을 확인해 주세요',
          subtitle: workoutErrorMessage(
            scope.error,
            fallback: '계정 연결을 확인하지 못했어요. 현재 계정을 확인한 뒤 수업 준비를 다시 열어 주세요.',
          ),
        ),
      ],
    );
  }
}

// Keep only deliberate edits for this signed-in session. Workout documents
// predate TV selection and have no saved target field.
class _WorkoutTvSelections
    extends Notifier<Map<(String, String), Set<String>>> {
  @override
  Map<(String, String), Set<String>> build() {
    ref.watch(imageUsageSourceProvider);
    return const {};
  }

  void choose(Workout workout, Set<String> ids) {
    state = {...state, (workout.ownerId, workout.id): Set.unmodifiable(ids)};
  }
}

final _tvSelectionsProvider =
    NotifierProvider<_WorkoutTvSelections, Map<(String, String), Set<String>>>(
      _WorkoutTvSelections.new,
    );

class _WorkoutReadinessPage extends HookConsumerWidget {
  const _WorkoutReadinessPage({
    super.key,
    required this.workout,
    required this.accountScope,
    required this.preparation,
  });
  final Workout workout;
  final Object accountScope;
  final DisplayPreparationState preparation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final deviceState = ref.watch(displayDevicesProvider);
    final devices = deviceState.value ?? const [];
    final nowMs =
        ref.watch(displayHealthNowProvider).value ??
        DateTime.now().millisecondsSinceEpoch;
    final eligibleDevices = devices
        .where(
          (item) =>
              item.paired &&
              item.zoneId == 'main' &&
              item.displayState == 'auto',
        )
        .toList();
    final eligibleIds = eligibleDevices.map((device) => device.id).toSet();
    // Extend the prepared cohort when registration or capabilities arrive.
    // A heartbeat, a rename or a checkbox edit never creates a new request.
    final cohort = useRef<List<DisplayDevice>?>(null);
    final savedSelection = ref.watch(
      _tvSelectionsProvider.select(
        (value) => value[(workout.ownerId, workout.id)],
      ),
    );
    void choose(Set<String> ids) =>
        ref.read(_tvSelectionsProvider.notifier).choose(workout, ids);
    final retry = useState(0);
    if (!deviceState.isLoading && !deviceState.hasError) {
      final previous = cohort.value;
      final known = {
        for (final d in previous ?? const <DisplayDevice>[])
          d.id: (
            d.playbackProtocol,
            d.preparationProtocol,
            d.imageUsageProtocol,
          ),
      };
      if (previous == null ||
          eligibleDevices.any(
            (d) =>
                known[d.id] !=
                (
                  d.playbackProtocol,
                  d.preparationProtocol,
                  d.imageUsageProtocol,
                ),
          )) {
        cohort.value = List.unmodifiable(eligibleDevices);
      }
    }
    final requestedTargets =
        cohort.value?.map((device) => device.id).toList() ?? const <String>[];
    final incompatible = preparation.incompatibleDeviceIds;
    final preparedTargets = requestedTargets
        .where((id) => !incompatible.contains(id))
        .toList();
    final selectableIds = eligibleIds.difference(incompatible);
    final targets = preparedTargets
        .where((id) => savedSelection == null || savedSelection.contains(id))
        .toSet();
    final allSelected = targets.containsAll(selectableIds);
    final fingerprint = preparationFingerprint(workout, preparedTargets);
    final approvalExpired =
        preparation.admission != null &&
        (preparation.admission!.status != 'preparing' ||
            preparation.admission!.prepareExpiresAtMs <= nowMs);
    final currentApproval =
        preparedTargets.isNotEmpty &&
        preparation.accessChecked &&
        preparation.clientFingerprint == fingerprint &&
        preparation.request != null &&
        !preparation.request!.expired(nowMs) &&
        preparation.request!.targetDeviceIds.length == preparedTargets.length &&
        preparation.request!.targetDeviceIds.toSet().containsAll(
          preparedTargets,
        ) &&
        !approvalExpired;
    final readiness = evaluateWorkoutReadiness(workout);
    final submittedCohort = useRef<List<DisplayDevice>?>(null);
    useEffect(() {
      final candidates = cohort.value;
      if (candidates == null) return null;
      var cancelled = false;
      Future.microtask(() {
        if (!cancelled && context.mounted) {
          submittedCohort.value = candidates;
          unawaited(
            ref
                .read(displayPreparationControllerProvider.notifier)
                .prepare(workout, requestedTargets, candidates: candidates),
          );
        }
      });
      return () => cancelled = true;
    }, [accountScope, workout, cohort.value, retry.value]);
    final selected = eligibleDevices
        .where((d) => targets.contains(d.id))
        .toList();
    final modern = selected.where((d) => d.preparationProtocol >= 1).toList();
    final requiredProtocol = requiredTimingProtocol(workout);
    final matchingRequest = preparation.clientFingerprint == fingerprint
        ? preparation.request
        : null;
    DisplayPreparationStatus statusOf(DisplayDevice device) =>
        displayPreparationStatus(
          device,
          requiredProtocol,
          matchingRequest,
          preparation.receipts[device.id],
          nowMs,
        );
    final allPrepared = selected.every(
      (d) => switch (statusOf(d)) {
        DisplayPreparationStatus.ready => true,
        DisplayPreparationStatus.legacy => true,
        _ => false,
      },
    );
    final localOnly = targets.isEmpty;
    final entitlement = localOnly ? ref.watch(storeEntitlementProvider) : null;
    final localAccessAllowed =
        entitlement != null &&
        !entitlement.isLoading &&
        !entitlement.hasError &&
        entitlement.value?.allowsNewClass(workout.ownerId, nowMs) == true;
    final accessChecked =
        cohort.value != null &&
        preparation.accessChecked &&
        preparation.clientFingerprint == fingerprint;
    final starting = useState(false);
    final startError = useState<Object?>(null);
    final canStart =
        readiness.isReady &&
        identical(cohort.value, submittedCohort.value) &&
        (localOnly ? accessChecked && localAccessAllowed : currentApproval) &&
        preparation.error == null &&
        !preparation.loading &&
        !deviceState.isLoading &&
        !deviceState.hasError &&
        !starting.value &&
        preparedTargets.toSet().containsAll(targets) &&
        selected.length == targets.length &&
        allPrepared;

    final submitted = useRef(false);
    Future<void> start() async {
      if (submitted.value || !canStart) return;
      submitted.value = true;
      starting.value = true;
      startError.value = null;
      try {
        if (localOnly) {
          await ref
              .read(displayPreparationControllerProvider.notifier)
              .releaseForLocalPlayback(workout);
        }
        if (!context.mounted) return;
        Navigator.of(context).pop(
          WorkoutPreflightSelection(
            targetDeviceIds: targets,
            localOnly: localOnly,
            preparation: localOnly
                ? null
                : DisplayPreparationProof(
                    manifestHash: matchingRequest?.manifestHash ?? fingerprint,
                    clientFingerprint: fingerprint,
                    preparedTargetDeviceIds: preparedTargets,
                    sessionId: matchingRequest?.sessionId,
                    revision: matchingRequest?.revision,
                  ),
          ),
        );
      } catch (error, stack) {
        if (!context.mounted) return;
        ref
            .read(errorReporterProvider)
            .capture(error, stack, action: 'workout.preflight.local_start');
        startError.value = error;
        submitted.value = false;
        starting.value = false;
      }
    }

    final colors = Theme.of(context).colorScheme;
    final readyCount = modern
        .where((device) => statusOf(device) == DisplayPreparationStatus.ready)
        .length;
    final cohortModern = eligibleDevices
        .where(
          (d) => preparedTargets.contains(d.id) && d.preparationProtocol >= 1,
        )
        .toList();
    final cohortReady = cohortModern
        .where((d) => statusOf(d) == DisplayPreparationStatus.ready)
        .length;
    final missingNames = modern
        .where((d) => statusOf(d) != DisplayPreparationStatus.ready)
        .map((d) => d.name)
        .join(', ');
    final expired = approvalExpired || matchingRequest?.expired(nowMs) == true;
    final retryingDevices = useState(<String>{});
    final retryErrors = useState(<String>{});
    Future<void> retryDevice(DisplayDevice device) async {
      if (expired || matchingRequest == null) {
        // An expired admission needs fresh receipts from the selected cohort.
        retry.value++;
        return;
      }
      if (retryingDevices.value.contains(device.id)) return;
      retryingDevices.value = {...retryingDevices.value, device.id};
      retryErrors.value = {...retryErrors.value}..remove(device.id);
      try {
        await ref
            .read(displayPreparationRepositoryProvider)
            .retryDevice(device.id, matchingRequest);
      } catch (_) {
        if (context.mounted) {
          retryErrors.value = {...retryErrors.value, device.id};
        }
      } finally {
        if (context.mounted) {
          retryingDevices.value = {...retryingDevices.value}..remove(device.id);
        }
      }
    }

    final waiting =
        currentApproval &&
        modern.any(
          (device) => statusOf(device) == DisplayPreparationStatus.waiting,
        );
    final blockedTVs = selected
        .where(
          (device) => switch (statusOf(device)) {
            DisplayPreparationStatus.ready ||
            DisplayPreparationStatus.legacy ||
            DisplayPreparationStatus.waiting => false,
            _ => true,
          },
        )
        .toList();

    return _PreparationLayout(
      workout: workout,
      onStart: canStart ? start : null,
      selectedReadiness: selected.isEmpty
          ? null
          : '선택한 TV 준비 $readyCount/${selected.length}',
      composition: PreparationLessonComposition(workout: workout),
      children: [
        if (eligibleDevices.isNotEmpty) ...[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '재생 TV · ${selected.length}대 선택',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              shadcn.ShadButton.ghost(
                height: 0,
                onPressed: () {
                  choose(allSelected ? <String>{} : selectableIds);
                },
                child: Text(allSelected ? '전체 해제' : '전체 선택'),
              ),
            ],
          ),
          for (final device in eligibleDevices) ...[
            PreparationDeviceTile(
              key: ValueKey('preparation-device-${device.id}'),
              name: device.name,
              selected: targets.contains(device.id),
              status: incompatible.contains(device.id)
                  ? 'TV 앱 업데이트 필요 · 준비 대상에서 제외됨'
                  : expired
                  ? '요청 만료'
                  : _preparationLabel(statusOf(device)),
              onChanged: incompatible.contains(device.id)
                  ? null
                  : (checked) {
                      final next = Set<String>.from(targets);
                      if (checked == true) {
                        next.add(device.id);
                      } else {
                        next.remove(device.id);
                      }
                      choose(next);
                    },
            ),
            if ((expired ||
                    statusOf(device) == DisplayPreparationStatus.failed) &&
                targets.contains(device.id) &&
                device.preparationProtocol >= 1)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed:
                      preparation.loading ||
                          retryingDevices.value.contains(device.id)
                      ? null
                      : () => retryDevice(device),
                  child: Text('${device.name} 다시 준비'),
                ),
              ),
            if (retryErrors.value.contains(device.id))
              Text('${device.name} 준비 요청을 보내지 못했어요.'),
          ],
          if (expired)
            const Text(
              '준비 요청이 만료됐어요. 다시 준비하면 이번 수업의 새 요청을 보내고 선택한 TV의 응답을 다시 확인해요.',
            ),
          if (!allPrepared)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '준비되지 않은 TV는 선택을 해제해 제외할 수 있어요.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          shadcn.ShadAccordion<String>(
            maintainState: false,
            children: [
              shadcn.ShadAccordionItem(
                value: 'connection',
                title: const Text('연결 정보'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (cohortModern.isNotEmpty)
                      Text('전체 TV 사전 다운로드 $cohortReady/${cohortModern.length}'),
                    for (final device in eligibleDevices)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (cohortModern.contains(device))
                              Text(
                                '사전 다운로드 · ${_preparationLabel(statusOf(device))}',
                              ),
                            DisplayVersionDetails(
                              key: ValueKey((device.id, device.pairedAtMs)),
                              device: device,
                              nowMs: nowMs,
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
        if (targets.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('TV 없이 수업을 시작할 수 있어요.'),
          ),
        if (!readiness.isReady)
          _CheckTile(
            ok: false,
            title: '수업 내용을 확인해 주세요',
            subtitle: readiness.issues.join('\n'),
          ),
        if (localOnly && !localAccessAllowed)
          _CheckTile(
            ok: false,
            title: entitlement?.isLoading == true
                ? '수업 이용 상태 확인 중'
                : '수업 이용 상태를 확인해 주세요',
            subtitle: entitlement?.isLoading == true
                ? '계정의 이용 권한을 확인하고 있어요.'
                : '계정 연결과 수업 이용 권한을 확인한 뒤 다시 시도해 주세요.',
          ),
        if (startError.value != null)
          _CheckTile(
            ok: false,
            title: '수업을 시작하지 못했어요',
            subtitle: workoutErrorMessage(startError.value),
          ),
        if (preparation.error != null || (!localOnly && approvalExpired)) ...[
          _CheckTile(
            ok: false,
            title: approvalExpired
                ? '요청 만료 · 수업 준비 승인을 다시 확인해 주세요'
                : '이용 상태를 다시 확인해 주세요',
            subtitle: preparation.error ?? '준비 시간이 만료되었거나 수업 상태가 변경됐어요.',
          ),
          shadcn.ShadButton.ghost(
            expands: true,
            height: 0,
            enabled: !preparation.loading,
            onPressed: preparation.loading ? null : () => retry.value++,
            child: const Text('수업 상태 다시 확인'),
          ),
        ] else if (deviceState.hasError) ...[
          const _CheckTile(
            ok: false,
            title: 'TV 목록 확인 실패',
            subtitle: '연결을 확인한 뒤 다시 시도해 주세요.',
          ),
          shadcn.ShadButton.ghost(
            expands: true,
            height: 0,
            onPressed: () => ref.invalidate(displayDevicesProvider),
            child: const Text('TV 목록 다시 확인'),
          ),
        ] else if (!accessChecked || preparation.loading || starting.value)
          PreparationShadcnStage(
            key: ValueKey('$fingerprint-${retry.value}'),
            label: starting.value
                ? '수업 시작 준비 중'
                : deviceState.isLoading
                ? '연결된 TV 확인 중'
                : '최신 수업 설정·이용 상태 확인 중',
            detail: starting.value
                ? '시작 준비가 끝나면 재생 화면으로 이동해요.'
                : '아래 수업 구성을 확인해 주세요. 확인이 끝나면 시작할 수 있어요.',
          ),
        if (modern.isNotEmpty &&
            accessChecked &&
            !preparation.loading &&
            !starting.value &&
            preparation.error == null) ...[
          if (waiting)
            PreparationShadcnStage(
              key: ValueKey(matchingRequest?.sessionId),
              label: '선택한 TV에서 이미지와 소리를 준비하고 있어요',
              detail: '준비 응답 대기 · $missingNames',
            )
          else
            _CheckTile(
              ok: readyCount == modern.length,
              title: readyCount == modern.length
                  ? '이미지와 소리 준비 완료'
                  : '이미지와 소리 준비 대기',
              subtitle: readyCount == modern.length
                  ? '선택한 TV에서 수업을 시작할 수 있어요.'
                  : '준비 응답 대기 · $missingNames',
            ),
          if (blockedTVs.isNotEmpty)
            Text(
              blockedTVs
                  .map((d) => '${d.name}: ${_preparationLabel(statusOf(d))}')
                  .join('\n'),
              style: TextStyle(color: colors.error),
            ),
          if (!allPrepared && !preparation.loading && preparation.error == null)
            shadcn.ShadButton.ghost(
              expands: true,
              height: 0,
              onPressed: () => retry.value++,
              child: const Text('TV 준비 다시 확인'),
            ),
        ],
        if (selected.length > modern.length)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '이미지 사전 확인 미지원 ${selected.length - modern.length}대',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

/// Reserve footer space outside the scroll view, including the bottom safe area.
class _PreparationLayout extends StatelessWidget {
  const _PreparationLayout({
    required this.workout,
    required this.children,
    this.onStart,
    this.composition,
    this.selectedReadiness,
  });
  final Workout workout;
  final List<Widget> children;
  final VoidCallback? onStart;
  final Widget? composition;
  final String? selectedReadiness;

  @override
  Widget build(BuildContext context) {
    return PreparationShadcnScope(
      child: Scaffold(
        backgroundColor: AppColors.canvas,
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 20, 0),
                child: Row(
                  children: [
                    shadcn.ShadButton.ghost(
                      height: 0,
                      key: const ValueKey('preparation-back'),
                      onPressed: () => Navigator.of(context).maybePop(),
                      child: const Icon(
                        shadcn.LucideIcons.arrowLeft,
                        size: 20,
                        semanticLabel: '뒤로',
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '수업 준비',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: SingleChildScrollView(
                      key: const ValueKey('preparation-page-scroll'),
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (MediaQuery.textScalerOf(context).scale(14) <=
                                  20) ...[
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: AppColors.selected,
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: const Icon(
                                    shadcn.LucideIcons.sparkles,
                                    color: AppColors.accent,
                                    size: 24,
                                  ),
                                ),
                                const SizedBox(width: 12),
                              ],
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      '오늘의 수업',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: AppColors.muted,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      workout.name,
                                      style: const TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                        height: 1.3,
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        shadcn.ShadBadge.outline(
                                          child: Text(
                                            preparationDurationText(workout),
                                          ),
                                        ),
                                        shadcn.ShadBadge.outline(
                                          child: Text(
                                            '${workout.modules.length}개 슬라이드',
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (workout.modules.isNotEmpty) ...[
                                      const SizedBox(height: 8),
                                      Text(
                                        preparationTimerKinds(workout),
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: AppColors.muted,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          shadcn.ShadCard(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const Text(
                                  '재생할 곳',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                ...children,
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          ?composition,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (selectedReadiness != null)
                Semantics(liveRegion: true, child: Text(selectedReadiness!)),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 580),
                  child: SizedBox(
                    width: double.infinity,
                    child: shadcn.ShadButton(
                      key: const ValueKey('preparation-start'),
                      enabled: onStart != null,
                      onPressed: onStart,
                      height: 0,
                      padding: const EdgeInsets.symmetric(
                        vertical: 16,
                        horizontal: 20,
                      ),
                      leading: const Icon(shadcn.LucideIcons.play, size: 18),
                      child: const Text('수업 시작', textAlign: TextAlign.center),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CheckTile extends StatelessWidget {
  const _CheckTile({
    required this.ok,
    required this.title,
    required this.subtitle,
  });

  final bool? ok;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          shadcn.ShadBadge.secondary(
            child: Icon(
              ok == true
                  ? Icons.check_circle_outline_rounded
                  : Icons.error_outline_rounded,
              size: 20,
              color: ok == true
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.error,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 3),
                Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

String _preparationLabel(DisplayPreparationStatus status) => switch (status) {
  DisplayPreparationStatus.offline => '최근 응답 없음 · 연결 확인 또는 제외',
  DisplayPreparationStatus.updateRequired => '이 수업은 TV 업데이트가 필요해요',
  DisplayPreparationStatus.legacy => '연결·재생 호환 · 이미지 확인 미지원',
  DisplayPreparationStatus.waiting => '이미지·소리 준비 중',
  DisplayPreparationStatus.failed => '자료 준비 실패 · 재시도 또는 제외',
  DisplayPreparationStatus.ready => '준비 완료',
  DisplayPreparationStatus.expired => '준비 확인 만료 · 다시 확인해 주세요',
};
