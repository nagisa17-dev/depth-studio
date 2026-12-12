// 오른쪽 설정 패널 — OUTPUT/MODEL/PROCESSING/DEPTH STYLE + 고정 action row (depth_plan.md §7.2)
import { useCallback, type ReactNode } from 'react'
import { COMPUTE_UNITS_OPTIONS, type JobSettings } from '../../shared/protocol'
import { isCancelable, isStartable } from '../state/fsm'
import { COMPUTE_UNITS_LABEL } from '../state/computeUnitsLabel'
import type { AppAction, AppState } from '../state/appReducer'

// F1: App.tsx의 __TEST__.startForTest 훅이 그대로 재사용한다 — 실제 Start 버튼과 다른 디스패치 순서를
// 테스트가 별도로 베끼면 둘이 갈라질 때 테스트가 실사용과 다른 경로를 검증하게 된다(L-014).
export async function startJobFlow(dispatch: (action: AppAction) => void, settings: JobSettings): Promise<void> {
  dispatch({ kind: 'start-requested' })
  try {
    const { jobId } = await window.depthStudio.start(settings)
    dispatch({ kind: 'job-started', jobId })
  } catch (err) {
    dispatch({ kind: 'start-failed', message: err instanceof Error ? err.message : String(err) })
  }
}

interface SettingsPanelProps {
  state: AppState
  dispatch: (action: AppAction) => void
}

function deriveDefaultOutputName(inputFileName: string): string {
  const dot = inputFileName.lastIndexOf('.')
  const base = dot > 0 ? inputFileName.slice(0, dot) : inputFileName
  return `${base}.depth.mp4`
}

interface RadioOption<T extends string | number> {
  value: T
  label: string
}

function RadioGroup<T extends string | number>({
  name,
  legend,
  options,
  value,
  onChange,
  disabled
}: {
  name: string
  legend: string
  options: RadioOption<T>[]
  value: T
  onChange: (value: T) => void
  disabled?: boolean
}): ReactNode {
  return (
    <fieldset className="radio-group">
      <legend>{legend}</legend>
      {options.map((option) => (
        <label key={String(option.value)} className="radio-group__option">
          <input
            type="radio"
            name={name}
            checked={value === option.value}
            disabled={disabled}
            onChange={() => onChange(option.value)}
          />
          {option.label}
        </label>
      ))}
    </fieldset>
  )
}

