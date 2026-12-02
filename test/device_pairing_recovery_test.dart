import 'package:cloud_board/src/app/feature/device/domain/entities/display_heartbeat_policy.dart';

import 'dart:async';
import 'dart:convert';

import 'package:cloud_board/src/app/feature/device/data/repositories/device_pairing_repository_impl.dart';
import 'package:cloud_board/src/app/feature/device/domain/usecases/device_pairing_actions.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/device_pairing_controller.dart';
import 'package:cloud_board/src/app/feature/device/data/repositories/device_mode_repository_impl.dart';
import 'package:cloud_board/src/app/feature/device/data/repositories/display_preparation_repository_impl.dart';
import 'package:cloud_board/src/app/feature/device/domain/repositories/display_preparation_repository.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_preparation.dart';
import 'package:cloud_board/src/app/feature/device/presentation/hooks/use_display_preparation.dart';
import 'package:cloud_board/src/app/feature/playback/presentation/controllers/playback_session_controller.dart';
import 'package:cloud_board/src/app/core/diagnostics/diagnostics_provider.dart';
import 'package:cloud_board/src/app/core/diagnostics/error_reporter.dart';
import 'package:cloud_board/src/app/core/observability/operation_telemetry.dart';
import 'package:cloud_board/src/app/feature/operations/data/models/store_operations_models.dart';
import 'package:cloud_board/src/app/feature/operations/domain/operation_history.dart';
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'package:cloud_board/src/app/feature/device/data/datasources/device_pairing_realtime_data_source.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// #61's recovery intent is retained through #176's server-owned repair. The
// real authorization/repair rules are exercised by display-recovery-emulator;
// this suite runs the real client source and verifies the callable contract and
// ordering/cancellation without restoring the unsafe direct UID mutation. The
// native callable transport is exercised on VM.
const _callable = BasicMessageChannel<Object?>(
  'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call',
  StandardMessageCodec(),
);

