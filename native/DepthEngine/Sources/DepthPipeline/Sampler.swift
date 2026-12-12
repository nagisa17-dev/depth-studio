// PTS-최근접 30fps CFR 리샘플러 — 순수 로직, 비디오 의존성 없음 (architecture.md §3, 비디오 없이 단위 테스트 가능)
import CoreMedia
import Foundation

/// `Sampler`가 소비하는 소스 프레임 1개를 30fps 출력 시점에 배치했을 때의 결과.
public struct SamplerEmission<Frame: AnyObject> {
    /// 출력 타임라인 인덱스 k (0..<outputCount). 출력 PTS = `CMTime(value: index, timescale: 30)`.
    public let index: Int
    public let frame: Frame
    /// true = 이 프레임에 대한 첫 emit(직전 emit과 다른 소스 프레임 → 추론 필요, "고유" 프레임).
    /// false = 복제(직전 emit과 동일 소스 프레임 → 완성된 출력 버퍼 재사용, 추론 생략).
    public let isUnique: Bool
}

/// PTS-최근접(1-frame lookahead) 30fps CFR 리샘플러. `Frame`은 참조 동일성(`===`)으로 "같은 소스 프레임"을
/// 판정할 수 있어야 하므로 `AnyObject` 제약을 둔다 — 실제 비디오와 무관하게 `(pts, opaque frame ref)` 쌍만으로
/// 동작해 단위 테스트가 가능하다.
///
/// 알고리즘은 architecture.md §3을 그대로 따른다:
/// ```
/// prev = nil
/// k = 0
/// for cur in frames:
///     target = CMTime(k, 30)
///     while k < N_out and cur.pts >= target:
///         chosen = (prev != nil and |prev.pts-target| <= |cur.pts-target|) ? prev : cur
///         emit(k, chosen); k += 1; target = CMTime(k, 30)
///     prev = cur
/// tail: while k < N_out: emit(k, prev); k += 1
/// ```
public final class Sampler<Frame: AnyObject> {
    /// N_out = round(duration × 30), 최소 1.
    public let outputCount: Int
    public static var outputTimescale: Int32 { 30 }

    private var k = 0
    private var prev: (pts: CMTime, frame: Frame)?
    private var lastEmittedFrame: Frame?
    private var finished = false

    public init(durationSeconds: Double) {
        self.outputCount = max(1, Int((durationSeconds * Double(Self.outputTimescale)).rounded()))
    }

    /// 소스 프레임 하나가 도착했을 때 호출한다. rebase된 PTS 순으로(오름차순) 호출해야 한다.
    /// target(30fps 타임라인)에 도달한 만큼(0회 이상) `emit`을 호출한 뒤, 이 프레임을 새 `prev`로 삼는다.
    public func feed(pts: CMTime, frame: Frame, emit: (SamplerEmission<Frame>) -> Void) {
        precondition(!finished, "finish() 이후 feed(_:) 호출 금지")

        while k < outputCount {
            let target = CMTime(value: Int64(k), timescale: Self.outputTimescale)
            guard CMTimeCompare(pts, target) >= 0 else { break }

            let chosen: (pts: CMTime, frame: Frame)
            if let prev, CMTimeCompare(Self.distance(prev.pts, target), Self.distance(pts, target)) <= 0 {
                chosen = prev
            } else {
                chosen = (pts, frame)
            }
            emitInternal(chosen.frame, emit: emit)
        }
        // prev 교체 — 이전 prev에 대한 참조는 여기서 해제된다(ARC, bounded memory).
        prev = (pts, frame)
    }

    /// 소스 스트림이 끝났을 때 호출한다. 남은 출력 슬롯을 마지막 프레임 복제로 채운다(tail-fill).
    /// 소스 프레임이 하나도 없었다면(feed가 한 번도 호출되지 않았다면) 아무것도 emit하지 않는다 —
    /// 호출자가 별도로 `decode_failed` 등 오류를 처리해야 한다.
    public func finish(emit: (SamplerEmission<Frame>) -> Void) {
        precondition(!finished, "finish() 중복 호출 금지")
        defer { finished = true }

        guard let prev else { return }
        while k < outputCount {
            emitInternal(prev.frame, emit: emit)
        }
    }

    private func emitInternal(_ frame: Frame, emit: (SamplerEmission<Frame>) -> Void) {
        let isUnique = (lastEmittedFrame == nil) || (lastEmittedFrame !== frame)
        lastEmittedFrame = frame
        emit(SamplerEmission(index: k, frame: frame, isUnique: isUnique))
        k += 1
    }

    /// `|a - b|`를 CMTime 유리수 산술로 정확히 계산한다. Double(초) 변환은 반올림 오차를 낳아, VFR처럼
    /// 서로 다른 timescale 프레임이 target과 정확히 동일 거리(정확한 동률)일 때 tie-break 방향이
    /// 흔들릴 수 있다(실측: VFR 픽스처 target k=12에서 재현) — CMTimeSubtract/CMTimeCompare는 공통
    /// timescale로 변환해 정확히 비교하므로 이 문제가 없다.
    private static func distance(_ a: CMTime, _ b: CMTime) -> CMTime {
        let diff = CMTimeSubtract(a, b)
        return CMTimeCompare(diff, .zero) < 0 ? CMTimeSubtract(.zero, diff) : diff
    }
}
