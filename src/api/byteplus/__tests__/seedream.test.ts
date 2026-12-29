import { describe, it, expect, vi, beforeEach } from 'vitest'

const localFetch = vi.fn()
const ensureProxyAllowsHost = vi.fn(async () => {})
vi.mock('../../backend', () => ({
  localFetch: (...a: unknown[]) => localFetch(...a),
  ensureProxyAllowsHost: (...a: unknown[]) => ensureProxyAllowsHost(...(a as [])),
}))

import {
  BYTEPLUS_REGIONS,
  ByteplusError,
  DEFAULT_SEEDREAM_MODEL,
  SEEDREAM_MODELS,
  SEEDREAM_TIERS,
  buildSeedreamBody,
  byteplusBaseUrl,
  explainByteplusError,
  generateSeedream,
  parseSeedreamResponse,
  seedreamSize,
} from '../seedream'

const dims = (s: string) => s.split('x').map(Number) as [number, number]

describe('seedreamSize', () => {
  // The documented contract: total pixels 921,600 to 8,294,400, aspect 1/16 to 16.
  it('always lands inside the documented pixel and aspect ranges', () => {
    const shapes: [number, number][] = [
      [1024, 1024], [512, 512], [1920, 1080], [1080, 1920], [4000, 250], [250, 4000],
      [6000, 6000], [64, 64], [3840, 2160], [1, 1000], [1000, 1], [0, 0], [-5, 10],
    ]
    for (const tier of SEEDREAM_TIERS) {
      for (const [w, h] of shapes) {
        const [ow, oh] = dims(seedreamSize(w, h, tier))
        const px = ow * oh
        expect(px, `${w}x${h} @ ${tier}`).toBeGreaterThanOrEqual(1280 * 720)
        expect(px, `${w}x${h} @ ${tier}`).toBeLessThanOrEqual(2880 * 2880)
        expect(ow / oh).toBeLessThanOrEqual(16.5)
        expect(oh / ow).toBeLessThanOrEqual(16.5)
        expect(ow % 16).toBe(0)
        expect(oh % 16).toBe(0)
      }
    }
  })

  it('gives the square sizes the docs list for each tier', () => {
    expect(seedreamSize(1024, 1024, '1K')).toBe('1024x1024')
    expect(seedreamSize(1024, 1024, '1.5K')).toBe('1536x1536')
    expect(seedreamSize(1024, 1024, '2K')).toBe('2048x2048')
  })

  it('keeps the shape of the picture that went in', () => {
    const [w, h] = dims(seedreamSize(1920, 1080, '2K'))
    expect(w / h).toBeCloseTo(16 / 9, 1)
    const [pw, ph] = dims(seedreamSize(1080, 1920, '1K'))
    expect(pw / ph).toBeCloseTo(9 / 16, 1)
  })

  it('a missing size falls back to square instead of NaN', () => {
    expect(seedreamSize(0, 0, '1K')).toBe('1024x1024')
    expect(seedreamSize(Number.NaN, 10, '1K')).toBe('1024x1024')
  })
})

describe('buildSeedreamBody', () => {
  const base = { model: DEFAULT_SEEDREAM_MODEL, prompt: 'a cat', size: '1024x1024', watermark: false }

  it('text to image carries no image field', () => {
    const body = buildSeedreamBody(base)
    expect(body).not.toHaveProperty('image')
    expect(body.model).toBe('dola-seedream-5-5-261028')
    expect(body.response_format).toBe('b64_json')
  })

  // BytePlus defaults watermark to TRUE. Leaving the field out would stamp
  // every image of a user who never asked for it.
  it('always states the watermark choice, false included', () => {
    expect(buildSeedreamBody(base).watermark).toBe(false)
    expect(buildSeedreamBody({ ...base, watermark: true }).watermark).toBe(true)
  })

  it('one reference is a string, several are an array', () => {
    expect(buildSeedreamBody({ ...base, images: ['data:image/png;base64,AA'] }).image).toBe('data:image/png;base64,AA')
    expect(buildSeedreamBody({ ...base, images: ['a', 'b'] }).image).toEqual(['a', 'b'])
    expect(buildSeedreamBody({ ...base, images: ['', ''] })).not.toHaveProperty('image')
  })
})

describe('parseSeedreamResponse', () => {
  it('reads the image and its real size', () => {
    const r = parseSeedreamResponse(JSON.stringify({ data: [{ b64_json: 'QUJD', size: '2048x1152' }] }), '1024x1024')
    expect(r).toEqual({ b64: 'QUJD', width: 2048, height: 1152 })
  })

  it('falls back to the requested size when the reply names none', () => {
    const r = parseSeedreamResponse(JSON.stringify({ data: [{ b64_json: 'QUJD' }] }), '1536x1536')
    expect(r.width).toBe(1536)
  })

  it('a 200 whose only entry is an error throws that error', () => {
    const text = JSON.stringify({ data: [{ error: { code: 'OutputImageSensitiveContentDetected', message: 'blocked' } }] })
    expect(() => parseSeedreamResponse(text, '1024x1024')).toThrowError(ByteplusError)
    try { parseSeedreamResponse(text, '1024x1024') } catch (e) {
      expect((e as ByteplusError).code).toBe('OutputImageSensitiveContentDetected')
    }
  })

  it('an empty or broken reply is an error, never a blank image', () => {
    expect(() => parseSeedreamResponse('{"data":[]}', '1024x1024')).toThrowError(/no image/)
    expect(() => parseSeedreamResponse('<html>', '1024x1024')).toThrowError(/not valid JSON/)
  })
})

