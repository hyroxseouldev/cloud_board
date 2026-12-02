import 'dart:async';

import 'package:firebase_database/firebase_database.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/device_pairing.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_version_check.dart';

/// One bounded request and one last accepted measurement per registration.
class DisplayVersionDataSource {
  const DisplayVersionDataSource(this.database, this.ownerId);
  final FirebaseDatabase database;
  final String ownerId;

  DatabaseReference _device(String id) =>
      database.ref('users/$ownerId/displayVersionChecks/$id');

  Stream<DisplayVersionCheck> watch(String id, int pairedAtMs) => _device(id)
      .onValue
      .map(
        (event) => DisplayVersionCheck.decode(event.snapshot.value, pairedAtMs),
      );

  Future<void> request(DisplayDevice device, int nowMs) async {
    final connectionId = device.connectionId;
    if (connectionId == null || !device.recentlySeen(nowMs)) {
      throw StateError('TV의 연결을 확인해 주세요.');
    }
    final request = _device(device.id).child('request');
    // A fixed deadline also fences a queued offline write at server commit.
    await request
        .set({
          'id': request.push().key!,
          'connectionId': connectionId,
          'pairedAtMs': device.pairedAtMs,
          'expiresAtMs': nowMs + 15000,
        })
        .timeout(const Duration(seconds: 15));
  }

  /// The socket ID comes exclusively from this TV's local presence handshake.
  /// The old and new TV can both observe the device row during a reconnect.
  StreamSubscription<void> listenOnDisplay({
    required String deviceId,
    required int pairedAtMs,
    required String connectionId,
    required bool Function() isCurrent,
    required Future<Map<String, Object>> Function() readInstallation,
    required void Function(Object, StackTrace) onError,
  }) {
    String? handled;
    return watch(deviceId, pairedAtMs)
        .asyncMap((check) async {
          if (!isCurrent()) return;
          final req = check.request;
          final explicit = req != null && req.connectionId == connectionId;
          final requestId = explicit ? req.id : 'connected';
          if (handled == requestId ||
              (check.report?.connectionId == connectionId &&
                  check.report?.requestId == requestId)) {
            return;
          }
          handled = requestId;
          final info = await readInstallation();
          if (!isCurrent() ||
              info['appVersion'] == null ||
              info['appBuild'] == null) {
            return;
          }
          // Rules re-check the registration, live socket, request ID and deadline
          // after the asynchronous package read, at the actual database commit.
          await _device(deviceId).child('report').set({
            'pairedAtMs': pairedAtMs,
            'connectionId': connectionId,
            'requestId': requestId,
            'version': info['appVersion'],
            'build': info['appBuild'],
            'confirmedAtMs': ServerValue.timestamp,
          });
        })
        .listen((_) {}, onError: onError);
  }
}
