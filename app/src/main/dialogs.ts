// 파일 대화상자 — open/save/overwrite-confirm/reveal (electron_architecture.md §3, depth_plan.md §6.2 경로 보안)
import { dialog, shell, type BrowserWindow } from 'electron'

const VIDEO_EXTENSIONS = ['mp4', 'mov', 'm4v', 'avi', 'mkv']

export async function showSelectInputDialog(window: BrowserWindow): Promise<string | null> {
  const result = await dialog.showOpenDialog(window, {
    title: '원본 영상 선택',
    properties: ['openFile'],
    filters: [
      { name: '영상 파일', extensions: VIDEO_EXTENSIONS },
      { name: '모든 파일', extensions: ['*'] }
    ]
  })
  if (result.canceled || result.filePaths.length === 0) return null
  return result.filePaths[0]
}

export async function showSelectOutputDialog(window: BrowserWindow, defaultName: string): Promise<string | null> {
  const result = await dialog.showSaveDialog(window, {
    title: '출력 위치 선택',
    defaultPath: defaultName,
    filters: [{ name: 'MP4 비디오', extensions: ['mp4'] }]
  })
  if (result.canceled || !result.filePath) return null
  return result.filePath
}

export async function showConfirmOverwriteDialog(window: BrowserWindow, pathLabel: string): Promise<boolean> {
  const result = await dialog.showMessageBox(window, {
    type: 'warning',
    buttons: ['취소', '덮어쓰기'],
    defaultId: 0,
    cancelId: 0,
    title: '파일 덮어쓰기 확인',
    message: '기존 파일을 덮어쓰시겠습니까?',
    detail: pathLabel
  })
  return result.response === 1
}

export function revealInFolder(absolutePath: string): void {
  shell.showItemInFolder(absolutePath)
}
