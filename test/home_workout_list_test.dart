import 'package:cloud_board/src/app/feature/workouts/data/repositories/workout_pins.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/workout_pins_controller.dart';

import 'support/home_thumbnail_pump.dart';

import 'package:cloud_board/src/app/feature/workouts/presentation/views/workout_search_screen.dart';
import 'package:cloud_board/src/app/feature/entitlement/data/models/store_entitlement_model.dart';
import 'package:cloud_board/src/app/feature/entitlement/domain/plan_usage.dart';
import 'package:cloud_board/src/app/feature/entitlement/presentation/controllers/entitlement_controller.dart';
import 'package:cloud_board/src/app/feature/entitlement/presentation/controllers/plan_usage_controller.dart';

import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:image/image.dart' as img;
import 'package:cloud_board/src/app/feature/workouts/presentation/services/home_thumbnail_loader.dart';
import 'package:shadcn_ui/shadcn_ui.dart' as shadcn;
import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/home_workout_thumbnail.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/widgets/workout_image.dart';
import 'package:cloud_board/src/app/feature/entitlement/presentation/widgets/plan_usage_notice.dart';

import 'support/ui_layout_evidence.dart';

import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/library_folder_controller.dart';
import 'package:cloud_board/src/app/core/widgets/motion/app_animated_sliver_list.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/workout_list_mode_controller.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/device_pairing_controller.dart';
import 'package:go_router/go_router.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_summary.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_catalog_page.dart';
import 'package:cloud_board/src/app/feature/playback/domain/entities/playback_session.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/playback_session_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/workout_edit_access.dart';
import 'package:cloud_board/src/app/core/theme/app_theme.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';

