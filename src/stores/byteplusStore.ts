// Settings for the bring-your-own-key BytePlus Seedream backend on Create.
//
// The API key follows the same rule as the chat provider keys (providerStore):
// the OS keychain where there is one (Windows Credential Manager, macOS
// Keychain), and the app's obfuscated localStorage slot where there is not
// (Linux desktop, the browser dev build). It is never sent anywhere except to
// the BytePlus region the user picked.

import { create } from 'zustand'
import { persist } from 'zustand/middleware'
import { secretGet, secretSet, secretDelete } from '../api/backend'
import {
  DEFAULT_SEEDREAM_MODEL,
  seedreamModelById,
  type ByteplusRegion,
  type SeedreamTier,
} from '../api/byteplus/seedream'

const KEYCHAIN_ACCOUNT = 'byteplus-ark'

// Same reversible wrap providerStore uses. Not encryption: it only keeps the
// key from being readable at a glance in a localStorage dump on the platforms
// that have no keychain.
function obfuscate(key: string): string {
  try { return btoa(key.split('').reverse().join('')) } catch { return key }
}
function deobfuscate(encoded: string): string {
  try { return atob(encoded).split('').reverse().join('') } catch { return encoded }
}

// True once the OS keychain has taken the key. partialize then stops writing
// the fallback copy to localStorage.
let keyInKeychain = false

interface ByteplusState {
  region: ByteplusRegion
  model: string
  tier: SeedreamTier
  watermark: boolean
  /** In memory only. Loaded by hydrateKey, written by setApiKey. */
  apiKey: string
  /** Persisted fallback copy for platforms without a keychain. */
  apiKeyFallback: string
  /** False until hydrateKey has answered, so the key card never flashes. */
  keyLoaded: boolean
  setRegion: (region: ByteplusRegion) => void
  setModel: (model: string) => void
  setTier: (tier: SeedreamTier) => void
  setWatermark: (watermark: boolean) => void
  setApiKey: (key: string) => Promise<void>
  clearApiKey: () => Promise<void>
  hydrateKey: () => Promise<void>
}

export const useByteplusStore = create<ByteplusState>()(
  persist(
    (set, get) => ({
      region: 'ap-southeast',
      model: DEFAULT_SEEDREAM_MODEL,
      tier: '2K',
      watermark: false,
      apiKey: '',
      apiKeyFallback: '',
      keyLoaded: false,
      setRegion: (region) => set({ region }),
      setModel: (model) => set({ model }),
      setTier: (tier) => set({ tier }),
      setWatermark: (watermark) => set({ watermark }),
      setApiKey: async (raw) => {
        // People paste "Bearer xxx" straight out of a curl example.
        const key = raw.trim().replace(/^Bearer\s+/i, '').trim()
        if (!key) return get().clearApiKey()
        try {
          await secretSet(KEYCHAIN_ACCOUNT, key)
          keyInKeychain = true
          set({ apiKey: key, apiKeyFallback: '', keyLoaded: true })
        } catch {
          keyInKeychain = false
          set({ apiKey: key, apiKeyFallback: obfuscate(key), keyLoaded: true })
        }
      },
      clearApiKey: async () => {
        try { await secretDelete(KEYCHAIN_ACCOUNT) } catch { /* no keychain here */ }
        keyInKeychain = false
        set({ apiKey: '', apiKeyFallback: '', keyLoaded: true })
      },
      hydrateKey: async () => {
        if (get().keyLoaded) return
        try {
          const stored = await secretGet(KEYCHAIN_ACCOUNT)
          if (stored) {
            keyInKeychain = true
            set({ apiKey: stored, apiKeyFallback: '', keyLoaded: true })
            return
          }
        } catch { /* no keychain on this platform: fall through */ }
        const fallback = get().apiKeyFallback
        set({ apiKey: fallback ? deobfuscate(fallback) : '', keyLoaded: true })
      },
    }),
    {
      name: 'lu-byteplus',
      version: 1,
      partialize: (s) => ({
        region: s.region,
        model: s.model,
        tier: s.tier,
        watermark: s.watermark,
        apiKeyFallback: keyInKeychain ? '' : s.apiKeyFallback,
      }),
      merge: (persisted: unknown, current) => {
        const p = (persisted ?? {}) as Partial<ByteplusState>
        const merged = { ...current, ...p, apiKey: '', keyLoaded: false }
        // A model id that left the catalog must not strand the picker.
        if (!seedreamModelById(merged.model)) merged.model = DEFAULT_SEEDREAM_MODEL
        if (merged.region !== 'ap-southeast' && merged.region !== 'eu-west') merged.region = 'ap-southeast'
        if (merged.tier !== '1K' && merged.tier !== '1.5K' && merged.tier !== '2K') merged.tier = '2K'
        return merged
      },
    },
  ),
)

/** Test hook: the keychain flag is module state. */
export function __resetByteplusKeychainFlagForTests(): void {
  keyInKeychain = false
}