export function SettingsPanel({ state, dispatch }: SettingsPanelProps) {
  const busy = !isStartable(state.engineState) && state.engineState !== 'idle' && state.engineState !== 'probing'
  const startable = isStartable(state.engineState) && state.outputPath !== null
  const cancelable = isCancelable(state.engineState)

  const updateSettings = useCallback(
    (partial: Partial<JobSettings>) => dispatch({ kind: 'settings-changed', settings: partial }),
    [dispatch]
  )

  const handleBrowseOutput = useCallback(async () => {
    const defaultName = state.input ? deriveDefaultOutputName(state.input.fileName) : 'depth-output.mp4'
    const outputPath = await window.depthStudio.selectOutput(defaultName)
    if (outputPath) dispatch({ kind: 'output-selected', path: outputPath })
  }, [state.input, dispatch])

  const handleStart = useCallback(async () => {
    if (!startable) return
    await startJobFlow(dispatch, state.settings)
  }, [startable, state.settings, dispatch])

  const handleCancel = useCallback(async () => {
    if (!cancelable) return
    dispatch({ kind: 'cancel-requested' })
    await window.depthStudio.cancel()
  }, [cancelable, dispatch])

  return (
    <section className="column column--settings" aria-labelledby="settings-column-heading">
      <h2 id="settings-column-heading" className="column__heading">
        설정
      </h2>

      <div className="settings-group">
        <h3>OUTPUT</h3>
        <p className="settings-group__path" title={state.outputPath ?? undefined}>
          {state.outputPath ?? '출력 경로가 선택되지 않았습니다'}
        </p>
        <button type="button" className="button button--secondary" onClick={() => void handleBrowseOutput()} disabled={busy}>
          찾아보기…
        </button>
        <p className="settings-group__fixed-note">MP4 / H.264</p>
        {/* F12: 출력에 오디오 트랙이 없다는 사실은 재생해 보기 전까진 잘 드러나지 않는다 — 미리 명시한다. */}
        <p className="settings-group__fixed-note">오디오 트랙 없음 (뎁스맵 영상만 출력)</p>
      </div>

      <div className="settings-group">
        <h3>MODEL</h3>
        <p className="settings-group__fixed-note">Depth Anything V2 Small F16 (번들됨)</p>
        <details className="settings-advanced">
          <summary>Advanced diagnostics</summary>
          {/* Phase 2 완료 — JobSettings.computeUnits가 실제로 엔진(MLComputeUnits)까지 전달된다. */}
          <RadioGroup
            name="computeUnits"
            legend="Compute Units"
            disabled={busy}
            value={state.settings.computeUnits}
            onChange={(computeUnits) => updateSettings({ computeUnits })}
            options={COMPUTE_UNITS_OPTIONS.map((value) => ({ value, label: COMPUTE_UNITS_LABEL[value] }))}
          />
        </details>
      </div>

      <div className="settings-group">
        <h3>PROCESSING</h3>
        <RadioGroup
          name="maxSide"
          legend="출력 최대변"
          disabled={busy}
          value={state.settings.maxSide}
          onChange={(maxSide) => updateSettings({ maxSide })}
          options={[
            { value: 512, label: '512' },
            { value: 768, label: '768 (권장)' },
            { value: 1024, label: '1024' },
            { value: 0, label: '원본' }
          ]}
        />
        <p className="settings-group__fixed-note">출력 FPS: 30 (고정)</p>
        <RadioGroup
          name="previewFps"
          legend="Preview"
          disabled={busy}
          value={state.settings.previewFps}
          onChange={(previewFps) => updateSettings({ previewFps })}
          options={[
            { value: 2, label: '2fps' },
            { value: 5, label: '5fps (기본)' },
            { value: 0, label: '끄기' }
          ]}
        />
      </div>

      <div className="settings-group">
        <h3>DEPTH STYLE</h3>
        <RadioGroup
          name="style"
          legend="색상 팔레트"
          disabled={busy}
          value={state.settings.style}
          onChange={(style) => updateSettings({ style })}
          options={[
            { value: 'gray', label: 'Grayscale' },
            { value: 'inferno', label: 'Inferno' },
            { value: 'viridis', label: 'Viridis' }
          ]}
        />
        {/* invert=false(기본) -> 가까움=흰색, invert=true -> 가까움=검은색. 방향 반전 버그 방지를 위해 명시. */}
        <RadioGroup
          name="invert"
          legend="근접 색상"
          disabled={busy}
          value={state.settings.invert ? 'black' : 'white'}
          onChange={(v) => updateSettings({ invert: v === 'black' })}
          options={[
            { value: 'white', label: '가까움 = 흰색' },
            { value: 'black', label: '가까움 = 검은색' }
          ]}
        />
        <label className="settings-slider">
          Temporal smoothing: {state.settings.smoothing.toFixed(2)}
          <input
            type="range"
            min={0}
            max={0.95}
            step={0.01}
            value={state.settings.smoothing}
            disabled={busy}
            onChange={(event) => updateSettings({ smoothing: Number(event.target.value) })}
            aria-label="Temporal smoothing"
          />
        </label>
      </div>

      <div className="action-row">
        <button type="button" className="button button--primary" onClick={() => void handleStart()} disabled={!startable}>
          ▶ Start
        </button>
        <button type="button" className="button button--danger" onClick={() => void handleCancel()} disabled={!cancelable}>
          {state.cancelling ? '취소 중…' : 'Cancel'}
        </button>
      </div>
    </section>
  )
}
