// window.depthStudio 전역 API 계약 — preload가 구현하고 renderer가 참조한다 (electron_architecture.md §3)
// preload(Node 컨텍스트)와 renderer(DOM 컨텍스트) 양쪽 tsconfig에 shared/로 포함되므로, 여기서는
// 두 쪽 모두 이미 안전하게 참조 가능한 타입(DOM의 File 포함 — tsconfig.node.json도 lib에 DOM을 추가해 둠)만 쓴다.
import type { JobSettings } from './protocol'
import type { InputSelectionResult, RendererMessage, StateSnapshot } from './messages'

export interface DepthStudioTestApi {
  /** 테스트 빌드에서만 존재 — 파일 대화상자/probe 없이 곧바로 start 파이프라인을 구동하는 기존 테스트 훅
   *  (real-engine.spec.ts/packaged.spec.ts가 씀. "start까지 정상 처리되는가"는 여전히 유효한 신호). */
  triggerStart(
    inputPath: string,
    outputPath: string,
    settings?: Partial<JobSettings>
  ): Promise<{ token: string; jobId: string }>
  /** F1/L-014: 네이티브 파일 대화상자만 건너뛰고 실제 selectAndProbe(=probe 시점 spawn+ready) 경로를 그대로
   *  탄다 — real-flow.spec.ts가 이 훅으로 진짜 수명주기를 구동해 FSM이 실사용과 같은 순서로 전이하는지 본다. */
  selectInputForTest(inputPath: string): Promise<InputSelectionResult>
  /** F1: 네이티브 저장 대화상자만 건너뛴다 — 나머지는 실제 selectOutput 핸들러와 동일. */
  selectOutputForTest(outputPath: string): Promise<string>
}

export interface DepthStudioApi {
  selectInput(): Promise<InputSelectionResult | null>
  selectOutput(defaultName: string): Promise<string | null>
  probe(token: string): Promise<unknown>
  start(settings: JobSettings): Promise<{ jobId: string }>
  cancel(): Promise<void>
  subscribe(listener: (message: RendererMessage) => void): () => void
  getDroppedPath(file: File): Promise<InputSelectionResult | null>
  confirmOverwrite(pathLabel: string): Promise<boolean>
  revealOutput(): Promise<void>
  getStateSnapshot(): Promise<StateSnapshot>
  isTestMode: boolean
  __TEST__?: DepthStudioTestApi
}
