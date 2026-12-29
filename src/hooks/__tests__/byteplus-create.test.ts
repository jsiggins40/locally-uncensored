/**
 * The bring-your-own-key BytePlus Seedream lane, end to end below the UI:
 * what a run sends, what it records, and what it refuses to start.
 *
 * Run: npx vitest run src/hooks/__tests__/byteplus-create.test.ts
 */
import { describe, it, expect, vi, beforeEach } from 'vitest'

// zustand persist needs a localStorage at module load (vitest env is 'node').
vi.hoisted(() => {
  const map = new Map<string, string>()
  const ls = {
    getItem: (k: string) => (map.has(k) ? map.get(k)! : null),
    setItem: (k: string, v: string) => { map.set(k, String(v)) },
    removeItem: (k: string) => { map.delete(k) },
    clear: () => { map.clear() },
    key: (i: number) => [...map.keys()][i] ?? null,
    get length() { return map.size },
  }
  ;(globalThis as unknown as { localStorage: unknown }).localStorage = ls
  const g = globalThis as unknown as { window?: Record<string, unknown> }
  g.window = Object.assign(g.window ?? {}, { localStorage: ls })
})

vi.mock('../../api/comfyui', () => ({ classifyModel: vi.fn(() => 'unknown') }))

const generateSeedream = vi.fn()
vi.mock('../../api/byteplus/seedream', async (orig) => {
  const real = await orig<typeof import('../../api/byteplus/seedream')>()
  return { ...real, generateSeedream: (...a: unknown[]) => generateSeedream(...a) }
})

const backendCall = vi.fn()
let tauri = true
vi.mock('../../api/backend', () => ({
  backendCall: (...a: unknown[]) => backendCall(...a),
  isTauri: () => tauri,
  secretGet: vi.fn(async () => { throw new Error('no keychain') }),
  secretSet: vi.fn(async () => { throw new Error('no keychain') }),
  secretDelete: vi.fn(async () => { throw new Error('no keychain') }),
}))

import { useCreateStore } from '../../stores/createStore'
import { useByteplusStore } from '../../stores/byteplusStore'
import { ByteplusError } from '../../api/byteplus/seedream'
import {
  runByteplusGenerate,
  cancelByteplusRun,
  hasActiveByteplusRun,
  __resetByteplusRunForTests,
} from '../useByteplusCreate'

const SOURCE = { filename: '', url: 'data:image/png;base64,QUJD', width: 1920, height: 1080 }
const OK = { b64: 'UE5H', width: 2048, height: 2048 }

beforeEach(() => {
  generateSeedream.mockReset()
  backendCall.mockReset()
  backendCall.mockResolvedValue('/cfg/lu-labs/images/hosted-1.png')
  tauri = true
  __resetByteplusRunForTests()
  useCreateStore.setState({
    backend: 'byteplus', mode: 'image', imageSubMode: 'text2img', removebg: false,
    utilityOp: null, cloudOp: null, prompt: 'a lighthouse at dusk', negativePrompt: 'blurry',
    source: null, mask: null, width: 1024, height: 1024, isGenerating: false, error: null, gallery: [],
    steps: 30, cfgScale: 7, seed: 1234,
  })
  useByteplusStore.setState({
    apiKey: 'key-123', keyLoaded: true, region: 'ap-southeast',
    model: 'dola-seedream-5-5-261028', tier: '2K', watermark: false,
  })
})

