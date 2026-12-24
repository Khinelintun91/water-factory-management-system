import {
  useCallback,
  useEffect,
  useRef,
  useState,
  type ComponentType,
  type CSSProperties,
} from 'react'
import { createPortal } from 'react-dom'
import { useNavigate } from 'react-router-dom'
import {
  AlertTriangle,
  Banknote,
  Bell,
  CheckCircle2,
  FilePenLine,
  HandCoins,
  Inbox,
  LockOpen,
  Newspaper,
  Pencil,
  ReceiptText,
  SearchCheck,
  Trash2,
  Truck,
  X,
} from 'lucide-react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../context/AuthContext'
import { ICON_STROKE, type IconProps } from './icons'

// In-app notification bell. Rows are created by DB triggers (migration
// 0011); the client only reads them and marks them read (RLS: own rows
// only). Freshness is instant while the app is open: migration 0043
// publishes the table to Supabase Realtime, so an INSERT/UPDATE on the
// signed-in user's own rows triggers a reload the moment it happens.
// A refetch on visibility/focus covers returning to a backgrounded tab
// (phone browsers suspend timers and sockets), and the old 30-second
// poll stays as a fallback, mirroring the old app's refetchInterval.

interface NotificationRow {
  id: string
  kind: string
  title: string
  body: string
  link: string
  priority: 'normal' | 'high'
  read_at: string | null
  created_at: string
}

interface KindStyle {
  Icon: ComponentType<IconProps>
  chip: string
}

export const NOTIFICATION_KIND_STYLE: Record<string, KindStyle> = {
  delivery: {
    Icon: Truck,
    chip: 'bg-sky-100/90 text-sky-700 dark:bg-sky-900/55 dark:text-sky-300',
  },
  collection: {
    Icon: Banknote,
    chip: 'bg-emerald-100/90 text-emerald-700 dark:bg-emerald-900/55 dark:text-emerald-300',
  },
  receipt: {
    Icon: ReceiptText,
    chip: 'bg-slate-100/90 text-slate-700 dark:bg-slate-800/80 dark:text-slate-200',
  },
  entry_edit: {
    Icon: Pencil,
    chip: 'bg-amber-100/90 text-amber-700 dark:bg-amber-900/55 dark:text-amber-300',
  },
  entry_delete: {
    Icon: Trash2,
    chip: 'bg-red-100/90 text-red-700 dark:bg-red-900/55 dark:text-red-300',
  },
  payment_edit: {
    Icon: Pencil,
    chip: 'bg-amber-100/90 text-amber-700 dark:bg-amber-900/55 dark:text-amber-300',
  },
  payment_delete: {
    Icon: Trash2,
    chip: 'bg-red-100/90 text-red-700 dark:bg-red-900/55 dark:text-red-300',
  },
  expense_edit: {
    Icon: Pencil,
    chip: 'bg-amber-100/90 text-amber-700 dark:bg-amber-900/55 dark:text-amber-300',
  },
  expense_delete: {
    Icon: Trash2,
    chip: 'bg-red-100/90 text-red-700 dark:bg-red-900/55 dark:text-red-300',
  },
  payroll: {
    Icon: HandCoins,
    chip: 'bg-emerald-100/90 text-emerald-700 dark:bg-emerald-900/55 dark:text-emerald-300',
  },
  payroll_edit: {
    Icon: HandCoins,
    chip: 'bg-amber-100/90 text-amber-700 dark:bg-amber-900/55 dark:text-amber-300',
  },
  payroll_delete: {
    Icon: HandCoins,
    chip: 'bg-red-100/90 text-red-700 dark:bg-red-900/55 dark:text-red-300',
  },
  dispute: {
    Icon: AlertTriangle,
    chip: 'bg-red-100/90 text-red-700 dark:bg-red-900/55 dark:text-red-300',
  },
  dispute_reply: {
    Icon: CheckCircle2,
    chip: 'bg-emerald-100/90 text-emerald-700 dark:bg-emerald-900/55 dark:text-emerald-300',
  },
  month_unlock: {
    Icon: LockOpen,
    chip: 'bg-red-100/90 text-red-700 dark:bg-red-900/55 dark:text-red-300',
  },
  write_off: {
    Icon: FilePenLine,
    chip: 'bg-red-100/90 text-red-700 dark:bg-red-900/55 dark:text-red-300',
  },
  data_quality: {
    Icon: SearchCheck,
    chip: 'bg-amber-100/90 text-amber-700 dark:bg-amber-900/55 dark:text-amber-300',
  },
  digest: {
    Icon: Newspaper,
    chip: 'bg-cyan-100/90 text-cyan-700 dark:bg-cyan-900/55 dark:text-cyan-300',
  },
}

