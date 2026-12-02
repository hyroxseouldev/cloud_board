@TestOn('browser')
library;

// Real FlutterFire web implementations from the app's dependency graph.
// ignore_for_file: depend_on_referenced_packages
import 'package:cloud_board/src/app/feature/operations/presentation/widgets/account_workout_settings_tab.dart';
import 'package:cloud_board/src/app/feature/workouts/data/datasources/workout_firestore_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/datasources/workout_preferences_data_source.dart';
import 'package:cloud_board/src/app/feature/workouts/data/models/workout_model.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_preferences.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_firestore_web/cloud_firestore_web.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_web/cloud_functions_web.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_web/firebase_auth_web.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_web/firebase_core_web.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_storage_web/firebase_storage_web.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  LiveTestWidgetsFlutterBinding();
  testWidgets(
    'coach saves the center volume in the real settings tab and reads the next lesson',
    (tester) async {
      if (!const bool.fromEnvironment('STA189_LOCAL_EMULATORS'))
        throw StateError('Local demo emulator runner required');
      const owner = 'sta189-chrome-owner',
          project = 'demo-cloudboard-sta189-callable';
      final report = FlutterError.onError;
      FlutterError.onError = (details) {
        // ignore: avoid_print
        print(
          'Cue browser probe: ${details.exceptionAsString()}\n${details.stack}',
        );
        report?.call(details);
      };
      addTearDown(() => FlutterError.onError = report);
      FirebaseCoreWeb.registerWith(webPluginRegistrar);
      FirebaseAuthWeb.registerWith(webPluginRegistrar);
      FirebaseFirestoreWeb.registerWith(webPluginRegistrar);
      FirebaseFunctionsWeb.registerWith(webPluginRegistrar);
      FirebaseStorageWeb.registerWith(webPluginRegistrar);
      webPluginRegistrar.registerMessageHandler();
      final app = await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: 'local-emulator-key',
          appId: '1:1234567890:web:1234567890abcdef',
          messagingSenderId: '1234567890',
          projectId: project,
          authDomain: 'localhost',
          storageBucket: '$project.firebasestorage.app',
        ),
      );
      final auth = FirebaseAuth.instanceFor(app: app);
      await auth.useAuthEmulator('127.0.0.1', 19490);
      final db = FirebaseFirestore.instanceFor(app: app)
        ..useFirestoreEmulator('127.0.0.1', 19480);
      db.settings = const Settings(persistenceEnabled: false);
      final storage = FirebaseStorage.instanceFor(app: app);
      await storage.useStorageEmulator('127.0.0.1', 19499);
      final functions = FirebaseFunctions.instanceFor(
        app: app,
        region: 'asia-northeast3',
      )..useFunctionsEmulator('127.0.0.1', 19401);
      await auth.signInWithEmailAndPassword(
        email: 'sta189-chrome@example.test',
        password: 'local-emulator-only',
      );
      expect(auth.currentUser!.uid, owner);
      final profile = db.doc('users/$owner');
      await profile.set({
        'uid': owner,
        'workoutSettings': const WorkoutPreferences(soundVolume: .4).toJson(),
      });
      final workouts = WorkoutFirestoreDataSource(db, functions: functions);
      final workout = Workout.empty(
        'browser-lesson',
        const WorkoutAuthor(id: owner, displayName: 'Coach', photoUrl: null),
      ).copyWith(name: 'Cue lesson', modules: [WorkoutModule.empty('work')]);
      await workouts.save(owner, WorkoutModel.fromEntity(workout));
      final stored = (await workouts.loadOne(
        owner,
        workout.id,
        requireServer: true,
      ))!.toEntity();
      final fresh = WorkoutPreferencesDataSource(db, storage, auth);
      final slider = find.byKey(const ValueKey('sound-volume'));
      Future<void> until(bool Function() condition) async {
        for (var i = 0; i < 150; i++) {
          await tester.pump(const Duration(milliseconds: 80));
          if (condition()) return;
        }
        fail('UI did not reach expected state');
      }

      Future<void> mount() async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: Scaffold(body: AccountWorkoutSettingsTab()),
            ),
          ),
        );
        await until(() => slider.evaluate().isNotEmpty);
      }

      Future<void> button(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pump();
      }

      Future<void> verifySaved(double expected) async {
        final revision = (await fresh.load(owner, fresh: true))!.revision;
        await button('공통 설정 저장');
        for (var i = 0; i < 80; i++) {
          await tester.pump(const Duration(milliseconds: 80));
          final read = await fresh.load(owner, fresh: true);
          if (read != null && read.revision > revision) {
            expect(read.applyTo(stored).soundVolume, expected);
            return;
          }
        }
        fail('No committed settings revision');
      }

      await mount();
      debugPrint('Cue probe: signed-in settings mounted with legacy gain');
      expect(tester.widget<Slider>(slider).value, .4);
      tester.widget<Slider>(slider).onChanged!(1.2);
      await tester.pump();
      expect(tester.widget<Slider>(slider).value, 1.2);
      await verifySaved(1.2);
      debugPrint(
        'Cue probe: maximum saved and read through a new server query',
      );
      var p = (await profile.get(const GetOptions(source: Source.server)))
          .data()!;
      expect(p['cueBoost'], 2);
      expect(p['workoutSettings']['soundVolume'], 1);
      await tester.pumpWidget(const SizedBox());
      await mount();
      expect(tester.widget<Slider>(slider).value, 1.2);
      await button('신호음 기본값 복원');
      await verifySaved(1);
      debugPrint('Cue probe: restored default and read the saved lesson');
      p = (await profile.get(const GetOptions(source: Source.server))).data()!;
      expect(p.containsKey('cueBoost'), false);
      await tester.pumpWidget(const SizedBox());
      await auth.signOut();
      await app.delete();
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
