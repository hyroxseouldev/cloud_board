import 'package:cloud_board/src/app/core/config/app_brand.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:package_info_plus_platform_interface/package_info_platform_interface.dart';

Future<PackageInfo> readInstalledAppInfo({bool fresh = false}) async {
  const name = String.fromEnvironment('APP_BUILD_NAME');
  const number = String.fromEnvironment('APP_BUILD_NUMBER');
  // An old web tab must keep the identity of its loaded code after deployment.
  if (kIsWeb && name.isNotEmpty && number.isNotEmpty) {
    return PackageInfo(
      appName: AppBrand.name,
      packageName: 'cloud_board',
      version: name,
      buildNumber: number,
    );
  }
  if (fresh && !kIsWeb) {
    // fromPlatform caches for the entire process. A manual TV query must also
    // detect a failed native read after the previous successful measurement.
    final info = await PackageInfoPlatform.instance.getAll();
    return PackageInfo(
      appName: info.appName,
      packageName: info.packageName,
      version: info.version,
      buildNumber: info.buildNumber,
      buildSignature: info.buildSignature,
      installerStore: info.installerStore,
      installTime: info.installTime,
      updateTime: info.updateTime,
    );
  }
  return PackageInfo.fromPlatform();
}
