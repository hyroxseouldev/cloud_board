import 'dart:math';
import 'dart:io' show Platform;

import 'package:cloud_board/src/app/core/services/android_cue_audio.dart';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:cloud_board/src/app/feature/workouts/domain/entities/workout_sound.dart';
import 'package:cloud_board/src/app/feature/workouts/domain/entities/cue_volume.dart';

part 'beep_player.g.dart';

class BeepPlayer {
  BeepPlayer({
    AudioPlayer? player,
    WorkoutSoundSourceCache? soundSources,
    this._previewAllowed,
  }) : _player = player ?? AudioPlayer(),
       _soundSources = soundSources ?? _workoutSoundSources;

  final AudioPlayer _player;
  final bool Function()? _previewAllowed;
  final WorkoutSoundSourceCache _soundSources;
  final Map<(WorkoutSound, bool, int), Source> _sources = {};
  bool _configured = false;
  bool _disposed = false;
  bool _enabled = true;
  int _request = 0;
  Future<void> _pending = Future.value();

  Future<void> play([
    WorkoutSound sound = WorkoutSound.classicBeep,
    double volume = 1,
  ]) => _enqueue(sound, volume, false);

  /// A single short cue, distinct from the longer interval-start sound.
  Future<void> playCountdown(WorkoutSound sound, double volume) =>
      _enqueue(sound, volume, true);

  Future<void> _enqueue(WorkoutSound sound, double volume, bool countdown) {
    if (_disposed || !_enabled || sound == WorkoutSound.silent || volume <= 0) {
      return Future.value();
    }
    final request = ++_request;
    final task = _pending.then((_) async {
      if (_disposed || !_enabled || request != _request) return;
      await _configure();
      if (_disposed || !_enabled || request != _request) return;
      final boost = CueVolume.boost(volume);
      final source = _sources[(sound, countdown, boost)] ??= await _soundSources
          .source(sound, countdown: countdown, boost: boost);
      if (_disposed || !_enabled || request != _request) return;
      await _player.stop();
      if (_disposed || !_enabled || request != _request) return;
      if (_previewAllowed != null) {
        await _player.setPlayerMode(PlayerMode.mediaPlayer);
        await _player.setVolume(volume.clamp(0, 1));
        await _player.setSource(source);
        if (_disposed || !_previewAllowed()) {
          throw StateError('Preview expired');
        }
        await _player.resume();
        return;
      }
      await _player.play(
        source,
        volume: volume.clamp(0, 1),
        mode: PlayerMode.mediaPlayer,
      );
    });
    // Serialize native calls. A failed request must not poison later playback.
    _pending = task.catchError((Object _) {});
    return task;
  }

  Future<void> _configure() async {
    if (!_configured) {
      await _player.setAudioContext(
        AudioContext(
          android: AudioContextAndroid(
            isSpeakerphoneOn: true,
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.notificationEvent,
            audioFocus: _previewAllowed == null
                ? AndroidAudioFocus.gainTransientMayDuck
                : AndroidAudioFocus.none,
          ),
          iOS: AudioContextIOS(
            category: _previewAllowed == null
                ? AVAudioSessionCategory.playback
                : AVAudioSessionCategory.ambient,
            options: _previewAllowed == null
                ? const {AVAudioSessionOptions.duckOthers}
                : const {},
          ),
        ),
      );
      await _player.setReleaseMode(ReleaseMode.stop);
      _configured = true;
    }
  }

  Future<void> stop() {
    ++_request;
    final task = _pending.then((_) async {
      if (!_disposed) await _player.stop();
    });
    _pending = task.catchError((Object _) {});
    return task;
  }

  Future<void> setEnabled(bool enabled) {
    _enabled = enabled;
    return enabled ? Future.value() : stop();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    ++_request;
    // A browser may suspend resume() until a future gesture. Release the
    // dedicated preview player immediately so that gesture cannot play a stale cue.
    if (_previewAllowed == null) await _pending;
    await _player.dispose();
  }
}

@Riverpod(keepAlive: true)
BeepPlayer beepPlayer(Ref ref) {
  final player = BeepPlayer();
  ref.onDispose(() => player.dispose());
  return player;
}

