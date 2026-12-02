# 비프 1

- Source: https://www.youtube.com/watch?v=gJ_9CAGuQ7Q
- Video title: Beep Sound Effect | NO COPYRIGHT
- Retrieved: 2026-09-17 at the user’s request.
- Asset: `video_beep.wav`, stereo 44.1 kHz, 16-bit PCM.
- Converted from the supplied video audio; leading/trailing silence removed with a 10 ms margin. The audible sound is unchanged.
- The video title claims “NO COPYRIGHT”; its metadata provides no explicit license. This records the source claim, not an independent license verification.

## Countdown cue (STA-28)

- `video_beep_tick.wav`: 180 ms excerpt from `video_beep.wav` (starting at 20 ms), with 8 ms linear fades at both ends and 0.8 gain for peak headroom. Same pitch and sample rate; no time stretching.
- Used only for countdown ticks. Interval start/end events retain the original 560 ms sound and existing `videoBeep` saved preference.

## 신호음 크기

0~100%는 기존 PCM과 재생 게인을 사용한다. 110%와 120%는 같은 PCM에서 미리 생성하는 개발 후보 음량이다. Android 수업 경로는 SoundPool의 좌우 게인을 1로 제한한다. 공통 Flutter 플레이어도 Web Audio와 Apple AVPlayer 등에 전달하는 게인을 1로 제한한다. 기본 시작음은 이미 16비트 PCM의 최대 피크에 도달한다.

추가 두 단계는 부드러운 비선형 곡선으로 RMS를 올리고 출력 샘플 피크를 풀스케일의 97% 이내로 제한한다. 원본의 채널 수와 샘플 수를 유지한다. `flutter test test/cue_volume_test.dart`로 실제 재생에 전달되는 WAV 데이터를 디코딩해 비교한다.

| 비프 1 | 원본 피크 절댓값 | 120% 피크 절댓값 | 110% RMS 변화 | 120% RMS 변화 |
| --- | ---: | ---: | ---: | ---: |
| 시작·전환 | 32768 | 31784 | +1.04 dB | +2.26 dB |
| 카운트다운 | 26214 | 31271 | +2.17 dB | +4.28 dB |

최종 상한은 센터에서 같은 TV와 시스템 음량으로 기존 최대와 비교 청취한 뒤 확정한다.
