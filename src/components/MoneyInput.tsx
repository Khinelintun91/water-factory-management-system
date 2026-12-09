import { useLayoutEffect, useRef, type InputHTMLAttributes } from 'react'
import { computeFormattedCaretPos, formatMoneyInput, parseMoneyDigits } from '../lib/moneyInput'

interface MoneyInputProps
  extends Omit<InputHTMLAttributes<HTMLInputElement>, 'value' | 'onChange' | 'type' | 'inputMode'> {
  /** Raw digit string stored in React state (e.g. "100000" or ""). */
  value: string
  /** Called with raw parsed digits (e.g. "100000" or ""). */
  onValueChange: (digits: string) => void
}

/**
 * Controlled numeric input with live comma thousand separators and caret
 * position preservation across edits (Pack E, U15/E23).
 */
export function MoneyInput({ value, onValueChange, ...rest }: MoneyInputProps) {
  const inputRef = useRef<HTMLInputElement | null>(null)
  const pendingCaretRef = useRef<number | null>(null)
  const formatted = formatMoneyInput(value)

  useLayoutEffect(() => {
    const pos = pendingCaretRef.current
    if (pos === null) return
    pendingCaretRef.current = null
    const el = inputRef.current
    if (el && document.activeElement === el) {
      try {
        el.setSelectionRange(pos, pos)
      } catch {
        /* non-selectable input fallback */
      }
    }
  }, [formatted])

  return (
    <input
      {...rest}
      ref={inputRef}
      type="text"
      inputMode="numeric"
      value={formatted}
      onChange={(e) => {
        const raw = e.target.value
        const caret = e.target.selectionStart
        const digits = parseMoneyDigits(raw)
        const nextFormatted = formatMoneyInput(digits)
        pendingCaretRef.current = computeFormattedCaretPos(raw, caret, nextFormatted)
        onValueChange(digits)
      }}
    />
  )
}
