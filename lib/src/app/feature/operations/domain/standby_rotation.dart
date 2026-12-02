import 'package:cloud_board/src/app/feature/operations/domain/entities/store_operations.dart';

bool standbyImageEnabled(BrandTemplate brand, int index) =>
    index >= brand.promotionEnabled.length || brand.promotionEnabled[index];

int standbyMinutes(BrandTemplate brand, int index) =>
    index < brand.promotionDurationMinutes.length &&
        brand.promotionDurationMinutes[index] > 0
    ? brand.promotionDurationMinutes[index]
    : 1;

bool hasEnabledStandbyImages(BrandTemplate brand) =>
    brand.promotionImageUrls.indexed.any(
      (entry) => entry.$2.isNotEmpty && standbyImageEnabled(brand, entry.$1),
    );

int standbySeconds(BrandTemplate brand, int index) {
  final common = brand.promotionDurationSeconds;
  return common != null && common >= 1 && common <= 86400
      ? common
      : standbyMinutes(brand, index) * 60;
}

/// Absolute-time scheduling keeps displays and reconnects on the same slide.
int? standbyImageIndex(
  BrandTemplate brand,
  DateTime now, {
  Set<int> failed = const {},
  int rotationOffsetMs = 0,
}) {
  final indices = List.generate(brand.promotionImageUrls.length, (i) => i)
      .where(
        (i) =>
            !failed.contains(i) &&
            standbyImageEnabled(brand, i) &&
            brand.promotionImageUrls[i].isNotEmpty,
      )
      .toList();
  if (indices.isEmpty) return null;
  final total = indices.fold<int>(
    0,
    (sum, i) => sum + standbySeconds(brand, i) * 1000,
  );
  var position = (now.millisecondsSinceEpoch + rotationOffsetMs) % total;
  for (final i in indices) {
    final duration = standbySeconds(brand, i) * 1000;
    if (position < duration) return i;
    position -= duration;
  }
  return indices.first;
}