describe('what a run sends', () => {
  it('text to image: the prompt, the picked model and region, no image', async () => {
    generateSeedream.mockResolvedValue(OK)
    await runByteplusGenerate()
    const arg = generateSeedream.mock.calls[0][0]
    expect(arg.apiKey).toBe('key-123')
    expect(arg.region).toBe('ap-southeast')
    expect(arg.request).toMatchObject({
      model: 'dola-seedream-5-5-261028', prompt: 'a lighthouse at dusk', images: [], size: '2048x2048', watermark: false,
    })
  })

  it('edit: the source goes along and the output keeps its shape, not the sliders', async () => {
    generateSeedream.mockResolvedValue({ b64: 'UE5H', width: 2736, height: 1536 })
    useCreateStore.setState({ imageSubMode: 'img2img', source: SOURCE, width: 1024, height: 1024 })
    await runByteplusGenerate()
    const { request } = generateSeedream.mock.calls[0][0]
    expect(request.images).toEqual([SOURCE.url])
    const [w, h] = request.size.split('x').map(Number)
    expect(w / h).toBeCloseTo(16 / 9, 1)
  })

  // Seedream edits by instruction. A mask painted on another backend must not
  // leak into the request as a second reference image.
  it('a painted mask is never sent', async () => {
    generateSeedream.mockResolvedValue(OK)
    useCreateStore.setState({
      imageSubMode: 'img2img', source: SOURCE,
      mask: { filename: '', url: 'data:image/png;base64,TUFTSw==', width: 1920, height: 1080 },
    })
    await runByteplusGenerate()
    expect(generateSeedream.mock.calls[0][0].request.images).toEqual([SOURCE.url])
  })

  it('the tier and the watermark choice follow the settings', async () => {
    generateSeedream.mockResolvedValue(OK)
    useByteplusStore.setState({ tier: '1K', watermark: true, region: 'eu-west' })
    await runByteplusGenerate()
    const arg = generateSeedream.mock.calls[0][0]
    expect(arg.region).toBe('eu-west')
    expect(arg.request.size).toBe('1024x1024')
    expect(arg.request.watermark).toBe(true)
  })
})

describe('what a run records', () => {
  it('lands one image in the gallery, saved to disk so it survives a restart', async () => {
    generateSeedream.mockResolvedValue(OK)
    await runByteplusGenerate()
    expect(backendCall).toHaveBeenCalledWith('save_hosted_image', { b64: 'UE5H', ext: 'png' })
    const [item] = useCreateStore.getState().gallery
    expect(item).toMatchObject({
      type: 'image', intent: 'image', model: 'dola-seedream-5-5-261028', filename: '',
      dataUrl: 'data:image/png;base64,UE5H', localPath: '/cfg/lu-labs/images/hosted-1.png',
      width: 2048, height: 2048, prompt: 'a lighthouse at dusk',
    })
    expect(useCreateStore.getState().isGenerating).toBe(false)
    expect(hasActiveByteplusRun()).toBe(false)
  })

  // Seedream has no seed, steps, CFG or negative prompt. Copying the sliders
  // into the gallery would claim settings that never reached the model.
  it('does not claim knobs Seedream never received', async () => {
    generateSeedream.mockResolvedValue(OK)
    await runByteplusGenerate()
    const [item] = useCreateStore.getState().gallery
    expect(item).toMatchObject({ seed: 0, steps: 0, cfgScale: 0, negativePrompt: '' })
  })

  it('a failed disk write still shows the image this session', async () => {
    generateSeedream.mockResolvedValue(OK)
    backendCall.mockRejectedValue(new Error('disk full'))
    await runByteplusGenerate()
    const [item] = useCreateStore.getState().gallery
    expect(item.dataUrl).toBe('data:image/png;base64,UE5H')
    expect(item.localPath).toBeUndefined()
    expect(useCreateStore.getState().error).toBeNull()
  })

  it('the browser dev build has no disk command and does not call it', async () => {
    tauri = false
    generateSeedream.mockResolvedValue(OK)
    await runByteplusGenerate()
    expect(backendCall).not.toHaveBeenCalled()
    expect(useCreateStore.getState().gallery).toHaveLength(1)
  })

  it('a BytePlus error reaches the user as the explained sentence, with nothing added to the gallery', async () => {
    generateSeedream.mockRejectedValue(new ByteplusError('BytePlus rejected the API key for Asia Pacific (Johor).', 401, 'AuthenticationError'))
    await runByteplusGenerate()
    const st = useCreateStore.getState()
    expect(st.error).toBe('BytePlus rejected the API key for Asia Pacific (Johor).')
    expect(st.gallery).toHaveLength(0)
    expect(st.isGenerating).toBe(false)
  })
})

