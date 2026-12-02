import 'package:cloud_board/src/app/core/services/firebase_account_scope.dart';
import 'package:cloud_board/src/app/feature/device/data/datasources/display_version_data_source.dart';
import 'package:cloud_board/src/app/feature/device/domain/entities/display_version_check.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final displayVersionSourceProvider = Provider.autoDispose((ref) {
  final scope = ref.watch(accountOwnerIdProvider);
  if (scope.isLoading || scope.hasError || scope.value == null) {
    throw StateError('연결된 센터를 확인해 주세요.');
  }
  final auth = ref.watch(firebaseClientAuthProvider);
  return DisplayVersionDataSource(
    FirebaseDatabase.instanceFor(
      app: auth.app,
      databaseURL: cloudBoardRealtimeDatabaseUrl,
    ),
    scope.requireValue!,
  );
});

final displayVersionCheckProvider = StreamProvider.autoDispose
    .family<DisplayVersionCheck, (String, int)>(
      (ref, device) =>
          ref.watch(displayVersionSourceProvider).watch(device.$1, device.$2),
      retry: (_, _) => null,
    );
