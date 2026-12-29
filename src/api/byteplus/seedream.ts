// BytePlus ModelArk — Seedream image generation and instruction based editing,
// called with the user's OWN API key (bring your own key). Nothing here touches
// LU Cloud: the request goes from this machine straight to BytePlus.
//
// Contract (docs.byteplus.com, Image generation API, read 2026-12-29):
//   POST {base}/images/generations   Authorization: Bearer <ModelArk API key>
//   body: model, prompt, image? (URL or data: URI, string or string[]),
//         size ("1K"/"1.5K"/"2K" or "WxH"), output_format, response_format,
//         watermark (DEFAULT TRUE on their side)
//   200:  { data: [{ b64_json | url, size }] }
//   4xx:  { error: { code, message } }
//
// Regions are isolated: a key made in one region only works on that region's
// host, and the EU region carries only part of the catalog. Both facts show up
// as errors a user cannot decode on their own, so explainError spells them out.
//
// Seedream takes no seed, no negative prompt, no steps and no CFG. The Create
// surface hides those knobs on this backend instead of sending values that
// would be silently dropped.

import { ensureProxyAllowsHost, localFetch } from '../backend'

export type ByteplusRegion = 'ap-southeast' | 'eu-west'

export const BYTEPLUS_REGIONS: { id: ByteplusRegion; label: string; baseUrl: string }[] = [
  { id: 'ap-southeast', label: 'Asia Pacific (Johor)', baseUrl: 'https://ark.ap-southeast.bytepluses.com/api/v3' },
  { id: 'eu-west', label: 'Europe (Dublin)', baseUrl: 'https://ark.eu-west.bytepluses.com/api/v3' },
]

export function byteplusBaseUrl(region: ByteplusRegion): string {
  return (BYTEPLUS_REGIONS.find((r) => r.id === region) ?? BYTEPLUS_REGIONS[0]).baseUrl
}

export interface SeedreamModel {
  id: string
  label: string
  /** Reference images one request may carry. */
  maxRefs: number
}

// Only the generation that shares one size contract (1K / 1.5K / 2K, total
// pixels 921,600 to 8,294,400). The older lite / 4.5 / 4.0 models use other
// pixel ranges; offering them here would mean requests that 400 on size.
export const SEEDREAM_MODELS: SeedreamModel[] = [
  { id: 'dola-seedream-5-5-261028', label: 'Seedream 5.5', maxRefs: 10 },
  { id: 'dola-seedream-5-0-pro-260628', label: 'Seedream 5.0 Pro', maxRefs: 10 },
  { id: 'dola-seedream-5-0-flash-260915', label: 'Seedream 5.0 Flash', maxRefs: 10 },
]

export const DEFAULT_SEEDREAM_MODEL = SEEDREAM_MODELS[0].id

export function seedreamModelById(id: string): SeedreamModel | undefined {
  return SEEDREAM_MODELS.find((m) => m.id === id)
}

export type SeedreamTier = '1K' | '1.5K' | '2K'
export const SEEDREAM_TIERS: SeedreamTier[] = ['1K', '1.5K', '2K']

const TIER_EDGE: Record<SeedreamTier, number> = { '1K': 1024, '1.5K': 1536, '2K': 2048 }
const MIN_PIXELS = 1280 * 720
const MAX_PIXELS = 2880 * 2880
const MAX_ASPECT = 16

/**
 * The exact "WxH" to request for a wanted aspect ratio at a resolution tier.
 *
 * Sending the bare tier lets the model pick the shape from the prompt, which
 * for an edit means the result can come back in a different aspect ratio than
 * the picture that went in. Spending the tier's pixel budget on the caller's
 * own ratio keeps an edit the shape of its source and a fresh image the shape
 * the Aspect control shows. Sides are multiples of 16; the result always sits
 * inside the documented pixel and aspect ranges.
 */
