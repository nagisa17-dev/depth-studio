// contextBridge allowlist — renderer가 Electron/Node를 직접 만지지 않고 오직 이 API만 통해 main과 통신한다.
import { contextBridge, ipcRenderer, webUtils, type IpcRendererEvent } from 'electron'
import { IPC_CHANNELS } from '../shared/messages'
import type { InputSelectionResult, RendererMessage, StateSnapshot } from '../shared/messages'
import type { JobSettings } from '../shared/protocol'
import type { DepthStudioApi } from '../shared/window-api'

// F11: __DEPTH_TEST_BUILD__는 electron.vite.config.ts가 빌드 시점에 주입한다 — prod 빌드에서는 false로
// 치환되어 아래 __TEST__ 노출 분기가 번들에서 제거된다(main/index.ts와 동일한 원칙, 배포 바이너리에 테스트
// 훅이 물리적으로 남지 않게 하기 위함).
const isTestMode = typeof __DEPTH_TEST_BUILD__ !== 'undefined' && __DEPTH_TEST_BUILD__ && process.env.DEPTH_TEST === '1'

function subscribe(listener: (message: RendererMessage) => void): () => void {
  const handler = (_event: IpcRendererEvent, message: RendererMessage): void => listener(message)
  ipcRenderer.on(IPC_CHANNELS.events, handler)
  return () => {
    ipcRenderer.removeListener(IPC_CHANNELS.events, handler)
  }
}

const api: DepthStudioApi = {
  selectInput: () => ipcRenderer.invoke(IPC_CHANNELS.selectInput) as Promise<InputSelectionResult | null>,

  selectOutput: (defaultName: string) =>
    ipcRenderer.invoke(IPC_CHANNELS.selectOutput, defaultName) as Promise<string | null>,

  probe: (token: string) => ipcRenderer.invoke(IPC_CHANNELS.probe, token),

  start: (settings: JobSettings) => ipcRenderer.invoke(IPC_CHANNELS.start, settings) as Promise<{ jobId: string }>,

  cancel: () => ipcRenderer.invoke(IPC_CHANNELS.cancel),

  subscribe,

  // Electron >= 32: File.path는 제거됨 — webUtils.getPathForFile만이 드롭된 File의 절대경로를 얻는 방법이다.
  // 얻은 경로는 여기서 renderer로 돌려주지 않고 곧장 main으로 넘겨 재검증시킨다(renderer는 절대경로를 모른다).
  getDroppedPath: (file: File) => {
    const absolutePath = webUtils.getPathForFile(file)
    return ipcRenderer.invoke(IPC_CHANNELS.getDroppedPath, absolutePath) as Promise<InputSelectionResult | null>
  },

  confirmOverwrite: (pathLabel: string) =>
    ipcRenderer.invoke(IPC_CHANNELS.confirmOverwrite, pathLabel) as Promise<boolean>,

  revealOutput: () => ipcRenderer.invoke(IPC_CHANNELS.revealOutput),

  getStateSnapshot: () => ipcRenderer.invoke(IPC_CHANNELS.getStateSnapshot) as Promise<StateSnapshot>,

  isTestMode,

  __TEST__: isTestMode
    ? {
        triggerStart: (inputPath: string, outputPath: string, settings?: Partial<JobSettings>) =>
          ipcRenderer.invoke(IPC_CHANNELS.testTriggerStart, { inputPath, outputPath, settings }) as Promise<{
            token: string
            jobId: string
          }>,
        selectInputForTest: (inputPath: string) =>
          ipcRenderer.invoke(IPC_CHANNELS.testSelectInput, inputPath) as Promise<InputSelectionResult>,
        selectOutputForTest: (outputPath: string) =>
          ipcRenderer.invoke(IPC_CHANNELS.testSelectOutput, outputPath) as Promise<string>
      }
    : undefined
}

contextBridge.exposeInMainWorld('depthStudio', api)