const FALLBACK_STYLE: KindStyle = {
  Icon: Bell,
  chip: 'bg-slate-100/90 text-slate-600 dark:bg-slate-800/80 dark:text-slate-300',
}

/**
 * Split pipe-delimited notification bodies (such as daily digest summaries)
 * into clean scannable segments. Plain single-sentence bodies return a 1-item
 * array so they render as a standard text paragraph.
 */
export function splitNotificationBody(body: string): string[] {
  const trimmed = body.trim()
  if (!trimmed) return []
  if (!trimmed.includes('|')) return [trimmed]
  return trimmed
    .split('|')
    .map((part) => part.trim())
    .filter(Boolean)
}

function yangonYmd(d: Date): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Yangon' }).format(d)
}

/** Short relative/absolute time, 12-hour AM/PM, always Asia/Yangon. */
function formatWhen(iso: string): string {
  const then = new Date(iso)
  const diffMin = Math.floor((Date.now() - then.getTime()) / 60000)
  if (diffMin < 1) return 'အခုပဲ'
  if (diffMin < 60) return `${diffMin} မိနစ် အလို`

  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Asia/Yangon',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
  }).formatToParts(then)
  const hour = Number(parts.find((p) => p.type === 'hour')?.value ?? 0)
  const minute = parts.find((p) => p.type === 'minute')?.value ?? '00'
  const h12 = hour % 12 === 0 ? 12 : hour % 12
  const time = `${h12}:${minute} ${hour < 12 ? 'AM' : 'PM'}`

  const dayGap = Math.round(
    (Date.parse(`${yangonYmd(new Date())}T00:00:00Z`) -
      Date.parse(`${yangonYmd(then)}T00:00:00Z`)) /
      86400000,
  )
  if (dayGap === 0) return time
  if (dayGap === 1) return `မနေ့က · ${time}`
  return `${yangonYmd(then)} · ${time}`
}