export function seedreamSize(width: number, height: number, tier: SeedreamTier): string {
  const edge = TIER_EDGE[tier] ?? TIER_EDGE['2K']
  let aspect = width > 0 && height > 0 ? width / height : 1
  aspect = Math.min(MAX_ASPECT, Math.max(1 / MAX_ASPECT, aspect))
  const area = edge * edge
  const snap = (v: number) => Math.max(16, Math.round(v / 16) * 16)
  let w = snap(Math.sqrt(area * aspect))
  let h = snap(Math.sqrt(area / aspect))
  // Rounding can nudge an extreme ratio just outside the range; walk the
  // longer side back in rather than send a request that is known to 400.
  while (w * h > MAX_PIXELS) { if (w >= h) w -= 16; else h -= 16 }
  while (w * h < MIN_PIXELS) { if (w >= h) w += 16; else h += 16 }
  return `${w}x${h}`
}

export interface SeedreamRequest {
  model: string
  prompt: string
  /** data: URIs (or public URLs) of the reference images; empty for text to image. */
  images?: string[]
  size: string
  watermark: boolean
}

/** The JSON body BytePlus expects. Pure, so the wire format is unit tested. */
export function buildSeedreamBody(req: SeedreamRequest): Record<string, unknown> {
  const body: Record<string, unknown> = {
    model: req.model,
    prompt: req.prompt,
    size: req.size,
    output_format: 'png',
    // Bytes inline: one round trip, and nothing depends on a download link
    // that BytePlus deletes after 24 hours.
    response_format: 'b64_json',
    // Their default is TRUE. Always say it out loud.
    watermark: req.watermark,
  }
  const images = (req.images ?? []).filter(Boolean)
  if (images.length === 1) body.image = images[0]
  else if (images.length > 1) body.image = images
  return body
}

export interface SeedreamResult {
  /** Raw base64 PNG, no data: prefix. */
  b64: string
  width: number
  height: number
}

export class ByteplusError extends Error {
  readonly status: number
  readonly code: string
  constructor(message: string, status: number, code: string) {
    super(message)
    this.name = 'ByteplusError'
    this.status = status
    this.code = code
  }
}

/** Pull `{ error: { code, message } }` out of a response body, tolerating junk. */
function readApiError(text: string): { code: string; message: string } {
  try {
    const j = JSON.parse(text) as { error?: { code?: unknown; message?: unknown } | string }
    if (j && typeof j.error === 'object' && j.error) {
      return { code: String(j.error.code ?? ''), message: String(j.error.message ?? '') }
    }
    if (j && typeof j.error === 'string') return { code: '', message: j.error }
  } catch { /* not JSON */ }
  return { code: '', message: text.slice(0, 300) }
}

/**
 * Turn a BytePlus failure into a sentence that names the fix. Their raw
 * messages are accurate and useless to a first time user: "The API key format
 * is incorrect" is what you get for pasting the account's Secret Access Key,
 * and for a key from the other region.
 */
export function explainByteplusError(status: number, code: string, message: string, region: ByteplusRegion, model: string): string {
  const c = code.toLowerCase()
  const m = message.toLowerCase()
  const regionLabel = BYTEPLUS_REGIONS.find((r) => r.id === region)?.label ?? region
  if (status === 401 || c.includes('authentication') || c.includes('unauthorized')) {
    return (
      `BytePlus rejected the API key for ${regionLabel}. Use a ModelArk API key (ModelArk console, API Key Management), ` +
      'not the account Access Key ID or Secret Access Key, and make sure it was created in the region selected here: ' +
      'keys do not work across regions.'
    )
  }
  if (status === 404 || c.includes('notfound') || c.includes('invalidendpointormodel')) {
    const label = seedreamModelById(model)?.label ?? model
    return (
      `${label} is not available to this key in ${regionLabel}. Activate it under Model activation in the ModelArk console.` +
      (region === 'eu-west' ? ' The Europe region only carries part of the catalog, so the model may exist in Asia Pacific only.' : '')
    )
  }
  if (status === 429 || c.includes('ratelimit') || c.includes('quota')) {
    return 'BytePlus is rate limiting this key or its quota is used up. Wait a moment, or check the balance in the ModelArk console.'
  }
  if (status === 402 || c.includes('balance') || c.includes('overdue') || m.includes('balance') || m.includes('overdue')) {
    return 'The BytePlus account has no usable balance. Top it up in the BytePlus console, then try again.'
  }
  if (c.includes('sensitive') || c.includes('moderation') || c.includes('risk') || m.includes('sensitive') || m.includes('moderation')) {
    return 'BytePlus declined this request under its content rules. The check runs on their side and cannot be changed here. Rephrase the prompt or use a different image.'
  }
  // localFetch folds a request that never left the machine into a 500 whose
  // body carries the proxy's own text. That is a connection problem here, not a
  // BytePlus outage, and saying "server error" would send the user to the
  // wrong place.
  if (status >= 500 && (m.includes('timed out') || m.includes('timeout'))) {
    return 'BytePlus did not answer in time. If the image was made on their side it may still have been billed; check Usage in the ModelArk console before trying again.'
  }
  if (status >= 500 && (m.includes('proxy_localhost') || m.includes('failed to fetch') || m.includes('not allowed'))) {
    return 'Could not reach BytePlus from this machine. Check the internet connection and any firewall or proxy, then try again.'
  }
  if (status >= 500) {
    return `BytePlus had a server error (${status}). Nothing was generated; try again in a moment.`
  }
  return message ? `BytePlus: ${message}` : `BytePlus request failed (${status}).`
}