void main() {
  test('heartbeat publishes atomic timing only for its live connection and never resurrects a device', () async {
    final db = _Database();
    const path = 'users/owner/devices/tv';
    const policy = DisplayHeartbeatPolicy(
      revision: 5,
      heartbeatIntervalSeconds: 60,
      noResponseTimeoutSeconds: 180,
    );
    db.device['presenceProtocol'] = 1;
    db.device['currentConnectionId'] = 'current';
    db.device['presence'] = {
      'current': {'online': true, 'lastSeenAtMs': 1},
    };
    db.device['appVersion'] = '2.1.0';
    db.device['appBuild'] = '80';
    await updateDisplayHeartbeat(
      db,
      'owner',
      'tv',
      policy: policy,
      connectionId: 'current',
    );
    expect(db.device['heartbeatPolicy'], {
      ...policy.toJson(),
      'connectionId': 'current',
    });
    expect(
      (db.device['presence'] as Map)['current']['lastSeenAtMs'],
      _Database.serverNow,
    );
    expect(db.device['name'], 'Keep TV name');
    expect(db.device['preferences'], {'volume': .5});
    expect(db.device['appVersion'], '1.1.1');
    expect(db.device['appBuild'], '3');
    // The previous socket cannot overwrite a newer verified TV version
    // while publication of the new socket is still pending.
    db.device['connectionVerification'] = {'connectionId': 'new', 'requestStartedAtMs': 2000};
    db.device['appVersion'] = '2.2.1';
    await updateDisplayHeartbeat(db, 'owner', 'tv', connectionId: 'current');
    expect(db.device['appVersion'], '2.2.1');
    await expectLater(
      updateDisplayHeartbeat(
        db,
        'owner',
        'tv',
        policy: DisplayHeartbeatPolicy.legacy,
        connectionId: 'current',
      ),
      throwsA(
        isA<FirebaseException>().having(
          (e) => e.code,
          'code',
          'failed-precondition',
        ),
      ),
    );
    await expectLater(
      updateDisplayHeartbeat(
        db,
        'owner',
        'tv',
        policy: policy,
        connectionId: 'old',
      ),
      throwsA(
        isA<FirebaseException>().having(
          (e) => e.code,
          'code',
          'failed-precondition',
        ),
      ),
    );
    expect(db.device['heartbeatPolicy']['revision'], 5);
    db.device['presence']['current']['online'] = false;
    await expectLater(
      updateDisplayHeartbeat(
        db,
        'owner',
        'tv',
        policy: policy,
        connectionId: 'current',
      ),
      throwsA(
        isA<FirebaseException>().having(
          (e) => e.code,
          'code',
          'failed-precondition',
        ),
      ),
    );
    expect(db.device['presence']['current']['online'], false);
    db.device['paired'] = false;
    await expectLater(
      updateDisplayHeartbeat(
        db,
        'owner',
        'tv',
        policy: policy,
        connectionId: 'current',
      ),
      throwsA(
        isA<FirebaseException>().having(
          (e) => e.code,
          'code',
          'failed-precondition',
        ),
      ),
    );
    expect(db.device['paired'], false);
    db.write(path, null);
    await expectLater(
      updateDisplayHeartbeat(
        db,
        'owner',
        'tv',
        policy: policy,
        connectionId: 'current',
      ),
      throwsA(
        isA<FirebaseException>().having(
          (e) => e.code,
          'code',
          'failed-precondition',
        ),
      ),
    );
    expect(db.read(path), isNull);
    await db.connection.close();
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  late _Database db;
  // The released client now refreshes auth and reads RTDB through REST before
  // callable repair. Exercise that real reader with an isolated HTTP boundary.
  void testRecovery(String description, WidgetTesterCallback callback) {
    testWidgets(
      description,
      (tester) => http.runWithClient(
        () => callback(tester),
        () => MockClient((request) async {
          expectSync(request.method, 'GET');
          expectSync(request.url.host, 'pairing-recovery.test');
          final path = request.url.path
              .substring(1)
              .replaceFirst(RegExp(r'\.json$'), '');
          return http.Response(jsonEncode(db.read(path)), 200);
        }),
      ),
    );
  }

  late Future<Object?> Function(Map parameters) verify;
  late Future<Object?> Function(Map arguments) invoke;
  final originalFunctions = FirebaseFunctionsPlatform.instance;
  setUpAll(() {
    if (kIsWeb) {
      // Native Pigeon's Int64 encoding is unsupported by dart2js. Keep the
      // native transport contract on VM; replace only that boundary on Chrome.
      FirebaseFunctionsPlatform.instance = _WebFunctions(
        (arguments) => invoke(arguments),
      );
    }
  });
  tearDownAll(() {
    if (kIsWeb) FirebaseFunctionsPlatform.instance = originalFunctions;
  });
  setUp(() {
    const packageChannel = MethodChannel('dev.fluttercommunity.plus/package_info');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(packageChannel, (call) async {
      expectSync(call.method, 'getAll');
      return {'version': '1.1.1', 'buildNumber': '3'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(packageChannel, null));
    PackageInfo.setMockInitialValues(
      appName: 'CloudBoard',
      packageName: 'fixture',
      version: '1.1.1',
      buildNumber: '3',
      buildSignature: '',
    );
    db = _Database();
    verify = (parameters) async {
      // Model only the server response/write boundary. Authorization cases are
      // separately covered by the real Functions/RTDB emulator suite.
      db.device['displayUid'] ??= 'display';
      db.device['connectionVerification'] = {
        'connectionId': parameters['connectionId'],
        'operationId': parameters['operationId'],
        'verifiedAtMs': 1000,
        'protocol': 1,
      };
      return {
        'ownerId': 'owner',
        'deviceId': 'tv',
        'status': 'verified',
        'verifiedAtMs': 1000,
        'recoveryProtocol': 1,
      };
    };
    invoke = (arguments) async {
      expectSync(arguments['functionName'], 'verifyDisplayConnection');
      expectSync(arguments['region'], 'asia-northeast3');
      expectSync(arguments['timeout'], 10000);
      final parameters = arguments['parameters'] as Map;
      expectSync(parameters['deviceId'], 'tv');
      expectSync(parameters['connectionId'], parameters['operationId']);
      db.log.add('verify:${parameters['connectionId']}');
      return verify(parameters);
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<Object?>(_callable, (message) async {
          try {
            return [await invoke((message! as List).single as Map)];
          } on PlatformException catch (error) {
            // Match the native FlutterFire envelope, whose details carry the
            // callable status separately from the Pigeon transport error code.
            return [
              error.code,
              error.message ?? 'Fixture callable failure',
              {
                'code': error.code,
                'message': error.message ?? 'Fixture callable failure',
                'additionalData': error.details,
              },
            ];
          }
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<Object?>(_callable, null);
    unawaited(db.connection.close());
  });

  test('unpair reads the exact device when native get returns an active parent cache', () async {
    db.childGetReturnsParent = true;
    final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
    // Firebase iOS #12168 returns the observed parent collection for a child
    // get(). A value subscription must retain the requested child path.
    final wrongSnapshot = await db.ref('users/owner/devices/tv').get();
    expectSync((wrongSnapshot.value! as Map)['pairingCode'], isNull);
    expectSync((wrongSnapshot.value! as Map)['tv'], isA<Map>());
    db.deviceGetReads = 0;
    final requests = <Map>[];
    invoke = (arguments) async {
      expectSync(arguments['functionName'], 'unpairDisplayConnection');
      expectSync(arguments['region'], 'asia-northeast3');
      expectSync(arguments['timeout'], 15000);
      final parameters = arguments['parameters'] as Map;
      requests.add(parameters);
      expectSync(parameters['deviceId'], 'tv');
      expectSync(parameters['expectedPairingCode'], '123456');
      expectSync(parameters['operationId'], isNotEmpty);
      // The expected generation remains the one read before the callable,
      // even if the record is concurrently paired again before completion.
      db.device['pairingCode'] = '654321';
      return {'unpaired': true, 'deviceId': 'tv'};
    };

    await source.unpair('tv');

    expectSync(requests, hasLength(1));
    expectSync(requests.single['expectedPairingCode'], '123456');
    expectSync(db.deviceGetReads, 0);
    expectSync(db.deviceValueReads, 1);
    expectSync(db.device['pairingCode'], '654321');
    expectSync(db.transactions, isEmpty);
    source.dispose();
  });

  test('unpair of an already removed device remains a no-op', () async {
    db.write('users/owner/devices/tv', null);
    final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
    var callableCount = 0;
    invoke = (arguments) async {
      callableCount++;
      return null;
    };

    await source.unpair('tv');

    expectSync(db.deviceValueReads, 1);
    expectSync(callableCount, 0);
    expectSync(db.transactions, isEmpty);
    source.dispose();
  });

  testRecovery(
    'existing anonymous pairing awaits disconnect registration then server repair before presence',
    (tester) async {
      db.disconnectBarrier = Completer<void>();
      final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
      final pending = source.issue(deviceId: 'local-id');
      await tester.pump();
      expectSync(db.log, [
        'disconnect:users/owner/devices/tv/presence/event-0',
      ]);
      expectSync(db.read('users/owner/devices/tv/displayUid'), isNull);
      db.disconnectBarrier!.complete();
      await tester.pump();
      expectSync(
        db.log.where((entry) => entry.startsWith('verify:')),
        ['verify:event-0'],
        reason:
            'The callable fixture must be reached before awaiting readiness',
      );
      final pairing = await pending;
      expectSync(pairing.deviceId, 'tv');
      expectSync(db.log, [
        'disconnect:users/owner/devices/tv/presence/event-0',
        'verify:event-0',
        'transaction:users/owner/devices/tv',
        'disconnect:users/owner/operations/events/event-0-offline',
        'set:users/owner/operations/events/event-0-online',
      ]);
      expectSync(db.device['displayUid'], 'display');
      expectSync(db.device['name'], 'Keep TV name');
      expectSync(db.device['preferences'], {'volume': .5});
      expectSync(db.device['preparationProtocol'], 2);
      expectSync(db.device['imageUsageProtocol'], 1);
      expectSync(db.device['mediaLeaseProtocol'], 1);
      expectSync(db.device['classAdmissionProtocol'], 1);
      expectSync(db.device['currentConnectionId'], 'event-0');
      expectSync(db.device['pendingOfflineEventKey'], 'event-0-offline');
      final online =
          db.read('users/owner/operations/events/event-0-online')! as Map;
      expectSync(online['type'], 'device_online');
      expectSync(online['connectionId'], 'event-0');
      expectSync(online['occurredAtMs'], _Database.serverNow);
      expectSync(online['deviceName'], 'Keep TV name');
      expectSync(online['recoveryOfEventId'], isNull);
      expectSync(
        db.read('users/owner/operations/events/event-0-offline'),
        isNull,
      );
      expectSync(db.read('displayAccess/display'), {
        'ownerId': 'owner',
        'deviceId': 'tv',
        'pairingCode': '123456',
      });
      await source.issue(deviceId: 'local-id');
      expectSync(
        db.log.where((line) => line.startsWith('verify:')),
        hasLength(1),
      );
      expectSync(db.transactions, ['users/owner/devices/tv']);
      source.dispose();
    },
  );

  testRecovery(
    'a failed presence publish retries with new server verification without replacing identity',
    (tester) async {
      db.failPublishOnce = true;
      final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
      final pending = source.issue(deviceId: 'tv');
      await tester.pump();
      expectSync(db.device['displayUid'], 'display');
      expectSync(db.operationDisconnects, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      await pending;
      expectSync(db.log.where((line) => line.startsWith('verify:')), [
        'verify:event-0',
        'verify:event-1',
      ]);
      expectSync(db.device['pairingCode'], '123456');
      expectSync(db.device['currentConnectionId'], 'event-1');
      expectSync(db.operationDisconnects.keys, [
        'users/owner/operations/events/event-1-offline',
      ]);
      expectSync(
        db.transactions.where((path) => path.endsWith('/displayUid')),
        isEmpty,
      );
      source.dispose();
    },
  );

  testRecovery(
    'reconnect records recovery even before the old disconnect arrives',
    (tester) async {
      final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
      final pending = source.issue(deviceId: 'tv');
      await tester.pump();
      await pending;
      final oldDisconnect = {
        ...db.presenceDisconnects,
        ...db.operationDisconnects,
      };
      db.connection.add(false);
      await tester.pump();
      expectSync(
        db.read('users/owner/devices/tv/presence/event-0/online'),
        isTrue,
        reason: 'The previous socket has not delivered its disconnect yet',
      );
      db.connection.add(true);
      await tester.pump();
      expectSync(db.device['currentConnectionId'], 'event-1');
      expectSync(db.log.where((line) => line.startsWith('verify:')), [
        'verify:event-0',
        'verify:event-1',
      ]);
      expectSync(db.device['displayUid'], 'display');
      expectSync(db.device['pairingCode'], '123456');
      expectSync(
        db.log,
        containsAllInOrder([
          'disconnect:users/owner/devices/tv/presence/event-1',
          'verify:event-1',
          'transaction:users/owner/devices/tv',
          'disconnect:users/owner/operations/events/event-1-offline',
          'cancel:users/owner/operations/events/event-0-offline',
          'set:users/owner/operations/events/event-1-online',
        ]),
      );
      expectSync(db.operationDisconnects.keys, [
        'users/owner/operations/events/event-1-offline',
      ]);
      final online =
          db.read('users/owner/operations/events/event-1-online')! as Map;
      expectSync(online['connectionId'], 'event-1');
      expectSync(online['recoveryOfEventId'], 'event-0-offline');
      expectSync(online['incidentId'], 'event-0-offline');
      // The old socket may already have queued its disconnect before its hook
      // was cancelled. Deliver that payload after the new connection is ready.
      oldDisconnect.forEach(db.write);
      expectSync(
        db.read('users/owner/devices/tv/presence/event-0/online'),
        isFalse,
      );
      expectSync(
        db.read('users/owner/devices/tv/presence/event-1/online'),
        isTrue,
      );
      expectSync(db.device['currentConnectionId'], 'event-1');
      expectSync(db.device['online'], isTrue);
      expectSync(db.device['pendingOfflineEventKey'], 'event-1-offline');
      expectSync(
        (db.device['connectionVerification'] as Map)['connectionId'],
        'event-1',
      );
      expectSync(
        db.read('users/owner/operations/events/event-0-offline/connectionId'),
        'event-0',
      );
      expectSync(
        db.read('users/owner/operations/events/event-1-offline'),
        isNull,
      );
      // Match the JSON transport's nested string-keyed maps before decoding.
      final events = jsonDecode(
        jsonEncode(db.read('users/owner/operations/events')),
      ) as Map<String, dynamic>;
      final incident = buildOperationIncidents(
        events.values.map(
          (value) =>
              OperationEventModel.fromJson(value as Map<String, dynamic>)
                  .toEntity(),
        ),
      ).single;
      expectSync(incident.event.id, 'event-0-offline');
      expectSync(incident.recovery?.id, 'event-1-online');
      expectSync(incident.recoveryLabel, '복구 확인');
      await source.issue(deviceId: 'tv');
      expectSync(
        db.log.where(
          (entry) =>
              entry == 'set:users/owner/operations/events/event-1-online',
        ),
        hasLength(1),
        reason: 'Reusing a ready connection must not duplicate its event',
      );
      source.dispose();
    },
  );

  testRecovery(
    'delayed failed offline telemetry does not block or retry verified presence',
    (tester) async {
      db.failOfflineEvent = true;
      db.operationDisconnectBarrier = Completer<void>();
      final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
      final pending = source.issue(deviceId: 'tv');
      var ready = false;
      unawaited(pending.then((_) => ready = true));
      await tester.pump();
      expectSync(ready, isTrue, reason: 'Telemetry cannot delay TV readiness');
      expectSync((await pending).deviceId, 'tv');
      expectSync(db.device['currentConnectionId'], 'event-0');
      expectSync(db.device['online'], isTrue);
      expectSync(db.operationDisconnects, isEmpty);
      expectSync(db.read('users/owner/operations/events'), isNull);
      expectSync(db.log, [
        'disconnect:users/owner/devices/tv/presence/event-0',
        'verify:event-0',
        'transaction:users/owner/devices/tv',
        'disconnect-attempt:users/owner/operations/events/event-0-offline',
      ]);

      db.operationDisconnectBarrier!.complete();
      await tester.pump();
      expectSync(db.failedOperationDisconnects, {
        'users/owner/operations/events/event-0-offline',
      });
      expectSync(db.operationDisconnects, isEmpty);
      // Publication reserves the event ID; it is not proof of hook success.
      expectSync(db.device['pendingOfflineEventKey'], 'event-0-offline');
      expectSync(
        db.read('users/owner/operations/events/event-0-online/connectionId'),
        'event-0',
      );
      await tester.pump(const Duration(seconds: 8));
      expectSync(db.log.where((entry) => entry.startsWith('verify:')), [
        'verify:event-0',
      ]);
      expectSync(db.transactions, ['users/owner/devices/tv']);
      source.dispose();
    },
  );

  testRecovery(
    'initial readiness emission joins unpaired code issuance before the access read completes',
    (tester) async {
      db.write('displayAccess/display', {'deviceId': 'tv'});
      db.write('users/owner/devices', <String, Object?>{});
      db.accessReadBarrier = Completer<void>();
      final fixture = _ReadinessFixture(db);
      final listener = fixture.container.listen(
        devicePairingControllerProvider,
        (_, _) {},
      );
      await tester.pumpAndSettle();
      expect(fixture.state.isLoading, isTrue);
      expect(
        db.accessReads,
        1,
        reason: 'initial Loading→idle rebuild joins the same issue flight',
      );
      db.accessReadBarrier!.complete();
      await tester.pumpAndSettle();
      expect(
        fixture.state.hasValue &&
            !fixture.state.isLoading &&
            !fixture.state.hasError,
        isTrue,
      );
      final code = fixture.state.value.code as String;
      expect(
        db.transactions.where((path) => path.startsWith('pairingCodes/')),
        ['pairingCodes/$code'],
      );
      expect(db.accessWrites, 1);
      expect((db.read('displayAccess/display') as Map)['pairingCode'], code);
      expect(db.log.where((entry) => entry.startsWith('verify:')), isEmpty);
      expect(db.operationDisconnects, isEmpty);
      expect(db.read('users/owner/operations/events'), isNull);
      listener.close();
      await fixture.close(tester);
    },
  );

  testRecovery(
    'current connection verification and publish gate real controller preparation after reconnect',
    (tester) async {
      final fixture = _ReadinessFixture(db);
      await fixture.mount(tester);
      expect(fixture.state.hasValue, isTrue);
      expect(fixture.preparation.subscriptions, 1);
      expect(fixture.preparation.heartbeats, 1);
      expect(db.log.where((e) => e.startsWith('verify:')), hasLength(1));
      final verified = verify;
      final gate = Completer<void>();
      db.publishBarrier = Completer<void>();
      verify = (parameters) async {
        await gate.future;
        return verified(parameters);
      };
      db.connection.add(false);
      await tester.pumpAndSettle();
      expect(fixture.state.isLoading, isTrue);
      db.connection.add(true);
      await tester.pumpAndSettle();
      expect(fixture.state.isLoading, isTrue);
      expect(fixture.preparation.subscriptions, 1);
      expect(fixture.preparation.heartbeats, 1);
      expect(db.operationDisconnects.keys, [
        'users/owner/operations/events/event-0-offline',
      ]);
      gate.complete();
      await tester.pumpAndSettle();
      expect(
        fixture.state.isLoading,
        isTrue,
        reason: 'verification alone cannot bypass presence publish',
      );
      expect(fixture.preparation.heartbeats, 1);
      expect(
        db.operationDisconnects.keys,
        ['users/owner/operations/events/event-0-offline'],
        reason: 'operations hooks also wait for verified presence publication',
      );
      db.publishBarrier!.complete();
      await tester.pumpAndSettle();
      expect(
        fixture.state.hasValue &&
            !fixture.state.isLoading &&
            !fixture.state.hasError,
        isTrue,
      );
      expect(fixture.preparation.subscriptions, 2);
      expect(fixture.preparation.heartbeats, 2);
      expect(db.operationDisconnects.keys, [
        'users/owner/operations/events/event-1-offline',
      ]);
      expect(
        db.log.where((e) => e.startsWith('verify:')),
        hasLength(2),
        reason: 'controller rebuilds must join one coordinator',
      );
      await fixture.close(tester);
    },
  );

  for (final manual in [false, true]) {
    testRecovery(
      'reconnect permission denial stays blocked until ${manual ? 'explicit refresh' : 'a new connection'}',
      (tester) async {
        final fixture = _ReadinessFixture(db);
        await fixture.mount(tester);
        final verified = verify;
        verify = (_) async => throw PlatformException(
          code: 'permission-denied',
          message: 'private failure',
        );
        db.connection.add(false);
        await tester.pumpAndSettle();
        db.connection.add(true);
        await tester.pumpAndSettle();
        expect(fixture.state.hasError, isTrue);
        expect(fixture.preparation.subscriptions, 1);
        expect(fixture.preparation.heartbeats, 1);
        expect(
          fixture.diagnostics.events.single.context['action'],
          'pairing.verify',
        );
        expect(
          fixture.diagnostics.events.single.context['firebaseCode'],
          'permission-denied',
        );
        await tester.pump(const Duration(seconds: 40));
        await tester.pumpAndSettle();
        expect(db.log.where((e) => e.startsWith('verify:')), hasLength(2));
        expect(fixture.state.hasError, isTrue);
        verify = verified;
        if (manual) {
          unawaited(
            fixture.container
                .read(devicePairingControllerProvider.notifier)
                .refresh(),
          );
        } else {
          db.connection.add(false);
          await tester.pumpAndSettle();
          db.connection.add(true);
        }
        await tester.pumpAndSettle();
        expect(
          fixture.state.hasValue &&
              !fixture.state.isLoading &&
              !fixture.state.hasError,
          isTrue,
        );
        expect(fixture.preparation.subscriptions, 2);
        expect(fixture.preparation.heartbeats, 2);
        expect(db.log.where((e) => e.startsWith('verify:')), hasLength(3));
        await fixture.close(tester);
      },
    );
  }

  testRecovery(
    'stale reconnect success cannot unblock a newer connection verification',
    (tester) async {
      final fixture = _ReadinessFixture(db);
      await fixture.mount(tester);
      final verified = verify;
      final old = Completer<void>(), current = Completer<void>();
      verify = (parameters) async {
        await (parameters['connectionId'] == 'event-1'
            ? old.future
            : current.future);
        return verified(parameters);
      };
      db.connection.add(false);
      await tester.pumpAndSettle();
      db.connection.add(true);
      await tester.pumpAndSettle();
      db.connection.add(false);
      await tester.pumpAndSettle();
      db.connection.add(true);
      await tester.pumpAndSettle();
      old.complete();
      await tester.pumpAndSettle();
      expect(fixture.state.isLoading, isTrue);
      expect(fixture.preparation.subscriptions, 1);
      expect(fixture.preparation.heartbeats, 1);
      expect(db.device['currentConnectionId'], 'event-0');
      current.complete();
      await tester.pumpAndSettle();
      expect(
        fixture.state.hasValue &&
            !fixture.state.isLoading &&
            !fixture.state.hasError,
        isTrue,
      );
      expect(db.device['currentConnectionId'], 'event-2');
      expect(fixture.preparation.subscriptions, 2);
      expect(fixture.preparation.heartbeats, 2);
      await fixture.close(tester);
    },
  );

  testRecovery(
    'reconnect transport retry exhaustion remains blocked without an automatic controller restart',
    (tester) async {
      final fixture = _ReadinessFixture(db);
      await fixture.mount(tester);
      verify = (_) async => throw PlatformException(code: 'unavailable');
      db.connection.add(false);
      await tester.pumpAndSettle();
      db.connection.add(true);
      await tester.pumpAndSettle();
      for (final seconds in [1, 2, 4, 8, 16]) {
        await tester.pump(Duration(seconds: seconds));
        await tester.pumpAndSettle();
      }
      expect(fixture.state.hasError, isTrue);
      expect(db.log.where((e) => e.startsWith('verify:')), hasLength(7));
      await tester.pump(const Duration(seconds: 40));
      await tester.pumpAndSettle();
      expect(db.log.where((e) => e.startsWith('verify:')), hasLength(7));
      expect(fixture.preparation.subscriptions, 1);
      expect(fixture.preparation.heartbeats, 1);
      await fixture.close(tester);
    },
  );

  testRecovery(
    'server denial cannot publish presence or replace a foreign UID',
    (tester) async {
      db.device['displayUid'] = 'another-display';
      final before = Map<String, Object?>.from(db.device);
      verify = (_) async => throw PlatformException(
        code: 'failed-precondition',
        details: {'code': 'connection_conflict'},
      );
      final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
      final failure = expectLater(
        source.issue(deviceId: 'tv'),
        throwsA(isA<TimeoutException>()),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));
      await failure;
      expectSync(db.device, before);
      expectSync(db.transactions, isEmpty);
      expectSync(db.operationDisconnects, isEmpty);
      expectSync(db.read('users/owner/operations/events'), isNull);
      source.dispose();
    },
  );

  testRecovery('removal after server verification never recreates the TV', (
    tester,
  ) async {
    db.removeBeforePublish = true;
    final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
    final failure = expectLater(
      source.issue(deviceId: 'tv'),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump();
    // Remaining server attempts also reject the deleted registration.
    verify = (_) async => throw PlatformException(
      code: 'failed-precondition',
      details: {'code': 'device_unpaired'},
    );
    await tester.pump(const Duration(seconds: 20));
    await failure;
    expectSync(db.read('users/owner/devices/tv'), isNull);
    expectSync(db.operationDisconnects, isEmpty);
    expectSync(db.read('users/owner/operations/events'), isNull);
    expectSync(
      db.transactions.where((path) => path.endsWith('/displayUid')),
      isEmpty,
    );
    source.dispose();
  });

  testRecovery(
    'late server response after account disposal cannot publish online',
    (tester) async {
      final response = Completer<Object?>();
      verify = (_) => response.future;
      final source = DevicePairingRealtimeDataSource(db, _Auth(), 'owner');
      final failure = expectLater(
        source.issue(deviceId: 'tv'),
        throwsStateError,
      );
      await tester.pump();
      source.dispose();
      response.complete({'status': 'verified'});
      await tester.pump(const Duration(seconds: 20));
      await failure;
      expectSync(db.transactions, isEmpty);
      expectSync(db.device['displayUid'], isNull);
      expectSync(db.operationDisconnects, isEmpty);
      expectSync(db.read('users/owner/operations/events'), isNull);
    },
  );
}

class _WebFunctions extends FirebaseFunctionsPlatform {
  _WebFunctions(this.invoke, {FirebaseApp? app, String region = 'us-central1'})
    : super(app, region);

  final Future<Object?> Function(Map arguments) invoke;

  @override
  FirebaseFunctionsPlatform delegateFor({
    FirebaseApp? app,
    required String region,
  }) {
    return _WebFunctions(invoke, app: app, region: region);
  }

  @override
  HttpsCallablePlatform httpsCallable(
    String? origin,
    String name,
    HttpsCallableOptions options,
  ) => _WebCallable(this, origin, name, options, invoke);
}

class _WebCallable extends HttpsCallablePlatform {
  _WebCallable(
    FirebaseFunctionsPlatform functions,
    String? origin,
    String name,
    HttpsCallableOptions options,
    this.invoke,
  ) : super(functions, origin, name, options, null);

  final Future<Object?> Function(Map arguments) invoke;

  @override
  Future<Object?> call([Object? parameters]) async {
    try {
      return await invoke({
        'functionName': name,
        'region': functions.region,
        'timeout': options.timeout.inMilliseconds,
        'parameters': parameters,
      });
    } on PlatformException catch (error) {
      throw FirebaseFunctionsException(
        code: error.code,
        message: error.message ?? 'Fixture callable failure',
        details: error.details,
      );
    }
  }
}

class _Auth extends Fake implements FirebaseAuth {
  @override
  User get currentUser => _User();
  @override
  FirebaseApp get app => _App();
}

class _App extends Fake implements FirebaseApp {
  @override
  String get name => 'pairing-recovery-fixture';
  @override
  FirebaseOptions get options => const FirebaseOptions(
    apiKey: 'fixture',
    appId: 'fixture',
    messagingSenderId: 'fixture',
    projectId: 'fixture',
  );
}

class _User extends Fake implements User {
  @override
  String get uid => 'display';
  @override
  bool get isAnonymous => true;
  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async =>
      'fixture-token';
}

class _Database extends Fake implements FirebaseDatabase {
  static const serverNow = 1000;
  @override
  String get databaseURL => 'https://pairing-recovery.test';
  final Map<String, Object?> root = {
    'displayAccess': <String, Object?>{
      'display': <String, Object?>{
        'ownerId': 'owner',
        'deviceId': 'tv',
        'pairingCode': '123456',
      },
    },
    'users': <String, Object?>{
      'owner': <String, Object?>{
        'devices': <String, Object?>{
          'tv': <String, Object?>{
            'id': 'tv',
            'mode': 'display',
            'paired': true,
            'pairingCode': '123456',
            'online': false,
            'lastSeenAtMs': 1,
            'name': 'Keep TV name',
            'preferences': {'volume': .5},
          },
        },
      },
    },
  };
  final connection = StreamController<bool>.broadcast();
  final log = <String>[], transactions = <String>[];
  final presenceDisconnects = <String, Object?>{};
  final operationDisconnects = <String, Object?>{};
  final failedOperationDisconnects = <String>{};
  Completer<void>? disconnectBarrier, publishBarrier, accessReadBarrier;
  Completer<void>? operationDisconnectBarrier;
  int accessReads = 0, accessWrites = 0;
  int deviceGetReads = 0, deviceValueReads = 0;
  bool childGetReturnsParent = false;
  bool failPublishOnce = false, removeBeforePublish = false;
  bool failOfflineEvent = false;
  int serial = 0;
  Map get device => read('users/owner/devices/tv')! as Map;
  Object? read(String path) {
    Object? value = root;
    for (final key in path.split('/').where((key) => key.isNotEmpty)) {
      value = value is Map ? value[key] : null;
    }
    return value;
  }

  void write(String path, Object? value) {
    final keys = path.split('/');
    Map node = root;
    for (final key in keys.take(keys.length - 1)) {
      node = (node[key] ??= <String, Object?>{}) as Map;
    }
    if (value == null) {
      node.remove(keys.last);
    } else {
      node[keys.last] = _resolveServerValues(value);
    }
  }

  Object? _resolveServerValues(Object? value) {
    if (value is Map) {
      if (value.length == 1 && value['.sv'] == 'timestamp') return serverNow;
      return {
        for (final entry in value.entries)
          entry.key: _resolveServerValues(entry.value),
      };
    }
    if (value is List) return value.map(_resolveServerValues).toList();
    return value;
  }

  @override
  DatabaseReference ref([String? path]) => _Reference(this, path ?? '');
}

class _Reference extends Fake implements DatabaseReference {
  _Reference(this.db, this.path);
  final _Database db;
  @override
  final String path;
  @override
  String get key => path.split('/').last;
  @override
  DatabaseReference child(String path) => _Reference(db, '${this.path}/$path');
  @override
  DatabaseReference push() => child('event-${db.serial++}');
  @override
  Future<DataSnapshot> get() async {
    if (path == 'displayAccess/display') {
      db.accessReads++;
      await db.accessReadBarrier?.future;
    }
    if (path == 'users/owner/devices/tv') {
      db.deviceGetReads++;
      if (db.childGetReturnsParent) {
        return _Snapshot(db.read('users/owner/devices'));
      }
    }
    return _Snapshot(db.read(path));
  }

  @override
  Future<DatabaseEvent> once([
    DatabaseEventType eventType = DatabaseEventType.value,
  ]) => onValue.first;

  @override
  Future<void> set(Object? value) async {
    if (path == 'displayAccess/display') {
      db.accessWrites++;
    } else if (path == 'users/owner/displayVersionChecks/tv/report') {
      final report = value! as Map;
      expectSync(report['connectionId'], db.device['currentConnectionId']);
      expectSync(report['requestId'], 'connected');
      expectSync(report['confirmedAtMs'], ServerValue.timestamp);
    } else {
      expectSync(path, startsWith('users/owner/operations/events/'));
      final event = value! as Map;
      expectSync(event['type'], 'device_online');
      expectSync(event['deviceId'], 'tv');
      expectSync(event['connectionId'], db.device['currentConnectionId']);
      expectSync(event['id'], key);
      expectSync(event['eventId'], key);
      final offlinePath =
          'users/owner/operations/events/${event['connectionId']}-offline';
      expectSync(
        db.operationDisconnects.containsKey(offlinePath),
        !db.failedOperationDisconnects.contains(offlinePath),
      );
      db.log.add('set:$path');
    }
    db.write(path, value);
  }

  @override
  Stream<DatabaseEvent> get onValue => Stream.multi((sink) {
    if (path == 'users/owner/devices/tv') {
      db.deviceValueReads++;
      sink.add(_Event(db.read(path)));
      sink.close();
      return;
    }
    if (path == 'users/owner/displayVersionChecks/tv') {
      sink.add(_Event(db.read(path)));
      sink.close();
      return;
    }
    expectSync(path, '.info/connected');
    sink.add(_Event(true));
    final sub = db.connection.stream.listen((value) => sink.add(_Event(value)));
    sink.onCancel = sub.cancel;
  });
  @override
  OnDisconnect onDisconnect() => _Disconnect(db, path);
  @override
  Future<TransactionResult> runTransaction(
    TransactionHandler handler, {
    bool applyLocally = true,
  }) async {
    db.transactions.add(path);
    db.log.add('transaction:$path');
    if (path.startsWith('pairingCodes/')) {
      final transaction = handler(db.read(path));
      if (!transaction.aborted) db.write(path, transaction.value);
      return _Result(!transaction.aborted, db.read(path));
    }
    expectSync(
      path,
      'users/owner/devices/tv',
      reason: 'The client never patches reverse UID separately.',
    );
    await db.publishBarrier?.future;
    if (db.failPublishOnce) {
      db.failPublishOnce = false;
      throw FirebaseException(plugin: 'firebase_database', code: 'unavailable');
    }
    if (db.removeBeforePublish) db.write(path, null);
    handler(null);
    final transaction = handler(db.read(path));
    if (!transaction.aborted) db.write(path, transaction.value);
    return _Result(!transaction.aborted, db.read(path));
  }
}

class _Event extends Fake implements DatabaseEvent {
  _Event(Object? value) : snapshot = _Snapshot(value);
  @override
  final DataSnapshot snapshot;
}

class _Snapshot extends Fake implements DataSnapshot {
  _Snapshot(this.value);
  @override
  final Object? value;
  @override
  bool get exists => value != null;
}

class _Result extends Fake implements TransactionResult {
  _Result(this.committed, Object? value) : snapshot = _Snapshot(value);
  @override
  final bool committed;
  @override
  final DataSnapshot snapshot;
}

class _Disconnect extends Fake implements OnDisconnect {
  _Disconnect(this.db, this.path);
  final _Database db;
  final String path;
  @override
  Future<void> set(Object? value, [Object? priority]) async {
    if (path.startsWith('users/owner/devices/tv/presence/')) {
      expectSync(value, {
        'online': false,
        'lastSeenAtMs': ServerValue.timestamp,
      });
      db.log.add('disconnect:$path');
      if (db.disconnectBarrier != null) await db.disconnectBarrier!.future;
      db.presenceDisconnects[path] = value;
      return;
    }
    expectSync(path, startsWith('users/owner/operations/events/'));
    final key = path.split('/').last;
    final connectionId = key.replaceFirst(RegExp(r'-offline$'), '');
    expectSync(db.device['displayUid'], 'display');
    expectSync(
      (db.device['connectionVerification'] as Map)['connectionId'],
      connectionId,
    );
    expectSync(db.device['currentConnectionId'], connectionId);
    expectSync(value, {
      'id': key,
      'eventId': key,
      'incidentId': key,
      'connectionId': connectionId,
      'phase': 'server_connection',
      'schemaVersion': 2,
      'deviceRole': 'display',
      'deviceName': 'Keep TV name',
      'appVersion': '1.1.1',
      'type': 'device_offline',
      'occurredAtMs': ServerValue.timestamp,
      'deviceId': 'tv',
      'scheduled': false,
    });
    if (db.operationDisconnectBarrier != null) {
      db.log.add('disconnect-attempt:$path');
      await db.operationDisconnectBarrier!.future;
    }
    if (db.failOfflineEvent) {
      db.failedOperationDisconnects.add(path);
      throw FirebaseException(plugin: 'firebase_database', code: 'unavailable');
    }
    db.operationDisconnects[path] = value;
    db.log.add('disconnect:$path');
  }

  @override
  Future<void> cancel() async {
    expectSync(path, startsWith('users/owner/operations/events/'));
    db.operationDisconnects.remove(path);
    db.log.add('cancel:$path');
  }
}

class _Diagnostics implements DiagnosticSink {
  final events = <DiagnosticEvent>[];
  @override
  Future<void> send(DiagnosticEvent event) async => events.add(event);
}

class _PreparationProbe extends Fake implements DisplayPreparationRepository {
  int subscriptions = 0, heartbeats = 0;
  @override
  Stream<DisplayPreparation?> watchRequest(String deviceId) {
    subscriptions++;
    return Stream.value(null);
  }

  @override
  Future<void> heartbeat(
    String deviceId, {
    bool ready = false,
    DisplayHeartbeatPolicy? policy,
    String? connectionId,
  }) async {
    heartbeats++;
  }

  @override
  Future<void> reportHealth(
    String deviceId, {
    String? stage,
    String? code,
    int attempt = 1,
    String? requestId,
    String? connectionId,
  }) async {}
}

class _ReadinessHarness extends HookConsumerWidget {
  const _ReadinessHarness();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pairing = ref.watch(devicePairingControllerProvider);
    useDisplayPreparation(
      context,
      ref,
      deviceId: 'tv',
      paired: pairing.hasValue && !pairing.isLoading && !pairing.hasError,
      standby: true,
      connected: true,
      foreground: true,
    );
    return const SizedBox();
  }
}

class _ReadinessFixture {
  _ReadinessFixture(_Database database)
    : source = DevicePairingRealtimeDataSource(database, _Auth(), 'owner');
  final DevicePairingRealtimeDataSource source;
  final preparation = _PreparationProbe();
  final diagnostics = _Diagnostics();
  late final container = ProviderContainer(
    overrides: [
      devicePairingActionsProvider.overrideWithValue(
        DevicePairingActions(DevicePairingRepositoryImpl(source)),
      ),
      deviceIdProvider.overrideWith((_) async => 'tv'),
      displayPreparationRepositoryProvider.overrideWithValue(preparation),
      serverTimeOffsetProvider.overrideWith((_) => Stream.value(0)),
      errorReporterProvider.overrideWithValue(ErrorReporter(diagnostics)),
      operationTelemetryProvider.overrideWithValue(
        OperationTelemetry(readAccount: () => 'display', emit: (_, _) async {}),
      ),
    ],
  );
  AsyncValue<dynamic> get state =>
      container.read(devicePairingControllerProvider);
  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: _ReadinessHarness()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    source.dispose();
    await tester.pump();
  }
}
