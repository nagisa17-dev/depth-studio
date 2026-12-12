// XCTest 대체 최소 어서션 라이브러리 — 이 머신(CLT-only, Xcode 없음)엔 XCTest.framework/Testing 모듈이 전혀 없어
// (Platforms/ 디렉토리·xctest 도구 부재, 별도 SwiftPM 프로브로 직접 확인) swift test가 근본적으로 동작하지 않는다.
// "외부 의존성 0개" 제약 하에서 실제 자동 검증을 가능케 하려는 임시 대체재다. Xcode 설치 후에는
// import XCTest로 되돌리면 테스트 본문은 그대로 재사용 가능하도록 real XCTest와 동일한 이름/시그니처를 따른다.
import Foundation

/// 어서션 실패 1건. 실행 중인 테스트의 FailureRecorder에 누적된다.
public struct TestAssertionFailure: CustomStringConvertible {
    public let message: String
    public let file: StaticString
    public let line: UInt

    public init(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        self.message = message
        self.file = file
        self.line = line
    }

    public var description: String {
        "\(file):\(line): \(message)"
    }
}

/// 테스트 1개 실행 동안의 실패 목록. 러너가 테스트마다 새로 만들어 CurrentRecorder에 꽂는다.
public final class FailureRecorder {
    public private(set) var failures: [TestAssertionFailure] = []

    public init() {}

    func record(_ failure: TestAssertionFailure) {
        failures.append(failure)
    }
}

/// 실행 중인 테스트의 레코더. 러너가 테스트 호출 전후로 설정/해제한다 (순차 실행 전제 — 동시성 불필요).
public enum CurrentRecorder {
    public static var recorder: FailureRecorder?
}

/// XCTestCase의 최소 대체 — setUp/tearDown 없이 인스턴스 메서드로 테스트를 정의하는 용도로만 사용한다.
open class XCTestCase {
    public init() {}
}

public func XCTFail(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    let failure = TestAssertionFailure(message.isEmpty ? "XCTFail" : message, file: file, line: line)
    if let recorder = CurrentRecorder.recorder {
        recorder.record(failure)
    } else {
        FileHandle.standardError.write(Data("경고: 테스트 컨텍스트 밖에서 XCTFail 호출됨: \(failure)\n".utf8))
    }
}

public func XCTAssertTrue(
    _ expression: @autoclosure () -> Bool,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if !expression() {
        XCTFail(message.isEmpty ? "값이 true가 아님" : message, file: file, line: line)
    }
}

public func XCTAssertFalse(
    _ expression: @autoclosure () -> Bool,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if expression() {
        XCTFail(message.isEmpty ? "값이 false가 아님" : message, file: file, line: line)
    }
}

public func XCTAssertEqual<T: Equatable>(
    _ expression1: @autoclosure () -> T,
    _ expression2: @autoclosure () -> T,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let lhs = expression1()
    let rhs = expression2()
    if lhs != rhs {
        let detail = message.isEmpty ? "(\"\(lhs)\") != (\"\(rhs)\")" : "\(message) - (\"\(lhs)\") != (\"\(rhs)\")"
        XCTFail(detail, file: file, line: line)
    }
}

/// 부동소수 근사 비교 — 실제 XCTest의 `XCTAssertEqual(_:_:accuracy:)`와 동일 시그니처.
public func XCTAssertEqual<T: FloatingPoint>(
    _ expression1: @autoclosure () -> T,
    _ expression2: @autoclosure () -> T,
    accuracy: T,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let lhs = expression1()
    let rhs = expression2()
    if abs(lhs - rhs) > accuracy {
        let detail = message.isEmpty
            ? "(\"\(lhs)\") is not equal to (\"\(rhs)\") +/- (\"\(accuracy)\")"
            : "\(message) - (\"\(lhs)\") is not equal to (\"\(rhs)\") +/- (\"\(accuracy)\")"
        XCTFail(detail, file: file, line: line)
    }
}

public func XCTAssertLessThanOrEqual<T: Comparable>(
    _ expression1: @autoclosure () -> T,
    _ expression2: @autoclosure () -> T,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let lhs = expression1()
    let rhs = expression2()
    if !(lhs <= rhs) {
        let detail = message.isEmpty ? "(\"\(lhs)\") > (\"\(rhs)\")" : "\(message) - (\"\(lhs)\") > (\"\(rhs)\")"
        XCTFail(detail, file: file, line: line)
    }
}

/// expression이 오류를 던지지 않으면 실패로 기록한다. 던진 오류는 errorHandler로 전달된다 (실제 XCTest와 동일하게 non-throwing).
public func XCTAssertThrowsError<T>(
    _ expression: @autoclosure () throws -> T,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ errorHandler: (Error) -> Void = { _ in }
) {
    do {
        _ = try expression()
    } catch {
        errorHandler(error)
        return
    }
    XCTFail(message.isEmpty ? "오류가 발생해야 하는데 발생하지 않음" : message, file: file, line: line)
}

public func XCTAssertNil<T>(
    _ expression: @autoclosure () -> T?,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if expression() != nil {
        XCTFail(message.isEmpty ? "값이 nil이 아님" : message, file: file, line: line)
    }
}

public func XCTAssertNotNil<T>(
    _ expression: @autoclosure () -> T?,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if expression() == nil {
        XCTFail(message.isEmpty ? "값이 nil임" : message, file: file, line: line)
    }
}

/// nil이면 실패를 기록하고 던진다 (실제 XCTest와 동일 — 이후 코드가 무의미하므로 테스트를 중단시킨다).
public func XCTUnwrap<T>(
    _ expression: @autoclosure () throws -> T?,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> T {
    guard let value = try expression() else {
        let failure = TestAssertionFailure(message.isEmpty ? "nil을 언래핑할 수 없음" : message, file: file, line: line)
        CurrentRecorder.recorder?.record(failure)
        throw failure
    }
    return value
}

extension TestAssertionFailure: Error {}
