import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

typedef DisplayClockBinding = ({
  String owner,
  String device,
  String connection,
});
typedef ConfirmClockSample = Future<void> Function();
typedef BeginClockSample = ConfirmClockSample? Function();
typedef _Sample = ({int stamp, int server, int monotonic, int uncertainty});

final displayServerClockProvider = Provider<DisplayServerClock>((ref) {
  final clock = DisplayServerClock();
  ref.onDispose(clock.dispose);
  return clock;
});

/// A separate, server-confirmed reference for displays. The SDK offset can stay
/// unchanged when Android adjusts its wall clock after establishing the socket.
class DisplayServerClock {
  DisplayServerClock({int Function()? wallMs, int Function()? elapsedMs})
    : wallMs = wallMs ?? (() => DateTime.now().millisecondsSinceEpoch),
      elapsedMs = elapsedMs ?? _monotonicClock();

  static int Function() _monotonicClock() {
    final elapsed = Stopwatch()..start();
    return () => elapsed.elapsedMilliseconds;
  }

  // Bound the error on a write/read bracket before using its midpoint.
  static const _maxRoundTripMs = 1500;
  static const _clockToleranceMs = 100;
  static const _maxSampleAge = Duration(minutes: 4);

  final int Function() wallMs;
  final int Function() elapsedMs;
  final _changes = StreamController<void>.broadcast();
  DisplayClockBinding? _binding;
  Object? _lease;
  _Sample? _sample;
  Timer? _timer;
  int _sequence = 0;
  int _accepted = 0;

  /// Foreground and connection changes invalidate all outstanding reads.
  void Function() attach(DisplayClockBinding binding) {
    final lease = Object();
    _lease = lease;
    _binding = binding;
    _sample = null;
    _changes.add(null);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_sample != null) _changes.add(null);
    });
    return () {
      if (!identical(_lease, lease)) return;
      _lease = null;
      _binding = null;
      _sample = null;
      _timer?.cancel();
      _changes.add(null);
    };
  }

  /// Begin immediately before the actual transaction, after any write queue.
  /// Invoke only after its server ACK. The scalar REST read bypasses SDK cache,
  /// including the SDK's locally estimated ServerValue.timestamp.
  ConfirmClockSample? beforeHeartbeat(
    DisplayClockBinding binding,
    Future<Object?> Function() readServerStamp,
  ) {
    if (_lease == null || _binding != binding) return null;
    final lease = _lease;
    final sequence = ++_sequence;
    final sent = elapsedMs();
    final wall = wallMs();
    return () async {
      if (!identical(_lease, lease) || elapsedMs() - sent > _maxRoundTripMs) {
        return;
      }
      try {
        final stamp = await readServerStamp();
        final received = elapsedMs();
        final rtt = received - sent;
        if (!identical(_lease, lease) ||
            sequence <= _accepted ||
            stamp is! int ||
            stamp <= 0 ||
            rtt < 0 ||
            rtt > _maxRoundTripMs ||
            (wallMs() - wall - rtt).abs() > _clockToleranceMs) {
          return;
        }
        // The write happened between send and read-back. A concurrent update
        // of this connection's heartbeat is inside the same bounds.
        final previous = _sample;
        if (previous != null && stamp <= previous.stamp) return;
        _sample = (
          stamp: stamp,
          server: stamp + rtt ~/ 2,
          monotonic: received,
          uncertainty: (rtt + 1) ~/ 2,
        );
        _accepted = sequence;
        _changes.add(null);
      } catch (_) {
        // A time read cannot fail a confirmed heartbeat or interrupt a class.
      }
    };
  }

  Stream<int> watch(Stream<int> sdkOffsets) => Stream.multi((sink) {
    int? sdk;
    int? published;
    void update({bool newSdkValue = false}) {
      var offset = sdk;
      final sample = _sample;
      if (sample != null) {
        final age = elapsedMs() - sample.monotonic;
        if (age >= 0 && age <= _maxSampleAge.inMilliseconds) {
          final estimate = sample.server + age - wallMs();
          // Preserve the precise SDK offset on healthy displays. Only shift a
          // deadline when disagreement exceeds the measured network uncertainty.
          if (offset == null ||
              (offset - estimate).abs() >
                  sample.uncertainty + _clockToleranceMs) {
            offset =
                published != null &&
                    (estimate - published!).abs() <=
                        sample.uncertainty + _clockToleranceMs
                ? published
                : estimate;
          }
        } else if (!newSdkValue && published != null) {
          // No fresh evidence to revise a running class. A new SDK value or
          // the next successful heartbeat can take over.
          return;
        }
      }
      if (offset != null && offset != published) {
        published = offset;
        sink.add(offset);
      }
    }

    final changes = _changes.stream.listen((_) => update());
    update();
    final raw = sdkOffsets.listen(
      (value) {
        final changed = sdk != value;
        sdk = value;
        update(newSdkValue: changed);
      },
      onError: (Object error, StackTrace stack) {
        if (_sample == null) sink.addError(error, stack);
      },
    );
    sink.onCancel = () async {
      await changes.cancel();
      await raw.cancel();
    };
  });

  void dispose() {
    _lease = null;
    _timer?.cancel();
    unawaited(_changes.close());
  }
}
