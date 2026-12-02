// components/calculator/engine.ts — the calculator's arithmetic, kept apart from the screen so it can be tested.
// It behaves like a phone calculator: chained operations (2 + 3 × 4 = 20, left to right), "=" again repeats the
// last operation, % of the first number in + and − (200 + 10 % = 220), clean decimals (0.1 + 0.2 = 0.3).
//
// The unlock code (30 Nov 2026 ticket "The calculator should work as normal calculator"): only a plain number
// followed by "=" — nothing pending, no operation typed since AC — is offered as a code (pinAttempt). Anything else
// is just arithmetic, and a wrong code changes nothing on screen.

export type Op = '+' | '-' | '*' | '/';

export interface CalcState {
  display: string;          // what is shown, without thousands separators
  stored: number | null;    // the first number of a pending operation
  op: Op | null;            // the pending operation
  fresh: boolean;           // the next digit starts a new number
  typed: boolean;           // the number on screen was entered (or made with % / ±) since the last operation
  pin: string;              // digits typed since AC / the last operation, for the unlock code
  usedOp: boolean;          // an operation was used since AC: then "=" is never an unlock attempt
  repeat: { op: Op; b: number } | null; // what "=" again repeats
}

export type CalcAction =
  | { type: 'digit'; d: string }
  | { type: 'dot' }
  | { type: 'clear' }
  | { type: 'back' }
  | { type: 'percent' }
  | { type: 'sign' }
  | { type: 'op'; op: Op }
  | { type: 'equals' };

export const initialCalc: CalcState = {
  display: '0', stored: null, op: null, fresh: true, typed: false, pin: '', usedOp: false, repeat: null,
};

const MAX_DIGITS = 12;

/** A number as the screen shows it: at most 12 significant digits, no float noise, exponent when huge or tiny. */
export function toDisplay(n: number): string {
  if (!Number.isFinite(n)) return 'Error';
  if (n === 0) return '0';
  const abs = Math.abs(n);
  if (abs >= 1e12 || abs < 1e-9) return n.toExponential(6).replace(/\.?0+e/, 'e');
  return String(Number(n.toPrecision(MAX_DIGITS)));
}

function apply(a: number, b: number, op: Op): number {
  switch (op) {
    case '+': return a + b;
    case '-': return a - b;
    case '*': return a * b;
    case '/': return b === 0 ? NaN : a / b;
  }
}

const errorState = (s: CalcState): CalcState => ({ ...s, display: 'Error', stored: null, op: null, fresh: true, typed: false, pin: '', repeat: null });

export function calcReducer(s: CalcState, a: CalcAction): { state: CalcState; pinAttempt?: string } {
  switch (a.type) {
    case 'digit': {
      const pin = (s.pin + a.d).slice(0, 32);
      if (s.fresh || s.display === '0' || s.display === 'Error') {
        // A new number after a result starts a new sum ("=" no longer repeats the old one)
        const repeat = s.op === null ? null : s.repeat;
        return { state: { ...s, display: a.d, fresh: false, typed: true, pin, repeat } };
      }
      if (s.display.replace(/[-.]/g, '').length >= MAX_DIGITS) return { state: s };
      return { state: { ...s, display: s.display + a.d, pin } };
    }
    case 'dot': {
      if (s.fresh || s.display === 'Error') return { state: { ...s, display: '0.', fresh: false, typed: true, usedOp: true, repeat: s.op === null ? null : s.repeat } };
      if (s.display.includes('.')) return { state: s };
      return { state: { ...s, display: `${s.display}.`, usedOp: true } };
    }
    case 'clear':
      return { state: { ...initialCalc } };
    case 'back': {
      if (s.display === 'Error') return { state: { ...initialCalc } };
      if (s.fresh) return { state: s };
      const next = s.display.slice(0, -1);
      const pin = s.pin.slice(0, -1);
      if (!next || next === '-' || next === '0') return { state: { ...s, display: '0', fresh: true, pin } };
      return { state: { ...s, display: next, pin } };
    }
    case 'sign': {
      if (s.display === 'Error' || s.display === '0') return { state: s };
      const display = s.display.startsWith('-') ? s.display.slice(1) : `-${s.display}`;
      return { state: { ...s, display, typed: true, usedOp: true } };
    }
    case 'percent': {
      const n = parseFloat(s.display);
      if (!Number.isFinite(n)) return { state: errorState(s) };
      // 200 + 10 % → 20 (10 % of 200); 50 × 10 % → 0.1
      const v = s.stored !== null && (s.op === '+' || s.op === '-') ? (s.stored * n) / 100 : n / 100;
      return { state: { ...s, display: toDisplay(v), fresh: true, typed: true, usedOp: true } };
    }
    case 'op': {
      const current = parseFloat(s.display);
      if (!Number.isFinite(current)) return { state: errorState(s) };
      const base = { ...s, op: a.op, fresh: true, typed: false, pin: '', usedOp: true, repeat: null };
      // Changing the operation before typing the second number
      if (s.stored !== null && s.op && !s.typed) return { state: { ...base, stored: s.stored } };
      if (s.stored !== null && s.op) {
        const next = apply(s.stored, current, s.op);
        if (!Number.isFinite(next)) return { state: errorState(s) };
        const shown = toDisplay(next);
        return { state: { ...base, stored: parseFloat(shown), display: shown } };
      }
      return { state: { ...base, stored: current } };
    }
    case 'equals': {
      const current = parseFloat(s.display);
      // A plain number then "=": offered as the unlock code; the screen stays as it is
      if (s.op === null && !s.usedOp && s.repeat === null) {
        return { state: { ...s, fresh: true, pin: '' }, pinAttempt: s.pin ? `${s.pin}=` : undefined };
      }
      if (!Number.isFinite(current)) return { state: errorState(s) };
      // "=" again: repeat the last operation on the result
      if (s.op === null && s.repeat) {
        const next = apply(current, s.repeat.b, s.repeat.op);
        if (!Number.isFinite(next)) return { state: errorState(s) };
        return { state: { ...s, display: toDisplay(next), fresh: true, pin: '' } };
      }
      if (s.stored === null || s.op === null) return { state: { ...s, fresh: true, pin: '' } };
      const b = s.typed ? current : s.stored; // "5 × =" squares, like a phone calculator
      const next = apply(s.stored, b, s.op);
      if (!Number.isFinite(next)) return { state: errorState(s) };
      return { state: { ...s, display: toDisplay(next), stored: null, op: null, fresh: true, typed: false, pin: '', repeat: { op: s.op, b } } };
    }
  }
}
