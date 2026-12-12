// Playwright Electron 스모크 테스트 설정 — tests/e2e 하나만 대상, 앱 프로세스가 무거워 순차 실행한다.
import { defineConfig } from '@playwright/test'

export default defineConfig({
  testDir: './tests/e2e',
  timeout: 60_000,
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: [['list']]
})
