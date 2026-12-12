// 미리보기 스로틀러 — capacity-1 최신 슬롯, 전용 직렬 큐, 프레임 루프를 절대 블록하지 않는다 (architecture.md §5.6, 리뷰 B4)
import CoreVideo
import Foundation

/// encoder 쪽에서 최대 `1/previewFps`초 간격으로만 미리보기를 인코드한다. 처리 중인 슬롯이 있으면
/// 새로 들어온 프레임으로 교체(오래된 것 drop)하고, 큐에 새 작업을 추가하지 않는다 — "결과 파일 frame
/// drop은 절대 없지만 preview drop은 허용" 정책(plan §5.6)을 정확히 구현한다.
public final class PreviewThrottler {
    private let queue = DispatchQueue(label: "depth-studio.preview")
    private let lock = NSLock()
    private var latestPending: CVPixelBuffer?
    private var busy = false
    private var lastEmittedAt: Double = -.greatestFiniteMagnitude
    private var currentIntervalSeconds: Double
    private let encode: (CVPixelBuffer) -> Data?
    private let onFrame: (Data) -> Void

    public private(set) var emittedCount = 0
    public private(set) var droppedCount = 0

    /// - Parameters:
    ///   - previewFps: 0이면 완전 비활성화(off) — `offer`가 즉시 아무 일도 하지 않는다.
    ///   - encode: 다운스케일+JPEG 인코딩 클로저(전용 큐에서 실행) — 실패 시 nil 반환.
    ///   - onFrame: 인코딩된 JPEG 바이트를 소비하는 싱크(IPC preview 이벤트 전송 등).
    public init(previewFps: Int, encode: @escaping (CVPixelBuffer) -> Data?, onFrame: @escaping (Data) -> Void) {
        self.currentIntervalSeconds = previewFps > 0 ? 1.0 / Double(previewFps) : .infinity
        self.encode = encode
        self.onFrame = onFrame
    }

    /// 현재 목표 fps(0=off). plan §5.6 자동 축소(5→2fps)가 실행 중 이 값을 낮출 수 있다.
    public func updateFps(_ previewFps: Int) {
        lock.lock()
        currentIntervalSeconds = previewFps > 0 ? 1.0 / Double(previewFps) : .infinity
        lock.unlock()
    }

    /// 프레임 루프에서 호출 — **절대 블록하지 않는다**. 시간 게이트 미충족이거나 이미 처리 중이면 즉시
    /// 반환(drop)하고, 실제 인코딩은 전용 직렬 큐에서 비동기로 수행한다.
    public func offer(_ buffer: CVPixelBuffer, nowSeconds: Double) {
        lock.lock()
        guard currentIntervalSeconds.isFinite else {
            lock.unlock()
            return // previewFps==0 — 완전 비활성화.
        }
        guard nowSeconds - lastEmittedAt >= currentIntervalSeconds else {
            lock.unlock()
            return // 시간 게이트 미충족 — drop, 큐를 건드리지 않는다.
        }
        lastEmittedAt = nowSeconds
        if busy {
            // 이미 처리 중 — capacity-1 슬롯을 최신 프레임으로 교체(오래된 것 drop), 큐에 새로 넣지 않는다.
            if latestPending != nil { droppedCount += 1 }
            latestPending = buffer
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()
        drain(buffer)
    }

    /// plan §5.6 자동 축소 판정 — 처리량이 목표(기본 30fps) 대비 5% 초과로 저하되면 5fps→2fps로 낮춘다.
    /// 방향: `measuredThroughputFps`가 낮을수록(목표 대비 저하가 클수록) 나쁨 — 저하가 크면 preview를 줄인다.
    /// 2fps나 0(off)에서는 더 낮출 단계가 없다(정책: 5→2 한 단계만, plan §5.6 "5fps 또는 2fps").
    public static func autoDegradedFps(currentFps: Int, measuredThroughputFps: Double, targetFps: Double = 30.0) -> Int {
        guard currentFps == 5 else { return currentFps }
        guard targetFps > 0 else { return currentFps }
        let shortfallFraction = (targetFps - measuredThroughputFps) / targetFps
        return shortfallFraction > 0.05 ? 2 : 5
    }

    private func drain(_ buffer: CVPixelBuffer) {
        queue.async { [weak self] in
            guard let self else { return }
            var current: CVPixelBuffer? = buffer
            while let b = current {
                if let jpeg = self.encode(b) {
                    self.onFrame(jpeg)
                    self.lock.lock()
                    self.emittedCount += 1
                    self.lock.unlock()
                }
                self.lock.lock()
                current = self.latestPending
                self.latestPending = nil
                if current == nil { self.busy = false }
                self.lock.unlock()
            }
        }
    }
}
