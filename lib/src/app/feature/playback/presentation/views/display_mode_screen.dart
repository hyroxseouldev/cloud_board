import 'package:cloud_board/src/app/feature/device/presentation/hooks/use_display_recovery.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/display_image_retention.dart';
import 'package:cloud_board/src/app/feature/operations/domain/entities/audience_branding.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/widgets/audience_logo_frame.dart';
import 'package:cloud_board/src/app/feature/device/presentation/hooks/use_display_preparation.dart';
import 'package:cloud_board/src/app/core/services/tv_playback_lifecycle.dart';
import 'package:cloud_board/src/app/feature/app_update/presentation/widgets/app_update_gate.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/widgets/playback_recovery_view.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_preferences.dart';
import 'package:go_router/go_router.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/device_mode.dart';
import 'package:cloud_board/src/app/feature/device/presentation/widgets/display_pairing_card.dart';
import 'package:cloud_board/src/app/feature/device/presentation/widgets/device_pairing_error_message.dart';
import 'package:cloud_board/src/app/core/theme/app_style.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'package:cloud_board/src/app/core/platform/device_form_factor.dart';
import 'package:cloud_board/src/app/core/services/beep_player.dart';
import 'package:cloud_board/src/app/feature/device/presentation/hooks/use_cue_preview.dart';
import 'package:cloud_board/src/app/core/services/firebase_account_scope.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/device_pairing.dart';
import 'package:cloud_board/src/app/feature/device/domain/usecases/device_pairing_actions.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/device_pairing_controller.dart';
import 'package:cloud_board/src/app/feature/device/data/repositories/device_mode_repository_impl.dart';
import 'package:cloud_board/src/app/feature/device/presentation/widgets/device_mode_toggle.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/views/workout_player_screen.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/services/workout_image_loader.dart';
import 'package:cloud_board/src/app/feature/playback/domain/entities/playback_session.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/playback_session_controller.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/display_playback_session.dart';
import 'package:cloud_board/src/app/feature/operations/domain/entities/store_operations.dart';
import 'package:cloud_board/src/app/feature/operations/domain/operations_metrics.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_heartbeat_policy.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/controllers/store_operations_controller.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/widgets/store_welcome_board.dart';

class DisplayModeScreen extends HookConsumerWidget {
  const DisplayModeScreen({super.key, this.onModeChanged});

  final ValueChanged<DeviceMode>? onModeChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isTv = ref.watch(androidTvProvider).value ?? false;
    final foreground = !isTv || ref.watch(tvPlaybackVisibleProvider);
    final recovery = ref.watch(playbackRecoveryControllerProvider);
    final active = ref.watch(activePlaybackSessionProvider);
    final pairing = ref.watch(devicePairingControllerProvider);
    ref.listen(accountOwnerIdProvider, (previous, next) {
      if (previous == null || previous.value == next.value || next.isLoading) {
        return;
      }
      unawaited(ref.read(devicePairingControllerProvider.notifier).refresh());
    });
    final connected = ref.watch(playbackConnectionProvider).value ?? false;
    // Firebase subscriptions refresh live; resubscribe after reconnect/resume,
    // including streams that previously terminated with an error.
    void refreshDisplayData() {
      if (ref.read(devicePairingControllerProvider).hasError &&
          !ref.read(devicePairingControllerProvider).isLoading) {
        unawaited(ref.read(devicePairingControllerProvider.notifier).refresh());
      }
      ref.invalidate(activePlaybackSessionProvider);
      ref.invalidate(displayDevicesProvider);
      ref.invalidate(effectiveBrandTemplateProvider);
      ref.invalidate(audienceBrandingForOwnerProvider);
      ref.invalidate(workoutSchedulesProvider);
    }

