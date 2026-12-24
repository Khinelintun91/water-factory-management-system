import type { ButtonHTMLAttributes, ReactNode } from 'react'
import { Inbox, Loader2 } from 'lucide-react'

// ---------------------------------------------------------------------------
// iOS 27 Liquid Glass (Aqua) shared UI kit. All pages build from these
// primitives so surfaces, sunlight contrast, >=44px touch targets, labels
// above inputs, and tabular figures stay consistent across the app.
//
// Class-string exports (cardCls, inputCls, btn*Cls) exist for elements that
// cannot be the components themselves (Link, <li>, table wrappers, ...).
// ---------------------------------------------------------------------------

/** Frosted Liquid Glass card surface: rounded-2xl, specular border + soft
 *  aqua-slate shadow. No padding — compose with p-4 / lg:p-5 (or use <Card>). */
export const cardCls = 'glass-surface rounded-2xl border'

export function Card({
  tone = 'default',
  className = '',
  children,
}: {
  tone?: 'default' | 'amber'
  className?: string
  children: ReactNode
}) {
  const toneCls = tone === 'amber' ? 'glass-amber' : 'glass-surface'
  return (
    <section className={`rounded-2xl border p-4 lg:p-5 ${toneCls} ${className}`}>
      {children}
    </section>
  )
}

/** Card heading row: semibold title + optional right-side action. */
export function CardTitle({
  children,
  action,
  className = '',
}: {
  children: ReactNode
  action?: ReactNode
  className?: string
}) {
  return (
    <div className={`flex flex-wrap items-center justify-between gap-2 ${className}`}>
      <h2 className="text-base font-semibold text-[#0c2338] dark:text-sky-50">{children}</h2>
      {action}
    </div>
  )
}

/** Page heading: bold title + one-line purpose subtitle, so a first-time
 *  user knows what the page is for at a glance. Optional right action. */
export function PageHeader({
  title,
  subtitle,
  action,
}: {
  title: ReactNode
  subtitle?: string
  action?: ReactNode
}) {
  return (
    <div className="flex items-start justify-between gap-3">
      <div className="min-w-0">
        <h1 className="text-xl font-bold text-[#0c2338] dark:text-sky-50 lg:text-2xl">
          {title}
        </h1>
        {subtitle && (
          <p className="mt-1 text-sm text-slate-600 dark:text-sky-200/75">{subtitle}</p>
        )}
      </div>
      {action}
    </div>
  )
}

/** Big-figure summary tile. `value` is a ReactNode so animated counters and
 *  unit suffixes compose. Tones: brand = sky-cyan highlight, danger = red
 *  (e.g. outstanding debt), amber = attention. */
export function StatCard({
  label,
  value,
  sub,
  tone = 'default',
  icon,
  iconCls,
  className = '',
}: {
  label: string
  value: ReactNode
  sub?: ReactNode
  tone?: 'default' | 'brand' | 'danger' | 'amber'
  icon?: ReactNode
  iconCls?: string
  className?: string
}) {
  const valueTone =
    tone === 'brand'
      ? 'text-brand-700 dark:text-brand-300'
      : tone === 'danger'
        ? 'text-red-600 dark:text-red-400'
        : tone === 'amber'
          ? 'text-accent-700 dark:text-accent-300'
          : 'text-[#0c2338] dark:text-sky-50'
  const surfaceCls =
    tone === 'brand'
      ? 'glass-brand rounded-2xl border'
      : tone === 'amber'
        ? 'glass-amber rounded-2xl border'
        : cardCls
  const defaultIconCls =
    tone === 'brand'
      ? 'bg-sky-100/90 text-brand-700 dark:bg-sky-900/60 dark:text-sky-300'
      : tone === 'danger'
        ? 'bg-red-100/90 text-red-700 dark:bg-red-950/60 dark:text-red-300'
        : tone === 'amber'
          ? 'bg-amber-100/90 text-amber-800 dark:bg-amber-950/60 dark:text-amber-300'
          : 'bg-sky-100/80 text-brand-700 dark:bg-sky-900/50 dark:text-sky-300'
  return (
    <div className={`${surfaceCls} p-3.5 lg:p-4 ${className}`}>
      <div className="flex items-start justify-between gap-2">
        <div className="min-w-0 flex-1 text-xs font-medium text-slate-600 dark:text-sky-200/75">
          {label}
        </div>
        {icon && (
          <span
            aria-hidden="true"
            className={`flex h-8 w-8 shrink-0 items-center justify-center rounded-xl ${iconCls ?? defaultIconCls}`}
          >
            {icon}
          </span>
        )}
      </div>
      <div className={`mt-1 text-lg font-bold tabular-nums lg:text-xl ${valueTone}`}>{value}</div>
      {sub && <div className="mt-1 text-xs text-slate-600 dark:text-sky-200/70">{sub}</div>}
    </div>
  )
}

// --- Buttons ---------------------------------------------------------------

const btnBase =
  'inline-flex items-center justify-center gap-2 font-semibold transition active:scale-[0.98] disabled:pointer-events-none disabled:opacity-50'
const btnSize = {
  md: 'min-h-[44px] rounded-xl px-4 py-2.5 text-base',
  sm: 'min-h-[44px] rounded-xl px-3 py-2 text-sm',
} as const