import 'package:cloud_board/src/app/feature/auth/domain/entities/auth_user.dart';
import 'package:cloud_board/src/app/feature/auth/presentation/controllers/auth_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/repositories/workout_repository.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/usecases/workout_actions.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/controllers/workout_controller.dart';
import 'package:cloud_board/src/app/feature/workouts/presentation/views/workout_list_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  for (final scene in [
    (name: 'home-390', size: const Size(390, 844), scale: 1.0),
    (name: 'home-320', size: const Size(320, 568), scale: 1.0),
    (name: 'home-320-large', size: const Size(320, 568), scale: 2.0),
  ]) {
    testWidgets('home layout evidence ${scene.name}', (tester) async {
      await loadLayoutFonts(tester);
      await tester.runAsync(
        () =>
            (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
                  rootBundle.load(
                    'packages/lucide_icons_flutter/assets/lucide.ttf',
                  ),
                ))
                .load(),
      );
      await _mount(
        tester,
        _CatalogRepository(_homeEvidenceCatalog()),
        size: scene.size,
        textScale: scene.scale,
        folders: ['Stationd'],
      );
      await captureLayout(
        tester,
        find.byKey(const ValueKey('layout-evidence')),
        scene.name,
      );
      if (scene.scale > 1) {
        await tester.drag(
          find.byKey(const ValueKey('workout-scroll')),
          const Offset(0, -550),
        );
        await pumpHomeThumbnails(tester);
        await captureLayout(
          tester,
          find.byKey(const ValueKey('layout-evidence')),
          '${scene.name}-scrolled',
        );
      }
      expect(tester.takeException(), isNull);
    }, skip: layoutEvidenceDirectory.isEmpty);
  }

  testWidgets(
    'home thumbnail requests are visible-only, deduplicated and never load workout details',
    (tester) async {
      final requests = <String>[];
      final cache = HomeThumbnailCache((source, {workoutId, updatedAt}) async {
        requests.add(source);
        return _homeEvidenceBytes();
      });
      addTearDown(cache.dispose);
      final items = _catalog(40)
          .asMap()
          .entries
          .map(
            (entry) => entry.value.copyWith(
              modules: [
                WorkoutModule.empty('slide')
                    .copyWith(imageSource: 'fixture-${entry.key}'),
              ],
            ),
          )
          .toList();
      final repository = _CatalogRepository(items);
      await _mount(tester, repository, thumbnails: cache);
      expect(requests.length, inInclusiveRange(1, 5));
      expect(repository.detailLoads, 0);
      final firstCount = requests.length;
      await tester.pump();
      expect(requests.length, firstCount);
      await tester.drag(
        find.byKey(const ValueKey('workout-scroll')),
        const Offset(0, -450),
      );
      await pumpHomeThumbnails(tester);
      expect(requests.length, greaterThan(firstCount));
      expect(requests.length, lessThan(15));
      expect(requests.toSet().length, requests.length);
      expect(repository.detailLoads, 0);
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [390.0, 1200.0]) {
    testWidgets(
      'home uses safe thumbnail placeholder for unsupported remote media at $width',
      (tester) async {
        final workout = _catalog(1).single.copyWith(
          modules: [
            WorkoutModule.empty('slide').copyWith(
              imageSource: 'https://example.invalid/private-class-media.png',
            ),
          ],
        );
        await _mount(
          tester,
          _CatalogRepository([workout]),
          size: Size(width, 844),
        );
        expect(find.byType(HomeWorkoutThumbnail), findsOneWidget);
        expect(find.byType(WorkoutImage), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('workout-scroll')),
            matching: find.byType(Image),
          ),
          findsNothing,
        );
        expect(find.textContaining('1개 슬라이드'), findsOneWidget);
        expect(
          tester
              .widget<shadcn.ShadButton>(
                find.descendant(
                  of: find.byTooltip('재생'),
                  matching: find.byType(shadcn.ShadButton),
                ),
              )
              .onPressed,
          isNotNull,
        );
        await tester.tap(find.byTooltip('워크아웃 메뉴'));
        await tester.pumpAndSettle();
        for (final label in ['편집', '복사', '삭제']) {
          expect(find.text(label), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('shadcn stays within home and preserves Material navigator', (
    tester,
  ) async {
    await _mount(tester, _CatalogRepository(_catalog(1)));
    final homeContext = tester.element(find.byType(WorkoutListScreen));
    final createContext = tester.element(
      find.byKey(const ValueKey('create-workout')),
    );
    expect(shadcn.ShadTheme.maybeOf(homeContext), isNull);
    expect(shadcn.ShadTheme.maybeOf(createContext), isNotNull);
    expect(Theme.of(createContext), same(Theme.of(homeContext)));
    expect(Navigator.of(createContext), same(Navigator.of(homeContext)));
    expect(find.byType(shadcn.ShadCard), findsOneWidget);
    expect(find.byType(HomeWorkoutThumbnail), findsOneWidget);
    expect(find.byType(shadcn.ShadSelect<String>), findsOneWidget);
  });

  testWidgets('STA-190 evidence class search', (tester) async {
    await loadLayoutFonts(tester);
    await _mount(
      tester,
      _CatalogRepository(_catalog(10)),
      folders: ['Stationd'],
    );
    await tester.tap(find.byTooltip('검색'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('workout-search')), '수업');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await captureLayout(
      tester,
      find.byKey(const ValueKey('layout-evidence')),
      'search-390',
    );
    expect(tester.takeException(), isNull);
  }, skip: layoutEvidenceDirectory.isEmpty);

  for (final scene in uiLayoutScenes) {
    testWidgets(
      'search and home have no usage entry ${scene.size} x${scene.scale}',
      (tester) async {
        await loadLayoutFonts(tester);
        await _mount(
          tester,
          _CatalogRepository(_catalog(10)),
          size: scene.size,
          textScale: scene.scale,
          folders: ['Stationd'],
        );
        addTearDown(tester.view.resetViewInsets);
        final semantics = tester.ensureSemantics();
        try {
          void noUsage() {
            expect(find.byType(PlanUsageNotice), findsNothing);
            expect(find.textContaining('사용량'), findsNothing);
            expect(find.bySemanticsLabel(RegExp('.*사용량.*')), findsNothing);
            expect(tester.takeException(), isNull);
          }

          noUsage();
          await tester.tap(find.byTooltip('검색'));
          await tester.pumpAndSettle();
          final search = find.byKey(const ValueKey('workout-search'));
          await tester.enterText(search, '수업 01');
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('workout-scroll')),
              matching: find.text('수업 01'),
            ),
            findsOneWidget,
          );
          expect(find.text('수업 02'), findsNothing);
          noUsage();
          tester.view.viewInsets = FakeViewPadding(
            bottom: scene.size.height < 540 ? 150 : 300,
          );
          await tester.pumpAndSettle();
          expect(
            tester.widget<shadcn.ShadInput>(search).focusNode!.hasFocus,
            isTrue,
          );
          noUsage();
          tester.view.resetViewInsets();
          await tester.tap(find.byTooltip('검색 지우기'));
          await tester.pumpAndSettle();
          expect(
            tester.widget<shadcn.ShadInput>(search).controller!.text,
            isEmpty,
          );
          await tester.tap(find.byTooltip('뒤로'));
          await tester.pumpAndSettle();
          noUsage();
        } finally {
          semantics.dispose();
        }
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  testWidgets(
    '77 classes are paged on demand, including timestamp ties, back and refresh',
    (tester) async {
      final fixture =
          _catalog(77)
              .map((workout) => workout.copyWith(updatedAt: DateTime(2026)))
              .toList()
            ..sort((a, b) => b.id.compareTo(a.id));
      final repo = _PagedCatalogRepository(
        fixture,
        pageSize: workoutCatalogPageSize,
      );
      await _mount(tester, repo);
      final seen = <String>[];
      for (var page = 0; page < 7; page++) {
        if (page > 0) {
          await tester.tap(find.byTooltip('다음 페이지'));
          await tester.pumpAndSettle();
        }
        final rows = tester
            .widget<AppAnimatedSliverList<WorkoutSummary>>(
              find.byKey(const ValueKey('workout-list')),
            )
            .items;
        expect(rows.length, page == 6 ? 5 : workoutCatalogPageSize);
        seen.addAll(rows.map((row) => row.id));
        expect(repo.loads, page + 1);
      }
      expect(seen, fixture.map((workout) => workout.id));
      expect(find.text('7 / 7'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.chevron_right_rounded),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byTooltip('이전 페이지'));
      await tester.pumpAndSettle();
      expect(find.text('6 / 7'), findsOneWidget);
      expect(repo.loads, 7);
      await tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      expect(find.text('1페이지'), findsOneWidget);
      expect(repo.loads, 8);
      await _openSearch(tester);
      await tester.enterText(find.byType(shadcn.ShadInput), fixture.last.name);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(_title(fixture.last.name), findsOneWidget);
      expect(repo.loads, 14);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pins from page seven lead home, survive refresh, occur once and unpin to original order',
    (tester) async {
      final fixture = _catalog(77);
      final repo = _PagedCatalogRepository(
        fixture,
        pageSize: workoutCatalogPageSize,
      );
      final pins = _Pins(fixture);
      addTearDown(pins.updates.close);
      await _mount(tester, repo, pins: pins);
      List<String> rows() => tester
          .widget<AppAnimatedSliverList<WorkoutSummary>>(
            find.byKey(const ValueKey('workout-list')),
          )
          .items
          .map((s) => s.id)
          .toList();
      Future<void> next() async {
        await tester.tap(find.byTooltip('다음 페이지'));
        await tester.pumpAndSettle();
      }

      Future<void> action(String label, {int index = 0}) async {
        await tester.tap(find.byTooltip('워크아웃 메뉴').at(index));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      for (var i = 0; i < 6; i++) {
        await next();
      }
      expect(rows().first, 'w73');
      await action('홈 상단에 고정');
      expect(rows().first, 'w73');
      expect(find.text('1 / 7'), findsOneWidget);
      await action('홈 상단에 고정', index: 1);
      expect(rows().take(2), ['w1', 'w73']);
      await tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      expect(rows().take(2), ['w1', 'w73']);
      final seen = [...rows()];
      for (var i = 0; i < 6; i++) {
        await next();
        seen.addAll(rows());
      }
      expect(seen.length, 77);
      expect(seen.toSet().length, 77);
      await _openSearch(tester);
      await tester.enterText(find.byType(shadcn.ShadInput), '수업 73');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(rows(), ['w73']);
      await action('홈 고정 해제');
      expect(rows(), ['w73']);
      await tester.tap(find.byTooltip('뒤로'));
      await tester.pumpAndSettle();
      expect(rows().first, 'w73');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'switching centers clears the previous pin list and restores it on return',
    (tester) async {
      final accounts = StreamController<AuthUser?>.broadcast();
      addTearDown(accounts.close);
      AuthUser coach(String owner) =>
          AuthUser(id: owner, email: '', displayName: 'Coach', photoUrl: null);
      Stream<AuthUser?> sessions() async* {
        yield coach('u');
        yield* accounts.stream;
      }

      final catalog = _catalog(2);
      final pins = _Pins(catalog)..stored = [summarizeWorkout(catalog.last)];
      addTearDown(pins.updates.close);
      await _mount(
        tester,
        _CatalogRepository([catalog.first]),
        pins: pins,
        accounts: sessions(),
      );
      final second = find.text(catalog.last.name);
      expect(second, findsOneWidget);
      accounts.add(coach('second-center'));
      await tester.pumpAndSettle();
      expect(second, findsNothing);
      accounts.add(coach('u'));
      await tester.pumpAndSettle();
      expect(second, findsOneWidget);
    },
  );

  for (final count in [10, 100, 500]) {
    testWidgets('folder menu uses metadata without draining $count workouts', (
      tester,
    ) async {
      final items = _catalog(count);
      items[items.length - 1] = items.last.copyWith(folder: '오래된 폴더');
      final repository = _PagedCatalogRepository(items);
      await _mount(tester, repository, folders: ['오래된 폴더']);
      expect(repository.loads, 1);
      await tester.tap(find.byTooltip('폴더 선택'));
      await tester.pumpAndSettle();
      expect(find.text('오래된 폴더'), findsOneWidget);
      expect(repository.loads, 1);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'v5 home keeps row actions accessible and the create action singular',
    (tester) async {
      await _mount(tester, _CatalogRepository(_catalog(1)));
      expect(find.text('수업 만들기'), findsNothing);
      expect(find.byTooltip('수업 만들기'), findsOneWidget);
      expect(find.text('내 수업 1개'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      for (final control in [
        find.byKey(const ValueKey('create-workout')),
        find.byTooltip('재생'),
        find.byTooltip('워크아웃 메뉴'),
      ]) {
        expect(tester.getSize(control).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(control).height, greaterThanOrEqualTo(48));
      }
      await tester.tap(find.byTooltip('워크아웃 메뉴'));
      await tester.pumpAndSettle();
      expect(find.text('편집'), findsOneWidget);
      expect(find.text('복사'), findsOneWidget);
      expect(find.text('삭제'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'scroll loads the next page and search finds the last unrequested page',
    (tester) async {
      final repo = _PagedCatalogRepository(_catalog(60));
      final container = await _mount(tester, repo, continuous: true);
      expect(repo.loads, 1);
      expect(container.read(workoutControllerProvider).requireValue.length, 24);
      final scroll = tester
          .widget<CustomScrollView>(
            find.byKey(const ValueKey('workout-scroll')),
          )
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(repo.loads, 2);
      expect(container.read(workoutControllerProvider).requireValue.length, 48);
      await _openSearch(tester);
      await tester.enterText(find.byType(shadcn.ShadInput), '수업 60');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(repo.loads, 3);
      expect(container.read(workoutControllerProvider).requireValue.length, 60);
      expect(_title('수업 60'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mode selector is hidden by default but can enable both browsing modes',
    (tester) async {
      final container = await _mount(tester, _CatalogRepository(_catalog(25)));
      expect(find.byTooltip('목록 표시 방식'), findsNothing);
      expect(
        find.byKey(const ValueKey('workout-page-indicator')),
        findsOneWidget,
      );
      expect(
        container.read(workoutListModeControllerProvider),
        WorkoutListMode.paged,
      );
      await tester.pumpWidget(const SizedBox.shrink());

      await _mount(
        tester,
        _CatalogRepository(_catalog(25)),
        showModeSelector: true,
        continuous: true,
      );
      await tester.tap(find.byTooltip('목록 표시 방식'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text('페이지 넘기기'),
          matching: find.byType(CheckedPopupMenuItem<WorkoutListMode>),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
      expect(
        tester
            .widget<AppAnimatedSliverList<WorkoutSummary>>(
              find.byKey(const ValueKey('workout-list')),
            )
            .items
            .length,
        12,
      );
      await tester.tap(find.byTooltip('다음 페이지'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      await tester.tap(find.byTooltip('목록 표시 방식'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text('무한 스크롤'),
          matching: find.byType(CheckedPopupMenuItem<WorkoutListMode>),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('workout-page-indicator')),
        findsNothing,
      );
      expect(
        tester
            .widget<AppAnimatedSliverList<WorkoutSummary>>(
              find.byKey(const ValueKey('workout-list')),
            )
            .items
            .length,
        25,
      );
      expect(_title('수업 01').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [const Size(390, 844), const Size(834, 1194)]) {
    testWidgets(
      'paged browsing restores search, resets filters, clamps deleted pages and refreshes at $size',
      (tester) async {
        final repository = _CatalogRepository(_catalog(25));
        final container = await _mount(
          tester,
          repository,
          size: size,
          layout: size.width < 600
              ? HomeWorkoutLayout.list
              : HomeWorkoutLayout.grid,
        );
        container
            .read(workoutListModeControllerProvider.notifier)
            .select(WorkoutListMode.paged);
        await tester.pumpAndSettle();
        expect(find.byTooltip('목록 표시 방식'), findsNothing);
        expect(find.text('1 / 3'), findsOneWidget);
        expect(
          tester
              .widget<IconButton>(
                find.byWidgetPredicate(
                  (w) => w is IconButton && w.tooltip == '이전 페이지',
                ),
              )
              .onPressed,
          isNull,
        );
        await tester.tap(find.byTooltip('다음 페이지'));
        await tester.pumpAndSettle();
        expect(_title('수업 13').hitTestable(), findsOneWidget);
        await _openSearch(tester);
        await tester.enterText(find.byType(shadcn.ShadInput), '수업 25');
        await tester.pumpAndSettle();
        expect(find.text('1 / 1'), findsOneWidget);
        expect(_title('수업 25'), findsOneWidget);
        await tester.tap(find.byTooltip('뒤로'));
        await tester.pumpAndSettle();
        expect(find.text('2 / 3'), findsOneWidget);
        expect(_title('수업 13').hitTestable(), findsOneWidget);
        await _folder(tester, 'Stationd');
        expect(find.text('1 / 2'), findsOneWidget);
        await tester.tap(find.byTooltip('다음 페이지'));
        await tester.pumpAndSettle();
        expect(find.text('2 / 2'), findsOneWidget);
        expect(
          tester
              .widget<IconButton>(
                find.byWidgetPredicate(
                  (w) => w is IconButton && w.tooltip == '다음 페이지',
                ),
              )
              .onPressed,
          isNull,
        );
        container.read(workoutControllerProvider.notifier).remove('w13');
        await tester.pumpAndSettle();
        expect(find.text('1 / 1'), findsOneWidget);
        container
            .read(workoutControllerProvider.notifier)
            .upsert(_catalog(13).last);
        await tester.pumpAndSettle();
        expect(find.text('1 / 2'), findsOneWidget);
        await tester.tap(find.byTooltip('다음 페이지'));
        await tester.pumpAndSettle();
        final refresh = tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
        await tester.pumpAndSettle();
        await refresh;
        expect(find.text('1 / 2'), findsOneWidget);
        expect(repository.loads, 2);
        expect(
          find.descendant(
            of: find.byType(shadcn.ShadSelect<String>),
            matching: find.text('Stationd'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('FAB double tap opens once and preserves plan denial', (
    tester,
  ) async {
    var opened = 0;
    await _mount(
      tester,
      _CatalogRepository(_catalog(1)),
      testCreateRoute: true,
      onCreate: () => opened++,
    );
    final fab = find.byKey(const ValueKey('create-workout'));
    await tester.tap(fab);
    await tester.tap(fab);
    await tester.pumpAndSettle();
    expect(opened, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await _mount(
      tester,
      _CatalogRepository(_catalog(1)),
      testCreateRoute: true,
      planDenied: true,
      onCreate: () => opened++,
    );
    await tester.tap(fab);
    await tester.pumpAndSettle();
    expect(find.text('수업 저장 한도에 도달했어요'), findsOneWidget);
    expect(opened, 1);
    await tester.tap(find.text('계속 편집'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('create-workout')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('floating create opens the workout editor and returns to home', (
    tester,
  ) async {
    await _mount(
      tester,
      _CatalogRepository(_catalog(1)),
      testCreateRoute: true,
    );
    expect(find.byTooltip('메뉴'), findsNothing);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('create-workout')));
    await tester.pumpAndSettle();
    expect(find.text('워크아웃 만들기 목적지'), findsOneWidget);
    GoRouter.of(tester.element(find.text('워크아웃 만들기 목적지'))).pop();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('create-workout')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing search restores folder and continuous scroll position', (
    tester,
  ) async {
    await _mount(tester, _CatalogRepository(_catalog(25)), continuous: true);
    await _folder(tester, 'Stationd');
    await tester.scrollUntilVisible(
      _title('수업 13'),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    final scroll = find.byKey(const ValueKey('workout-scroll'));
    final before = tester.widget<CustomScrollView>(scroll).controller!.offset;
    expect(before, greaterThan(0));
    await _openSearch(tester);
    await tester.enterText(find.byType(shadcn.ShadInput), '수업 01');
    await tester.pumpAndSettle();
    expect(_title('수업 01'), findsOneWidget);
    await tester.tap(find.byTooltip('뒤로'));
    await tester.pumpAndSettle();
    expect(find.byType(shadcn.ShadInput), findsNothing);
    expect(
      tester.widget<CustomScrollView>(scroll).controller!.offset,
      closeTo(before, 1),
    );
    expect(_title('수업 13').hitTestable(), findsOneWidget);
    await tester.drag(scroll, const Offset(0, 2000));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(shadcn.ShadSelect<String>),
        matching: find.text('Stationd'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'list tiles ignore legacy grid and retain thumbnail ratio as the window resizes',
    (tester) async {
      for (final width in [320.0, 390.0, 640.0, 768.0, 834.0, 960.0, 1600.0]) {
        await _mount(
          tester,
          _CatalogRepository(_catalog(1)),
          size: Size(width, 1000),
          textScale: 2,
          layout: HomeWorkoutLayout.grid,
        );
        expect(find.byKey(const ValueKey('workout-list')), findsOneWidget);
        expect(find.byKey(const ValueKey('workout-grid')), findsNothing);
        final thumbnail = tester.getSize(
          find.byKey(const ValueKey('workout-thumbnail-w1')),
        );
        expect(thumbnail.width, lessThan(width));
        expect(thumbnail.width / thumbnail.height, closeTo(16 / 9, .001));
        await tester.ensureVisible(find.byTooltip('재생'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('재생').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets('class commands do not flash a page overlay or reset browsing', (
    tester,
  ) async {
    final commands = _Commands();
    await _mount(tester, _CatalogRepository(_catalog(25)), commands: commands);
    await _openSearch(tester);
    await tester.enterText(find.byType(shadcn.ShadInput), '수업');
    await tester.drag(
      find.byKey(const ValueKey('workout-scroll')),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    final grid = find.byKey(const ValueKey('workout-scroll'));
    final before = tester.widget<CustomScrollView>(grid).controller!.offset;
    final gridElement = tester.element(grid);
    for (final result in [
      const AsyncData<String?>(null),
      AsyncError<String?>(StateError('offline'), StackTrace.current),
    ]) {
      commands.setStatus(const AsyncLoading());
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.ancestor(
          of: grid,
          matching: find.byWidgetPredicate(
            (widget) => widget is AbsorbPointer && widget.absorbing,
          ),
        ),
        findsNothing,
      );
      expect(tester.element(grid), same(gridElement));
      expect(tester.widget<CustomScrollView>(grid).controller!.offset, before);
      expect(
        tester
            .widget<shadcn.ShadInput>(find.byType(shadcn.ShadInput))
            .controller!
            .text,
        '수업',
      );
      commands.setStatus(result);
      await tester.pump();
      expect(tester.element(grid), same(gridElement));
    }
    expect(
      find.byType(SnackBar),
      findsNothing,
      reason: 'The active class shell owns playback feedback, not each page',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'active workout card explains lock; edit/delete disabled and copy allowed',
    (tester) async {
      final workout = _catalog(1).single;
      await _mount(
        tester,
        _CatalogRepository([workout]),
        activeSession: PlaybackSession(
          id: 's',
          ownerId: 'u',
          zoneId: 'main',
          workout: workout,
          status: PlaybackStatus.paused,
          stepIndex: 0,
          remainingMs: 60000,
          anchorServerMs: 0,
          revision: 1,
          updatedByDeviceId: 'controller',
        ),
      );
      await tester.ensureVisible(_title('수업 01'));
      await tester.pumpAndSettle();
      await tester.tap(_title('수업 01'));
      await tester.pumpAndSettle();
      expect(find.text(workoutPlayingEditMessage), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('워크아웃 메뉴'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('워크아웃 메뉴'));
      await tester.pumpAndSettle();
      PopupMenuItem<dynamic> item(String label) =>
          tester.widget<PopupMenuItem<dynamic>>(
            find.ancestor(
              of: find.text(label),
              matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
            ),
          );
      expect(item('편집').enabled, isFalse);
      expect(item('삭제').enabled, isFalse);
      expect(item('복사').enabled, isTrue);
    },
  );

  for (final size in [
    const Size(390, 844),
    const Size(834, 1194),
    const Size(1194, 834),
  ]) {
    testWidgets(
      'continuous lazy scrolling reaches every item and retains filters at $size',
      (tester) async {
        final repository = _CatalogRepository(_catalog(60));
        final container = await _mount(
          tester,
          repository,
          size: size,
          continuous: true,
          layout: size.width < 600
              ? HomeWorkoutLayout.list
              : HomeWorkoutLayout.grid,
        );
        expect(find.byTooltip('다음 페이지'), findsNothing);
        expect(
          find.byKey(const ValueKey('workout-page-indicator')),
          findsNothing,
        );
        expect(
          _title('수업 60'),
          findsNothing,
        ); // Offscreen rows are not built eagerly.
        expect(find.byKey(const ValueKey('workout-list')), findsOneWidget);
        expect(find.byKey(const ValueKey('workout-grid')), findsNothing);
        await tester.scrollUntilVisible(
          _title('수업 60'),
          600,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 30,
        );
        await tester.pumpAndSettle();
        expect(_title('수업 60').hitTestable(), findsOneWidget);
        expect(find.byType(FloatingActionButton), findsOneWidget);
        container.read(workoutControllerProvider.notifier).remove('w60');
        await tester.pumpAndSettle();
        expect(_title('수업 60'), findsNothing);
        await _openSearch(tester);
        await tester.enterText(find.byType(shadcn.ShadInput), '수업 59');
        await tester.pumpAndSettle();
        expect(_title('수업 59').hitTestable(), findsOneWidget);
        expect(find.text('내 수업 1개'), findsOneWidget);
        await tester.tap(find.byTooltip('검색 지우기'));
        await tester.pumpAndSettle();
        await _folder(tester, 'Stationd');
        expect(find.text('내 수업 13개'), findsOneWidget);
        await tester.enterText(find.byType(shadcn.ShadInput), '수업 59');
        await tester.pumpAndSettle();
        expect(find.text('검색 결과가 없습니다.'), findsOneWidget);
        await tester.tap(find.byTooltip('검색 지우기'));
        await tester.pumpAndSettle();
        await _folder(tester, '다른 폴더');
        for (var i = 14; i <= 59; i++) {
          container.read(workoutControllerProvider.notifier).remove('w$i');
        }
        await tester.pumpAndSettle();
        expect(find.text('모든 폴더'), findsOneWidget);
        expect(find.text('내 수업 13개'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'refresh waits for the server, preserves browsing, and coalesces requests',
    (tester) async {
      final repository = _CatalogRepository(_catalog(13));
      final container = await _mount(tester, repository, continuous: true);
      await _folder(tester, 'Stationd');
      await _openSearch(tester);
      await tester.enterText(find.byType(shadcn.ShadInput), '수업');
      await tester.pumpAndSettle();
      final scroll = find.byKey(const ValueKey('workout-scroll'));
      await tester.drag(scroll, const Offset(0, -300));
      await tester.pumpAndSettle();
      final before = tester.widget<CustomScrollView>(scroll).controller!.offset;
      final originalElement = tester.element(scroll);
      repository.gate = Completer<void>();
      repository.server = [
        ...repository.cached,
        _catalog(14).last.copyWith(folder: 'Stationd'),
      ];
      final controller = container.read(workoutControllerProvider.notifier);
      final refresh = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      final duplicate = controller.refresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(repository.loads, 2);
      expect(tester.element(scroll), same(originalElement));
      expect(
        tester.widget<CustomScrollView>(scroll).controller!.offset,
        before,
      );
      repository.gate!.complete();
      await refresh;
      await duplicate;
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<shadcn.ShadInput>(find.byType(shadcn.ShadInput))
            .controller!
            .text,
        '수업',
      );
      expect(
        tester.widget<CustomScrollView>(scroll).controller!.offset,
        before,
      );
      controller.upsert(_catalog(1).single.copyWith(name: '새 제목'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    for (final count in [0, 1]) {
      testWidgets('$kind pull refresh works over the header with $count rows', (
        tester,
      ) async {
        final repository = _CatalogRepository(_catalog(count));
        await _mount(tester, repository);
        // The old fixed header was outside the refresh scrollable.
        final point = tester.getCenter(find.text('내 수업 $count개'));
        final gesture = await tester.startGesture(point, kind: kind);
        await gesture.moveBy(const Offset(0, 340));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(repository.loads, 2);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('desktop web offers an accessible refresh action', (
    tester,
  ) async {
    if (!kIsWeb) return;
    final repository = _CatalogRepository(_catalog(1));
    await _mount(tester, repository, size: const Size(1280, 800));
    await tester.tap(find.byTooltip('새로고침'));
    await tester.pumpAndSettle();
    expect(repository.loads, 2);
    expect(tester.takeException(), isNull);
  });

  for (final emptyCatalog in [true, false]) {
    testWidgets(
      'pull refresh works for ${emptyCatalog ? 'empty catalog' : 'zero search results'}',
      (tester) async {
        final repository = _CatalogRepository(emptyCatalog ? [] : _catalog(1));
        await _mount(tester, repository);
        if (!emptyCatalog) {
          await _openSearch(tester);
          await tester.enterText(find.byType(shadcn.ShadInput), '없는 수업');
          await tester.pumpAndSettle();
        }
        await tester.drag(
          find.byKey(const ValueKey('workout-scroll')),
          const Offset(0, 320),
        );
        await tester.pumpAndSettle();
        expect(repository.loads, 2);
        expect(
          find.byType(FloatingActionButton),
          emptyCatalog ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('failed reload retains the list and the next pull can recover', (
    tester,
  ) async {
    final repository = _CatalogRepository(_catalog(1));
    await _mount(tester, repository);
    repository.fail = true;
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('새로고침하지 못했습니다. 다시 시도해 주세요.'), findsOneWidget);
    expect(_title('수업 01'), findsOneWidget);
    expect(find.text('다시 시도'), findsNothing);
    repository.fail = false;
    await tester.drag(
      find.byKey(const ValueKey('workout-scroll')),
      const Offset(0, 340),
    );
    await tester.pumpAndSettle();
    expect(
      find
          .text('수업 01', findRichText: false)
          .evaluate()
          .where((e) => e.widget is Text)
          .length,
      1,
    );
    expect(find.text('다시 시도'), findsNothing);
    expect(repository.loads, 3);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _folder(WidgetTester tester, String name) async {
  await tester.tap(find.byTooltip('폴더 선택'));
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(
      of: find.byType(shadcn.ShadOption<String>),
      matching: find.text(name),
    ),
  );
  await tester.pumpAndSettle();
}

Future<ProviderContainer> _mount(
  WidgetTester tester,
  _CatalogRepository repository, {
  Size size = const Size(390, 844),
  PlaybackSession? activeSession,
  _Commands? commands,
  bool testCreateRoute = false,
  bool? showModeSelector,
  bool continuous = false,
  double textScale = 1,
  List<String> folders = const [],
  HomeThumbnailCache? thumbnails,
  _Pins? pins,
  Stream<AuthUser?>? accounts,
  bool planDenied = false,
  VoidCallback? onCreate,
  HomeWorkoutLayout layout = HomeWorkoutLayout.list,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const WorkoutListScreen()),
      GoRoute(path: '/search', builder: (_, _) => const WorkoutSearchScreen()),
      GoRoute(
        path: '/editor/new',
        builder: (_, _) {
          onCreate?.call();
          return const Scaffold(body: Text('워크아웃 만들기 목적지'));
        },
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (pins != null) ...[
          workoutPinOwnerProvider.overrideWith(
            (ref) => ref.watch(authStateProvider).unwrapPrevious().value?.id,
          ),
          workoutPinsRepositoryProvider.overrideWithValue(pins),
        ],
        homeWorkoutLayoutProvider.overrideWith(() => _FixtureLayout(layout)),
        if (planDenied) ...[
          planAccessProvider.overrideWith(
            (_) => Stream.value(
              StoreEntitlementModel.fromJson({
                'policyVersion': 'plan-entitlements-v2',
                'status': 'trialing',
                'plan': 'free',
                'validUntilMs': 32503647600000,
                'maxWorkouts': 7,
                'workoutsUnlimited': false,
                'maxSavedSlides': 3,
                'savedSlidesUnlimited': false,
              }).toEntity('u', true, 1000),
            ),
          ),
          planUsageProvider.overrideWith(
            (_) => Stream.value(
              const PlanUsage(
                workoutCount: 7,
                savedSlideCount: 0,
                serverConfirmed: true,
              ),
            ),
          ),
        ],
        if (thumbnails != null)
          homeThumbnailCacheProvider('u').overrideWithValue(thumbnails),
        libraryFoldersProvider.overrideWith((ref) => Stream.value(folders)),
        if (showModeSelector != null)
          workoutListModeSelectorEnabledProvider.overrideWithValue(
            showModeSelector,
          ),
        displayDevicesProvider.overrideWith((ref) => Stream.value([])),
        if (commands != null)
          playbackActionControllerProvider.overrideWith(() => commands),
        activePlaybackSessionProvider.overrideWith(
          (ref) => Stream.value(activeSession),
        ),
        authStateProvider.overrideWith(
          (ref) =>
              accounts ??
              Stream.value(
                const AuthUser(
                  id: 'u',
                  email: '',
                  displayName: 'Coach',
                  photoUrl: null,
                ),
              ),
        ),
        loadWorkoutsProvider.overrideWith(
          (ref) async => LoadWorkouts(repository),
        ),
      ],
      child: MaterialApp.router(
        theme: XonTheme.light,
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: RepaintBoundary(
            key: const ValueKey('layout-evidence'),
            child: XonTheme.responsiveBuilder(context, child),
          ),
        ),
      ),
    ),
  );
  await pumpHomeThumbnails(tester);
  final container = ProviderScope.containerOf(
    tester.element(find.byType(WorkoutListScreen)),
  );
  if (continuous) {
    container
        .read(workoutListModeControllerProvider.notifier)
        .select(WorkoutListMode.continuous);
    await tester.pumpAndSettle();
  }
  if (planDenied) {
    final access = container.listen(planAccessProvider, (_, _) {});
    final usage = container.listen(planUsageProvider, (_, _) {});
    addTearDown(access.close);
    addTearDown(usage.close);
    await tester.pumpAndSettle();
  }
  return container;
}

List<Workout> _catalog(int count) => List.generate(
  count,
  (index) =>
      Workout.empty(
        'w${index + 1}',
        const WorkoutAuthor(id: 'u', displayName: 'Coach', photoUrl: null),
      ).copyWith(
        name: '수업 ${(index + 1).toString().padLeft(2, '0')}',
        folder: index < 13 ? 'Stationd' : '다른 폴더',
        updatedAt: DateTime(2026, 9, 11).subtract(Duration(minutes: index)),
      ),
);

class _CatalogRepository implements WorkoutRepository {
  _CatalogRepository(this.cached);
  final List<Workout> cached;
  List<Workout>? server;
  Completer<void>? gate;
  bool fail = false;
  int loads = 0;
  int detailLoads = 0;
  @override
  Stream<List<WorkoutSummary>> watchSummaries({bool requireServer = false}) =>
      watch().map((items) => items.map(summarizeWorkout).toList());
  @override
  Future<Workout?> loadOne(String id) async {
    detailLoads++;
    return (server ?? cached).where((w) => w.id == id).firstOrNull;
  }

  @override
  Stream<List<Workout>> watch() async* {
    loads++;
    if (fail) throw StateError('offline');
    yield cached;
    if (gate != null) await gate!.future;
    yield server ?? cached;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Pins extends Fake implements WorkoutPins {
  _Pins(this.catalog);
  final List<Workout> catalog;
  final updates = StreamController<List<WorkoutSummary>>.broadcast();
  List<WorkoutSummary> stored = [];
  @override
  Stream<List<WorkoutSummary>> watch(String owner) async* {
    if (owner != 'u') {
      yield const [];
      return;
    }
    yield stored;
    yield* updates.stream;
  }

  @override
  Future<void> set(String owner, String id, bool pinned) async {
    expect(owner, 'u');
    stored = [
      if (pinned) summarizeWorkout(catalog.singleWhere((w) => w.id == id)),
      ...stored.where((s) => s.id != id),
    ];
    updates.add(stored);
  }
}

class _Commands extends PlaybackActionController {
  @override
  AsyncValue<String?> build() => const AsyncData(null);
  void setStatus(AsyncValue<String?> value) => state = value;
}

class _PagedCatalogRepository extends _CatalogRepository
    implements PagedWorkoutCatalog {
  _PagedCatalogRepository(super.cached, {this.pageSize = 24});
  final int pageSize;
  @override
  Stream<WorkoutCatalogPage> watchCatalog({bool requireServer = false}) async* {
    var offset = 0;
    while (offset < cached.length) {
      loads++;
      offset = (offset + pageSize).clamp(0, cached.length);
      yield WorkoutCatalogPage(
        cached.take(offset).map(summarizeWorkout).toList(),
        complete: offset == cached.length,
      );
    }
  }
}

Future<void> _openSearch(WidgetTester tester) async {
  if (find.byType(shadcn.ShadInput).evaluate().isEmpty) {
    await tester.tap(find.byTooltip('검색'));
    await tester.pumpAndSettle();
  }
}

Finder _title(String text) =>
    find.byWidgetPredicate((widget) => widget is Text && widget.data == text);

Uint8List _homeEvidenceBytes() {
  final picture = img.Image(width: 192, height: 108)
    ..clear(img.ColorRgb8(42, 77, 65));
  img.fillRect(
    picture,
    x1: 130,
    y1: 0,
    x2: 191,
    y2: 107,
    color: img.ColorRgb8(160, 184, 148),
  );
  img.drawString(
    picture,
    'MOVE',
    font: img.arial24,
    x: 12,
    y: 30,
    color: img.ColorRgb8(255, 253, 248),
  );
  return img.encodePng(picture);
}

List<Workout> _homeEvidenceCatalog() => _catalog(6)
    .asMap()
    .entries
    .map(
      (entry) => entry.value.copyWith(
        name: ['HYROX 기초 체력', '토요일 팀 워크아웃', '함께하는 서킷'][entry.key % 3],
        modules: [
          WorkoutModule.empty('slide').copyWith(
            workSeconds: 900,
            sets: 1,
            imageSource: entry.key == 1
                ? ''
                : 'data:image/png;base64,${base64Encode(_homeEvidenceBytes())}',
          ),
        ],
      ),
    )
    .toList();

class _FixtureLayout extends HomeWorkoutLayoutController {
  _FixtureLayout(this.initial);
  final HomeWorkoutLayout initial;
  @override
  HomeWorkoutLayout build() => initial;
}
