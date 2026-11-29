// Controlled numeric-input helpers (Package C, Part 2D).
//
// Display thousand separators while typing (e.g. 100000 -> "100,000"), strip
// non-digits (letters, punctuation, spaces), and parse cleanly back to an
// integer. Keeps React state simple: state can store either raw digits
// ("100000") or formatted text ("100,000"); both functions handle either.

/**
 * Strip all non-digit characters and collapse redundant leading zeros
 * (preserving a single "0" and empty string "").
 */
export function parseMoneyDigits(raw: string): string {
  const digits = raw.replace(/\D/g, '')
  if (digits === '') return ''
  return digits.replace(/^0+(?=\d)/, '')
}

/**
 * Format a numeric value or user-typed string with US-style comma thousand
 * separators for display inside an <input type="text" inputMode="numeric">.
 * Empty / null / undefined -> "". "0" -> "0". "100000" -> "100,000".
 */
export function formatMoneyInput(
  value: string | number | null | undefined,
): string {
  if (value === null || value === undefined) return ''
  const digits = parseMoneyDigits(String(value))
  if (digits === '') return ''
  return digits.replace(/\B(?=(\d{3})+(?!\d))/g, ',')
}

/**
 * Parse a formatted or raw numeric input string back to a non-negative
 * integer. Empty or non-digit strings return 0.
 */
export function parseMoneyInt(
  value: string | number | null | undefined,
): number {
  if (value === null || value === undefined) return 0
  if (typeof value === 'number') {
    return Number.isFinite(value) && value > 0 ? Math.trunc(value) : 0
  }
  const digits = parseMoneyDigits(value)
  if (digits === '') return 0
  const n = Number(digits)
  return Number.isSafeInteger(n) ? n : 0
}