describe('explainByteplusError', () => {
  const model = DEFAULT_SEEDREAM_MODEL

  // Both of these were hit for real while setting the lane up: an account
  // Secret Access Key pasted as the API key, and a key from the other region.
  // BytePlus answers both with the same "API key format is incorrect".
  it('a rejected key names the two real causes', () => {
    const msg = explainByteplusError(401, 'AuthenticationError', 'The API key format is incorrect.', 'ap-southeast', model)
    expect(msg).toMatch(/ModelArk API key/)
    expect(msg).toMatch(/Secret Access Key/)
    expect(msg).toMatch(/region/)
    expect(msg).toMatch(/Asia Pacific/)
  })

  // Also hit for real: a Europe key cannot see Seedream 5.5 at all.
  it('a missing model says to activate it and that Europe carries less', () => {
    const msg = explainByteplusError(404, 'InvalidEndpointOrModel.NotFound', 'does not exist or you do not have access', 'eu-west', model)
    expect(msg).toMatch(/Seedream 5\.5/)
    expect(msg).toMatch(/Europe/)
    expect(msg).toMatch(/Model activation/)
    // The Europe remark is for Europe keys only.
    const asia = explainByteplusError(404, 'ModelNotOpen', 'has not activated the model', 'ap-southeast', model)
    expect(asia).toMatch(/Model activation/)
    expect(asia).not.toMatch(/Europe/)
  })

  // A timeout is not "check your internet": the image may exist and be billed.
  it('a timeout warns that the image may have been billed', () => {
    const msg = explainByteplusError(500, '', 'proxy_localhost: operation timed out', 'ap-southeast', model)
    expect(msg).toMatch(/did not answer in time/)
    expect(msg).toMatch(/billed/)
  })

  it('moderation is reported as theirs and not adjustable here', () => {
    const msg = explainByteplusError(400, 'InputTextSensitiveContentDetected', 'sensitive', 'ap-southeast', model)
    expect(msg).toMatch(/content rules/)
    expect(msg).toMatch(/cannot be changed here/)
  })

  it('a request that never left the machine is not called a BytePlus outage', () => {
    const msg = explainByteplusError(500, '', "proxy_localhost: host 'x' not allowed", 'ap-southeast', model)
    expect(msg).toMatch(/Could not reach BytePlus/)
    expect(explainByteplusError(503, '', 'upstream', 'ap-southeast', model)).toMatch(/server error \(503\)/)
  })

  it('rate limits and an empty balance get their own sentence', () => {
    expect(explainByteplusError(429, 'RateLimitExceeded', '', 'ap-southeast', model)).toMatch(/rate limiting/)
    expect(explainByteplusError(403, 'AccountOverdueError', 'overdue balance', 'ap-southeast', model)).toMatch(/balance/)
  })
})

describe('generateSeedream', () => {
  beforeEach(() => { localFetch.mockReset(); ensureProxyAllowsHost.mockClear() })
  const request = { model: DEFAULT_SEEDREAM_MODEL, prompt: 'a cat', size: '1024x1024', watermark: false }

  it('posts to the picked region with the key as a bearer and registers the host first', async () => {
    localFetch.mockResolvedValue(new Response(JSON.stringify({ data: [{ b64_json: 'QUJD', size: '1024x1024' }] }), { status: 200 }))
    const r = await generateSeedream({ apiKey: '  key-123  ', region: 'eu-west', request })
    expect(r.b64).toBe('QUJD')
    expect(ensureProxyAllowsHost).toHaveBeenCalledWith('https://ark.eu-west.bytepluses.com/api/v3')
    const [url, init] = localFetch.mock.calls[0] as [string, { method: string; headers: Record<string, string>; body: string }]
    expect(url).toBe('https://ark.eu-west.bytepluses.com/api/v3/images/generations')
    expect(init.method).toBe('POST')
    expect(init.headers.Authorization).toBe('Bearer key-123')
    expect(JSON.parse(init.body).model).toBe(DEFAULT_SEEDREAM_MODEL)
  })

  it('turns an HTTP error into the explained message, keeping status and code', async () => {
    // A fresh Response per call: a body can only be read once.
    localFetch.mockImplementation(async () => new Response(JSON.stringify({ error: { code: 'AuthenticationError', message: 'The API key format is incorrect.' } }), { status: 401 }))
    await expect(generateSeedream({ apiKey: 'k', region: 'ap-southeast', request })).rejects.toMatchObject({
      name: 'ByteplusError', status: 401, code: 'AuthenticationError',
    })
    await expect(generateSeedream({ apiKey: 'k', region: 'ap-southeast', request })).rejects.toThrow(/ModelArk API key/)
  })

  it('explains a moderated image that arrives inside a 200', async () => {
    localFetch.mockResolvedValue(new Response(JSON.stringify({ data: [{ error: { code: 'OutputImageSensitiveContentDetected', message: 'x' } }] }), { status: 200 }))
    await expect(generateSeedream({ apiKey: 'k', region: 'ap-southeast', request })).rejects.toThrow(/content rules/)
  })
})

describe('catalog', () => {
  it('both documented regions resolve, and an unknown one falls back to the first', () => {
    expect(byteplusBaseUrl('ap-southeast')).toBe('https://ark.ap-southeast.bytepluses.com/api/v3')
    expect(byteplusBaseUrl('eu-west')).toBe('https://ark.eu-west.bytepluses.com/api/v3')
    expect(byteplusBaseUrl('nowhere' as never)).toBe(BYTEPLUS_REGIONS[0].baseUrl)
  })

  it('Seedream 5.5 is the default and every model id is unique', () => {
    expect(DEFAULT_SEEDREAM_MODEL).toBe('dola-seedream-5-5-261028')
    expect(new Set(SEEDREAM_MODELS.map((m) => m.id)).size).toBe(SEEDREAM_MODELS.length)
  })
})
