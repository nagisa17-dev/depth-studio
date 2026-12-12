// window 전역 타입 확장 — preload가 노출한 depthStudio API + 테스트 전용 훅
import type { JobSettings } from '../shared/protocol'
import type { DepthStudioApi } from '../shared/window-api'

declare global {
  interface Window {
    depthStudio: DepthStudioApi
    /** 테스트 빌드(__DEPTH_TEST_BUILD__)에서 DEPTH_TEST=1일 때만 App.tsx가 설치한다
     *  (Playwright 스모크/실엔진/real-flow E2E 전용 진입점) */
    __DEPTH_STUDIO_TEST__?: {
      triggerStart(inputPath: string, outputPath: string, settings?: Partial<JobSettings>): Promise<void>
      /** F1/L-014: 실제 selectAndProbe(=probe 시점 spawn+ready) 경로를 그대로 타는 입력 선택 훅 */
      selectInputForTest(inputPath: string): Promise<void>
      /** F1: 실제 selectOutput + Start 버튼과 동일한 경로를 그대로 타는 시작 훅 */
      startForTest(outputPath: string, settings?: Partial<JobSettings>): Promise<void>
      /** DOM 경합 없이 job 진행 중 관측된 사실(마지막 값)을 읽기 위한 테스트 전용 스냅숏 */
      getDebugSnapshot(): { engineState: string; previewReceived: boolean; lastInferenceFps: number | null }
    }
  }
}

export {}
