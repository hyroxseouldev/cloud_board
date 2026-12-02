/// Values up to unity retain the original waveform and player gain. The two
/// additional detents select progressively denser, peak-limited PCM masters.
abstract final class CueVolume {
  static const max = 1.2;
  static int boost(double volume) => volume >= 1.15
      ? 2
      : volume > 1
      ? 1
      : 0;

  static double decode(double legacyVolume, Object? boostLevel) {
    if (legacyVolume == 1 && (boostLevel == 1 || boostLevel == 2)) {
      return 1 + (boostLevel as num) / 10;
    }
    return legacyVolume.clamp(0, 1);
  }
}
