// 헤더 JSON에서 type 필드만 미리 읽는 헬퍼 — 전체 메시지 디코딩 전 라우팅에 사용
import Foundation

public enum TypeField {
    private struct Envelope: Decodable {
        let type: String
    }

    /// 헤더 JSON 전체를 특정 메시지 구조체로 디코딩하기 전에 type만 빠르게 확인한다.
    public static func peekType(headerData: Data) throws -> String {
        try JSONDecoder().decode(Envelope.self, from: headerData).type
    }
}