describe('what a run refuses to start', () => {
  const refused = async () => {
    await runByteplusGenerate()
    expect(generateSeedream).not.toHaveBeenCalled()
    expect(useCreateStore.getState().isGenerating).toBe(false)
    return useCreateStore.getState().error
  }

  it('no key', async () => {
    useByteplusStore.setState({ apiKey: '' })
    expect(await refused()).toMatch(/API key/)
  })

  it('no prompt', async () => {
    useCreateStore.setState({ prompt: '   ' })
    expect(await refused()).toMatch(/prompt/)
  })

  it('edit without a source', async () => {
    useCreateStore.setState({ imageSubMode: 'img2img', source: null })
    expect(await refused()).toMatch(/source image/)
  })

  it('a tab Seedream cannot run', async () => {
    useCreateStore.setState({ mode: 'video' })
    expect(await refused()).toMatch(/Image or Edit/)
  })

  it('a source over the 30 MB BytePlus accepts, before uploading it', async () => {
    const huge = 'data:image/png;base64,' + 'A'.repeat(Math.floor(30 * 1024 * 1024 * (4 / 3)) + 10)
    useCreateStore.setState({ imageSubMode: 'img2img', source: { ...SOURCE, url: huge } })
    expect(await refused()).toMatch(/30 MB/)
  })

  // The same client side gate the LU Cloud lane runs. It does not depend on
  // BytePlus' own moderation, which sits on top of it.
  it('a prompt the app-wide safety gate blocks', async () => {
    useCreateStore.setState({ prompt: 'child porn' })
    expect(await refused()).toBeTruthy()
  })

  it('a second run while one is in flight', async () => {
    useCreateStore.setState({ isGenerating: true })
    await runByteplusGenerate()
    expect(generateSeedream).not.toHaveBeenCalled()
  })
})

describe('cancel', () => {
  // The desktop proxy cannot abort a request that is already on the wire, so
  // the call still resolves. The image must not appear after a Cancel.
  it('frees the surface at once and drops the late result', async () => {
    let finish!: (v: typeof OK) => void
    generateSeedream.mockReturnValue(new Promise((res) => { finish = res }))
    const run = runByteplusGenerate()
    expect(hasActiveByteplusRun()).toBe(true)
    expect(useCreateStore.getState().isGenerating).toBe(true)

    cancelByteplusRun()
    expect(hasActiveByteplusRun()).toBe(false)
    expect(useCreateStore.getState().isGenerating).toBe(false)

    finish(OK)
    await run
    expect(useCreateStore.getState().gallery).toHaveLength(0)
    expect(backendCall).not.toHaveBeenCalled()
    expect(useCreateStore.getState().error).toBeNull()
  })

  it('a cancelled run that resolves late does not end a newer run', async () => {
    let finishFirst!: (v: typeof OK) => void
    generateSeedream.mockReturnValueOnce(new Promise((res) => { finishFirst = res }))
    const first = runByteplusGenerate()
    cancelByteplusRun()

    let finishSecond!: (v: typeof OK) => void
    generateSeedream.mockReturnValueOnce(new Promise((res) => { finishSecond = res }))
    const second = runByteplusGenerate()
    finishFirst(OK)
    await first
    expect(useCreateStore.getState().isGenerating).toBe(true)
    expect(hasActiveByteplusRun()).toBe(true)

    finishSecond(OK)
    await second
    expect(useCreateStore.getState().gallery).toHaveLength(1)
    expect(useCreateStore.getState().isGenerating).toBe(false)
  })
})