@Riverpod(keepAlive: true)
AndroidCueAudio? androidCueAudio(Ref ref) {
  if (kIsWeb || !Platform.isAndroid) return null;
  final audio = AndroidCueAudio();
  ref.onDispose(() {
    audio.dispose().catchError((Object _) {});
  });
  return audio;
}

Future<void> prepareAndroidCue(
  AndroidCueAudio audio,
  WorkoutSound sound, {
  bool countdown = false,
  int boost = 0,
}) {
  if (sound == WorkoutSound.silent) return Future.value();
  return audio.prepare(
    cueSampleKey(sound, countdown, boost),
    () => _workoutSoundSources.pcm(sound, countdown: countdown, boost: boost),
  );
}

final _workoutSoundSources = WorkoutSoundSourceCache();

String cueSampleKey(WorkoutSound sound, bool countdown, int boost) =>
    '${sound.name}:${countdown ? 'tick' : 'start'}${boost == 0 ? '' : boost}';

/// Preparation and playback share retained WAV bytes on web. AudioCache only
/// retains asset URLs there, so HTTP cache alone cannot guarantee offline cues.
Future<Source> workoutSoundSource(
  WorkoutSound sound, {
  bool countdown = false,
  int boost = 0,
}) => _workoutSoundSources.source(sound, countdown: countdown, boost: boost);

class WorkoutSoundSourceCache {
  WorkoutSoundSourceCache({AssetBundle? bundle, this.web = kIsWeb})
    : _bundle = bundle ?? rootBundle;

  final AssetBundle _bundle;
  final bool web;
  // Two bundled recordings and at most two derived masters of each.
  static const maxAssetBytes = 1024 * 1024;
  final Map<(bool, int), Future<BytesSource>> _recordings = {};

  Future<Source> source(
    WorkoutSound sound, {
    bool countdown = false,
    int boost = 0,
  }) async {
    if (sound != WorkoutSound.videoBeep) {
      return BytesSource(
        await pcm(sound, countdown: countdown, boost: boost),
        mimeType: 'audio/wav',
      );
    }
    final path = countdown
        ? 'sounds/video_beep_tick.wav'
        : 'sounds/video_beep.wav';
    if (!web && boost == 0) return AssetSource(path);
    return _recording(countdown, boost, path);
  }

  Future<Uint8List> pcm(
    WorkoutSound sound, {
    required bool countdown,
    required int boost,
  }) async {
    if (sound != WorkoutSound.videoBeep) {
      return _master(_createWave(sound), boost);
    }
    final path = countdown
        ? 'sounds/video_beep_tick.wav'
        : 'sounds/video_beep.wav';
    return (await _recording(countdown, boost, path)).bytes;
  }

  Future<BytesSource> _recording(bool countdown, int boost, String path) async {
    final key = (countdown, boost);
    final pending = _recordings.putIfAbsent(key, () async {
      if (boost == 0) return _load(path);
      final original = await _recording(countdown, 0, path);
      return BytesSource(_master(original.bytes, boost), mimeType: 'audio/wav');
    });
    try {
      return await pending;
    } catch (_) {
      // A failed preparation must remain failed, but the next attempt may retry.
      if (identical(_recordings[key], pending)) {
        _recordings.remove(key);
      }
      rethrow;
    }
  }

  Future<BytesSource> _load(String path) async {
    final data = await _bundle
        .load('assets/$path')
        .timeout(const Duration(seconds: 10));
    if (data.lengthInBytes < 44 ||
        data.lengthInBytes > maxAssetBytes ||
        data.getUint32(0) != 0x52494646 ||
        data.getUint32(8) != 0x57415645) {
      throw FormatException('Invalid bundled WAV: $path');
    }
    return BytesSource(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      mimeType: 'audio/wav',
    );
  }
}

