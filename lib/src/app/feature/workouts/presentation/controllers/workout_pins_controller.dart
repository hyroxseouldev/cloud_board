import 'package:cloud_board/src/app/core/services/firebase_account_scope.dart';
import 'package:cloud_board/src/app/feature/workouts/data/repositories/workout_pins.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_summary.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final workoutPinsRepositoryProvider = Provider(
  (ref) => WorkoutPins(
    FirebaseFirestore.instance,
    FirebaseFunctions.instanceFor(region: 'asia-northeast3'),
  ),
);

final workoutPinOwnerProvider = Provider<String?>((ref) {
  if (Firebase.apps.isEmpty) return null;
  final user = ref.watch(firebaseAccountUserProvider).unwrapPrevious().value;
  return user == null || user.isAnonymous ? null : user.uid;
});

final pinnedWorkoutsProvider = StreamProvider.autoDispose
    .family<List<WorkoutSummary>, String>(
      (ref, owner) => ref.watch(workoutPinsRepositoryProvider).watch(owner),
    );