/** "2048x2048" → numbers; falls back to what was requested. */
function parseSize(size: unknown, fallback: string): { width: number; height: number } {
  const pick = (s: unknown) => {
    const m = typeof s === 'string' ? /^(\d+)\s*x\s*(\d+)$/i.exec(s.trim()) : null
    return m ? { width: Number(m[1]), height: Number(m[2]) } : null
  }
  return pick(size) ?? pick(fallback) ?? { width: 0, height: 0 }
}

/** Read the first usable image out of a 200 body. Throws ByteplusError on a per image error. */
export function parseSeedreamResponse(text: string, requestedSize: string): SeedreamResult {
  let json: { data?: Array<{ b64_json?: unknown; size?: unknown; error?: { code?: unknown; message?: unknown } }>; error?: unknown }
  try {
    json = JSON.parse(text)
  } catch {
    throw new ByteplusError('BytePlus sent a reply that is not valid JSON.', 200, 'bad_response')
  }
  const items = Array.isArray(json?.data) ? json.data : []
  const ok = items.find((d) => typeof d?.b64_json === 'string' && d.b64_json.length > 0)
  if (ok) {
    return { b64: ok.b64_json as string, ...parseSize(ok.size, requestedSize) }
  }
  // A 200 whose only entry is an error is how a moderated image comes back.
  const failed = items.find((d) => d?.error)
  if (failed?.error) {
    throw new ByteplusError(String(failed.error.message ?? 'image failed'), 200, String(failed.error.code ?? ''))
  }
  throw new ByteplusError('BytePlus returned no image.', 200, 'empty_response')
}

/**
 * One image from Seedream. Goes through the Rust proxy in the desktop app (the
 * webview CSP has no entry for BytePlus, and a public host needs registering
 * first) and through a plain fetch in the browser dev build.
 */
export async function generateSeedream(opts: {
  apiKey: string
  region: ByteplusRegion
  request: SeedreamRequest
  signal?: AbortSignal
}): Promise<SeedreamResult> {
  const { apiKey, region, request, signal } = opts
  const base = byteplusBaseUrl(region)
  await ensureProxyAllowsHost(base)
  const res = await localFetch(`${base}/images/generations`, {
    method: 'POST',
    body: JSON.stringify(buildSeedreamBody(request)),
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${apiKey.trim()}` },
    signal,
    // Images take seconds, not minutes, but a 2K edit with several references
    // can run long. Well under the proxy's 300 s default so a hung request ends.
    timeoutMs: 180_000,
  })
  const text = await res.text()
  if (!res.ok) {
    const { code, message } = readApiError(text)
    throw new ByteplusError(explainByteplusError(res.status, code, message, region, request.model), res.status, code)
  }
  try {
    return parseSeedreamResponse(text, request.size)
  } catch (e) {
    if (e instanceof ByteplusError && e.code !== 'bad_response' && e.code !== 'empty_response') {
      throw new ByteplusError(explainByteplusError(200, e.code, e.message, region, request.model), 200, e.code)
    }
    throw e
  }
}