// A smooth, bounded transfer curve raises RMS even when the original
// recording already reaches full scale. Keep duration, channels, zero
// crossings, RIFF metadata and the untouched legacy samples.
Uint8List _master(Uint8List original, int boost) {
  if (boost == 0) return original;
  if (boost != 1 && boost != 2) throw ArgumentError.value(boost);
  final copy = Uint8List.fromList(original);
  final data = ByteData.sublistView(copy);
  final knee = boost == 1 ? 2.0 : 16.0;
  final scale = .97 * sqrt(1 + knee) * 32767;
  var pcm16 = false;
  for (var chunk = 12; chunk + 8 <= copy.length;) {
    final length = data.getUint32(chunk + 4, Endian.little);
    final start = chunk + 8;
    final end = start + length;
    if (end > copy.length) break;
    final type = data.getUint32(chunk);
    if (type == 0x666d7420 && length >= 16) {
      pcm16 =
          data.getUint16(start, Endian.little) == 1 &&
          data.getUint16(start + 14, Endian.little) == 16;
    }
    if (type == 0x64617461 && pcm16 && length.isEven) {
      for (var offset = start; offset < end; offset += 2) {
        final x = data.getInt16(offset, Endian.little) / 32768;
        data.setInt16(
          offset,
          (scale * x / sqrt(1 + knee * x * x)).round(),
          Endian.little,
        );
      }
      return copy;
    }
    chunk = end + (length & 1);
  }
  throw const FormatException('Expected 16-bit PCM WAV');
}

Uint8List _createWave(WorkoutSound sound) {
  const sampleRate = 44100;
  final durationMs = switch (sound) {
    WorkoutSound.gentleBeep => 160,
    WorkoutSound.doubleBeep => 520,
    WorkoutSound.boxingBell => 720,
    WorkoutSound.longFinish => 1050,
    WorkoutSound.softBell => 620,
    _ => 280,
  };
  final sampleCount = sampleRate * durationMs ~/ 1000;
  final dataLength = sampleCount * 2;
  final bytes = ByteData(44 + dataLength);

  void text(int offset, String value) {
    for (var index = 0; index < value.length; index++) {
      bytes.setUint8(offset + index, value.codeUnitAt(index));
    }
  }

  text(0, 'RIFF');
  bytes.setUint32(4, 36 + dataLength, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, 1, Endian.little);
  bytes.setUint32(24, sampleRate, Endian.little);
  bytes.setUint32(28, sampleRate * 2, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  text(36, 'data');
  bytes.setUint32(40, dataLength, Endian.little);

  for (var index = 0; index < sampleCount; index++) {
    final seconds = index / sampleRate;
    final progress = index / sampleCount;
    final value = _sample(sound, seconds, progress);
    bytes.setInt16(
      44 + index * 2,
      (value.clamp(-1.0, 1.0) * 28000).round(),
      Endian.little,
    );
  }
  return bytes.buffer.asUint8List();
}

double _sample(WorkoutSound sound, double seconds, double progress) {
  double tone(double frequency) => sin(2 * pi * frequency * seconds);
  final fade = sin(pi * progress).clamp(0.0, 1.0);
  switch (sound) {
    case WorkoutSound.videoBeep:
      throw StateError('비프 1은 번들 음원으로 재생해야 합니다.');
    case WorkoutSound.silent:
      return 0;
    case WorkoutSound.gentleBeep:
      return tone(660) * fade * .65;
    case WorkoutSound.classicBeep:
      return tone(1046.5) * fade;
    case WorkoutSound.sharpBeep:
      return (tone(1396.9) * .8 + tone(2093) * .2) * fade;
    case WorkoutSound.lowPulse:
      return tone(440) * pow(1 - progress, 1.4);
    case WorkoutSound.softBell:
      final decay = exp(-4.2 * progress);
      return (tone(659.3) * .72 + tone(1318.5) * .2 + tone(1975.5) * .08) *
          decay;
    case WorkoutSound.boxingBell:
      final attack = min(1.0, seconds * 35);
      final decay = exp(-3.5 * progress);
      return (tone(880) * .55 + tone(1320) * .3 + tone(1760) * .15) *
          attack *
          decay;
    case WorkoutSound.doubleBeep:
      final local = seconds < .2
          ? seconds / .2
          : seconds > .3 && seconds < .5
          ? (seconds - .3) / .2
          : -1.0;
      if (local < 0) return 0;
      return tone(987.8) * sin(pi * local.clamp(0, 1));
    case WorkoutSound.longFinish:
      final frequency = progress < .52 ? 784.0 : 1046.5;
      return tone(frequency) * sin(pi * progress);
  }
}
