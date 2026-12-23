import { Fragment, useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import { downloadCsv, toCsv } from '../lib/exports'
import { fmtTime12, formatMMK, personName, todayYangon } from '../lib/types'
import { parseMoneyInt } from '../lib/moneyInput'
import { buildEditDiff, formatBackdateBanner } from '../lib/entrySafety'
import {
  AUTO_EXPENSE_CATEGORY,
  LARGE_EXPENSE_WARN_MMK,
  buildExpenseCsvData,
  buildExpenseMonthOptions,
  canMutateExpenseRow,
  computeDayExpenseTotal,
  filterExpenses,
  formatExpensePeriodLabel,
  isExpenseMonthLocked,
  newExpenseRequestId,
  normalizeExpenseDateInput,
  summarizeExpenseBreakdown,
  toYearMonth,
  type ExpenseCategory,
  type ExpenseRecord,
} from '../lib/expensesHelpers'
import { MoneyInput } from '../components/MoneyInput'
import {
  Banner,
  DangerButton,
  EmptyState,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  cardCls,
  inputCls,
} from '../components/ui'

interface ProfileLite {
  id: string
  username: string
  display_name: string | null
}

interface DuplicateNotice {
  created_at: string
  creator_display: string
}

export default function ExpensesPage() {
  const { isPrimaryOwner } = useAuth()
  // Owner-only backdating: only the primary owner sees a date field; every
  // other OM role's expenses are dated today (Asia/Yangon).
  const isOwner = isPrimaryOwner

  const [todayStr, setTodayStr] = useState(() => todayYangon())
  const [rows, setRows] = useState<ExpenseRecord[]>([])
  const [cats, setCats] = useState<ExpenseCategory[]>([])
  const [lockedMonths, setLockedMonths] = useState<Set<string>>(() => new Set())
  const [creatorNames, setCreatorNames] = useState<Map<string, string>>(() => new Map())

  const [monthFilter, setMonthFilter] = useState(() => todayYangon().slice(0, 7))
  const [categoryFilter, setCategoryFilter] = useState('all')
  const [searchQuery, setSearchQuery] = useState('')
  const [shown, setShown] = useState(200)

  const [loading, setLoading] = useState(true)
  const [loadErr, setLoadErr] = useState<string | null>(null)
  const [msg, setMsg] = useState<string | null>(null)
  const [okMsg, setOkMsg] = useState<string | null>(null)
  const [rowMsg, setRowMsg] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [checkingDup, setCheckingDup] = useState(false)

  const [confirmId, setConfirmId] = useState<string | null>(null)
  const [deleteReason, setDeleteReason] = useState('')

  // Same-day edit form (one row at a time).
  const [editId, setEditId] = useState<string | null>(null)
  const [eTitle, setETitle] = useState('')
  const [eAmount, setEAmount] = useState('')
  const [eCategoryId, setECategoryId] = useState('')
  const [eNotes, setENotes] = useState('')
  const [eReason, setEReason] = useState('')

  // New expense form state + idempotent draft request ID (I-D / I5).
  const [title, setTitle] = useState('')
  const [amount, setAmount] = useState('')
  const [categoryId, setCategoryId] = useState('')
  const [notes, setNotes] = useState('')
  const [expDate, setExpDate] = useState(() => todayYangon())
  const [confirming, setConfirming] = useState(false)
  const [dupNotice, setDupNotice] = useState<DuplicateNotice | null>(null)
  const [draftRequestId, setDraftRequestId] = useState(() => newExpenseRequestId())

  const loadSeqRef = useRef(0)

  const resetConfirm = useCallback(() => {
    setConfirming(false)
    setDupNotice(null)
    setDraftRequestId(newExpenseRequestId())
  }, [])

  const load = useCallback(async () => {
    const seq = ++loadSeqRef.current
    setLoading(true)
    setLoadErr(null)
    try {
      const [ex, catRes, lockRes, profRows] = await Promise.all([
        fetchAll<ExpenseRecord>((from, to) =>
          supabase
            .from('expenses')
            .select('*')
            .order('expense_date', { ascending: false })
            .order('created_at', { ascending: false })
            .order('id', { ascending: false })
            .range(from, to),
        ),
        supabase.from('expense_categories').select('id, name').order('name'),
        supabase.from('month_locks').select('month'),
        fetchAll<ProfileLite>((from, to) =>
          supabase
            .from('profiles')
            .select('id, username, display_name')
            .order('username')
            .order('id')
            .range(from, to),
        ),
      ])
      if (catRes.error) throw new Error(catRes.error.message)
      if (lockRes.error) throw new Error(lockRes.error.message)
      if (seq !== loadSeqRef.current) return

      setRows(ex)
      setCats((catRes.data ?? []) as ExpenseCategory[])
      setLockedMonths(
        new Set(((lockRes.data ?? []) as { month: string }[]).map((l) => toYearMonth(l.month))),
      )
      setCreatorNames(new Map(profRows.map((p) => [p.id, personName(p)])))
    } catch (err) {
      if (seq !== loadSeqRef.current) return
      setLoadErr(friendlyError(err))
    } finally {
      if (seq === loadSeqRef.current) setLoading(false)
    }
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  // Midnight Yangon date rollover: refresh todayStr, date picker, and rows when
  // the tab returns to focus on a new calendar day (I-I / I17).
  useEffect(() => {
    const checkRollover = () => {
      if (document.visibilityState === 'hidden') return
      const nowToday = todayYangon()
      if (nowToday === todayStr) return
      const prevToday = todayStr
      setTodayStr(nowToday)
      setExpDate((d) => (d === prevToday ? nowToday : d))
      setMonthFilter((m) => (m === prevToday.slice(0, 7) ? nowToday.slice(0, 7) : m))
      void load()
    }
    document.addEventListener('visibilitychange', checkRollover)
    window.addEventListener('focus', checkRollover)
    return () => {
      document.removeEventListener('visibilitychange', checkRollover)
      window.removeEventListener('focus', checkRollover)
    }
  }, [todayStr, load])

  const catNameById = useMemo(
    () => new Map(cats.map((c) => [c.id, c.name])),
    [cats],
  )
  const catName = useCallback(
    (id: string | null) => (id ? catNameById.get(id) ?? '' : ''),
    [catNameById],
  )
  const creatorName = useCallback(
    (id: string | null) => (id ? creatorNames.get(id) ?? '' : ''),
    [creatorNames],
  )

  // Manual choices: existing categories only, minus the reserved auto-booked one.
  const manualCats = useMemo(
    () => cats.filter((c) => c.name !== AUTO_EXPENSE_CATEGORY),
    [cats],
  )
  const hasUncategorized = useMemo(() => rows.some((r) => r.category_id === null), [rows])

  const monthOpts = useMemo(() => buildExpenseMonthOptions(todayStr), [todayStr])

  const filteredRows = useMemo(
    () =>
      filterExpenses(
        rows,
        { monthFilter, categoryFilter, query: searchQuery },
        catNameById,
      ),
    [rows, monthFilter, categoryFilter, searchQuery, catNameById],
  )
  const visibleRows = useMemo(() => filteredRows.slice(0, shown), [filteredRows, shown])
  const remainingCount = Math.max(0, filteredRows.length - visibleRows.length)

  // Dynamic category breakdown matching active filters (I-H / I8).
  const breakdown = useMemo(
    () => summarizeExpenseBreakdown(filteredRows, catNameById),
    [filteredRows, catNameById],
  )

  const amountNum = parseMoneyInt(amount)
  const effectiveDate = isOwner ? normalizeExpenseDateInput(expDate, todayStr) : todayStr
  const effectiveDateLocked = isExpenseMonthLocked(effectiveDate, lockedMonths)
  const backdateBanner = isOwner ? formatBackdateBanner(effectiveDate, todayStr) : null
  const selectedDayTotal = useMemo(
    () => computeDayExpenseTotal(rows, effectiveDate),
    [rows, effectiveDate],
  )
  const isLargeAmount = amountNum >= LARGE_EXPENSE_WARN_MMK

  function onExportCsv() {
    const { headers, rows: csvRows } = buildExpenseCsvData(
      filteredRows,
      catNameById,
      creatorNames,
    )
    downloadCsv(`expenses-${monthFilter}.csv`, toCsv(headers, csvRows))
  }

  async function onAdd(e: FormEvent) {
    e.preventDefault()
    if (busy || checkingDup) return
    setMsg(null)
    setOkMsg(null)
    const trimmedTitle = title.trim()
    if (!trimmedTitle) {
      setMsg('အကြောင်းအရာ ထည့်ပါ')
      return
    }
    if (amountNum <= 0) {
      setMsg('ပမာဏ 0 ထက် ကြီးရပါမယ်')
      return
    }
    if (!categoryId) {
      setMsg('အမျိုးအစား ရွေးပါ')
      return
    }
    if (effectiveDateLocked) {
      setMsg(`${effectiveDate.slice(0, 7)} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ`)
      return
    }

    // Cross-OM 15-min duplicate check before opening confirmation card (I-D / I5).
    setCheckingDup(true)
    setDupNotice(null)
    try {
      const { data, error } = await supabase.rpc('check_recent_duplicate_expense_any', {
        p_title: trimmedTitle,
        p_amount: amountNum,
        p_expense_date: effectiveDate,
      })
      if (!error) {
        const hit = (Array.isArray(data) ? data[0] : data) as
          | { found?: boolean; created_at?: string | null; creator_display?: string | null }
          | null
          | undefined
        if (hit?.found && hit.created_at) {
          setDupNotice({
            created_at: hit.created_at,
            creator_display: hit.creator_display || '—',
          })
        }
      }
    } catch {
      /* Duplicate check is advisory; never block recording on transient hiccup */
    } finally {
      setCheckingDup(false)
    }
    setConfirming(true)
  }

  async function doInsert() {
    if (busy) return
    setBusy(true)
    setMsg(null)
    setOkMsg(null)
    try {
      const { error } = await supabase.rpc('create_expense', {
        p_title: title.trim(),
        p_amount: amountNum,
        p_category_id: categoryId,
        p_notes: notes.trim() || null,
        p_expense_date: effectiveDate,
        p_client_request_id: draftRequestId,
      })
      if (error) {
        setMsg(friendlyError(error))
        setConfirming(false)
        setDupNotice(null)
        return
      }
      setTitle('')
      setAmount('')
      setCategoryId('')
      setNotes('')
      setExpDate(todayYangon())
      setConfirming(false)
      setDupNotice(null)
      setDraftRequestId(newExpenseRequestId())
      setOkMsg('အသုံးစရိတ် မှတ်တမ်း သိမ်းဆည်းပြီးပါပြီ')
      await load()
    } catch (err) {
      setMsg(friendlyError(err))
    } finally {
      setBusy(false)
    }
  }

  function startEdit(row: ExpenseRecord) {
    setConfirmId(null)
    setDeleteReason('')
    setRowMsg(null)
    setOkMsg(null)
    setEditId(row.id)
    setETitle(row.title)
    setEAmount(String(row.amount))
    setECategoryId(row.category_id ?? '')
    setENotes(row.notes ?? '')
    setEReason('')
  }

  async function saveEdit(row: ExpenseRecord) {
    if (busy) return
    const trimmedTitle = eTitle.trim()
    if (!trimmedTitle) {
      setRowMsg('အကြောင်းအရာ ထည့်ပါ')
      return
    }
    const newAmount = parseMoneyInt(eAmount)
    if (newAmount <= 0) {
      setRowMsg('ပမာဏ 0 ထက် ကြီးရပါမယ်')
      return
    }
    if (!eCategoryId) {
      setRowMsg('အမျိုးအစား ရွေးပါ')
      return
    }
    const reason = eReason.trim()
    if (reason.length < 2) {
      setRowMsg('ပြင်ရသည့် အကြောင်းအရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    setRowMsg(null)
    setOkMsg(null)
    try {
      const { error } = await supabase
        .from('expenses')
        .update({
          title: trimmedTitle,
          amount: newAmount,
          category_id: eCategoryId,
          notes: eNotes.trim() || null,
          change_reason: reason,
        })
        .eq('id', row.id)
      if (error) {
        setRowMsg(friendlyError(error))
        return
      }
      setEditId(null)
      setRowMsg(null)
      setOkMsg('အသုံးစရိတ် မှတ်တမ်း ပြင်ဆင်ပြီးပါပြီ')
      await load()
    } catch (err) {
      setRowMsg(friendlyError(err))
    } finally {
      setBusy(false)
    }
  }

  async function onDelete(row: ExpenseRecord) {
    if (busy) return
    const reason = deleteReason.trim()
    if (reason.length < 2) {
      setRowMsg('ဖျက်ရသည့် အကြောင်းအရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    setRowMsg(null)
    setOkMsg(null)
    try {
      // Atomic single-RPC delete (I-A / I2 — 0067 delete_expense).
      const { error } = await supabase.rpc('delete_expense', {
        p_expense_id: row.id,
        p_reason: reason,
      })
      if (error) {
        setRowMsg(friendlyError(error))
        return
      }
      setConfirmId(null)
      setDeleteReason('')
      setRowMsg(null)
      setOkMsg('အသုံးစရိတ် မှတ်တမ်း ဖျက်သိမ်းပြီးပါပြီ')
      await load()
    } catch (err) {
      setRowMsg(friendlyError(err))
    } finally {
      setBusy(false)
    }
  }

  // --- Shared row controls for mobile cards and desktop table --------------

  function rowButtons(r: ExpenseRecord) {
    const check = canMutateExpenseRow(r, lockedMonths, todayStr)
    if (check.reason === 'settlement') {
      return (
        <span className="inline-flex min-h-[28px] items-center rounded-full bg-stone-100 px-2.5 py-0.5 text-xs font-medium text-stone-600 dark:bg-neutral-800 dark:text-neutral-300">
          စာရင်းပိတ် အလိုအလျောက်
        </span>
      )
    }
    if (check.reason === 'locked') {
      return (
        <span className="inline-flex min-h-[28px] items-center rounded-full bg-amber-100 px-2.5 py-0.5 text-xs font-medium text-amber-800 dark:bg-amber-950/50 dark:text-amber-200">
          လ ပိတ်ထားသည်
        </span>
      )
    }
    if (!check.allowed || editId === r.id || confirmId === r.id) {
      return null
    }
    return (
      <div className="flex gap-2">
        <button
          type="button"
          onClick={() => startEdit(r)}
          className="inline-flex min-h-[44px] items-center rounded-lg bg-brand-50 px-3.5 text-sm font-medium text-brand-700 transition active:scale-[0.98] dark:bg-brand-950/50 dark:text-brand-300"
        >
          ပြင်ရန်
        </button>
        <button
          type="button"
          onClick={() => {
            setEditId(null)
            setConfirmId(r.id)
            setDeleteReason('')
            setRowMsg(null)
            setOkMsg(null)
          }}
          className="inline-flex min-h-[44px] items-center rounded-lg bg-red-50 px-3.5 text-sm font-medium text-red-600 transition active:scale-[0.98] dark:bg-red-950/40 dark:text-red-400"
        >
          ဖျက်ရန်
        </button>
      </div>
    )
  }

  function rowPanel(r: ExpenseRecord) {
    if (!canMutateExpenseRow(r, lockedMonths, todayStr).allowed) return null
    if (confirmId === r.id) {
      return (
        <div className="space-y-2 rounded-xl border border-red-200 bg-red-50/60 p-3 dark:border-red-900 dark:bg-red-950/20">
          <input
            value={deleteReason}
            onChange={(e) => setDeleteReason(e.target.value)}
            placeholder="ဖျက်ရသည့် အကြောင်းအရင်း (လိုအပ်)"
            className={inputCls}
          />
          {rowMsg && (
            <p className="text-sm text-red-600" role="alert">
              {rowMsg}
            </p>
          )}
          <div className="flex flex-wrap gap-2">
            <DangerButton size="sm" onClick={() => onDelete(r)} disabled={busy}>
              သေချာပါတယ်, ဖျက်မည်
            </DangerButton>
            <SecondaryButton
              size="sm"
              onClick={() => {
                setConfirmId(null)
                setDeleteReason('')
                setRowMsg(null)
              }}
            >
              မဖျက်တော့ပါ
            </SecondaryButton>
          </div>
        </div>
      )
    }
    if (editId === r.id) {
      // Preserve an existing auto-booked category on this row if present so
      // editing notes/title cannot accidentally clear it.
      const editCats =
        r.category_id && !manualCats.some((c) => c.id === r.category_id)
          ? [...manualCats, ...cats.filter((c) => c.id === r.category_id)]
          : manualCats
      const eAmountNum = parseMoneyInt(eAmount)
      const editDiff = buildEditDiff([
        { label: 'အကြောင်းအရာ', before: r.title, after: eTitle.trim() },
        {
          label: 'ပမာဏ',
          before: r.amount,
          after: eAmountNum,
          format: (v) => formatMMK(Number(v) || 0),
        },
        {
          label: 'အမျိုးအစား',
          before: r.category_id ?? '',
          after: eCategoryId,
          format: (v) => (v ? catName(String(v)) || '—' : '—'),
        },
        { label: 'မှတ်ချက်', before: r.notes ?? '', after: eNotes.trim() },
      ])
      return (
        <div className="space-y-2.5 rounded-xl border border-stone-200 bg-stone-50/70 p-3.5 dark:border-neutral-800 dark:bg-neutral-800/40">
          <div className="font-semibold">အသုံးစရိတ် ပြင်ရန်</div>
          <Field label="အကြောင်းအရာ">
            <input
              value={eTitle}
              onChange={(e) => setETitle(e.target.value)}
              className={inputCls}
            />
          </Field>
          <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
            <Field label="ပမာဏ (ကျပ်)">
              <MoneyInput
                value={eAmount}
                onValueChange={setEAmount}
                className={inputCls}
              />
            </Field>
            <Field label="အမျိုးအစား">
              <select
                value={eCategoryId}
                onChange={(e) => setECategoryId(e.target.value)}
                required
                className={inputCls}
              >
                <option value="">ရွေးပါ</option>
                {editCats.map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.name}
                  </option>
                ))}
              </select>
            </Field>
          </div>
          <input
            value={eNotes}
            onChange={(e) => setENotes(e.target.value)}
            placeholder="မှတ်ချက် (ရှိလျှင်)"
            className={inputCls}
          />
          <Field label="ပြင်ရသည့် အကြောင်းရင်း">
            <input
              value={eReason}
              onChange={(e) => setEReason(e.target.value)}
              placeholder="ပြင်ရသည့် အကြောင်းအရင်း (လိုအပ်)"
              className={inputCls}
            />
          </Field>
          <div className="rounded-xl border border-stone-200 bg-white px-3 py-2 text-xs dark:border-neutral-700 dark:bg-neutral-900">
            {editDiff.length === 0 ? (
              <span className="text-stone-500 dark:text-neutral-400">ပြောင်းလဲမှု မရှိပါ</span>
            ) : (
              <ul className="space-y-0.5 tabular-nums">
                {editDiff.map((d) => (
                  <li key={d.label}>
                    <span className="font-medium">{d.label}:</span> {d.before} → {d.after}
                  </li>
                ))}
              </ul>
            )}
          </div>
          {rowMsg && (
            <p className="text-sm text-red-600" role="alert">
              {rowMsg}
            </p>
          )}
          <div className="flex flex-wrap gap-2">
            <PrimaryButton
              size="sm"
              onClick={() => saveEdit(r)}
              disabled={busy || editDiff.length === 0}
            >
              သိမ်းမည်
            </PrimaryButton>
            <SecondaryButton
              size="sm"
              onClick={() => {
                setEditId(null)
                setRowMsg(null)
              }}
            >
              မလုပ်တော့ပါ
            </SecondaryButton>
          </div>
        </div>
      )
    }
    return null
  }

  const thCls = 'px-3 py-3 font-medium'
  const tdCls = 'px-3 py-3 tabular-nums'
  const periodLabel = formatExpensePeriodLabel(monthFilter)

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="အသုံးစရိတ်များ"
        subtitle="နေ့စဉ် ကုန်ကျစရိတ်များ မှတ်တမ်း ထည့်ရန်"
        action={
          <SecondaryButton
            onClick={onExportCsv}
            disabled={loading || filteredRows.length === 0}
            className="shrink-0"
          >
            CSV ထုတ်မည်
          </SecondaryButton>
        }
      />

      {loadErr && (
        <Banner tone="red">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <span>{loadErr}</span>
            <SecondaryButton size="sm" onClick={() => void load()} disabled={loading}>
              ထပ်မံ ကြိုးစားမည်
            </SecondaryButton>
          </div>
        </Banner>
      )}

      {okMsg && <Banner tone="brand">{okMsg}</Banner>}

      <form onSubmit={onAdd} className={`${cardCls} space-y-3 p-4 lg:p-5`}>
        <div className="text-base font-semibold">အသုံးစရိတ်အသစ်</div>
        {isOwner && (
          <Field label="ရက်စွဲ">
            <input
              type="date"
              value={effectiveDate}
              max={todayStr}
              onChange={(e) => {
                setExpDate(normalizeExpenseDateInput(e.target.value, todayStr))
                resetConfirm()
              }}
              className={inputCls}
            />
          </Field>
        )}
        {effectiveDateLocked && (
          <Banner tone="red">
            {effectiveDate.slice(0, 7)} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ
          </Banner>
        )}
        {!effectiveDateLocked && backdateBanner && <Banner tone="amber">⚠️ {backdateBanner}</Banner>}
        <Field label="အကြောင်းအရာ">
          <input
            value={title}
            onChange={(e) => {
              setTitle(e.target.value)
              resetConfirm()
            }}
            required
            placeholder="အကြောင်းအရာ (ဥပမာ - ဒီဇယ်)"
            className={inputCls}
          />
        </Field>
        <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
          <Field label="ပမာဏ (ကျပ်)">
            <MoneyInput
              value={amount}
              onValueChange={(digits) => {
                setAmount(digits)
                resetConfirm()
              }}
              required
              className={inputCls}
            />
          </Field>
          <Field label="အမျိုးအစား">
            <select
              value={categoryId}
              onChange={(e) => {
                setCategoryId(e.target.value)
                resetConfirm()
              }}
              required
              className={inputCls}
            >
              <option value="">ရွေးပါ</option>
              {manualCats.map((c) => (
                <option key={c.id} value={c.id}>
                  {c.name}
                </option>
              ))}
            </select>
          </Field>
        </div>
        <input
          value={notes}
          onChange={(e) => {
            setNotes(e.target.value)
            resetConfirm()
          }}
          placeholder="မှတ်ချက် (ရှိလျှင်)"
          className={inputCls}
        />
        {msg && (
          <p className="text-sm text-red-600" role="alert">
            {msg}
          </p>
        )}
        {!confirming && (
          <div className="max-md:sticky max-md:bottom-[calc(5.75rem_+_env(safe-area-inset-bottom))] max-md:z-10 max-md:-mx-4 max-md:border-t max-md:border-stone-200/90 max-md:bg-white/95 max-md:px-4 max-md:py-2.5 max-md:backdrop-blur dark:max-md:border-neutral-800 dark:max-md:bg-neutral-900/95">
            <PrimaryButton
              type="submit"
              disabled={busy || checkingDup || amountNum <= 0 || !categoryId || effectiveDateLocked}
              className="w-full"
            >
              {checkingDup ? 'စစ်ဆေးနေသည်…' : 'သိမ်းရန်'}
            </PrimaryButton>
          </div>
        )}
        {confirming && title.trim() && amountNum > 0 && categoryId && (
          <div className="space-y-2 rounded-2xl border-2 border-accent-400 bg-accent-50 p-4 text-sm dark:border-accent-700 dark:bg-amber-950/30">
            <div className="text-base font-bold">သိမ်းမည့် အချက်အလက် စစ်ဆေးပါ</div>
            {dupNotice && (
              <div className="rounded-xl border border-red-300 bg-red-50 px-3 py-2 text-xs font-medium text-red-800 dark:border-red-800 dark:bg-red-950/50 dark:text-red-200">
                ⚠️ မကြာသေးမီက တူညီသော အသုံးစရိတ် ({dupNotice.creator_display} ·{' '}
                {fmtTime12(dupNotice.created_at)}) ထည့်ပြီးသား ရှိပါသည် — ထပ်မထည့်မိစေရန် ပြန်စစ်ပါ
              </div>
            )}
            {isLargeAmount && (
              <div className="rounded-xl border border-amber-400 bg-amber-100/80 px-3 py-2 text-xs font-semibold text-amber-900 dark:border-amber-700 dark:bg-amber-950/60 dark:text-amber-200">
                ⚠️ ပမာဏ ကြီးမားနေပါသည် — သုည (0) အရေအတွက် သေချာပြန်စစ်ပါ
              </div>
            )}
            <p className="leading-relaxed">
              <span className="font-semibold">{title.trim()}</span>
              {catName(categoryId) ? ` (${catName(categoryId)})` : ''} အတွက်{' '}
              <span className="font-bold tabular-nums">{formatMMK(amountNum)}</span> (
              <span className="tabular-nums">{amountNum.toLocaleString('en-US')}</span> ကျပ်)
              အသုံးစရိတ် မှတ်တမ်းတင်ပါမည်။
            </p>
            {isOwner && (
              <p className="text-xs opacity-80 tabular-nums">ရက်စွဲ: {effectiveDate}</p>
            )}
            <p className="font-semibold tabular-nums">
              {effectiveDate === todayStr
                ? 'ယနေ့ အသုံးစရိတ် စုစုပေါင်း:'
                : `${effectiveDate} အသုံးစရိတ် စုစုပေါင်း:`}{' '}
              {formatMMK(selectedDayTotal)} → {formatMMK(selectedDayTotal + amountNum)}
            </p>
            <div className="flex gap-2 pt-1">
              <PrimaryButton disabled={busy} onClick={doInsert} className="flex-1">
                {busy ? 'သိမ်းနေသည်…' : 'အတည်ပြုမည်'}
              </PrimaryButton>
              <SecondaryButton disabled={busy} onClick={resetConfirm}>
                ပြန်ပြင်မည်
              </SecondaryButton>
            </div>
          </div>
        )}
      </form>

      {loading ? (
        <LoadingState />
      ) : loadErr && rows.length === 0 ? null : rows.length === 0 ? (
        <EmptyState text="မှတ်တမ်း မရှိသေးပါ" />
      ) : (
        <>
          <div className="flex flex-wrap items-center gap-2">
            <select
              value={monthFilter}
              onChange={(e) => {
                setMonthFilter(e.target.value)
                setShown(200)
              }}
              className={`${inputCls} w-auto`}
              aria-label="လ ရွေးရန်"
            >
              {monthOpts.map((o) => (
                <option key={o.value} value={o.value}>
                  {o.label}
                </option>
              ))}
            </select>
            <select
              value={categoryFilter}
              onChange={(e) => {
                setCategoryFilter(e.target.value)
                setShown(200)
              }}
              className={`${inputCls} w-auto`}
              aria-label="အမျိုးအစား စစ်ရန်"
            >
              <option value="all">အမျိုးအစား အားလုံး</option>
              {cats.map((c) => (
                <option key={c.id} value={c.id}>
                  {c.name}
                </option>
              ))}
              {hasUncategorized && <option value="uncategorized">အမျိုးအစား မသတ်မှတ်</option>}
            </select>
            <input
              value={searchQuery}
              onChange={(e) => {
                setSearchQuery(e.target.value)
                setShown(200)
              }}
              placeholder="ခေါင်းစဉ်/မှတ်ချက် ရှာရန်"
              className={`${inputCls} min-w-[160px] flex-1 sm:max-w-xs`}
              aria-label="ခေါင်းစဉ်/မှတ်ချက် ရှာရန်"
            />
            <span className="text-sm font-medium text-stone-600 tabular-nums dark:text-neutral-300">
              {filteredRows.length} ခု · {formatMMK(breakdown.total)}
            </span>
          </div>
          <p className="text-xs text-stone-500 dark:text-neutral-400">
            ပြင်/ဖျက် လုပ်ခွင့်က ထည့်သွင်းသည့် နေ့ တစ်နေ့တည်းသာ ရပါမယ် (ပိုင်ရှင် အပါအဝင် အားလုံး)။
          </p>

          <div className={`${cardCls} space-y-2.5 p-4 lg:p-5`}>
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <div className="text-base font-semibold">
                အမျိုးအစားအလိုက် ခွဲခြမ်းစိတ်ဖြာမှု ({periodLabel})
              </div>
              <div className="text-sm font-bold tabular-nums text-brand-700 dark:text-brand-400">
                စုစုပေါင်း {formatMMK(breakdown.total)}
              </div>
            </div>
            {breakdown.items.length === 0 ? (
              <p className="text-sm text-stone-500 dark:text-neutral-400">မှတ်တမ်း မရှိသေးပါ</p>
            ) : (
              breakdown.items.map((c) => (
                <div key={c.name} className="text-sm">
                  <div className="flex items-center justify-between gap-2">
                    <span>{c.name}</span>
                    <span className="font-medium tabular-nums">
                      {formatMMK(c.total)} · {c.pct.toFixed(1)}%
                    </span>
                  </div>
                  <div className="mt-1 h-2 rounded-full bg-stone-200 dark:bg-neutral-800">
                    <div
                      className="h-2 rounded-full bg-brand-600"
                      style={{ width: `${c.pct}%` }}
                    />
                  </div>
                </div>
              ))
            )}
          </div>

          {/* Phone / tablet: one card per record. */}
          {filteredRows.length === 0 && (
            <EmptyState text="ရွေးထားသော ကာလတွင် မှတ်တမ်း မရှိပါ" />
          )}
          <ul className="space-y-3 lg:hidden">
            {visibleRows.map((r) => (
              <li key={r.id} className={`${cardCls} p-3.5`}>
                <div className="flex items-center justify-between gap-2">
                  <div className="font-semibold">{r.title}</div>
                  <div className="font-bold tabular-nums">{formatMMK(r.amount)}</div>
                </div>
                <div className="mt-0.5 text-sm text-stone-500 dark:text-neutral-400">
                  {r.expense_date}
                  {catName(r.category_id) ? ` · ${catName(r.category_id)}` : ''}
                  {creatorName(r.created_by) ? ` · ${creatorName(r.created_by)}` : ''}
                  {r.notes ? ` · ${r.notes}` : ''}
                </div>
                <div className="mt-2.5 empty:hidden">{rowButtons(r)}</div>
                <div className="mt-2.5 empty:hidden">{rowPanel(r)}</div>
              </li>
            ))}
          </ul>

          {/* Desktop: table. */}
          <div className={`${cardCls} hidden overflow-x-auto lg:block`}>
            <table className="w-full min-w-[820px] text-sm">
              <thead>
                <tr className="border-b border-stone-200 bg-stone-50/80 text-left text-stone-500 dark:border-neutral-800 dark:bg-neutral-800/50 dark:text-neutral-400">
                  <th className={`${thCls} pl-4`}>အကြောင်းအရာ</th>
                  <th className={thCls}>ရက်စွဲ</th>
                  <th className={thCls}>အမျိုးအစား</th>
                  <th className={thCls}>ထည့်သူ</th>
                  <th className={`${thCls} text-right`}>ပမာဏ (ကျပ်)</th>
                  <th className={`${thCls} pr-4`}>
                    <span className="sr-only">လုပ်ဆောင်ချက်</span>
                  </th>
                </tr>
              </thead>
              <tbody>
                {visibleRows.map((r) => {
                  const panel = rowPanel(r)
                  return (
                    <Fragment key={r.id}>
                      <tr className="border-b border-stone-100 align-top last:border-0 dark:border-neutral-800/70">
                        <td className="px-3 py-3 pl-4">
                          <div className="font-medium">{r.title}</div>
                          {r.notes && <div className="text-xs opacity-60">{r.notes}</div>}
                        </td>
                        <td className={`${tdCls} whitespace-nowrap`}>{r.expense_date}</td>
                        <td className="px-3 py-3">{catName(r.category_id)}</td>
                        <td className="px-3 py-3 text-stone-600 dark:text-neutral-300">
                          {creatorName(r.created_by) || '—'}
                        </td>
                        <td className={`${tdCls} text-right font-semibold`}>{formatMMK(r.amount)}</td>
                        <td className="px-3 py-2 pr-4">{rowButtons(r)}</td>
                      </tr>
                      {panel && (
                        <tr className="border-b border-stone-100 last:border-0 dark:border-neutral-800/70">
                          <td colSpan={6} className="px-4 pb-3">
                            {panel}
                          </td>
                        </tr>
                      )}
                    </Fragment>
                  )
                })}
              </tbody>
            </table>
          </div>

          {remainingCount > 0 && (
            <div className="flex justify-center pt-1">
              <SecondaryButton size="sm" onClick={() => setShown((n) => n + 200)}>
                နောက်ထပ် ၂၀၀ ကြည့်ရန် (ကျန် {remainingCount} ခု)
              </SecondaryButton>
            </div>
          )}
        </>
      )}
    </div>
  )
}