const primaryVisual =
  'brand-gradient text-white shadow-sm shadow-brand-600/25 hover:brightness-95 dark:shadow-brand-500/20'
const secondaryVisual =
  'border border-slate-300/85 bg-white/80 text-[#0c2338] shadow-sm hover:bg-white dark:border-sky-300/25 dark:bg-slate-900/65 dark:text-sky-50 dark:hover:bg-slate-800/80'
const dangerVisual =
  'bg-red-600 text-white shadow-sm shadow-red-600/25 hover:bg-red-700 dark:bg-red-600 dark:hover:bg-red-500'

export const btnPrimaryCls = `${btnBase} ${btnSize.md} ${primaryVisual}`
export const btnSecondaryCls = `${btnBase} ${btnSize.md} ${secondaryVisual}`
export const btnDangerCls = `${btnBase} ${btnSize.md} ${dangerVisual}`

type BtnProps = ButtonHTMLAttributes<HTMLButtonElement> & { size?: 'md' | 'sm' }

export function PrimaryButton({ size = 'md', className = '', type = 'button', ...props }: BtnProps) {
  return (
    <button
      type={type}
      className={`${btnBase} ${btnSize[size]} ${primaryVisual} ${className}`}
      {...props}
    />
  )
}

export function SecondaryButton({ size = 'md', className = '', type = 'button', ...props }: BtnProps) {
  return (
    <button
      type={type}
      className={`${btnBase} ${btnSize[size]} ${secondaryVisual} ${className}`}
      {...props}
    />
  )
}

export function DangerButton({ size = 'md', className = '', type = 'button', ...props }: BtnProps) {
  return (
    <button
      type={type}
      className={`${btnBase} ${btnSize[size]} ${dangerVisual} ${className}`}
      {...props}
    />
  )
}

// --- Forms -----------------------------------------------------------------

/** Standard text/select input: large (48px), 16px text (no iOS zoom),
 *  high-contrast frosted surface + visible sky-cyan focus ring. */
export const inputCls =
  'min-h-[48px] w-full rounded-xl border border-slate-300/90 bg-white/90 px-3.5 py-2.5 text-base text-[#0c2338] shadow-sm outline-none transition placeholder:text-slate-400 focus:border-brand-500 focus:bg-white focus:ring-2 focus:ring-brand-500/35 dark:border-sky-300/25 dark:bg-slate-900/75 dark:text-sky-50 dark:placeholder:text-slate-400 dark:focus:border-brand-400 dark:focus:bg-slate-900/90'

export const labelCls = 'mb-1.5 block text-sm font-medium text-slate-700 dark:text-sky-100/90'

/** Label-above-input wrapper (renders a real <label>). */
export function Field({
  label,
  className = '',
  children,
}: {
  label: string
  className?: string
  children: ReactNode
}) {
  return (
    <label className={`block ${className}`}>
      <span className={labelCls}>{label}</span>
      {children}
    </label>
  )
}

// --- States ----------------------------------------------------------------

/** Dashed empty placeholder with Lucide Inbox icon, guidance text and an optional action. */
export function EmptyState({
  text,
  hint,
  action,
}: {
  text: string
  hint?: string
  action?: ReactNode
}) {
  return (
    <div className="glass-surface rounded-2xl border border-dashed border-sky-300/80 px-4 py-8 text-center dark:border-sky-400/25">
      <span className="mx-auto flex h-12 w-12 items-center justify-center rounded-2xl bg-sky-100/80 text-brand-600 dark:bg-sky-900/50 dark:text-sky-300">
        <Inbox className="h-6 w-6" strokeWidth={1.9} aria-hidden="true" />
      </span>
      <p className="mt-3 font-medium text-[#0c2338] dark:text-sky-50">{text}</p>
      {hint && <p className="mt-1 text-sm text-slate-600 dark:text-sky-200/75">{hint}</p>}
      {action && <div className="mt-3">{action}</div>}
    </div>
  )
}

/** Lucide Loader2 spinner + text loading placeholder. */
export function LoadingState({ text = 'ခဏစောင့်ပါ…' }: { text?: string }) {
  return (
    <div
      className="flex items-center gap-2.5 py-8 text-sm text-slate-600 dark:text-sky-200/80"
      role="status"
    >
      <Loader2
        className="h-5 w-5 animate-spin text-brand-600 dark:text-sky-400"
        strokeWidth={2}
        aria-hidden="true"
      />
      {text}
    </div>
  )
}

/** Inline alert strip (queue warnings, blocking notices). */
export function Banner({
  tone = 'amber',
  action,
  children,
}: {
  tone?: 'amber' | 'red' | 'brand'
  action?: ReactNode
  children: ReactNode
}) {
  const toneCls =
    tone === 'red'
      ? 'border-red-300/90 bg-red-50/90 text-red-800 dark:border-red-500/35 dark:bg-red-950/55 dark:text-red-200'
      : tone === 'brand'
        ? 'glass-brand text-brand-900 dark:text-sky-100'
        : 'glass-amber text-accent-800 dark:text-amber-200'
  return (
    <div className={`flex items-center justify-between gap-3 rounded-2xl border p-3.5 text-sm font-medium ${toneCls}`}>
      <span>{children}</span>
      {action}
    </div>
  )
}
