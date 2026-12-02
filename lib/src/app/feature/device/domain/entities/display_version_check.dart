import 'package:cloud_board/src/app/feature/device/domain/entities/device_pairing.dart';

typedef VersionRequest = ({String connectionId, String id, int expiresAtMs});
typedef VersionReport = ({
  String connectionId,
  String requestId,
  String version,
  String build,
  int confirmedAtMs,
});

class DisplayVersionCheck {
  const DisplayVersionCheck({this.request, this.report});
  final VersionRequest? request;
  final VersionReport? report;

  // Registration generations are independent even when the installation keeps
  // the same device ID after unpairing and pairing again.
  factory DisplayVersionCheck.decode(Object? value, int pairedAtMs) {
    final data = value is Map ? value : const {};
    final request = data['request'];
    final report = data['report'];
    return DisplayVersionCheck(
      request:
          request is Map &&
              request['pairedAtMs'] == pairedAtMs &&
              request['connectionId'] is String &&
              request['id'] is String &&
              request['expiresAtMs'] is int
          ? (
              connectionId: request['connectionId'] as String,
              id: request['id'] as String,
              expiresAtMs: request['expiresAtMs'] as int,
            )
          : null,
      report:
          report is Map &&
              report['pairedAtMs'] == pairedAtMs &&
              report['connectionId'] is String &&
              report['requestId'] is String &&
              report['version'] is String &&
              report['build'] is String &&
              report['confirmedAtMs'] is int
          ? (
              connectionId: report['connectionId'] as String,
              requestId: report['requestId'] as String,
              version: report['version'] as String,
              build: report['build'] as String,
              confirmedAtMs: report['confirmedAtMs'] as int,
            )
          : null,
    );
  }

  bool unanswered(String? connectionId) =>
      request != null &&
      request!.connectionId == connectionId &&
      (report?.connectionId != connectionId ||
          report?.requestId != request!.id);

  bool pending(String? connectionId, int nowMs) =>
      unanswered(connectionId) && request!.expiresAtMs > nowMs;

  bool currentReport(DisplayDevice device, int nowMs) =>
      device.recentlySeen(nowMs) &&
      report != null &&
      report!.connectionId == device.connectionId &&
      !unanswered(device.connectionId);
}
