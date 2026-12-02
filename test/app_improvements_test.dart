import 'package:cloud_board/src/app/feature/device/domain/entities/device_pairing.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_preparation.dart';

import 'support/workout_recovery_fixture.dart';
import 'support/workout_preferences_fixture.dart';

import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/workout_slide_list_card.dart';

import 'timer_editor_test.dart' as timer_interaction;

import 'package:cloud_board/src/app/feature/workouts/data/datasources/slide_editor_local_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/repositories/slide_editor_repository_impl.dart';

import 'support/workout_catalog_fixture.dart';

import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/workout_preferences_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/data/repositories/workout_preferences_repository_impl.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_preferences.dart';
import 'package:cloud_board/src/app/core/theme/app_theme.dart';

import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:cloud_board/src/app/core/widgets/unsaved_changes_guard.dart';
import 'package:cloud_board/src/app/core/widgets/hex_color_field.dart';
import 'package:cloud_board/src/app/core/utils/hex_color.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout.dart';
import 'package:cloud_board/src/app/feature/workouts/data/models/workout_model.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/slide_settings.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/workout_metrics.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/views/slide_editor_screen.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/views/workout_editor_screen.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/workout_controller.dart';
import 'package:cloud_board/src/app/feature/auth/domain/entities/auth_user.dart';
import 'package:cloud_board/src/app/feature/auth/presentation/controllers/auth_controller.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/device_mode.dart';
import 'package:cloud_board/src/app/feature/device/presentation/views/display_settings_screen.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/device_mode_controller.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/device_pairing_controller.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/views/standby_settings_screen.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/controllers/store_operations_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/folder_selector.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/workout_image.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/player_controller.dart';
import 'package:cloud_board/src/app/feature/playback/data/models/playback_session_model.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/playback_session_controller.dart';
import 'package:cloud_board/src/app/feature/operations/domain/entities/store_operations.dart';
import 'package:cloud_board/src/app/feature/operations/domain/standby_rotation.dart';
import 'package:cloud_board/src/app/feature/operations/data/models/store_operations_models.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/widgets/standby_slideshow.dart';
import 'package:cloud_board/src/app/feature/operations/presentation/widgets/store_welcome_board.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/views/workout_list_screen.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/slide_duration_field.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/workout_slide_preview.dart';

final module = WorkoutModule.empty('m')
    .copyWith(name: '새 운동 1', workSeconds: 90, restSeconds: 45, sets: 5);
final workout = Workout.empty(
  'w',
  const WorkoutAuthor(id: 'u', displayName: 'Coach', photoUrl: null),
).copyWith(name: '수업', modules: [module]);
const pixel =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

