import { useEffect } from 'react'
import { useByteplusStore } from '../stores/byteplusStore'

/** Whether the bring-your-own-key Seedream lane has a key. Loads the saved key
 *  once per session, wherever the lane is first shown; `keyLoaded` stays false
 *  until the keychain has answered so nothing flashes a "no key" state. */
export function useByteplusKey(): { hasKey: boolean; keyLoaded: boolean } {
  const hasKey = useByteplusStore((s) => s.apiKey.length > 0)
  const keyLoaded = useByteplusStore((s) => s.keyLoaded)
  const hydrateKey = useByteplusStore((s) => s.hydrateKey)
  useEffect(() => { void hydrateKey() }, [hydrateKey])
  return { hasKey, keyLoaded }
}
