import 'dart:async';

import 'package:cloud_board/src/app/feature/device/data/datasources/device_pairing_realtime_data_source.dart';
import 'package:cloud_board/src/app/feature/device/data/datasources/display_version_data_source.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/device_pairing.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_version_check.dart';
import 'package:cloud_board/src/app/feature/device/presentation/controllers/display_version_controller.dart';
import 'package:cloud_board/src/app/feature/device/presentation/widgets/display_version_details.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class _Query extends Fake implements DisplayVersionDataSource {
  final requests = <String>[];
  @override
  Future<void> request(DisplayDevice device, int nowMs) async {
    requests.add(device.id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('each native version measurement rereads the installed package even after a cache hit', () async {
    PackageInfo.setMockInitialValues(
      appName: 'TV',
      packageName: 'tv',
      version: '2.2.2',
      buildNumber: '82',
      buildSignature: '',
    );
    const channel = MethodChannel('dev.fluttercommunity.plus/package_info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getAll');
      reads++;
      if (reads == 2) throw PlatformException(code: 'package_unavailable');
      return {
        'version': reads == 1 ? '2.2.3' : '2.2.2',
        'buildNumber': reads == 1 ? '83' : '82',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect((await displayInstallationInfo())['appBuild'], '82');
    expect((await displayInstallationInfo(fresh: true))['appBuild'], '83');
    expect(await displayInstallationInfo(fresh: true), isEmpty);
    expect((await displayInstallationInfo(fresh: true))['appBuild'], '82');
    expect(reads, 3);
  }, skip: kIsWeb);
  const now = 1700000000000;
  DisplayDevice device({
    String name = '오2',
    int paired = 123,
    bool online = true,
  }) => decodeDisplayDevice('station-tv', {
    'id': 'station-tv',
    'paired': true,
    'pairedAtMs': paired,
    'pairingCode': '294817',
    'name': name,
    'presenceProtocol': 1,
    'currentConnectionId': 'socket',
    'presence': {
      'socket': {'online': online, 'lastSeenAtMs': now},
    },
  });

  test(
    'renaming preserves the screen number and re-registration starts fresh',
    () {
      expect(
        device().registrationNumber,
        device(name: '메인 디스플레이').registrationNumber,
      );
      expect(
        device().registrationNumber,
        isNot(device(paired: 124).registrationNumber),
      );
      expect(
        DisplayVersionCheck.decode({
          'report': {
            'pairedAtMs': 123,
            'requestId': 'old',
            'connectionId': 'socket',
            'build': '82',
            'version': '2.2.2',
            'confirmedAtMs': now,
          },
        }, 124).report,
        isNull,
      );
    },
  );

  testWidgets(
    'report history remains visible across a query, timeout, downgrade and disconnection',
    (tester) async {
      final query = _Query();
      final changes = StreamController<DisplayVersionCheck>.broadcast();
      addTearDown(changes.close);
      const old = (
        connectionId: 'socket',
        requestId: 'connected',
        version: '2.2.3',
        build: '83',
        confirmedAtMs: now - 5000,
      );
      const request = (
        connectionId: 'socket',
        id: 'request-2',
        expiresAtMs: now + 15000,
      );
      Future<void> show({int clock = now, bool online = true}) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              displayVersionCheckProvider.overrideWith(
                (ref, key) => changes.stream,
              ),
              displayVersionSourceProvider.overrideWithValue(query),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: DisplayVersionDetails(
                  device: device(online: online),
                  nowMs: clock,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      Finder button() => find.widgetWithText(TextButton, '이 TV 다시 조회');
      await show();
      changes.add(const DisplayVersionCheck());
      await tester.pumpAndSettle();
      expect(find.text('아직 확인된 버전 없음'), findsOneWidget);
      changes.add(const DisplayVersionCheck(report: old));
      await tester.pumpAndSettle();
      expect(find.text('실행 버전 2.2.3(83)'), findsOneWidget);
      await tester.tap(button());
      changes.add(const DisplayVersionCheck(report: old, request: request));
      await tester.pumpAndSettle();
      expect(query.requests, ['station-tv']);
      expect(find.text('조회 중'), findsOneWidget);
      expect(tester.widget<TextButton>(button()).onPressed, isNull);
      expect(find.textContaining('마지막 보고 · 2.2.3(83)'), findsOneWidget);
      await show(clock: now + 15001);
      expect(find.text('응답 없음'), findsOneWidget);
      changes.add(
        const DisplayVersionCheck(
          request: request,
          report: (
            connectionId: 'socket',
            requestId: 'request-2',
            version: '2.2.2',
            build: '82',
            confirmedAtMs: now + 1000,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('실행 버전 2.2.2(82)'), findsOneWidget);
      await show(online: false);
      expect(find.text('TV에서 CloudBoard를 열고 다시 조회하세요.'), findsOneWidget);
      expect(find.textContaining('마지막 보고 · 2.2.2(82)'), findsOneWidget);
    },
  );
}
