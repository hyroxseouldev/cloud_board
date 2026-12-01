import 'dart:async';

import 'package:cloud_board/src/app/core/services/display_server_clock.dart';
import 'package:flutter_test/flutter_test.dart';

const connection = (owner: 'owner', device: 'tv', connection: 'first');

void main() {
  testWidgets(
    'healthy SDK stays stable; wall steps correct locally, with stale samples held until fresh evidence',
    (tester) async {
      var wall = 20000, elapsed = 0;
      final clock = DisplayServerClock(
        wallMs: () => wall,
        elapsedMs: () => elapsed,
      );
      final sdk = StreamController<int>();
      final history = <int>[];
      final sub = clock.watch(sdk.stream).listen(history.add);
      final detach = clock.attach(connection);
      sdk.add(3);
      await tester.pump();
      final confirm = clock.beforeHeartbeat(connection, () async => 20013)!;
      elapsed += 20;
      wall += 20;
      await confirm();
      await tester.pump();
      expect(history, [3]);

      // Android changes its wall clock after the socket handshake.
      wall -= 5000;
      await tester.pump(const Duration(seconds: 1));
      expect(history, [3, 5003]);
      elapsed += 300000;
      wall += 300000;
      await tester.pump(const Duration(seconds: 1));
      sdk.add(3); // An identical cached estimate is not a new measurement.
      await tester.pump();
      expect(history.last, 5003);
      sdk.add(5002);
      await tester.pump();
      expect(history.last, 5002);
      await clock.beforeHeartbeat(connection, () async => wall + 6000)!();
      await tester.pump();
      expect(history.last, 6000);

      detach();
      await tester.pump();
      expect(history.last, 5002);
      unawaited(sub.cancel());
      unawaited(sdk.close());
      clock.dispose();
    },
  );

  testWidgets(
    'rejects delayed, stale, failed, and superseded connection samples',
    (tester) async {
      var wall = 20000, elapsed = 0;
      final clock = DisplayServerClock(
        wallMs: () => wall,
        elapsedMs: () => elapsed,
      );
      final history = <int>[];
      final sub = clock.watch(Stream.value(0)).listen(history.add);
      final detach = clock.attach(connection);
      await tester.pump();
      final slow = clock.beforeHeartbeat(connection, () async => wall + 5000)!;
      wall += 1800;
      elapsed += 1800;
      await slow();
      final jump = clock.beforeHeartbeat(connection, () async => wall + 5000)!;
      wall += 1000;
      await jump();
      await clock.beforeHeartbeat(
        connection,
        () async => throw StateError('offline'),
      )!();
      await clock.beforeHeartbeat(connection, () async => null)!();
      await tester.pump();
      expect(history, [0]);

      final obsolete = Completer<int>();
      final pending = clock.beforeHeartbeat(
        connection,
        () => obsolete.future,
      )!();
      final foreground = clock.attach(connection);
      detach(); // Disposing the previous watcher must not invalidate the new one.
      final older = Completer<int>();
      final first = clock.beforeHeartbeat(connection, () => older.future)!();
      await clock.beforeHeartbeat(connection, () async => wall + 5000)!();
      older.complete(wall + 8000);
      await first;
      obsolete.complete(wall + 9000);
      await pending;
      await clock.beforeHeartbeat(connection, () async => wall + 4000)!();
      await tester.pump();
      expect(history, [0, 5000]);

      final afterReconnect = (
        owner: connection.owner,
        device: connection.device,
        connection: 'new',
      );
      final detachNew = clock.attach(afterReconnect);
      foreground();
      expect(clock.beforeHeartbeat(connection, () async => 1), isNull);
      await clock.beforeHeartbeat(afterReconnect, () async => wall - 3000)!();
      await tester.pump();
      expect(history.last, -3000);
      detachNew();
      unawaited(sub.cancel());
      clock.dispose();
    },
  );
}
