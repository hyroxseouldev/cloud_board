import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_board/src/app/feature/workouts/data/models/workout_summary_model.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_summary.dart';

class WorkoutPins {
  const WorkoutPins(this.firestore, this.functions);
  final FirebaseFirestore firestore;
  final FirebaseFunctions functions;

  Stream<List<WorkoutSummary>> watch(String ownerId) => firestore
      .collection('users/$ownerId/workoutPins')
      .orderBy('pinnedAt', descending: true)
      .snapshots()
      .map(
        (page) => [
          for (final doc in page.docs)
            WorkoutSummaryModel.fromJson({...doc.data(), 'id': doc.id})
                .toEntity(),
        ],
      );

  Future<void> set(String ownerId, String id, bool pinned) async {
    await functions.httpsCallable('setWorkoutPin').call({
      'ownerId': ownerId,
      'workoutId': id,
      'pinned': pinned,
    });
  }
}