    ref.listen(playbackConnectionProvider, (previous, next) {
      if (previous?.value == false && next.value == true) refreshDisplayData();
      if (previous?.value == true && next.value == false) {
        ref
            .read(playbackRecoveryControllerProvider.notifier)
            .recordDisplayConnection(
              connected: false,
              session: ref.read(displayPlaybackSessionProvider),
            );
      }
    });
    useOnAppLifecycleStateChange((previous, next) {
      if (next == AppLifecycleState.resumed) {
        if (ref.read(displayConnectionStateProvider).value?.connectionId !=
            null) {
          unawaited(
            ref.read(devicePairingControllerProvider.notifier).refresh(),
          );
        }
        refreshDisplayData();
      }
    });
    final deviceId = ref.watch(deviceIdProvider).value;
    final deviceValues = ref.watch(displayDevicesProvider);
    final devices = deviceValues.value ?? const [];
    final brand =
        ref.watch(effectiveBrandTemplateProvider).unwrapPrevious().value ??
        BrandTemplate.initial();
    final audienceBranding = ref.watch(audienceBrandingProvider);
    final schedules =
        ref.watch(workoutSchedulesProvider).value ?? const <WorkoutSchedule>[];
    useEffect(() {
      final retry = Timer.periodic(const Duration(seconds: 15), (_) {
        if (!context.mounted ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.paused) {
          return;
        }
        if (ref.read(activePlaybackSessionProvider).hasError) {
          ref.invalidate(activePlaybackSessionProvider);
        }
        if (ref.read(displayDevicesProvider).hasError) {
          ref.invalidate(displayDevicesProvider);
        }
        if (ref.read(effectiveBrandTemplateProvider).hasError) {
          ref.invalidate(effectiveBrandTemplateProvider);
        }
        if (ref.read(workoutSchedulesProvider).hasError) {
          ref.invalidate(workoutSchedulesProvider);
        }
        if (ref.read(playbackConnectionProvider).hasError) {
          ref.invalidate(playbackConnectionProvider);
        }
      });
      return retry.cancel;
    }, const []);
    final now = useState(DateTime.now());
    final finishedSessionId = useState<String?>(null);
    final serverOffset = ref.watch(serverTimeOffsetProvider).value ?? 0;
    useEffect(() {
      final timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => now.value = DateTime.now(),
      );
      return timer.cancel;
    }, const []);
    useEffect(() {
      if (!isTv) return null;
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      unawaited(WakelockPlus.enable());
      unawaited(
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
      );
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      return () {
        unawaited(WakelockPlus.disable());
        unawaited(SystemChrome.setPreferredOrientations(const []));
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic;
      };
    }, [isTv]);
    final currentDevice = devices
        .where((item) => item.id == deviceId)
        .firstOrNull;

    final ownerScope = ref.watch(accountOwnerIdProvider);
    final scopeReady =
        !ownerScope.isLoading &&
        !ownerScope.hasError &&
        ownerScope.value != null;
    final displaySession = ref.watch(displayPlaybackSessionProvider);
    final session = scopeReady ? displaySession : null;
    final retainedImages = ref.watch(displayImageRetentionProvider);
    useEffect(
      () {
        if (connected &&
            !active.isLoading &&
            !active.hasError &&
            recovery.hasValue &&
            !recovery.isLoading &&
            !recovery.hasError) {
          ref
              .read(playbackRecoveryControllerProvider.notifier)
              .recordDisplayConnection(connected: true, session: session);
        }
        return null;
      },
      [
        connected,
        active.isLoading,
        active.hasError,
        recovery.hasValue,
        recovery.isLoading,
        recovery.hasError,
        deviceId,
        currentDevice?.paired,
        scopeReady,
      ],
    );
    final completedLocally =
        session != null &&
        ref
            .read(displayPlaybackSessionProvider.notifier)
            .completedLocally(session.id);
    useEffect(
      () {
        if (!scopeReady ||
            (!deviceValues.isLoading &&
                !deviceValues.hasError &&
                currentDevice?.paired != true)) {
          retainedImages.clear();
        }
        return null;
      },
      [
        scopeReady,
        deviceValues.isLoading,
        deviceValues.hasError,
        currentDevice?.paired,
        retainedImages,
      ],
    );
    useDisplayRecovery(
      context,
      ref,
      deviceId: deviceId,
      paired:
          scopeReady &&
          pairing.hasValue &&
          !pairing.isLoading &&
          !pairing.hasError &&
          currentDevice?.paired == true &&
          (currentDevice?.recoveryProtocol ?? 0) >= 1,
      connected: connected,
    );
    final targetsThisDevice =
        session == null ||
        (session.targetDeviceIds.isEmpty
            ? currentDevice == null || session.zoneId == currentDevice.zoneId
            : deviceId != null && session.targetDeviceIds.contains(deviceId));
    final isActive =
        session != null &&
        session.status != PlaybackStatus.completed &&
        targetsThisDevice &&
        !completedLocally &&
        finishedSessionId.value != session.id &&
        session.workout.modules.isNotEmpty;
    final localConnection = ref
        .watch(displayConnectionStateProvider)
        .value
        ?.connectionId;
    useCuePreview(
      ref,
      deviceId: deviceId,
      connection: currentDevice?.connectionId,
      stillStandby: () {
        // A class or a new pairing can arrive while the TV awaits its claim or decoder.
        final latest = ref.read(activePlaybackSessionProvider);
        final retained = ref.read(displayPlaybackSessionProvider);
        final scope = ref.read(accountOwnerIdProvider);
        final roster = ref.read(displayDevicesProvider);
        return !latest.isLoading &&
            !latest.hasError &&
            (latest.value == null ||
                latest.value?.status == PlaybackStatus.completed) &&
            (retained == null || retained.status == PlaybackStatus.completed) &&
            !scope.isLoading &&
            !scope.hasError &&
            scope.value == ownerScope.value &&
            !roster.isLoading &&
            !roster.hasError &&
            (roster.value?.any(
                  (d) =>
                      d.id == deviceId &&
                      d.paired &&
                      d.connectionId == currentDevice?.connectionId,
                ) ??
                false);
      },
      standby:
          scopeReady &&
          connected &&
          foreground &&
          currentDevice?.paired == true &&
          !deviceValues.isLoading &&
          !deviceValues.hasError &&
          !active.isLoading &&
          !active.hasError &&
          recovery.hasValue &&
          !recovery.hasError &&
          (session == null || session.status == PlaybackStatus.completed) &&
          (active.value == null ||
              active.value?.status == PlaybackStatus.completed),
    );
    useDisplayPreparation(
      context,
      ref,
      deviceId: deviceId,
      ownerId: scopeReady ? ownerScope.value : null,
      connectionId: localConnection,
      preparationRetry: currentDevice?.preparationRetry ?? '',
      initialHeartbeatPolicy:
          currentDevice?.heartbeatPolicy ?? DisplayHeartbeatPolicy.target,
      paired:
          scopeReady &&
          pairing.hasValue &&
          !pairing.isLoading &&
          !pairing.hasError &&
          currentDevice?.paired == true &&
          localConnection != null &&
          localConnection == currentDevice?.connectionId &&
          (currentDevice?.preparationProtocol ?? 0) >= 1,
      standby:
          !active.isLoading &&
          !active.hasError &&
          recovery.hasValue &&
          (session == null || session.status == PlaybackStatus.completed),
      connected: connected,
      foreground: foreground,
      recoverHeartbeat: () async {
        // Re-read before restarting transport: a class may have started since
        // the heartbeat cycle began. Playing AND paused sessions are preserved.
        final latest = ref.read(activePlaybackSessionProvider);
        final retained = ref.read(displayPlaybackSessionProvider);
        final owner = ref.read(accountOwnerIdProvider);
        if (!context.mounted ||
            latest.isLoading ||
            latest.hasError ||
            owner.isLoading ||
            owner.hasError ||
            owner.value != ownerScope.value ||
            (latest.value != null &&
                latest.value!.status != PlaybackStatus.completed) ||
            (retained != null && retained.status != PlaybackStatus.completed)) {
          return false;
        }
        return ref
            .read(playbackRecoveryControllerProvider.notifier)
            .recoverConfirmed(restartTransport: true);
      },
    );
    final showCompletion =
        session != null &&
        session.status == PlaybackStatus.completed &&
        targetsThisDevice &&
        !completedLocally &&
        finishedSessionId.value != session.id &&
        now.value.millisecondsSinceEpoch +
                serverOffset -
                session.anchorServerMs <
            5000;
    final remoteState = currentDevice?.displayState ?? 'auto';
    final showBlack =
        remoteState == RemoteDisplayState.black.name ||
        (!isActive &&
            remoteState == RemoteDisplayState.auto.name &&
            isBlackScreenTime(brand, now.value));
    final allowPlayback =
        foreground &&
        scopeReady &&
        (session != null ||
            (recovery.hasValue && !recovery.isLoading && !recovery.hasError)) &&
        currentDevice?.paired == true &&
        remoteState == RemoteDisplayState.auto.name;
    useEffect(
      () {
        var cancelled = false;
        if (isActive && allowPlayback) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (cancelled || !context.mounted) return;
            unawaited(
              precacheWorkoutImages(
                context,
                workoutImageWindow(
                  session.workout,
                  count: session.workout.modules.length,
                  includeCountdown: true,
                ),
                isCancelled: () => cancelled,
                retention: retainedImages,
                continueOnError: true,
              ).catchError((Object error) {
                debugPrint('Display image preparation failed: $error');
                return 0;
              }),
            );
          });
        }
        return () => cancelled = true;
      },
      [
        session?.id,
        session?.workout,
        session?.briefing,
        isActive,
        allowPlayback,
      ],
    );

    useEffect(
      () {
        if (!isActive || !allowPlayback || deviceId == null) return null;
        var cancelled = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (cancelled ||
              !context.mounted ||
              !connected ||
              active.isLoading ||
              active.hasError ||
              active.value?.id != session.id ||
              active.value?.revision != session.revision ||
              recovery.isLoading ||
              recovery.hasError ||
              !recovery.hasValue) {
            return;
          }
          unawaited(
            ref
                .read(devicePairingActionsProvider)
                .acknowledge(
                  deviceId: deviceId,
                  sessionId: session.id,
                  revision: session.revision,
                )
                .catchError((Object _) {}),
          );
        });
        return () => cancelled = true;
      },
      [
        deviceId,
        session?.id,
        session?.revision,
        isActive,
        allowPlayback,
        connected,
        recovery.hasValue,
        recovery.isLoading,
        recovery.hasError,
        active.isLoading,
        active.hasError,
      ],
    );

    // The standby clock continues to enforce scheduled black-screen periods,
    // but must not rebuild a playing slide each second.
    final player = useMemoized(
      () => session == null
          ? const SizedBox.shrink()
          : WorkoutPlayerScreen(
              key: ValueKey(session.id),
              workoutId: session.workout.id,
              startModule: 0,
              sessionId: session.id,
              displayMode: true,
              displayPreferences:
                  currentDevice?.preferences ?? const DisplayPreferences(),
              onStandby: () => finishedSessionId.value = session.id,
            ),
      [session?.id, currentDevice?.preferences],
    );
    return PopScope(
      canPop: !isTv,
      child: TvAppUpdateGate(
        readyForUpdate:
            foreground &&
            connected &&
            recovery.hasValue &&
            !recovery.isLoading &&
            !recovery.hasError &&
            !active.isLoading &&
            !active.hasError &&
            !(targetsThisDevice &&
                session != null &&
                session.status != PlaybackStatus.completed) &&
            !showCompletion &&
            !showBlack,
        child: FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (!foreground)
                PlaybackRecoveryView(
                  displayMode: true,
                  error: recovery.error ?? active.error,
                  stackTrace: recovery.stackTrace ?? active.stackTrace,
                  onRetry: () => unawaited(
                    ref
                        .read(playbackRecoveryControllerProvider.notifier)
                        .recover(restartTransport: false),
                  ),
                )
              else if (showBlack)
                const ColoredBox(color: Colors.black)
              else if ((isActive || showCompletion) &&
                  allowPlayback &&
                  session.briefing != true)
                player
              else
                _DisplayStandby(
                  isLoading: active.isLoading,
                  error: active.error,
                  pairing: pairing,
                  currentDevice: currentDevice,
                  onRefreshPairing: () => ref
                      .read(devicePairingControllerProvider.notifier)
                      .refresh(),
                  connected: connected,
                  brand: brand,
                  audienceBranding: audienceBranding,
                  schedules: schedules,
                  now: now.value,
                  onTestSound: () async {
                    try {
                      await ref.read(beepPlayerProvider).play();
                    } catch (_) {}
                  },
                ),
              if (!showBlack && !isTv)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: kIsWeb && !isActive
                              ? AppStyle.webPageMaxWidth
                              : double.infinity,
                        ),
                        child: SizedBox(
                          height: 64,
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 18),
                              child: DeviceModeToggle(
                                onChanged: (mode) {
                                  onModeChanged?.call(mode);
                                  if (mode == DeviceMode.controller) {
                                    context.go('/displays');
                                  }
                                },
                              ),
                            ),
                          ),
                        ),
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