export default function NotificationBell() {
  const navigate = useNavigate()
  const { session } = useAuth()
  const userId = session?.user.id
  const [open, setOpen] = useState(false)
  const [filter, setFilter] = useState<'all' | 'unread'>('all')
  const [rows, setRows] = useState<NotificationRow[]>([])
  const [unread, setUnread] = useState(0)
  const [anchorPos, setAnchorPos] = useState<{ top: number; right: number }>({
    top: 72,
    right: 16,
  })
  const buttonRef = useRef<HTMLButtonElement>(null)

  const load = useCallback(async () => {
    const [{ data }, { count }] = await Promise.all([
      supabase
        .from('notifications')
        .select('id, kind, title, body, link, priority, read_at, created_at')
        .order('created_at', { ascending: false })
        .limit(30),
      supabase
        .from('notifications')
        .select('id', { count: 'exact', head: true })
        .is('read_at', null),
    ])
    setRows((data ?? []) as NotificationRow[])
    setUnread(count ?? 0)
  }, [])

  useEffect(() => {
    load()
    const t = setInterval(load, 30000)
    // Coming back to the app (tab visible again / window refocused) may
    // have missed events while the browser suspended us — reload at once
    // instead of waiting for the next poll tick.
    const onVisible = () => {
      if (document.visibilityState === 'visible') load()
    }
    document.addEventListener('visibilitychange', onVisible)
    window.addEventListener('focus', load)
    return () => {
      clearInterval(t)
      document.removeEventListener('visibilitychange', onVisible)
      window.removeEventListener('focus', load)
    }
  }, [load])

  // Instant delivery: Realtime streams changes to this user's own
  // notification rows (the filter narrows the subscription; RLS is what
  // enforces it server-side). Any event just runs the same reload as
  // the poll, so the badge and list can never drift from the table.
  useEffect(() => {
    if (!userId) return
    const channel = supabase
      .channel(`notifications:${userId}`)
      .on(
        'postgres_changes',
        {
          event: 'INSERT',
          schema: 'public',
          table: 'notifications',
          filter: `user_id=eq.${userId}`,
        },
        () => load(),
      )
      .on(
        'postgres_changes',
        {
          event: 'UPDATE',
          schema: 'public',
          table: 'notifications',
          filter: `user_id=eq.${userId}`,
        },
        () => load(),
      )
      .subscribe()
    return () => {
      supabase.removeChannel(channel)
    }
  }, [userId, load])

  const updateAnchor = useCallback(() => {
    const el = buttonRef.current
    if (!el) return
    const rect = el.getBoundingClientRect()
    setAnchorPos({
      top: Math.round(rect.bottom + 8),
      right: Math.max(12, Math.round(window.innerWidth - rect.right)),
    })
  }, [])

  // Position desktop popover below bell button + close on Escape + lock mobile scroll.
  useEffect(() => {
    if (!open) return
    updateAnchor()
    function onKey(e: KeyboardEvent) {
      if (e.key === 'Escape') setOpen(false)
    }
    const prevOverflow = document.body.style.overflow
    const lockMobileScroll = window.innerWidth < 640
    if (lockMobileScroll) {
      document.body.style.overflow = 'hidden'
    }
    window.addEventListener('resize', updateAnchor)
    window.addEventListener('scroll', updateAnchor, true)
    document.addEventListener('keydown', onKey)
    return () => {
      if (lockMobileScroll) {
        document.body.style.overflow = prevOverflow
      }
      window.removeEventListener('resize', updateAnchor)
      window.removeEventListener('scroll', updateAnchor, true)
      document.removeEventListener('keydown', onKey)
    }
  }, [open, updateAnchor])

  async function openItem(n: NotificationRow) {
    if (!n.read_at) {
      await supabase
        .from('notifications')
        .update({ read_at: new Date().toISOString() })
        .eq('id', n.id)
      load()
    }
    setOpen(false)
    if (n.link) navigate(n.link)
  }

  async function markAllRead() {
    if (unread === 0) return
    await supabase
      .from('notifications')
      .update({ read_at: new Date().toISOString() })
      .is('read_at', null)
    load()
  }

  const visibleRows = filter === 'unread' ? rows.filter((r) => !r.read_at) : rows
  const sheetStyle = {
    '--notif-top': `${anchorPos.top}px`,
    '--notif-right': `${anchorPos.right}px`,
  } as CSSProperties

  return (
    <div className="relative">
      <button
        ref={buttonRef}
        type="button"
        aria-label="အသိပေးချက်များ"
        aria-expanded={open}
        aria-haspopup="dialog"
        title="အသိပေးချက်များ"
        onClick={() => {
          setOpen((o) => !o)
          load()
        }}
        className="relative flex h-11 w-11 items-center justify-center rounded-full border border-slate-200/90 bg-white/80 text-[#0c2338] shadow-sm transition hover:bg-white active:scale-95 dark:border-sky-300/20 dark:bg-slate-900/70 dark:text-sky-100 dark:hover:bg-slate-800/80"
      >
        <Bell className="h-5 w-5" strokeWidth={ICON_STROKE} aria-hidden="true" />
        {unread > 0 && (
          <span className="absolute -right-0.5 -top-0.5 flex h-5 min-w-5 items-center justify-center rounded-full bg-red-600 px-1 text-[10px] font-bold tabular-nums text-white shadow-sm">
            {unread > 99 ? '99+' : unread}
          </span>
        )}
      </button>

      {open &&
        typeof document !== 'undefined' &&
        createPortal(
          <div
            className="fixed inset-0 z-50 bg-slate-950/60 backdrop-blur-xs print:hidden sm:bg-transparent sm:backdrop-blur-none"
            onClick={() => setOpen(false)}
          >
            <div
              role="dialog"
              aria-modal="true"
              aria-label="အသိပေးချက်များ"
              style={sheetStyle}
              onClick={(e) => e.stopPropagation()}
              className="notif-sheet notif-sheet-surface fixed inset-x-0 bottom-0 flex max-h-[84dvh] w-full flex-col overflow-hidden rounded-t-3xl border border-slate-200/90 bg-white/95 pb-[calc(1rem_+_env(safe-area-inset-bottom))] shadow-pop backdrop-blur-xl dark:border-sky-300/20 dark:bg-[#0b1c2e]/96 sm:w-[25rem] sm:max-w-[calc(100vw-2rem)] sm:max-h-[75dvh] sm:rounded-2xl sm:pb-0"
            >
              {/* Mobile drag handle indicator */}
              <div className="flex justify-center pt-2.5 pb-1 sm:hidden" aria-hidden="true">
                <span className="h-1.5 w-10 rounded-full bg-slate-300/90 dark:bg-sky-200/25" />
              </div>

              {/* Sheet / Popover Header */}
              <div className="flex items-center justify-between gap-2 border-b border-slate-200/80 px-3.5 py-2.5 dark:border-sky-300/15">
                <div className="flex min-w-0 items-center gap-2">
                  <span
                    aria-hidden="true"
                    className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-sky-100/90 text-brand-700 dark:bg-sky-900/60 dark:text-sky-300"
                  >
                    <Bell className="h-4 w-4" strokeWidth={ICON_STROKE} />
                  </span>
                  <span className="truncate text-sm font-semibold leading-[1.8] text-[#0c2338] dark:text-sky-50">
                    အသိပေးချက်များ
                  </span>
                  {unread > 0 && (
                    <span className="shrink-0 rounded-full bg-red-100 px-2 py-0.5 text-xs font-bold tabular-nums text-red-700 dark:bg-red-950/70 dark:text-red-300">
                      {unread > 99 ? '99+' : unread}
                    </span>
                  )}
                </div>
                <div className="flex shrink-0 items-center gap-1">
                  {unread > 0 && (
                    <button
                      type="button"
                      onClick={markAllRead}
                      className="inline-flex min-h-[44px] items-center rounded-xl px-2.5 text-xs font-semibold text-brand-700 transition hover:bg-sky-100/80 active:scale-[0.98] dark:text-sky-300 dark:hover:bg-sky-900/50"
                    >
                      အားလုံး ဖတ်ပြီး
                    </button>
                  )}
                  <button
                    type="button"
                    aria-label="ပိတ်မည်"
                    title="ပိတ်မည်"
                    onClick={() => setOpen(false)}
                    className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl text-slate-600 transition hover:bg-slate-100 active:scale-95 dark:text-sky-200 dark:hover:bg-slate-800/80"
                  >
                    <X className="h-5 w-5" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  </button>
                </div>
              </div>

              {/* Filter Switch (All vs Unread) */}
              <div className="border-b border-slate-200/70 px-3 py-2 dark:border-sky-300/12">
                <div
                  role="tablist"
                  aria-label="အသိပေးချက် စစ်ရန်"
                  className="grid grid-cols-2 gap-1 rounded-2xl border border-slate-200/80 bg-slate-100/80 p-1 dark:border-sky-300/15 dark:bg-slate-900/80"
                >
                  <button
                    type="button"
                    role="tab"
                    aria-selected={filter === 'all'}
                    onClick={() => setFilter('all')}
                    className={`inline-flex min-h-[44px] items-center justify-center rounded-xl px-3 text-xs font-semibold transition active:scale-[0.98] ${
                      filter === 'all'
                        ? 'brand-gradient text-white shadow-sm'
                        : 'text-slate-700 hover:bg-white/75 dark:text-slate-200 dark:hover:bg-slate-800/70'
                    }`}
                  >
                    <span className="tabular-nums">အားလုံး ({rows.length})</span>
                  </button>
                  <button
                    type="button"
                    role="tab"
                    aria-selected={filter === 'unread'}
                    onClick={() => setFilter('unread')}
                    className={`inline-flex min-h-[44px] items-center justify-center rounded-xl px-3 text-xs font-semibold transition active:scale-[0.98] ${
                      filter === 'unread'
                        ? 'brand-gradient text-white shadow-sm'
                        : 'text-slate-700 hover:bg-white/75 dark:text-slate-200 dark:hover:bg-slate-800/70'
                    }`}
                  >
                    <span className="tabular-nums">မဖတ်ရသေး ({unread})</span>
                  </button>
                </div>
              </div>

              {/* Scrollable Card List */}
              <div className="min-h-0 flex-1 space-y-2.5 overflow-y-auto overscroll-contain p-3">
                {visibleRows.length === 0 ? (
                  <div className="flex flex-col items-center justify-center gap-2 py-10 text-center">
                    <span
                      aria-hidden="true"
                      className="flex h-11 w-11 items-center justify-center rounded-2xl bg-sky-50 text-sky-600 dark:bg-sky-950/60 dark:text-sky-300"
                    >
                      {filter === 'unread' ? (
                        <CheckCircle2 className="h-5 w-5" strokeWidth={ICON_STROKE} />
                      ) : (
                        <Inbox className="h-5 w-5" strokeWidth={ICON_STROKE} />
                      )}
                    </span>
                    <p className="text-sm font-medium text-slate-600 dark:text-sky-200/75">
                      {filter === 'unread'
                        ? 'မဖတ်ရသေးသော အသိပေးချက် မရှိပါ'
                        : 'အသိပေးချက် မရှိသေးပါ'}
                    </p>
                  </div>
                ) : (
                  visibleRows.map((n) => {
                    const style = NOTIFICATION_KIND_STYLE[n.kind] ?? FALLBACK_STYLE
                    const KindIcon = style.Icon
                    const isUnread = !n.read_at
                    const bodyParts = n.body ? splitNotificationBody(n.body) : []
                    return (
                      <button
                        key={n.id}
                        type="button"
                        onClick={() => openItem(n)}
                        className={`relative block w-full overflow-hidden rounded-2xl border p-3.5 text-left transition active:scale-[0.99] ${
                          isUnread
                            ? 'border-sky-300/80 bg-sky-50/90 pl-4 hover:bg-sky-100/80 dark:border-sky-400/35 dark:bg-sky-950/60 dark:hover:bg-sky-950/80'
                            : 'border-slate-200/80 bg-slate-50/75 hover:bg-slate-100/80 dark:border-sky-300/12 dark:bg-slate-900/60 dark:hover:bg-slate-800/75'
                        }`}
                      >
                        {isUnread && (
                          <span
                            aria-hidden="true"
                            className="absolute inset-y-2.5 left-1.5 w-1 rounded-full bg-brand-600 dark:bg-sky-400"
                          />
                        )}
                        <span className="flex items-start gap-2.5">
                          <span
                            className={`flex h-9 w-9 shrink-0 items-center justify-center rounded-xl ${style.chip}`}
                          >
                            <KindIcon
                              className="h-4 w-4"
                              strokeWidth={ICON_STROKE}
                              aria-hidden="true"
                            />
                          </span>
                          <span className="min-w-0 flex-1">
                            <span className="flex items-start justify-between gap-2">
                              <span
                                className={`min-w-0 flex-1 break-words text-sm leading-[1.8] ${
                                  isUnread
                                    ? 'font-semibold text-[#0c2338] dark:text-sky-50'
                                    : 'font-medium text-slate-700 dark:text-sky-100/85'
                                }`}
                              >
                                {n.title}
                                {n.priority === 'high' && (
                                  <span className="ml-1.5 inline-flex items-center rounded-md bg-red-100 px-1.5 py-0.5 text-xs font-bold text-red-700 dark:bg-red-900/60 dark:text-red-300">
                                    အရေးကြီး
                                  </span>
                                )}
                              </span>
                              {isUnread && (
                                <span
                                  aria-hidden="true"
                                  className="mt-2 h-2 w-2 shrink-0 rounded-full bg-brand-600 dark:bg-sky-400"
                                />
                              )}
                            </span>
                            {bodyParts.length > 1 ? (
                              <span className="mt-1.5 flex flex-wrap gap-1.5">
                                {bodyParts.map((part, idx) => (
                                  <span
                                    key={idx}
                                    className="rounded-lg border border-slate-200/80 bg-white/85 px-2 py-0.5 text-xs leading-[1.85] text-slate-700 dark:border-sky-300/15 dark:bg-slate-900/75 dark:text-sky-100/85"
                                  >
                                    {part}
                                  </span>
                                ))}
                              </span>
                            ) : bodyParts.length === 1 ? (
                              <span className="mt-1 block break-words text-xs leading-[1.85] text-slate-700 dark:text-sky-100/85">
                                {bodyParts[0]}
                              </span>
                            ) : null}
                            <span className="mt-1.5 block text-xs tabular-nums text-slate-500 dark:text-sky-300/65">
                              {formatWhen(n.created_at)}
                            </span>
                          </span>
                        </span>
                      </button>
                    )
                  })
                )}
              </div>
            </div>
          </div>,
          document.body,
        )}
    </div>
  )
}
