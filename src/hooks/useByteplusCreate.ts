// Third twin of useCreate's generate/cancel: the bring-your-own-key BytePlus
// Seedream lane. The current Create state goes straight from this machine to
// BytePlus with the user's own ModelArk key. No LU Cloud, no credits, no
// ComfyUI. Store choreography (isGenerating, progress, gallery) mirrors the
// other two lanes so every downstream component works unchanged; the seam
// lives in CreateExpProvider.
//
// Two intents only: 'image' (text to image) and 'edit' (the source image plus
// an instruction). Seedream edits by instruction, not by mask, so a painted
// mask is not sent.

import { useCallback } from 'react'
import { v4 as uuid } from 'uuid'
import { useCreateStore } from '../stores/createStore'
import { useByteplusStore } from '../stores/byteplusStore'
import { backendCall, isTauri } from '../api/backend'
import {
  ByteplusError,
  generateSeedream,
  seedreamModelById,
  seedreamSize,
  DEFAULT_SEEDREAM_MODEL,
} from '../api/byteplus/seedream'
import { checkPromptSafety, SAFETY_BLOCK_MESSAGE } from '../lib/render/safety'

// BytePlus caps a reference image at 30 MB. A data: URL is about 4/3 the size
// of the bytes it carries; check before the upload rather than after a 400.
const MAX_SOURCE_DATA_URL_CHARS = Math.floor(30 * 1024 * 1024 * (4 / 3))

// Module scope for the same reason useCloudCreate keeps its handle there: the
// generate() closure outlives the Create view's remount, and Cancel has to
// reach the run that is actually in flight. One run at a time (the store's
// isGenerating gate), so a singleton is correct.
let activeAbort: AbortController | null = null

/** True while a BytePlus run is in flight; CreateContext routes Cancel by it. */
export const hasActiveByteplusRun = (): boolean => activeAbort !== null

/** One Seedream run from the current Create state. Plain function (not a
 *  hook) so the whole contract is unit tested without a renderer. */
export async function runByteplusGenerate(): Promise<void> {
  const s = useCreateStore.getState()
  if (s.isGenerating) return
  const intent = s.intent()
  const bp = useByteplusStore.getState()

  s.setError(null)
  if (intent !== 'image' && intent !== 'edit') {
    s.setError('BytePlus Seedream makes and edits images. Pick Image or Edit.')
    return
  }
  if (!bp.apiKey) {
    s.setError('Add your BytePlus ModelArk API key first.')
    return
  }
  const prompt = s.prompt.trim()
  if (!prompt) {
    s.setError(intent === 'edit' ? 'Describe the change you want.' : 'Please enter a prompt.')
    return
  }
  if (intent === 'edit' && !s.source) {
    s.setError('Add a source image first.')
    return
  }
  // Same client side gate the LU Cloud lane runs. BytePlus applies its own
  // moderation on top; this one does not depend on theirs.
  if (checkPromptSafety(prompt).blocked) {
    s.setError(SAFETY_BLOCK_MESSAGE)
    return
  }
  if (intent === 'edit' && s.source && s.source.url.length > MAX_SOURCE_DATA_URL_CHARS) {
    s.setError('That source image is over the 30 MB BytePlus accepts. Use a smaller file.')
    return
  }

  const model = seedreamModelById(bp.model)?.id ?? DEFAULT_SEEDREAM_MODEL
  // An edit keeps the shape of its source; a fresh image takes the shape the
  // Aspect control shows. Either way the tier decides the pixel budget.
  const shapeW = intent === 'edit' && s.source?.width ? s.source.width : s.width
  const shapeH = intent === 'edit' && s.source?.height ? s.source.height : s.height
  const size = seedreamSize(shapeW, shapeH, bp.tier)

  s.setIsGenerating(true)
  s.setProgressPhase('sampling')
  s.setProgress(30, intent === 'edit' ? 'Editing with Seedream…' : 'Generating with Seedream…')
  const ac = new AbortController()
  activeAbort = ac
  const startedAt = Date.now()

  try {
    const result = await generateSeedream({
      apiKey: bp.apiKey,
      region: bp.region,
      signal: ac.signal,
      request: {
        model,
        prompt,
        images: intent === 'edit' && s.source ? [s.source.url] : [],
        size,
        watermark: bp.watermark,
      },
    })
    // The desktop proxy cannot abort a request that is already on the wire,
    // so a cancelled run still resolves. Drop it instead of adding an image
    // the user asked not to have. (BytePlus has billed it by then; there is
    // no cancel endpoint for a synchronous image call.)
    if (ac.signal.aborted) return

    const st = useCreateStore.getState()
    const dataUrl = `data:image/png;base64,${result.b64}`
    // Write the bytes to the app's image folder so the tile survives a
    // restart: partialize strips dataUrl, and there is no job to re-sign.
    let localPath: string | undefined
    if (isTauri()) {
      try {
        localPath = await backendCall<string>('save_hosted_image', { b64: result.b64, ext: 'png' })
      } catch {
        // Still shown and downloadable this session. Say so, quietly, by
        // leaving localPath empty; the render itself succeeded.
      }
    }
    st.setProgressPhase('complete')
    st.setProgress(100, 'Complete!')
    st.setLastGenTime(`${Math.round((Date.now() - startedAt) / 1000)}s`)
    st.addToPromptHistory(prompt)
    st.addToGallery({
      id: uuid(),
      type: 'image',
      // Empty like a cloud item: a filename means "ask ComfyUI for it" to the
      // download and display paths, and ComfyUI has never seen this image.
      filename: '',
      subfolder: '',
      prompt,
      negativePrompt: '',
      model,
      modelType: 'unknown',
      // Seedream takes none of these. Zeros, not the sliders' leftovers,
      // so the gallery does not claim settings that were never used.
      seed: 0,
      steps: 0,
      cfgScale: 0,
      sampler: '',
      scheduler: '',
      width: result.width || shapeW,
      height: result.height || shapeH,
      batchSize: 1,
      createdAt: Date.now(),
      dataUrl,
      localPath,
      intent,
    })
  } catch (err) {
    if (ac.signal.aborted) return
    const st = useCreateStore.getState()
    if (err instanceof ByteplusError) st.setError(err.message)
    else st.setError(`BytePlus request failed: ${err instanceof Error ? err.message : String(err)}`)
  } finally {
    // Only the run that owns the handle clears it; a cancelled run that
    // resolves late must not wipe a newer run's state.
    if (activeAbort === ac) {
      activeAbort = null
      const st = useCreateStore.getState()
      st.setIsGenerating(false)
      st.setProgress(0)
    }
  }
}

export function cancelByteplusRun(): void {
  const ac = activeAbort
  if (!ac) return
  ac.abort()
  // Free the surface right away. The request may still finish on the wire;
  // generate() sees the aborted signal and drops the result.
  activeAbort = null
  const st = useCreateStore.getState()
  st.setError(null)
  st.setIsGenerating(false)
  st.setProgress(0)
}

export function useByteplusCreate() {
  const generate = useCallback(() => runByteplusGenerate(), [])
  const cancel = useCallback(() => cancelByteplusRun(), [])
  return { generate, cancel }
}

/** Test hook: drop a handle a failed test left behind. */
export function __resetByteplusRunForTests(): void {
  activeAbort = null
}
