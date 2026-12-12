// Vitest 설정 — 순수 단위 테스트 대상(ipc-codec/reducer/range-parser/settings-validation + 컴포넌트 렌더 테스트).
// Playwright e2e는 별도 러너. 기본 environment는 'node'(빠름) — DOM이 필요한 파일만 파일 상단
// `// @vitest-environment jsdom` 주석으로 개별 전환한다(SettingsPanel.test.tsx).
import react from '@vitejs/plugin-react'
import { defineConfig } from 'vitest/config'

export default defineConfig({
  plugins: [react()],
  test: {
    include: ['tests/unit/**/*.test.{ts,tsx}'],
    environment: 'node'
  }
})
