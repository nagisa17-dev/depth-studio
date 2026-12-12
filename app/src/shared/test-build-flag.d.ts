// F11: electron.vite.config.ts가 `define`으로 빌드 시점에 주입하는 전역 상수. 기본(prod) 빌드는 false로
// 텍스트 치환되어 이 상수를 참조하는 분기가 정적으로 죽은 코드가 되고, minify 단계에서 실제로 번들 밖으로
// 제거된다(__TEST__ 훅 관련 코드가 배포용 번들에 물리적으로 남지 않는다 — strings 스캔으로 검증).
// vitest 등 electron.vite.config.ts를 거치지 않는 실행 경로에서는 이 상수가 정의되지 않을 수 있으므로,
// 각 사용처는 `typeof __DEPTH_TEST_BUILD__ !== 'undefined' && __DEPTH_TEST_BUILD__` 형태로 안전하게 참조한다
// (선언되지 않은 식별자에 대한 typeof는 예외를 던지지 않는다 — JS에서 유일하게 안전한 미선언 참조 형태).
declare const __DEPTH_TEST_BUILD__: boolean