class _DisplayStandby extends StatelessWidget {
  const _DisplayStandby({
    required this.isLoading,
    required this.error,
    required this.pairing,
    required this.currentDevice,
    required this.onRefreshPairing,
    required this.connected,
    required this.onTestSound,
    required this.brand,
    required this.audienceBranding,
    required this.schedules,
    required this.now,
  });

  final bool isLoading;
  final Object? error;
  final AsyncValue<DevicePairing> pairing;
  final DisplayDevice? currentDevice;
  final Future<void> Function() onRefreshPairing;
  final bool connected;
  final Future<void> Function() onTestSound;
  final BrandTemplate brand;
  final AudienceBranding? audienceBranding;
  final List<WorkoutSchedule> schedules;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final next = nextSchedule(schedules, now);
    final nextDate = next == null ? null : _nextScheduleDate(next, now);
    if (currentDevice?.paired == true) {
      return AudienceLogoFrame(
        branding: audienceBranding,
        scene: AudienceLogoScene.standby,
        preferences: currentDevice?.preferences ?? const DisplayPreferences(),
        backgroundColor: StoreWelcomeBoard.canvasColor(brand),
        child: StoreWelcomeBoard(
          brand: brand,
          showProductLogo: audienceBranding == null,
          registrationNumber: currentDevice!.registrationNumber,
          displayPreferences:
              currentDevice?.preferences ?? const DisplayPreferences(),
          now: now,
          connected: connected,
          nextClass: next == null || nextDate == null
              ? null
              : '${nextDate.month}/${nextDate.day} ${nextDate.hour.toString().padLeft(2, '0')}:${nextDate.minute.toString().padLeft(2, '0')} · ${next.workoutName}',
        ),
      );
    }
    return Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              pairing.when(
                loading: () => const CircularProgressIndicator(),
                error: (error, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '연결 코드를 불러오지 못했습니다.\n${devicePairingErrorMessage(error)}',
                      textAlign: TextAlign.center,
                    ),
                    TextButton.icon(
                      onPressed: onRefreshPairing,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('연결 코드 다시 만들기'),
                    ),
                  ],
                ),
                data: (ticket) => DisplayPairingCard(
                  ticket: ticket,
                  now: now,
                  onRefresh: onRefreshPairing,
                ),
              ),
              if (!connected || error != null)
                const Padding(
                  padding: EdgeInsets.only(top: 16),
                  child: Text(
                    '네트워크 연결을 확인하고 있습니다.',
                    style: TextStyle(color: Color(0xFF777683)),
                  ),
                ),
              if (!isLoading)
                TextButton.icon(
                  onPressed: onTestSound,
                  icon: const Icon(Icons.volume_up_rounded),
                  label: const Text('소리 테스트'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

DateTime _nextScheduleDate(WorkoutSchedule schedule, DateTime now) {
  for (var offset = 0; offset < 8; offset++) {
    final day = DateTime(
      now.year,
      now.month,
      now.day,
    ).add(Duration(days: offset));
    if (!schedule.weekdays.contains(day.weekday)) continue;
    final date = scheduledDateTime(schedule, day);
    if (date.isAfter(now)) return date;
  }
  return scheduledDateTime(schedule, now.add(const Duration(days: 7)));
}
