// Everything the Create surface shows for the bring-your-own-key BytePlus
// Seedream backend: the switch into it, its model picker, the key setup card
// and its settings block. Kept in one file so the other Create components only
// gain an `if (backend === 'byteplus')` and nothing BytePlus specific.

import { useState } from 'react'
import { KeyRound, ExternalLink } from 'lucide-react'
import { useCreateStore } from '../../../stores/createStore'
import { useByteplusStore } from '../../../stores/byteplusStore'
import { useSettingsStore } from '../../../stores/settingsStore'
import { openExternal } from '../../../api/backend'
import {
  BYTEPLUS_REGIONS,
  SEEDREAM_MODELS,
  SEEDREAM_TIERS,
  DEFAULT_SEEDREAM_MODEL,
  seedreamModelById,
  type ByteplusRegion,
  type SeedreamTier,
} from '../../../api/byteplus/seedream'
import { useCreateExp } from './CreateContext'
import { Button } from '../ui/Button'
import { EmptyState } from '../ui/EmptyState'
import { Section } from '../ui/Section'
import { Segmented } from '../ui/Segmented'
import { Select, type SelectOption } from '../ui/Select'
import { Tooltip } from '../ui/Tooltip'

const BYOK_BADGE = { label: 'Your key', color: 'bg-emerald-500/15 text-emerald-600 dark:text-emerald-200' }

const KEY_PAGE: Record<ByteplusRegion, string> = {
  'ap-southeast': 'https://ai.byteplus.com/ark/region:ap-southeast-1/apikey',
  'eu-west': 'https://ai.byteplus.com/ark/region:eu-west-1/apikey',
}

/**
 * The switch into and out of the Seedream lane, in the Composer's action bar.
 * Leaving it returns to whatever the global Local/Cloud switch says, the same
 * rule AppShell applies.
 */
export function ByteplusToggle() {
  const backend = useCreateStore((s) => s.backend)
  const setBackend = useCreateStore((s) => s.setBackend)
  const isGenerating = useCreateStore((s) => s.isGenerating)
  const appMode = useSettingsStore((s) => s.settings.appMode)
  const { cloudAvailable } = useCreateExp()
  const on = backend === 'byteplus'
  return (
    <Tooltip
      content={on
        ? 'Using BytePlus Seedream with your own API key. Click to go back.'
        : 'Use BytePlus Seedream with your own API key. Requests go from this computer straight to BytePlus.'}
    >
      <div>
        <Button
          variant="ghost"
          size="sm"
          icon={KeyRound}
          active={on}
          disabled={isGenerating}
          ariaLabel={on ? 'Leave BytePlus Seedream' : 'Use BytePlus Seedream with your own key'}
          onClick={() => setBackend(on ? (appMode === 'cloud' && cloudAvailable ? 'cloud' : 'local') : 'byteplus')}
        >
          Seedream
        </Button>
      </div>
    </Tooltip>
  )
}

export function ByteplusModelChip() {
  const model = useByteplusStore((s) => s.model)
  const setModel = useByteplusStore((s) => s.setModel)
  const options: SelectOption[] = SEEDREAM_MODELS.map((m) => ({ value: m.id, label: m.label, badge: BYOK_BADGE }))
  return (
    <Select
      size="sm"
      align="right"
      className="min-w-[150px] max-w-[230px]"
      options={options}
      value={seedreamModelById(model)?.id ?? DEFAULT_SEEDREAM_MODEL}
      onChange={setModel}
    />
  )
}

/** Resolution tier, the one quality knob Seedream has. Used in the Composer's
 *  tuning row in place of the steps based Quality control. */
export function ByteplusTierControl({ layoutId }: { layoutId: string }) {
  const tier = useByteplusStore((s) => s.tier)
  const setTier = useByteplusStore((s) => s.setTier)
  return (
    <Segmented
      size="sm"
      layoutId={layoutId}
      value={tier}
      onChange={(v) => setTier(v as SeedreamTier)}
      options={SEEDREAM_TIERS.map((t) => ({ value: t, label: t }))}
    />
  )
}

function RegionSelect() {
  const region = useByteplusStore((s) => s.region)
  const setRegion = useByteplusStore((s) => s.setRegion)
  return (
    <Select
      size="sm"
      className="w-full"
      options={BYTEPLUS_REGIONS.map((r) => ({ value: r.id, label: r.label }))}
      value={region}
      onChange={(v) => setRegion(v as ByteplusRegion)}
    />
  )
}

