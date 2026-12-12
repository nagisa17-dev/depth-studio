// electron-vite 빌드 설정 — main/preload/renderer 3계층 빌드를 한 곳에서 정의한다
import { resolve } from 'node:path'
import { defineConfig, externalizeDepsPlugin } from 'electron-vite'
import react from '@vitejs/plugin-react'

// F11: __TEST__ 훅(testTriggerStart/testSelectInput/testSelectOutput/window.__DEPTH_STUDIO_TEST__)은 이전에는
// 런타임 env var(DEPTH_TEST=1) 하나로만 켜졌다 — 즉 "배포용으로 빌드된 바로 그 바이너리"에도 훅 코드가
// 물리적으로 들어있었고, 그 바이너리를 DEPTH_TEST=1로 실행하기만 하면 파일 대화상자/확인창을 모두 건너뛰고
// 임의 경로로 처리를 구동할 수 있었다(실제 배포 desktop 앱에서는 원치 않는 공격 표면). __DEPTH_TEST_BUILD__는
// 빌드 시점 상수라 기본 빌드에서는 false로 치환되고, 그 분기 자체가 번들에서 제거된다 — 런타임에 env var를
// 아무리 켜도 소용없다. 테스트 빌드가 필요할 때만 DEPTH_TEST_BUILD=1로 빌드한다(scripts/package-app.sh 참고).
const isTestBuild = process.env.DEPTH_TEST_BUILD === '1'
const testBuildDefine = { __DEPTH_TEST_BUILD__: JSON.stringify(isTestBuild) }

export default defineConfig({
  main: {
    plugins: [externalizeDepsPlugin()],
    define: testBuildDefine,
    build: {
      rollupOptions: {
        input: { index: resolve(__dirname, 'src/main/index.ts') }
      }
    }
  },
  preload: {
    plugins: [externalizeDepsPlugin()],
    define: testBuildDefine,
    build: {
      rollupOptions: {
        input: { index: resolve(__dirname, 'src/preload/index.ts') }
      }
    }
  },
  renderer: {
    root: resolve(__dirname, 'src/renderer'),
    plugins: [react()],
    define: testBuildDefine,
    build: {
      rollupOptions: {
        input: resolve(__dirname, 'src/renderer/index.html')
      }
    }
  }
})
