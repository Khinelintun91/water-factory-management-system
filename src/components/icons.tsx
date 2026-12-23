import type { ComponentType } from 'react'
import {
  ArrowLeftRight,
  Banknote,
  BarChart3,
  CircleUser,
  Droplet,
  Eye,
  HandCoins,
  History,
  Home,
  LayoutGrid,
  MessageSquareWarning,
  Moon,
  ReceiptText,
  Settings,
  ShieldCheck,
  Store,
  Sun,
  Tag,
  Truck,
  UserCog,
  Wallet,
} from 'lucide-react'

// ---------------------------------------------------------------------------
// Unmistakable Icon System — Phase 1.
// Uniform strokeWidth={1.9} across every navigation and shell icon so every
// destination is recognizable in under 1 second on a 360px screen.
// ---------------------------------------------------------------------------

export const ICON_STROKE = 1.9

export type IconProps = {
  className?: string
  strokeWidth?: number
}

/** Custom crisp 20L Water Bottle / Dispenser Jug icon (24x24, uniform 1.9
 *  stroke, round caps/joins) so /inventory reads unmistakably as a 20L
 *  purified-water bottle rather than a cardboard package. */
export function WaterBottle20LIcon({
  className,
  strokeWidth = ICON_STROKE,
}: IconProps) {
  return (
    <svg
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={strokeWidth}
      strokeLinecap="round"
      strokeLinejoin="round"
      className={className}
      aria-hidden="true"
    >
      {/* Cap & narrow neck */}
      <path d="M9 2.5h6" />
      <path d="M9.75 2.5v2.3" />
      <path d="M14.25 2.5v2.3" />
      {/* Sloped shoulders & sturdy 20L jug body */}
      <path d="M9.75 4.8 6.4 7.7a2.2 2.2 0 0 0-.9 1.78v9.72a2.3 2.3 0 0 0 2.3 2.3h8.4a2.3 2.3 0 0 0 2.3-2.3V9.48a2.2 2.2 0 0 0-.9-1.78l-3.35-2.9" />
      {/* Signature 20L horizontal ribs + water wave */}
      <path d="M5.5 11.4h13" />
      <path d="M5.5 16.4h13" />
      <path d="M9.2 14c1.5-.75 4.1-.75 5.6 0" />
    </svg>
  )
}

/** Brand mark: crisp Lucide water droplet. */
export function DropIcon({ className, strokeWidth = ICON_STROKE }: IconProps) {
  return <Droplet className={className} strokeWidth={strokeWidth} aria-hidden="true" />
}

/** Sun icon — shown on the header theme toggle while dark mode is on
 *  (the icon pictures what a tap switches TO: light). */
export function SunIcon({ className, strokeWidth = ICON_STROKE }: IconProps) {
  return <Sun className={className} strokeWidth={strokeWidth} aria-hidden="true" />
}

/** Moon icon — shown on the header theme toggle while light mode is on
 *  (the icon pictures what a tap switches TO: dark). */
export function MoonIcon({ className, strokeWidth = ICON_STROKE }: IconProps) {
  return <Moon className={className} strokeWidth={strokeWidth} aria-hidden="true" />
}

/** Menu grid icon for the phone floating pill dock ("မီနူး"). */
export function MoreIcon({ className, strokeWidth = ICON_STROKE }: IconProps) {
  return <LayoutGrid className={className} strokeWidth={strokeWidth} aria-hidden="true" />
}

/** Exact 1:1 route-to-icon registry (zero overlapping people icons, zero
 *  heartbeat ECG line, zero 9-dots fallback for real routes). */
export const NAV_ICON_MAP: Record<string, ComponentType<IconProps>> = {
  '/': Home,
  '/entries': Truck,
  '/payments': Banknote,
  '/agents': Store,
  '/collections': Wallet,
  '/inventory': WaterBottle20LIcon,
  '/agent-monitor': Eye,
  '/expenses': ReceiptText,
  '/payroll': HandCoins,
  '/reports': BarChart3,
  '/handover': ArrowLeftRight,
  '/data-quality': ShieldCheck,
  '/history': History,
  '/disputes': MessageSquareWarning,
  '/damage-items': Tag,
  '/users': UserCog,
  '/my': CircleUser,
  '/settings': Settings,
}

/** Semantic icon identifier for each route (used by tests to guarantee
 *  every nav destination has a distinct, unmistakable icon). */
export const NAV_ICON_NAMES: Record<string, string> = {
  '/': 'Home',
  '/entries': 'Truck',
  '/payments': 'Banknote',
  '/agents': 'Store',
  '/collections': 'Wallet',
  '/inventory': 'WaterBottle20LIcon',
  '/agent-monitor': 'Eye',
  '/expenses': 'ReceiptText',
  '/payroll': 'HandCoins',
  '/reports': 'BarChart3',
  '/handover': 'ArrowLeftRight',
  '/data-quality': 'ShieldCheck',
  '/history': 'History',
  '/disputes': 'MessageSquareWarning',
  '/damage-items': 'Tag',
  '/users': 'UserCog',
  '/my': 'CircleUser',
  '/settings': 'Settings',
}

/** Icon for a nav route path; falls back to LayoutGrid only for unknown paths. */
export function NavIcon({
  to,
  className,
  strokeWidth = ICON_STROKE,
}: {
  to: string
  className?: string
  strokeWidth?: number
}) {
  const Icon = NAV_ICON_MAP[to] ?? LayoutGrid
  return <Icon className={className} strokeWidth={strokeWidth} aria-hidden="true" />
}
