/**
 * Where the BytePlus key lives, and that switching Create onto the Seedream
 * lane never leaves the surface on a tab it cannot run.
 */
import { describe, it, expect, vi, beforeEach } from 'vitest'

const store = vi.hoisted(() => {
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
  return { map }
})

vi.mock('../../api/comfyui', () => ({ classifyModel: vi.fn(() => 'unknown') }))

const vault = new Map<string, string>()
let keychain = true
vi.mock('../../api/backend', () => ({
  secretGet: vi.fn(async (a: string) => { if (!keychain) throw new Error('unsupported'); return vault.get(a) ?? null }),
  secretSet: vi.fn(async (a: string, v: string) => { if (!keychain) throw new Error('unsupported'); vault.set(a, v) }),
  secretDelete: vi.fn(async (a: string) => { if (!keychain) throw new Error('unsupported'); vault.delete(a) }),
}))

import { useByteplusStore, __resetByteplusKeychainFlagForTests } from '../byteplusStore'
import { useCreateStore } from '../createStore'

const persisted = () => JSON.parse(store.map.get('lu-byteplus') ?? '{}')?.state ?? {}

beforeEach(() => {
  vault.clear()
  keychain = true
  __resetByteplusKeychainFlagForTests()
  useByteplusStore.setState({ apiKey: '', apiKeyFallback: '', keyLoaded: false })
})

describe('the API key', () => {
  it('goes to the OS keychain and leaves nothing in localStorage', async () => {
    await useByteplusStore.getState().setApiKey('key-abc')
    expect(vault.get('byteplus-ark')).toBe('key-abc')
    expect(useByteplusStore.getState().apiKey).toBe('key-abc')
    expect(persisted().apiKeyFallback).toBe('')
    expect(JSON.stringify(persisted())).not.toContain('key-abc')
  })

  it('never persists the plain key, with or without a keychain', async () => {
    keychain = false
    await useByteplusStore.getState().setApiKey('key-abc')
    expect(persisted()).not.toHaveProperty('apiKey')
    expect(JSON.stringify(persisted())).not.toContain('key-abc')
    // Without a keychain the obfuscated fallback is what survives a restart.
    expect(persisted().apiKeyFallback).toBeTruthy()
  })

  it('comes back after a restart on a platform without a keychain', async () => {
    keychain = false
    await useByteplusStore.getState().setApiKey('key-abc')
    useByteplusStore.setState({ apiKey: '', keyLoaded: false })
    await useByteplusStore.getState().hydrateKey()
    expect(useByteplusStore.getState().apiKey).toBe('key-abc')
    expect(useByteplusStore.getState().keyLoaded).toBe(true)
  })

  it('comes back from the keychain after a restart', async () => {
    vault.set('byteplus-ark', 'key-from-vault')
    await useByteplusStore.getState().hydrateKey()
    expect(useByteplusStore.getState().apiKey).toBe('key-from-vault')
  })

  it('no saved key is a loaded, empty state, not a pending one', async () => {
    await useByteplusStore.getState().hydrateKey()
    expect(useByteplusStore.getState()).toMatchObject({ apiKey: '', keyLoaded: true })
  })

  // People paste "Bearer xxx" straight out of a curl example, with spaces.
  it('strips a pasted Bearer prefix and whitespace', async () => {
    await useByteplusStore.getState().setApiKey('  Bearer key-abc \n')
    expect(useByteplusStore.getState().apiKey).toBe('key-abc')
  })

  it('removing the key clears the vault and the fallback', async () => {
    await useByteplusStore.getState().setApiKey('key-abc')
    await useByteplusStore.getState().clearApiKey()
    expect(vault.has('byteplus-ark')).toBe(false)
    expect(useByteplusStore.getState().apiKey).toBe('')
    expect(persisted().apiKeyFallback).toBe('')
  })
})

describe('switching Create onto the Seedream lane', () => {
  const reset = (patch: Record<string, unknown>) => useCreateStore.setState({
    backend: 'local', mode: 'image', imageSubMode: 'text2img', removebg: false,
    utilityOp: null, cloudOp: null, source: null, mask: null, error: null, ...patch,
  })
  const SRC = { filename: 'a.png', url: 'data:image/png;base64,QUJD', width: 10, height: 10 }

  it('from Image stays on Image', () => {
    reset({})
    useCreateStore.getState().setBackend('byteplus')
    expect(useCreateStore.getState().backend).toBe('byteplus')
    expect(useCreateStore.getState().intent()).toBe('image')
  })

  it('from Edit keeps the source and drops the mask Seedream would never get', () => {
    reset({ imageSubMode: 'img2img', source: SRC, mask: SRC })
    useCreateStore.getState().setBackend('byteplus')
    const s = useCreateStore.getState()
    expect(s.intent()).toBe('edit')
    expect(s.source).toEqual(SRC)
    expect(s.mask).toBeNull()
  })

  it('from any tab Seedream cannot run lands on Image', () => {
    for (const patch of [
      { mode: 'video' }, { removebg: true, imageSubMode: 'img2img' },
      { utilityOp: 'upscale' }, { cloudOp: 'music' }, { cloudOp: 'character' },
    ]) {
      reset(patch)
      useCreateStore.getState().setBackend('byteplus')
      expect(useCreateStore.getState().intent(), JSON.stringify(patch)).toBe('image')
    }
  })

  it('the backend axis is still never persisted', () => {
    reset({})
    useCreateStore.getState().setBackend('byteplus')
    const opts = (useCreateStore as unknown as { persist: { getOptions: () => { partialize: (s: unknown) => Record<string, unknown> } } }).persist.getOptions()
    expect(opts.partialize(useCreateStore.getState())).not.toHaveProperty('backend')
  })
})