function KeyForm({ compact = false, onSaved }: { compact?: boolean; onSaved?: () => void }) {
  const region = useByteplusStore((s) => s.region)
  const setApiKey = useByteplusStore((s) => s.setApiKey)
  const [draft, setDraft] = useState('')
  const [saving, setSaving] = useState(false)
  const save = async () => {
    if (!draft.trim() || saving) return
    setSaving(true)
    try {
      await setApiKey(draft)
      setDraft('')
      onSaved?.()
    } finally {
      setSaving(false)
    }
  }
  return (
    <div className={compact ? 'space-y-2' : 'w-full max-w-sm space-y-2 pt-1 text-left'}>
      <label className="block t-label text-gray-500">Region the key was created in</label>
      <RegionSelect />
      <label className="block t-label text-gray-500 pt-1" htmlFor="byteplus-key">ModelArk API key</label>
      <input
        id="byteplus-key"
        type="password"
        autoComplete="off"
        spellCheck={false}
        value={draft}
        onChange={(e) => setDraft(e.target.value)}
        onKeyDown={(e) => { if (e.key === 'Enter') void save() }}
        placeholder="Paste the key"
        className="w-full h-[var(--control-h-md)] px-2.5 rounded-md bg-white/[0.04] border border-white/[0.08] focus:border-white/20 outline-none t-body text-gray-200 placeholder:text-gray-600"
      />
      <div className="flex items-center gap-2 pt-1">
        <Button variant="primary" size="md" disabled={!draft.trim()} loading={saving} onClick={() => void save()}>Save key</Button>
        <Button variant="ghost" size="md" icon={ExternalLink} onClick={() => void openExternal(KEY_PAGE[region])}>Get a key</Button>
      </div>
    </div>
  )
}

/** Stage body while the lane has no key yet. */
export function ByteplusKeyCard() {
  return (
    <EmptyState
      icon={KeyRound}
      tone="accent"
      title="Add your BytePlus API key"
      description="Seedream runs on BytePlus ModelArk with your own account. Use a ModelArk API key, not the account Access Key or Secret Access Key. It is stored on this computer and sent only to BytePlus, which bills your account for each image."
    >
      <KeyForm />
    </EmptyState>
  )
}

/** The Advanced drawer's content on this backend. Seedream takes no steps,
 *  CFG, seed, sampler, LoRA or negative prompt, so none of those are shown. */
export function ByteplusSettings() {
  const hasKey = useByteplusStore((s) => s.apiKey.length > 0)
  const watermark = useByteplusStore((s) => s.watermark)
  const setWatermark = useByteplusStore((s) => s.setWatermark)
  const clearApiKey = useByteplusStore((s) => s.clearApiKey)
  const [replacing, setReplacing] = useState(false)
  return (
    <div className="py-1">
      <Section title="Seedream" icon={KeyRound} defaultOpen collapsible={false}>
        <div className="space-y-1">
          <div className="t-label text-gray-500">Resolution</div>
          <ByteplusTierControl layoutId="byteplus-tier-settings" />
        </div>
        <label className="flex items-center gap-2 t-body text-gray-300 cursor-pointer">
          <input type="checkbox" checked={watermark} onChange={(e) => setWatermark(e.target.checked)} />
          Add the BytePlus “AI generated” watermark
        </label>
        <p className="text-xs leading-relaxed text-gray-500">
          Seedream has no steps, guidance, seed or negative prompt. An edit follows your instruction on the whole image and keeps its shape.
        </p>
      </Section>
      <Section title="Account" icon={KeyRound} defaultOpen collapsible={false}>
        {hasKey && !replacing ? (
          <>
            <div className="space-y-1">
              <div className="t-label text-gray-500">Region</div>
              <RegionSelect />
            </div>
            <p className="text-xs leading-relaxed text-gray-500">A key only works in the region it was created in.</p>
            <div className="flex items-center gap-2">
              <Button variant="secondary" size="sm" onClick={() => setReplacing(true)}>Replace key</Button>
              <Button variant="danger" size="sm" onClick={() => void clearApiKey()}>Remove key</Button>
            </div>
          </>
        ) : (
          <>
            <KeyForm compact onSaved={() => setReplacing(false)} />
            {hasKey && <Button variant="ghost" size="sm" onClick={() => setReplacing(false)}>Keep the current key</Button>}
          </>
        )}
      </Section>
    </div>
  )
}
