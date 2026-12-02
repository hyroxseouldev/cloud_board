import 'package:json_annotation/json_annotation.dart';

import 'package:cloud_board/src/app/feature/workouts/data/models/workout_model.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/cue_volume.dart';
import 'package:cloud_board/src/app/feature/playback/domain/entities/playback_session.dart';

part 'playback_session_model.g.dart';

final _workoutEntities = Expando<Workout>();

@JsonSerializable()
class PlaybackSessionModel {
  const PlaybackSessionModel({
    required this.id,
    required this.ownerId,
    required this.zoneId,
    required this.targetDeviceIds,
    required this.workoutSnapshot,
    required this.status,
    this.briefing = false,
    this.timerCompleted = false,
    this.startDelayMs = 0,
    required this.stepIndex,
    required this.remainingMs,
    required this.anchorServerMs,
    required this.revision,
    required this.updatedByDeviceId,
  });

  final String id;
  final String ownerId;
  @JsonKey(defaultValue: 'main')
  final String zoneId;
  @JsonKey(defaultValue: <String>[])
  final List<String> targetDeviceIds;
  final Map<String, dynamic> workoutSnapshot;
  final String status;
  @JsonKey(defaultValue: false)
  final bool briefing;
  final bool timerCompleted;
  @JsonKey(defaultValue: 0)
  final int startDelayMs;
  final int stepIndex;
  final int remainingMs;
  final int anchorServerMs;
  final int revision;
  final String updatedByDeviceId;

  factory PlaybackSessionModel.fromJson(Map<String, dynamic> json) =>
      _$PlaybackSessionModelFromJson(json);

  Map<String, dynamic> toJson() => _$PlaybackSessionModelToJson(this);

  PlaybackSession toEntity() => PlaybackSession(
    id: id,
    ownerId: ownerId,
    zoneId: zoneId,
    targetDeviceIds: targetDeviceIds,
    workout: _workoutEntities[workoutSnapshot] ??=
        WorkoutModel.fromJson({
          ...workoutSnapshot,
          'modules': [
            for (final module
                in (workoutSnapshot['modules'] as List? ?? const []))
              if (module is Map)
                <String, dynamic>{
                  ...Map<String, dynamic>.from(module),
                  'includeFinalRest': module['includeFinalRest'] ?? false,
                }
              else
                throw const FormatException('수업 슬라이드 데이터가 올바르지 않습니다.'),
          ],
        }).toEntity().copyWith(
          soundVolume: CueVolume.decode(
            (workoutSnapshot['soundVolume'] as num?)?.toDouble() ?? 1,
            workoutSnapshot['cueBoost'],
          ),
        ),
    status: PlaybackStatus.values.firstWhere(
      (value) => value.name == status,
      orElse: () => PlaybackStatus.completed,
    ),
    stepIndex: stepIndex,
    briefing: briefing,
    timerCompleted: timerCompleted,
    startDelayMs: startDelayMs,
    remainingMs: remainingMs,
    anchorServerMs: anchorServerMs,
    revision: revision,
    updatedByDeviceId: updatedByDeviceId,
  );

  factory PlaybackSessionModel.fromWorkout({
    required String id,
    required String ownerId,
    required String zoneId,
    required List<String> targetDeviceIds,
    required Workout workout,
    required int stepIndex,
    required int durationMs,
    required String deviceId,
    bool briefing = false,
  }) {
    final snapshot = playbackWorkoutWire(workout)
      ..['createdAt'] = workout.createdAt.toIso8601String()
      ..['updatedAt'] = workout.updatedAt.toIso8601String();
    return PlaybackSessionModel(
      id: id,
      ownerId: ownerId,
      zoneId: zoneId,
      targetDeviceIds: List.unmodifiable(targetDeviceIds),
      workoutSnapshot: snapshot,
      status: briefing
          ? PlaybackStatus.paused.name
          : PlaybackStatus.playing.name,
      briefing: briefing,
      startDelayMs: briefing ? 0 : workout.countdownSeconds.clamp(0, 60) * 1000,
      stepIndex: stepIndex,
      remainingMs: durationMs,
      anchorServerMs: 0,
      revision: 1,
      updatedByDeviceId: deviceId,
    );
  }
}