void main() {
  testWidgets(
    'class start failure leaves the list usable and preparation can retry',
    (tester) async {
      tester.view.physicalSize = const Size(834, 1194);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final commands = _FailedStart();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            memoryWorkoutRecovery,
            slideEditorRepositoryProvider.overrideWithValue(
              LocalSlideEditorRepository(SlideEditorLocalDataSource()),
            ),

            authStateProvider.overrideWith(
              (ref) => Stream.value(
                const AuthUser(
                  id: 'u',
                  email: 'coach@example.com',
                  displayName: 'Coach',
                  photoUrl: null,
                ),
              ),
            ),
            fixtureWorkoutDetails,
            fixtureSavedSlideOrder,
            workoutControllerProvider.overrideWith(_TestWorkouts.new),
            workoutPreferencesRepositoryProvider.overrideWithValue(
              FixtureWorkoutPreferences(ownerId: 'u'),
            ),
            accountWorkoutPreferencesProvider('u')
                .overrideWith((ref) async => const WorkoutPreferences()),
            displayDevicesProvider.overrideWith(
              (ref) => Stream.value(const []),
            ),
            deviceModeControllerProvider.overrideWith(_TestDeviceMode.new),
            playbackActionControllerProvider.overrideWith(() => commands),
          ],
          child: MaterialApp(
            theme: XonTheme.light,
            home: const WorkoutListScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('재생'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('수업 시작'));
      await tester.pumpAndSettle();
      expect(commands.starts, 1);
      expect(commands.state.hasError, isTrue);
      // The signed-in shell owns the one safe error notice. This isolated
      // page must not enqueue a duplicate; the shell has its own UI regression.
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byKey(const ValueKey('workout-list')), findsOneWidget);
      await tester.tap(find.byTooltip('재생'));
      await tester.pumpAndSettle();
      expect(find.text('수업 준비'), findsOneWidget);
    },
  );
  testWidgets(
    'offline TVs default to phone-only and never publish a broadcast start',
    (tester) async {
      tester.view.physicalSize = const Size(834, 1194);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final commands = _FailedStart();
      Uri? playerUri;
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const WorkoutListScreen()),
          GoRoute(
            path: '/player/:id',
            builder: (_, state) {
              playerUri = state.uri;
              return const Scaffold(body: Text('휴대폰 재생'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            memoryWorkoutRecovery,
            slideEditorRepositoryProvider.overrideWithValue(
              LocalSlideEditorRepository(SlideEditorLocalDataSource()),
            ),
            authStateProvider.overrideWith(
              (ref) => Stream.value(
                const AuthUser(
                  id: 'u',
                  email: 'coach@example.com',
                  displayName: 'Coach',
                  photoUrl: null,
                ),
              ),
            ),
            fixtureWorkoutDetails,
            fixtureSavedSlideOrder,
            workoutControllerProvider.overrideWith(_TestWorkouts.new),
            workoutPreferencesRepositoryProvider.overrideWithValue(
              FixtureWorkoutPreferences(ownerId: 'u'),
            ),
            accountWorkoutPreferencesProvider('u')
                .overrideWith((ref) async => const WorkoutPreferences()),
            displayDevicesProvider.overrideWith(
              (ref) => Stream.value(const [
                DisplayDevice(
                  id: 'offline-tv',
                  name: 'TV',
                  zoneId: 'main',
                  zoneName: '',
                  online: false,
                  lastSeenAtMs: 0,
                  currentSessionId: null,
                  acknowledgedRevision: 0,
                  paired: true,
                ),
              ]),
            ),
            deviceModeControllerProvider.overrideWith(_TestDeviceMode.new),
            playbackActionControllerProvider.overrideWith(() => commands),
          ],
          child: MaterialApp.router(
            theme: XonTheme.light,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('재생'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '수업 시작'))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.text('수업 시작'));
      await tester.pumpAndSettle();
      expect(find.text('휴대폰 재생'), findsOneWidget);
      expect(commands.starts, 0);
      expect(playerUri?.queryParameters.containsKey('session'), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('system back asks before discarding the slide draft', (
    tester,
  ) async {
    final guard = ExitGuard();
    var saves = 0;
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('목록으로 복귀')),
        ),
        GoRoute(
          path: '/edit',
          builder: (_, _) => SlideEditorScreen(
            workoutId: 'w',
            moduleId: 'm',
            guard: guard,
            request: SlideEditRequest(
              module: module,
              onSave: (_) async {
                saves++;
                return true;
              },
            ),
          ),
          onExit: (_, _) => guard.confirm(),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          memoryWorkoutRecovery,
          slideEditorRepositoryProvider.overrideWithValue(
            LocalSlideEditorRepository(SlideEditorLocalDataSource()),
          ),
        ],
        child: MaterialApp.router(
          theme: XonTheme.light,
          builder: XonTheme.responsiveBuilder,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    router.push('/edit');
    await tester.pumpAndSettle();
    await renameSlide(tester, '저장하지 않은 제목');
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('저장하지 않고 나갈까요?'), findsOneWidget);
    await tester.tap(find.text('계속 편집'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('slide-title-text'))).data,
      '저장하지 않은 제목',
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('저장 안 하고 나가기'));
    await tester.pumpAndSettle();
    expect(find.text('목록으로 복귀'), findsOneWidget);
    expect(saves, 0);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'malformed standby images actually skip to next image or fallback',
    (tester) async {
      for (final sources in [
        ['#bad', pixel],
        ['#bad', '#also-bad'],
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: XonTheme.light,
            builder: XonTheme.responsiveBuilder,
            home: StandbySlideshow(
              brand: BrandTemplate.initial().copyWith(
                promotionImageUrls: sources,
                standbyTransition: StandbyTransition.none,
              ),
              now: DateTime.fromMillisecondsSinceEpoch(0),
              fallback: const Text('기본 대기 화면'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (sources.last == pixel) {
          expect(find.byKey(const ValueKey(1)), findsOneWidget);
        } else {
          expect(find.text('기본 대기 화면'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    },
  );
  test('mm:ss accepts only complete valid values and round trips seconds', () {
    for (final entry in {
      '01:30': 90,
      '00:45': 45,
      '10:00': 600,
      '00:00': 0,
    }.entries) {
      expect(parseSlideTime(entry.key), entry.value);
      expect(formatSlideTime(entry.value), entry.key);
    }
    for (final invalid in [
      '',
      '1:30',
      '01:',
      '01:3',
      '00:60',
      '01:99',
      '-01:00',
      '01:00x',
      '1000:00',
    ]) {
      expect(parseSlideTime(invalid), isNull, reason: invalid);
    }
  });
  testWidgets('duration field opens wheel sheet and returns mm:ss', (
    tester,
  ) async {
    final controller = TextEditingController(text: '01:30');
    addTearDown(controller.dispose);
    int? changed;
    await tester.pumpWidget(
      MaterialApp(
        theme: XonTheme.light,
        builder: XonTheme.responsiveBuilder,
        home: Scaffold(
          body: SlideDurationField(
            controller: controller,
            label: '운동 시간',
            minimumSeconds: 1,
            onChanged: (value) => changed = value,
            validator: (_) => null,
          ),
        ),
      ),
    );

    await tester.tap(find.byType(SlideDurationField));
    await tester.pumpAndSettle();
    expect(find.text('운동 시간 설정'), findsOneWidget);
    expect(find.byKey(const ValueKey('minutes-picker')), findsOneWidget);
    expect(find.byKey(const ValueKey('seconds-picker')), findsOneWidget);

    tester
        .widget<CupertinoPicker>(find.byKey(const ValueKey('minutes-picker')))
        .onSelectedItemChanged!(2);
    tester
        .widget<CupertinoPicker>(find.byKey(const ValueKey('seconds-picker')))
        .onSelectedItemChanged!(5);
    await tester.pump();
    expect(find.text('02:05'), findsOneWidget);
    await tester.tap(find.text('완료'));
    await tester.pumpAndSettle();

    expect(controller.text, '02:05');
    expect(changed, 125);
    expect(find.text('운동 시간 설정'), findsNothing);
  });
  testWidgets('timing and sets use one slide-style summary block', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final work = TextEditingController(text: '01:30');
    final rest = TextEditingController(text: '00:45');
    final sets = TextEditingController(text: '5');
    addTearDown(work.dispose);
    addTearDown(rest.dispose);
    addTearDown(sets.dispose);
    var changes = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: XonTheme.light,
        builder: XonTheme.responsiveBuilder,
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: SlideTimingBlocks(
              workController: work,
              restController: rest,
              setsController: sets,
              onChanged: () => changes++,
              workValidator: (_) => null,
              restValidator: (_) => null,
              setsValidator: (_) => null,
            ),
          ),
        ),
      ),
    );
    expect(find.text('시간 및 세트'), findsOneWidget);
    expect(find.text('5세트 · 01:30 / 휴식 00:45'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('timing-summary-block')));
    await tester.pumpAndSettle();
    expect(find.text('시간 및 세트 설정'), findsOneWidget);
    await tester.tap(find.text('세트'));
    await tester.pumpAndSettle();
    tester
        .widget<CupertinoPicker>(
          find.byKey(const ValueKey('combined-set-count-picker')),
        )
        .onSelectedItemChanged!(6);
    await tester.pump();
    expect(find.text('7세트 · 01:30 / 휴식 00:45'), findsOneWidget);
    await tester.tap(find.text('완료'));
    await tester.pumpAndSettle();
    expect(sets.text, '7');
    expect(find.text('7세트 · 01:30 / 휴식 00:45'), findsOneWidget);
    expect(changes, 1);
    expect(tester.takeException(), isNull);
  });
  testWidgets('slide preview reflects timer, set and phase colors', (
    tester,
  ) async {
    final previewModule = module.copyWith(
      showTimer: true,
      showTimerGauge: true,
      showSets: true,
      workGaugeColor: '#123456',
      workTextColor: '#ABCDEF',
      restGaugeColor: '#654321',
      restTextColor: '#FEDCBA',
    );
    Future<void> show(WorkoutModule value, {bool rest = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: XonTheme.light,
          builder: XonTheme.responsiveBuilder,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 640,
                child: WorkoutSlidePreview(module: value, isRest: rest),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await show(previewModule);
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byKey(const ValueKey('slide-gauge')),
          )
          .color,
      const Color(0xFF123456),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('slide-time-text')))
          .style
          ?.color,
      const Color(0xFFABCDEF),
    );
    expect(find.byKey(const ValueKey('slide-sets')), findsOneWidget);
    final setsWithTimer = tester.getTopRight(
      find.byKey(const ValueKey('slide-sets')),
    );

    await show(previewModule.copyWith(showTimerGauge: false));
    expect(find.byKey(const ValueKey('slide-timer')), findsOneWidget);
    expect(find.byKey(const ValueKey('slide-gauge')), findsNothing);

    await show(previewModule.copyWith(showTimer: false));
    expect(find.byKey(const ValueKey('slide-timer')), findsNothing);
    expect(find.byKey(const ValueKey('slide-sets')), findsOneWidget);
    final setsWithoutTimer = tester.getTopRight(
      find.byKey(const ValueKey('slide-sets')),
    );
    expect(setsWithoutTimer.dx, moreOrLessEquals(setsWithTimer.dx));
    expect(setsWithoutTimer.dy, lessThan(setsWithTimer.dy));

    await show(previewModule, rest: true);
    expect(find.text('휴식'), findsOneWidget);
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byKey(const ValueKey('slide-gauge')),
          )
          .color,
      const Color(0xFF654321),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('slide-time-text')))
          .style
          ?.color,
      const Color(0xFFFEDCBA),
    );
    expect(tester.takeException(), isNull);
  });
  test('legacy slides default to visible timer and existing colors', () {
    final json = WorkoutModuleModel.fromEntity(module).toJson()
      ..remove('workGaugeColor')
      ..remove('restGaugeColor')
      ..remove('workTextColor')
      ..remove('restTextColor')
      ..remove('showTimer');
    json.remove('showTimerGauge');
    json.remove('showSets');
    final restored = WorkoutModuleModel.fromJson(json).toEntity();
    expect(restored.showTimer, isTrue);
    expect(restored.showTimerGauge, isTrue);
    expect(restored.showSets, isTrue);
    expect(
      WorkoutModuleModel.fromJson({...json, 'showTimer': false})
          .toEntity()
          .showSets,
      isFalse,
    );
    expect(slideColor(restored, rest: false, text: false), 0xFFFFFFFF);
    expect(slideColor(restored, rest: true, text: true), 0xFF0047FF);
    expect(
      slideColor(
        restored.copyWith(timerColorValue: 0xFF112233),
        rest: true,
        text: false,
      ),
      0xFF112233,
    );
    expect(
      slideColor(restored, rest: false, text: false, secondsLeft: 3),
      0xFFFF3B30,
    );
  });
  test('four styles survive JSON and playback snapshot serialization', () {
    final styled = module.copyWith(
      workGaugeColor: '#112233',
      restGaugeColor: '#445566',
      workTextColor: '#778899',
      restTextColor: '#AABBCC',
      showTimer: true,
      showTimerGauge: false,
      showSets: false,
    );
    final model = PlaybackSessionModel.fromWorkout(
      id: 's',
      ownerId: 'u',
      zoneId: 'main',
      targetDeviceIds: [],
      workout: workout.copyWith(modules: [styled]),
      stepIndex: 0,
      durationMs: 90000,
      deviceId: 'd',
    );
    final restored = PlaybackSessionModel.fromJson(
      jsonDecode(jsonEncode(model.toJson())) as Map<String, dynamic>,
    ).toEntity().workout.modules.single;
    expect(restored, styled);
    expect(slideColor(restored, rest: false, text: false), 0xFF112233);
    expect(slideColor(restored, rest: true, text: false), 0xFF445566);
    expect(slideColor(restored, rest: false, text: true), 0xFF778899);
    expect(slideColor(restored, rest: true, text: true), 0xFFAABBCC);
    expect(isHexColor('#aAbB00'), isTrue);
    for (final bad in ['red', '#123', '#GGGGGG', '#12345678', ' #123456']) {
      expect(isHexColor(bad), isFalse);
    }
  });
  test('multiple time blocks serialize and play in their saved order', () {
    const blocks = [
      WorkoutIntervalBlock(id: 'b1', workSeconds: 30, restSeconds: 10, sets: 2),
      WorkoutIntervalBlock(id: 'b2', workSeconds: 45, restSeconds: 0, sets: 1),
    ];
    final multiBlockModule = withIntervalBlocks(module, blocks);
    final restored = WorkoutModuleModel.fromJson(
      jsonDecode(
        jsonEncode(WorkoutModuleModel.fromEntity(multiBlockModule).toJson()),
      ) as Map<String, dynamic>,
    ).toEntity();

    expect(restored.intervalBlocks, blocks);
    expect(restored.workSeconds, blocks.first.workSeconds);
    expect(restored.restSeconds, blocks.first.restSeconds);
    expect(restored.sets, blocks.first.sets);

    final multiBlockWorkout = workout.copyWith(modules: [restored]);
    final steps = buildPlayerSteps(multiBlockWorkout);
    expect(steps.map((step) => step.duration), [30, 10, 30, 10, 45]);
    expect(steps.map((step) => step.isRest), [false, true, false, true, false]);
    expect(steps.map((step) => step.totalSets), [2, 2, 2, 2, 1]);
    expect(workoutDuration(multiBlockWorkout), 125);
  });
  test('hidden timer progresses on server time and remaining sets recover', () {
    final hidden = workout.copyWith(
      countdownSeconds: 0,
      modules: [module.copyWith(showTimer: false)],
    );
    final steps = buildPlayerSteps(hidden);
    final session = PlaybackSessionModel.fromWorkout(
      id: 's',
      ownerId: 'u',
      zoneId: 'main',
      targetDeviceIds: [],
      workout: hidden,
      stepIndex: 0,
      durationMs: 90000,
      deviceId: 'd',
    ).toEntity().copyWith(anchorServerMs: 0);
    for (final entry in {
      0: 5,
      90000: 4,
      135000: 4,
      225000: 3,
      540000: 1,
    }.entries) {
      final position = resolvePlaybackPosition(session, steps, entry.key);
      final step = steps[position.index];
      expect(
        remainingSets(
          set: step.set,
          total: step.totalSets,
          isRest: step.isRest,
        ),
        entry.value,
      );
    }
  });
  test('new slide titles do not collide', () {
    expect(nextSlideName([]), '새 운동 1');
    expect(nextSlideName([module, module.copyWith(name: '새 운동 2')]), '새 운동 3');
  });
  testWidgets(
    'home list keeps search and add available without layout controls',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const WorkoutListScreen()),
          GoRoute(
            path: '/displays',
            builder: (_, _) => const DisplaySettingsScreen(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            memoryWorkoutRecovery,
            slideEditorRepositoryProvider.overrideWithValue(
              LocalSlideEditorRepository(SlideEditorLocalDataSource()),
            ),

            authStateProvider.overrideWith(
              (ref) => Stream.value(
                const AuthUser(
                  id: 'u',
                  email: 'coach@example.com',
                  displayName: 'Coach',
                  photoUrl: null,
                ),
              ),
            ),
            fixtureWorkoutDetails,
            fixtureSavedSlideOrder,
            workoutControllerProvider.overrideWith(_TestWorkouts.new),
            accountWorkoutPreferencesProvider('u')
                .overrideWith((ref) async => const WorkoutPreferences()),
            displayDevicesProvider.overrideWith(
              (ref) => Stream.value(const []),
            ),
            deviceModeControllerProvider.overrideWith(_TestDeviceMode.new),
          ],
          child: MaterialApp.router(
            theme: XonTheme.light,
            builder: XonTheme.responsiveBuilder,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('workout-grid')), findsNothing);
      expect(find.byKey(const ValueKey('workout-list')), findsOneWidget);
      expect(find.byKey(const ValueKey('create-workout')), findsOneWidget);
      expect(find.text('수업'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('create-workout')).hitTestable(),
        findsOneWidget,
      );
      expect(find.byType(FloatingActionButton), findsNothing);

      expect(find.byTooltip('리스트 보기'), findsNothing);
      expect(find.byTooltip('그리드 보기'), findsNothing);

      expect(find.byTooltip('메뉴'), findsNothing);
      expect(find.byTooltip('디스플레이 설정'), findsNothing);
      expect(find.byTooltip('기기 모드'), findsNothing);
      await tester.tap(find.text('디스플레이 연결하기'));
      await tester.pumpAndSettle();
      expect(find.text('등록된 디스플레이'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('추가'));
      await tester.pumpAndSettle();
      expect(find.text('디스플레이 추가'), findsOneWidget);
      expect(find.widgetWithText(TextField, '디스플레이의 6자리 코드'), findsOneWidget);
      await tester.tap(find.text('취소'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('검색'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '없는 수업');
      await tester.pumpAndSettle();
      expect(find.text('검색 결과가 없습니다.'), findsOneWidget);
      expect(find.byKey(const ValueKey('create-workout')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  test(
    'standby timings loop, skip broken images and preserve legacy defaults',
    () {
      final brand = BrandTemplate.initial().copyWith(
        promotionImageUrls: ['a', 'b', 'c'],
        promotionDurationMinutes: [1, 2, 3],
        standbyTransition: StandbyTransition.slide,
        standbyImageFit: StandbyImageFit.cover,
      );
      int? at(int minute, {Set<int> failed = const {}}) => standbyImageIndex(
        brand,
        DateTime.fromMillisecondsSinceEpoch(minute * 60000),
        failed: failed,
      );
      expect(at(0), 0);
      expect(at(1), 1);
      expect(at(2), 1);
      expect(at(3), 2);
      expect(at(6), 0);
      expect(at(0, failed: {0}), 1);
      expect(at(0, failed: {0, 1, 2}), isNull);
      final model = BrandTemplateModel.fromEntity(brand);
      expect(BrandTemplateModel.fromJson(model.toJson()).toEntity(), brand);
      final legacy = model.toJson()
        ..remove('promotionDurationMinutes')
        ..remove('standbyTransition')
        ..remove('standbyImageFit');
      final restored = BrandTemplateModel.fromJson(legacy).toEntity();
      expect(standbyMinutes(restored, 0), 1);
      expect(restored.standbyTransition, StandbyTransition.fade);
      expect(restored.standbyImageFit, StandbyImageFit.contain);
      expect(
        standbyImageIndex(BrandTemplate.initial(), DateTime.now()),
        isNull,
      );
      expect(
        standbyImageIndex(
          brand.copyWith(promotionImageUrls: ['a']),
          DateTime.now(),
        ),
        0,
      );
    },
  );

  test('shared seconds rotate enabled images at exact boundaries and preserve original minutes', () {
    final brand = BrandTemplate.initial().copyWith(
      promotionImageUrls: ['a', 'b', 'c'],
      promotionDurationMinutes: [1, 2, 3],
      promotionEnabled: [true, false, true],
      promotionDurationSeconds: 10,
    );
    int? at(int ms, BrandTemplate value) => standbyImageIndex(
      value,
      DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
    );
    expect(
      [
        at(0, brand),
        at(9999, brand),
        at(10000, brand),
        at(19999, brand),
        at(20000, brand),
      ],
      [0, 0, 2, 2, 0],
    );
    expect(
      at(10000, brand.copyWith(promotionEnabled: [false, false, true])),
      2,
    );
    expect(
      at(10000, brand.copyWith(promotionEnabled: [false, false, false])),
      isNull,
    );
    final reopened = BrandTemplateModel.fromJson(
      BrandTemplateModel.fromEntity(brand).toJson(),
    ).toEntity();
    expect(reopened, brand);
    final legacy = reopened.copyWith(
      promotionDurationSeconds: null,
      promotionEnabled: [],
    );
    expect(
      [
        at(59999, legacy),
        at(60000, legacy),
        at(179999, legacy),
        at(180000, legacy),
      ],
      [0, 1, 1, 2],
    );
  });

  for (final fit in StandbyImageFit.values) {
    testWidgets('standby uses persisted $fit image fit', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: XonTheme.light,
          builder: XonTheme.responsiveBuilder,
          home: StandbySlideshow(
            brand: BrandTemplate.initial().copyWith(
              promotionImageUrls: [pixel],
              standbyImageFit: fit,
            ),
            now: DateTime.fromMillisecondsSinceEpoch(0),
            fallback: const Text('기본 화면'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<WorkoutImage>(find.byType(WorkoutImage)).fit,
        fit == StandbyImageFit.cover ? BoxFit.cover : BoxFit.contain,
      );
    });
  }

  for (final effect in StandbyTransition.values) {
    testWidgets('standby $effect renders, advances and skips image failure', (
      tester,
    ) async {
      final brand = BrandTemplate.initial().copyWith(
        promotionImageUrls: [pixel, pixel],
        promotionDurationMinutes: [1, 2],
        standbyTransition: effect,
      );
      Future<void> show(int minute) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: XonTheme.light,
            builder: XonTheme.responsiveBuilder,
            home: SizedBox(
              width: 400,
              height: 300,
              child: StandbySlideshow(
                brand: brand,
                now: DateTime.fromMillisecondsSinceEpoch(minute * 60000),
                fallback: const Text('기본 화면'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(0);
      expect(find.byKey(const ValueKey(0)), findsOneWidget);
      await show(1);
      expect(find.byKey(const ValueKey(1)), findsOneWidget);
      tester.widget<WorkoutImage>(find.byType(WorkoutImage)).onError!();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(0)), findsOneWidget);
      tester.widget<WorkoutImage>(find.byType(WorkoutImage)).onError!();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('기본 화면'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  for (final size in [
    const Size(390, 844),
    const Size(800, 1280),
    const Size(1280, 720),
    const Size(1920, 1080),
  ]) {
    testWidgets('welcome fits $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: XonTheme.light,
          builder: XonTheme.responsiveBuilder,
          home: StoreWelcomeBoard(
            brand: BrandTemplate.initial(),
            now: DateTime(2026),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('HEX picker and input synchronize and reject invalid input', (
    tester,
  ) async {
    String? changed;
    final key = GlobalKey<FormState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: XonTheme.light,
        builder: XonTheme.responsiveBuilder,
        home: Scaffold(
          body: Form(
            key: key,
            child: HexColorField(
              label: '색상',
              initialValue: '#112233',
              onChanged: (v) => changed = v,
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextFormField), '#AABBCC');
    await tester.tap(find.byTooltip('색상 컬러 피커'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('picker-hex-input')))
          .controller!
          .text,
      '#AABBCC',
    );
    final palette = find.byKey(const ValueKey('color-saturation-value'));
    expect(palette, findsOneWidget);
    await tester.ensureVisible(palette);
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(palette));
    await tester.pumpAndSettle();
    await tester.tap(find.text('선택'));
    await tester.pumpAndSettle();
    expect(changed, isNot('#AABBCC'));
    expect(isHexColor(changed!), isTrue);
    await tester.enterText(find.byType(TextFormField), '#xyz');
    expect(key.currentState!.validate(), isFalse);
  });
  testWidgets('slide save stays in editor and subsequent edits can be saved', (
    tester,
  ) async {
    final saved = <WorkoutModule>[];
    final guard = ExitGuard();
    final request = SlideEditRequest(
      module: module,
      onSave: (value) async {
        saved.add(value);
        return saved.length > 1;
      },
    );
    final router = GoRouter(
      initialLocation: '/edit',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('목록')),
        ),
        GoRoute(
          path: '/editor/w',
          builder: (_, _) => const Scaffold(body: Text('목록')),
        ),
        GoRoute(
          path: '/edit',
          builder: (_, _) => SlideEditorScreen(
            workoutId: 'w',
            moduleId: 'm',
            guard: guard,
            request: request,
          ),
          onExit: (_, _) => guard.confirm(),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          memoryWorkoutRecovery,
          slideEditorRepositoryProvider.overrideWithValue(
            LocalSlideEditorRepository(SlideEditorLocalDataSource()),
          ),
        ],
        child: MaterialApp.router(
          theme: XonTheme.light,
          builder: XonTheme.responsiveBuilder,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final title = find.byKey(const ValueKey('slide-title-button'));
    expect(
      tester
          .widget<TextButton>(find.byKey(const ValueKey('slide-save-button')))
          .onPressed,
      isNull,
    );
    expect(find.text('저장됨'), findsOneWidget);
    await renameSlide(tester, '수정 제목');
    expect(
      tester
          .widget<TextButton>(find.byKey(const ValueKey('slide-save-button')))
          .onPressed,
      isNotNull,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('slide-timer-summary')));
    await tester.pumpAndSettle();
    await timer_interaction.tap(tester, 'timer-detail-toggle');
    await tester.ensureVisible(find.text('구간 추가'));
    await tester.tap(find.text('구간 추가'));
    await tester.pumpAndSettle();
    await timer_interaction.tap(tester, 'add-interval-block');
    expect(find.text('구간 2'), findsOneWidget);
    expect(saved, isEmpty);
    await tester.tap(find.byKey(const ValueKey('apply-timer-editor')));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    router.go('/');
    await tester.pumpAndSettle();
    expect(find.text('저장하지 않고 나갈까요?'), findsOneWidget);
    await tester.tap(find.text('계속 편집'));
    await tester.pumpAndSettle();
    expect(title.hitTestable(), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('slide-title-text'))).data,
      '수정 제목',
    );
    await tester.tap(find.text('타이머'));
    await tester.pumpAndSettle();
    final displayMode = find.byKey(const ValueKey('timer-display-toggle'));
    await scrollTo(tester, displayMode);
    await tester.tap(
      find.descendant(of: displayMode, matching: find.text('숫자만')),
    );
    await tester.pumpAndSettle();
    await scrollTo(tester, find.byKey(const ValueKey('slide-show-sets')));
    await tester.tap(find.byKey(const ValueKey('slide-show-sets')));
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('slide-save-button'));
    await tester.scrollUntilVisible(
      save,
      400,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved.single.name, '수정 제목');
    expect(saved.single.workSeconds, 90);
    expect(saved.single.restSeconds, 45);
    expect(saved.single.intervalBlocks, hasLength(2));
    expect(saved.single.intervalBlocks.last.workSeconds, 60);
    expect(saved.single.intervalBlocks.last.restSeconds, 0);
    expect(saved.single.intervalBlocks.last.sets, 1);
    expect(saved.single.showTimer, isTrue);
    expect(saved.single.showTimerGauge, isFalse);
    expect(saved.single.showSets, isFalse);
    expect(find.textContaining('편집 내용은 유지됩니다'), findsOneWidget);
    final retry = find.byTooltip('다시 저장');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(saved.length, 2);
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    expect(router.routeInformationProvider.value.uri.path, '/edit');
    expect(title.hitTestable(), findsOneWidget);
    expect(find.text('슬라이드를 저장했습니다.'), findsOneWidget);
    expect(await guard.confirm(), isTrue);

    await renameSlide(tester, '저장 후 다시 수정');
    router.go('/');
    await tester.pumpAndSettle();
    expect(find.text('저장하지 않고 나갈까요?'), findsOneWidget);
    await tester.tap(find.text('계속 편집'));
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved.length, 3);
    expect(saved.last, saved[1].copyWith(name: '저장 후 다시 수정'));
    expect(router.routeInformationProvider.value.uri.path, '/edit');
    expect(await guard.confirm(), isTrue);

    router.go('/');
    await tester.pumpAndSettle();
    expect(find.text('저장하지 않고 나갈까요?'), findsNothing);
    expect(find.text('목록'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('folder cancel preserves selection and validates new names', (
    tester,
  ) async {
    var value = '기존';
    await tester.pumpWidget(
      MaterialApp(
        theme: XonTheme.light,
        builder: XonTheme.responsiveBuilder,
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: FolderSelector(
              value: value,
              folders: const {'기존'},
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    Future<void> add() async {
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('+ 새 폴더 추가').last);
      await tester.pumpAndSettle();
    }

    await add();
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    expect(value, '기존');
    await add();
    await tester.tap(find.text('추가'));
    await tester.pumpAndSettle();
    expect(find.text('폴더 이름을 입력해 주세요.'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), ' 기존 ');
    await tester.tap(find.text('추가'));
    await tester.pumpAndSettle();
    expect(find.text('같은 이름의 폴더가 있습니다.'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), ' 신규 ');
    await tester.tap(find.text('추가'));
    await tester.pumpAndSettle();
    expect(value, '신규');
    expect(tester.takeException(), isNull);
  });

  for (final id in ['w', 'new']) {
    testWidgets(
      '$id workout save stays in editor through retry and later edits',
      (tester) async {
        tester.view.physicalSize = const Size(834, 1194);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final saved = <Workout>[];
        final guard = ExitGuard();
        final router = GoRouter(
          initialLocation: '/editor/$id',
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('홈')),
            ),
            GoRoute(
              path: '/editor/:id',
              builder: (_, state) => WorkoutEditorScreen(
                workoutId: state.pathParameters['id']!,
                guard: guard,
              ),
              onExit: (_, _) => guard.confirm(),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              memoryWorkoutRecovery,
              slideEditorRepositoryProvider.overrideWithValue(
                LocalSlideEditorRepository(SlideEditorLocalDataSource()),
              ),

              authStateProvider.overrideWith(
                (ref) => Stream.value(
                  const AuthUser(
                    id: 'u',
                    email: 'coach@example.com',
                    displayName: 'Coach',
                    photoUrl: null,
                  ),
                ),
              ),
              fixtureWorkoutDetails,
              fixtureSavedSlideOrder,
              workoutControllerProvider.overrideWith(_TestWorkouts.new),
              accountWorkoutPreferencesProvider('u')
                  .overrideWith((ref) async => const WorkoutPreferences()),
              workoutActionControllerProvider.overrideWith(
                () => _RetryWorkoutSave(saved),
              ),
            ],
            child: MaterialApp.router(
              theme: XonTheme.light,
              builder: XonTheme.responsiveBuilder,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final saveButton = find.byKey(const ValueKey('workout-save-button'));
        expect(
          tester.widget<TextButton>(saveButton).onPressed,
          id == 'new' ? isNotNull : isNull,
        );
        final initialName = tester
            .widget<TextField>(
              find.byKey(const ValueKey('workout-name-button')),
            )
            .controller!
            .text;
        await tester.tap(find.byKey(const ValueKey('workout-name-button')));
        await tester.pumpAndSettle();
        final nameInput = find.widgetWithText(TextFormField, '워크아웃 이름');
        await tester.enterText(nameInput, '   ');
        await tester.tap(find.widgetWithText(FilledButton, '변경'));
        await tester.pumpAndSettle();
        expect(find.text('이름을 입력해 주세요.'), findsOneWidget);
        await tester.enterText(nameInput, '취소할 이름');
        await tester.tap(find.widgetWithText(TextButton, '취소'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('workout-name-button')),
              )
              .controller!
              .text,
          initialName,
        );
        expect(
          tester.widget<TextButton>(saveButton).onPressed,
          id == 'new' ? isNotNull : isNull,
        );
        await renameWorkout(tester, '  첫 번째 저장  ');
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('workout-name-button')),
              )
              .controller!
              .text,
          '첫 번째 저장',
        );
        await tester.pump();
        final title = tester.getRect(find.text('수업 구성'));
        final save = tester.getRect(find.byTooltip('저장'));
        expect(save.center.dy, closeTo(title.center.dy, 1));
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byTooltip('저장'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('저장'));
        await tester.pumpAndSettle();
        expect(saved, isEmpty);
        expect(find.text('저장하지 못했습니다. 변경사항은 유지됩니다. 다시 저장해 주세요.'), findsNothing);
        expect(find.text('저장 실패 · 변경사항 유지됨'), findsOneWidget);
        expect(find.text('다시 저장'), findsOneWidget);
        expect(
          tester
              .widget<TextButton>(
                find.byKey(const ValueKey('workout-save-button')),
              )
              .onPressed,
          isNotNull,
        );
        expect(router.routeInformationProvider.value.uri.path, '/editor/$id');
        await tester.tap(find.byTooltip('저장'));
        await tester.pumpAndSettle();
        expect(saved.length, 1);
        expect(find.text('수업 구성'), findsOneWidget);
        expect(find.text('저장됨'), findsOneWidget);
        expect(
          tester
              .widget<TextButton>(
                find.byKey(const ValueKey('workout-save-button')),
              )
              .onPressed,
          isNull,
        );
        expect(
          router.routeInformationProvider.value.uri.path,
          '/editor/${saved.first.id}',
        );
        expect(find.text('저장하지 않고 나갈까요?'), findsNothing);
        await renameWorkout(tester, '이어서 수정');
        await tester.pump();
        await tester.tap(find.byTooltip('저장'));
        await tester.pumpAndSettle();
        expect(saved.length, 2);
        expect(saved.last.id, saved.first.id);
        expect(saved.last.name, '이어서 수정');
        expect(find.text('수업 구성'), findsOneWidget);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text('홈'), findsOneWidget);
        expect(find.text('저장하지 않고 나갈까요?'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final id in ['w', 'new']) {
    testWidgets('$id timer apply defers persistence until the slide save', (
      tester,
    ) async {
      final saved = <Workout>[];
      final parentGuard = ExitGuard(), childGuard = ExitGuard();
      final router = GoRouter(
        initialLocation: '/editor/$id',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('홈')),
          ),
          GoRoute(
            path: '/editor/:id',
            builder: (_, state) => WorkoutEditorScreen(
              workoutId: state.pathParameters['id']!,
              guard: parentGuard,
            ),
            onExit: (_, _) => parentGuard.confirm(),
            routes: [
              GoRoute(
                path: 'slides/:moduleId',
                builder: (_, state) => SlideEditorScreen(
                  workoutId: id,
                  moduleId: state.pathParameters['moduleId']!,
                  guard: childGuard,
                  request: state.extra as SlideEditRequest,
                ),
                onExit: (_, _) => childGuard.confirm(),
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            memoryWorkoutRecovery,
            slideEditorRepositoryProvider.overrideWithValue(
              LocalSlideEditorRepository(SlideEditorLocalDataSource()),
            ),

            authStateProvider.overrideWith(
              (ref) => Stream.value(
                const AuthUser(
                  id: 'u',
                  email: 'coach@example.com',
                  displayName: 'Coach',
                  photoUrl: null,
                ),
              ),
            ),
            fixtureWorkoutDetails,
            fixtureSavedSlideOrder,
            workoutControllerProvider.overrideWith(_TestWorkouts.new),
            accountWorkoutPreferencesProvider('u')
                .overrideWith((ref) async => const WorkoutPreferences()),
            workoutActionControllerProvider.overrideWith(
              () => _SaveWorkouts(saved),
            ),
          ],
          child: MaterialApp.router(
            theme: XonTheme.light,
            builder: XonTheme.responsiveBuilder,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (id == 'w') {
        await renameWorkout(tester, '저장하지 않은 워크아웃 이름');
        await tester.pump();
      }
      if (id == 'new') {
        await scrollTo(tester, find.byKey(const ValueKey('add-slide-at-end')));
        await tester.tap(find.byKey(const ValueKey('add-slide-at-end')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('create-slide-blank')));
        await tester.pumpAndSettle();
      } else {
        await scrollTo(tester, _slideListCard('새 운동 1'));
        await tester.tap(_slideListCard('새 운동 1'));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const ValueKey('slide-editor-tabs')), findsOneWidget);
      expect(find.text('저장하지 않고 나갈까요?'), findsNothing);
      await renameSlide(tester, '저장하지 않은 슬라이드 이름');
      await tester.tap(find.byKey(const ValueKey('slide-timer-summary')));
      await tester.pumpAndSettle();
      if (find.text('운동 방식을 선택하세요').evaluate().isNotEmpty) {
        await timer_interaction.tap(tester, 'timer-mode-interval');
      }
      await timer_interaction.input(tester, 'timer-work', '02:00');
      await tester.tap(find.byKey(const ValueKey('apply-timer-editor')));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      expect(find.text('타이머 편집'), findsNothing);
      expect(find.text('워크아웃 이름이 필요합니다'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('slide-save-button')));
      await tester.pump(const Duration(milliseconds: 400));
      if (id == 'new') {
        expect(find.text('워크아웃 이름이 필요합니다'), findsOneWidget);
        await tester.enterText(
          find.widgetWithText(TextFormField, '저장할 워크아웃 이름'),
          '새 수업',
        );
        await tester.tap(find.text('계속 저장'));
      }
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(saved.single.modules.single.name, '저장하지 않은 슬라이드 이름');
      expect(saved.single.name, id == 'new' ? '새 수업' : '저장하지 않은 워크아웃 이름');
      expect(
        saved.single.modules.single.workSeconds,
        greaterThanOrEqualTo(120),
      );
      expect(find.text('타이머 편집'), findsNothing);
      expect(find.text('저장하지 않고 나갈까요?'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('저장하지 않고 나갈까요?'), findsNothing);
      expect(find.text('수업 구성'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.widgetWithText(TextField, '수업 이름'))
            .controller!
            .text,
        id == 'new' ? '새 수업' : '저장하지 않은 워크아웃 이름',
      );
      expect(saved, hasLength(1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }

  for (final id in ['w', 'new']) {
    testWidgets(
      '$id workout child route saves once and refreshes parent draft',
      (tester) async {
        final saved = <Workout>[];
        final parentGuard = ExitGuard(), childGuard = ExitGuard();
        final router = GoRouter(
          initialLocation: '/editor/$id',
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('홈')),
            ),
            GoRoute(
              path: '/editor/:id',
              builder: (_, state) => WorkoutEditorScreen(
                workoutId: state.pathParameters['id']!,
                guard: parentGuard,
              ),
              onExit: (_, _) => parentGuard.confirm(),
              routes: [
                GoRoute(
                  path: 'slides/:moduleId',
                  builder: (_, state) => SlideEditorScreen(
                    workoutId: id,
                    moduleId: state.pathParameters['moduleId']!,
                    guard: childGuard,
                    request: state.extra as SlideEditRequest,
                  ),
                  onExit: (_, _) => childGuard.confirm(),
                ),
              ],
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              memoryWorkoutRecovery,
              slideEditorRepositoryProvider.overrideWithValue(
                LocalSlideEditorRepository(SlideEditorLocalDataSource()),
              ),

              authStateProvider.overrideWith(
                (ref) => Stream.value(
                  const AuthUser(
                    id: 'u',
                    email: 'coach@example.com',
                    displayName: 'Coach',
                    photoUrl: null,
                  ),
                ),
              ),
              fixtureWorkoutDetails,
              fixtureSavedSlideOrder,
              workoutControllerProvider.overrideWith(_TestWorkouts.new),
              accountWorkoutPreferencesProvider('u')
                  .overrideWith((ref) async => const WorkoutPreferences()),
              workoutActionControllerProvider.overrideWith(
                () => _SaveWorkouts(saved),
              ),
            ],
            child: MaterialApp.router(
              theme: XonTheme.light,
              builder: XonTheme.responsiveBuilder,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (id == 'new') {
          await scrollTo(
            tester,
            find.byKey(const ValueKey('add-slide-at-end')),
          );
          await tester.tap(find.byKey(const ValueKey('add-slide-at-end')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('create-slide-blank')));
          await tester.pumpAndSettle();
        } else {
          await scrollTo(tester, _slideListCard('새 운동 1'));
          await tester.tap(_slideListCard('새 운동 1'));
          await tester.pumpAndSettle();
        }
        expect(find.byKey(const ValueKey('slide-editor-tabs')), findsOneWidget);
        expect(find.text('저장하지 않고 나갈까요?'), findsNothing);
        await renameSlide(tester, '하위 페이지에서 수정');
        await tester.pump();
        expect(saved, isEmpty);
        final save = find.byKey(const ValueKey('slide-save-button'));
        await tester.scrollUntilVisible(
          save,
          400,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(save);
        await tester.pump(const Duration(milliseconds: 400));
        if (id == 'new') {
          expect(find.text('워크아웃 이름이 필요합니다'), findsOneWidget);
          await tester.enterText(
            find.widgetWithText(TextFormField, '저장할 워크아웃 이름'),
            '새 수업',
          );
          await tester.tap(find.text('계속 저장'));
          await tester.pumpAndSettle();
        }
        await tester.pumpAndSettle();
        expect(saved.length, 1);
        expect(saved.single.modules.single.name, '하위 페이지에서 수정');
        expect(find.byKey(const ValueKey('slide-editor-tabs')), findsOneWidget);
        expect(find.text('슬라이드를 저장했습니다.'), findsOneWidget);
        expect(await childGuard.confirm(), isTrue);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('저장하지 않고 나갈까요?'), findsNothing);
        expect(find.byKey(const ValueKey('slide-editor-tabs')), findsNothing);
        await tester.ensureVisible(_slideListCard('하위 페이지에서 수정'));
        await tester.pumpAndSettle();
        expect(_slideListCard('하위 페이지에서 수정'), findsOneWidget);
        expect(find.text('저장됨'), findsOneWidget);
        expect(
          tester
              .widget<TextButton>(
                find.byKey(const ValueKey('workout-save-button')),
              )
              .onPressed,
          isNull,
        );
        if (id == 'w') {
          await tester.tap(find.byTooltip('슬라이드 메뉴').first);
          await tester.pumpAndSettle();
          await tester.tap(find.text('복제'));
          await tester.pumpAndSettle();
          expect(_slideListCard('새 운동 1'), findsOneWidget);
          expect(saved.length, 1);
          Future<void> deleteFirst() async {
            await tester.tap(find.byTooltip('슬라이드 메뉴').first);
            await tester.pumpAndSettle();
            await tester.tap(find.text('삭제'));
            await tester.pumpAndSettle();
          }

          await deleteFirst();
          expect(find.text('슬라이드를 삭제할까요?'), findsOneWidget);
          await tester.tap(find.text('취소'));
          await tester.pumpAndSettle();
          expect(_slideListCard('하위 페이지에서 수정'), findsOneWidget);
          await deleteFirst();
          await tester.tap(find.widgetWithText(FilledButton, '삭제'));
          await tester.pumpAndSettle();
          expect(_slideListCard('하위 페이지에서 수정'), findsNothing);
          expect(_slideListCard('새 운동 1'), findsOneWidget);
          expect(saved.length, 1);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'standby draft preserves image duration through reorder, failure and retry',
    (tester) async {
      final saved = <BrandTemplate>[];
      final guard = ExitGuard();
      final initial = BrandTemplate.initial().copyWith(
        promotionImageUrls: [pixel, pixel],
        promotionDurationMinutes: [1, 3],
      );
      final router = GoRouter(
        initialLocation: '/standby',
        routes: [
          GoRoute(
            path: '/operations',
            builder: (_, _) => const Scaffold(body: Text('운영 목록')),
          ),
          GoRoute(
            path: '/standby',
            builder: (_, _) => StandbySettingsScreen(guard: guard),
            onExit: (_, _) => guard.confirm(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            memoryWorkoutRecovery,
            slideEditorRepositoryProvider.overrideWithValue(
              LocalSlideEditorRepository(SlideEditorLocalDataSource()),
            ),

            brandTemplateProvider.overrideWith((ref) => Stream.value(initial)),
            storeOperationsActionControllerProvider.overrideWith(
              () => _SaveBrand(saved),
            ),
          ],
          child: MaterialApp.router(
            theme: XonTheme.light,
            builder: XonTheme.responsiveBuilder,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await scrollTo(
        tester,
        find.byType(DropdownButtonFormField<StandbyImageFit>),
      );
      await tester.tap(find.byType(DropdownButtonFormField<StandbyImageFit>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('화면 꽉 채우기 (일부 잘릴 수 있음)').last);
      await tester.pumpAndSettle();
      final interval = find.widgetWithText(TextFormField, '이미지 공통 표시 시간 (초)');
      await scrollTo(tester, interval);
      await tester.enterText(interval, '7');
      final secondSwitch = find.byKey(const ValueKey('standby-enabled-1'));
      await scrollTo(tester, secondSwitch);
      await tester.tap(secondSwitch);
      await tester.pumpAndSettle();
      tester
          .widget<ReorderableListView>(find.byType(ReorderableListView))
          .onReorderItem!(0, 1);
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      final save = find.widgetWithText(FilledButton, '저장');
      await tester.scrollUntilVisible(
        save,
        300,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(saved.single.promotionDurationMinutes, [3, 1]);
      expect(saved.single.promotionDurationSeconds, 7);
      expect(saved.single.promotionEnabled, [false, true]);
      expect(saved.single.promotionImageUrls, [pixel, pixel]);
      expect(saved.single.standbyImageFit, StandbyImageFit.cover);
      expect(find.textContaining('변경사항은 유지됩니다'), findsOneWidget);
      final retry = find.widgetWithText(FilledButton, '다시 저장');
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(saved.length, 2);
      expect(find.text('운영 목록'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    80,
    scrollable: find
        .descendant(
          of:
              find
                  .byKey(const ValueKey('workout-slide-list'))
                  .evaluate()
                  .isNotEmpty
              ? find.byKey(const ValueKey('workout-slide-list'))
              : find.byType(ListView).first,
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

class _TestWorkouts extends FixtureWorkoutController {
  @override
  Stream<List<Workout>> fullBuild() async* {
    yield [workout];
  }
}

class _FailedStart extends PlaybackActionController {
  int starts = 0;
  @override
  Future<String?> start({
    required Workout workout,
    required int stepIndex,
    required int durationMs,
    required List<String> targetDeviceIds,
    DisplayPreparationProof? preparationProof,
  }) async {
    starts++;
    state = const AsyncLoading();
    await Future<void>.delayed(Duration.zero);
    state = AsyncError(StateError('연결을 확인해 주세요.'), StackTrace.current);
    return null;
  }
}

class _TestDeviceMode extends DeviceModeController {
  @override
  Future<DeviceMode> build() async => DeviceMode.controller;
}

class _SaveWorkouts extends WorkoutActionController {
  _SaveWorkouts(this.saved);
  final List<Workout> saved;
  @override
  Future<Workout?> save(Workout value) async {
    saved.add(value);
    ref.read(workoutControllerProvider.notifier).upsert(value);
    ref.read(workoutDetailProvider(value.id).notifier).replace(value);
    return value;
  }
}

class _SaveBrand extends StoreOperationsActionController {
  _SaveBrand(this.saved);
  final List<BrandTemplate> saved;
  @override
  Future<bool> saveBrandTemplate(BrandTemplate value) async {
    saved.add(value);
    return saved.length > 1;
  }
}

class _RetryWorkoutSave extends WorkoutActionController {
  _RetryWorkoutSave(this.saved);
  final List<Workout> saved;
  var attempts = 0;
  @override
  Future<Workout?> save(Workout value) async {
    if (attempts++ == 0) {
      state = AsyncError(StateError('저장 실패'), StackTrace.current);
      return null;
    }
    saved.add(value);
    ref.read(workoutControllerProvider.notifier).upsert(value);
    ref.read(workoutDetailProvider(value.id).notifier).replace(value);
    state = const AsyncData('저장했습니다.');
    return value;
  }
}

Future<void> renameSlide(WidgetTester tester, String value) async {
  await tester.tap(find.byKey(const ValueKey('slide-title-button')));
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextFormField, '슬라이드 제목'), value);
  await tester.tap(find.widgetWithText(FilledButton, '변경'));
  await tester.pumpAndSettle();
}

Future<void> renameWorkout(WidgetTester tester, String value) async {
  await tester.tap(find.byKey(const ValueKey('workout-name-button')));
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextFormField, '워크아웃 이름'), value);
  await tester.tap(find.widgetWithText(FilledButton, '변경'));
  await tester.pumpAndSettle();
}

Finder _slideListCard(String name) => find.byWidgetPredicate(
  (widget) => widget is WorkoutSlideListCard && widget.module.name == name,
);
