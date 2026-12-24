import { useCallback, useEffect, useRef, useState, type ComponentType } from 'react'
import { useNavigate } from 'react-router-dom'
import {
  AlertTriangle,
  Banknote,
  Bell,
  CheckCircle2,
  FilePenLine,
  LockOpen,
  Newspaper,
  Pencil,
  ReceiptText,
  SearchCheck,
  Trash2,
  Truck,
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
  const [rows, setRows] = useState<NotificationRow[]>([])
  const [unread, setUnread] = useState(0)
  const rootRef = useRef<HTMLDivElement>(null)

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

  // Close on outside click / Escape.
  useEffect(() => {
    if (!open) return
    function onDown(e: MouseEvent) {
      if (rootRef.current && !rootRef.current.contains(e.target as Node)) {
        setOpen(false)
      }
    }
    function onKey(e: KeyboardEvent) {
      if (e.key === 'Escape') setOpen(false)
    }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onDown)
      document.removeEventListener('keydown', onKey)
    }
  }, [open])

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

  // `static` below the sm breakpoint so the open panel is positioned
  // against the sticky header (see .notif-panel in index.css). From sm
  // up it stays anchored to this button, same as before.
  return (
    <div ref={rootRef} className="static sm:relative">
      <button
        type="button"
        aria-label="အသိပေးချက်များ"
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

      {open && (
        <div className="notif-panel glass-surface-strong absolute right-0 top-full z-30 mt-2 w-80 max-w-[calc(100vw-1.5rem)] overflow-hidden rounded-2xl border shadow-pop">
          <div className="flex items-center justify-between gap-2 border-b border-slate-200/80 px-3.5 py-2.5 dark:border-sky-300/15">
            <span className="min-w-0 break-words text-sm font-semibold leading-[1.8] text-[#0c2338] dark:text-sky-50">
              အသိပေးချက်များ
            </span>
            {unread > 0 && (
              <button
                type="button"
                onClick={markAllRead}
                className="min-h-[44px] shrink-0 rounded-lg px-2.5 py-1 text-xs font-semibold text-brand-700 transition hover:bg-brand-50 dark:text-sky-300 dark:hover:bg-sky-900/50"
              >
                အားလုံး ဖတ်ပြီး
              </button>
            )}
          </div>
          <div className="notif-scroll max-h-96 overflow-y-auto overscroll-contain">
            {rows.length === 0 && (
              <p className="py-8 text-center text-sm text-slate-500 dark:text-sky-200/70">
                အသိပေးချက် မရှိသေးပါ
              </p>
            )}
            {rows.map((n) => {
              const style = NOTIFICATION_KIND_STYLE[n.kind] ?? FALLBACK_STYLE
              const KindIcon = style.Icon
              const isUnread = !n.read_at
              return (
                <button
                  key={n.id}
                  type="button"
                  onClick={() => openItem(n)}
                  className={`block w-full border-b border-slate-200/70 px-3.5 py-2.5 text-left transition last:border-b-0 hover:bg-sky-50/70 dark:border-sky-300/10 dark:hover:bg-sky-900/35 ${
                    isUnread ? 'bg-sky-50/75 dark:bg-sky-950/50' : ''
                  }`}
                >
                  <span className="flex items-start gap-2.5">
                    <span
                      className={`flex h-9 w-9 shrink-0 items-center justify-center rounded-xl ${style.chip}`}
                    >
                      <KindIcon className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                    </span>
                    <span className="min-w-0 flex-1">
                      <span
                        className={`block break-words text-sm leading-[1.8] ${
                          isUnread
                            ? 'font-semibold text-[#0c2338] dark:text-sky-50'
                            : 'text-slate-700 dark:text-sky-100/80'
                        }`}
                      >
                        {n.title}
                        {n.priority === 'high' && (
                          <span className="ml-1.5 rounded-md bg-red-100 px-1.5 py-0.5 text-xs font-bold text-red-700 dark:bg-red-900/60 dark:text-red-300">
                            အရေးကြီး
                          </span>
                        )}
                      </span>
                      {n.body && (
                        <span className="mt-1 block break-words text-xs leading-[1.8] text-slate-600 dark:text-sky-200/70">
                          {n.body}
                        </span>
                      )}
                      <span className="mt-1 block text-xs text-slate-500 dark:text-sky-300/60">
                        {formatWhen(n.created_at)}
                      </span>
                    </span>
                    {isUnread && (
                      <span className="mt-2 h-2 w-2 shrink-0 rounded-full bg-brand-600 dark:bg-sky-400" />
                    )}
                  </span>
                </button>
              )
            })}
          </div>
        </div>
      )}
    </div>
  )
}
