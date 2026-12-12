// 테스트 재현성을 위한 시드 고정 LCG 난수 생성기 (SystemRandomNumberGenerator 대체용)
import Foundation

/// Numerical Recipes 상수를 사용하는 단순 선형합동생성기. 테스트 전용 — 암호학적 용도 아님.
struct SeededLCG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state = 6364136223846793005 &* state &+ 1442695040888963407
        return state
    }
}
