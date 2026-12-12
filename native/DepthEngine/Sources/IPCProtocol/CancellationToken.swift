// 스레드 안전 취소 플래그 — CLI SIGINT/SIGTERM 핸들러와 파이프라인/인코더 루프가 공유한다 (리뷰 A4).
// IPCProtocol에 두는 이유: MediaIO(VideoEncoder)와 DepthPipeline(PipelineRunner) 양쪽이 참조해야 하는데
// 두 모듈은 서로 의존하지 않으므로(MediaIO가 더 하위), 두 모듈이 공통으로 의존하는 최하위 타깃에 둔다.
import Foundation

/// `NSLock` 기반의 단순 취소 플래그. 여러 스레드(신호 핸들러 큐, 처리 루프)에서 동시에 읽고 쓸 수 있다.
public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled = false
    /// F7: finalize(encoder.finish — endSession/finishWriting/검증)에 진입하면 true로 고정한다.
    /// 이 시점 이후로는 취소가 "커밋 지점"을 지난 것으로 간주 — cancel 요청이 와도 무시하고 경고만 보낸다.
    private var _isCommitted = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        _isCancelled = true
    }

    public var isCommitted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCommitted
    }

    /// finalize 진입 시 1회 호출 — 이후 cancel()이 호출돼도 isCancelled는 여전히 true가 될 수 있지만
    /// (호출부가 "취소 요청이 왔었다"를 알아야 할 수도 있어 막지 않는다), isCommitted로 "이미 늦었다"를
    /// 별도로 판별할 수 있게 한다.
    public func markCommitted() {
        lock.lock()
        defer { lock.unlock() }
        _isCommitted = true
    }
}
