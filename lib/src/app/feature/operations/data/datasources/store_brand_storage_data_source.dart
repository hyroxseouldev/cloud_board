import 'package:cloud_board/src/app/feature/image_usage/data/image_usage_data_source.dart';

import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';

class StoreBrandStorageDataSource {
  const StoreBrandStorageDataSource(this._storage, this._auth);

  final FirebaseStorage _storage;
  final FirebaseAuth _auth;

  Future<String> upload({
    required Uint8List bytes,
    required String extension,
    required String purpose,
    String? expectedOwnerId,
  }) async {
    final user = _auth.currentUser;
    if (user == null ||
        user.isAnonymous ||
        (expectedOwnerId != null && user.uid != expectedOwnerId)) {
      throw StateError('센터 계정을 확인해 주세요.');
    }
    final normalized = extension.toLowerCase().replaceAll('.', '');
    final safeExtension = {'png', 'webp', 'gif'}.contains(normalized)
        ? normalized
        : 'jpg';
    final managed = await managedUploadIfEnrolled(
      _storage.app,
      ownerId: user.uid,
      bytes: bytes,
      contentType: safeExtension == 'jpg'
          ? 'image/jpeg'
          : 'image/$safeExtension',
      purpose: 'brand',
    );
    if (managed != null) return managed;
    final reference = _storage.ref(
      'users/${user.uid}/brand/$purpose-${DateTime.now().microsecondsSinceEpoch}.$safeExtension',
    );
    await reference.putData(
      bytes,
      SettableMetadata(
        contentType: safeExtension == 'jpg'
            ? 'image/jpeg'
            : 'image/$safeExtension',
      ),
    );
    return reference.getDownloadURL();
  }
}
