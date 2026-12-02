import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Delete } from 'lucide-react';
import { CalcAction, CalcState, Op, calcReducer, initialCalc } from './engine';

// The calculator disguise. It works as a normal calculator (ticket of 30 Nov 2026); only a plain number then "="
// is offered as the unlock code, and a wrong code changes nothing. The arithmetic lives in ./engine.ts.

interface CalculatorProps {
  onPinEntry: (pin: string) => void;
}

const OPS: Record<string, Op> = {
  '+': '+',
  '−': '-',
  '-': '-',
  '×': '*',
  '*': '*',
  '÷': '/',
  '/': '/',
};

function formatDisplay(value: string): string {
  if (!value || value === 'Error') return value || '0';
  if (value.includes('e')) return value; // 1.2e+15: no thousands separators in an exponent
  const neg = value.startsWith('-');
  const raw = neg ? value.slice(1) : value;
  const [intPart, decPart] = raw.split('.');
  const withCommas = intPart.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const joined =
    decPart !== undefined ? `${withCommas}.${decPart}` : withCommas;
  return neg ? `-${joined}` : joined;
}

function displayFontClass(display: string): string {
  const len = display.replace(/,/g, '').length;
  if (len > 12) return 'text-[2.35rem]';
  if (len > 9) return 'text-[3rem]';
  if (len > 7) return 'text-[3.5rem]';
  return 'text-[4.5rem] sm:text-[5rem]';
}

const Calculator: React.FC<CalculatorProps> = ({ onPinEntry }) => {
  const [calc, setCalc] = useState<CalcState>(initialCalc);
  const calcRef = useRef(calc);
  const pinRef = useRef(onPinEntry);
  pinRef.current = onPinEntry;

  const dispatch = useCallback((action: CalcAction) => {
    const { state, pinAttempt } = calcReducer(calcRef.current, action);
    calcRef.current = state;
    setCalc(state);
    if (pinAttempt) pinRef.current(pinAttempt);
  }, []);

  // A keyboard works too (computer, or a phone with a keyboard)
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      const k = e.key;
      let action: CalcAction | null = null;
      if (/^[0-9]$/.test(k)) action = { type: 'digit', d: k };
      else if (k === '.' || k === ',') action = { type: 'dot' };
      else if (k === 'Enter' || k === '=') action = { type: 'equals' };
      else if (k === 'Backspace') action = { type: 'back' };
      else if (k === 'Escape' || k === 'Delete' || k === 'c' || k === 'C') action = { type: 'clear' };
      else if (k === '%') action = { type: 'percent' };
      else if (OPS[k]) action = { type: 'op', op: OPS[k] };
      if (action) {
        e.preventDefault();
        dispatch(action);
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [dispatch]);

  const shown = useMemo(() => formatDisplay(calc.display), [calc.display]);
  const inputDigit = (d: string) => dispatch({ type: 'digit', d });
  const inputDot = () => dispatch({ type: 'dot' });
  const clearAll = () => dispatch({ type: 'clear' });
  const backspace = () => dispatch({ type: 'back' });
  const percent = () => dispatch({ type: 'percent' });
  const chooseOp = (label: string) => { const op = OPS[label]; if (op) dispatch({ type: 'op', op }); };
  const equals = () => dispatch({ type: 'equals' });

  // Android / Material calculator: rounded rects, teal accents
  const key =
    'select-none touch-manipulation rounded-[1.35rem] font-medium leading-none ' +
    'active:brightness-110 transition-[filter,background-color,color] duration-75 ' +
    'flex items-center justify-center ' +
    'h-[min(20vw,5.25rem)] w-[min(20vw,5.25rem)] text-[min(7vw,1.65rem)]';
  const numBtn = `${key} bg-[#303134] text-[#e8eaed]`;
  const fnBtn = `${key} bg-[#5f6368] text-[#e8eaed]`;
  const opBtn = (active: boolean) =>
    `${key} ${
      active
        ? 'bg-[#a8dadc] text-[#003d40]'
        : 'bg-[#004d40] text-[#80cbc4]'
    }`;
  const eqBtn = `${key} bg-[#80cbc4] text-[#003d40] font-semibold`;

  const opActive = (label: string) =>
    Boolean(calc.op && OPS[label] === calc.op && calc.fresh);

  return (
    <div
      dir="ltr"
      className="fixed inset-0 z-[100] flex flex-col bg-[#202124] text-[#e8eaed]"
      style={{
        paddingTop: 'env(safe-area-inset-top)',
        paddingBottom: 'max(0.5rem, env(safe-area-inset-bottom))',
        paddingLeft: 'env(safe-area-inset-left)',
        paddingRight: 'env(safe-area-inset-right)',
      }}
    >
      <div className="flex min-h-0 flex-1 flex-col justify-end px-[min(6vw,1.5rem)] pb-5">
        <div
          className={`w-full text-right font-light tabular-nums tracking-tight leading-none text-[#e8eaed] ${displayFontClass(
            shown
          )}`}
          aria-live="polite"
        >
          {shown}
        </div>
      </div>

      <div
        className="mx-auto grid w-full max-w-[28rem] grid-cols-4 place-items-center px-3 pb-3"
        style={{ gap: 'min(2.8vw, 0.7rem)' }}
      >
        <button type="button" className={fnBtn} onClick={clearAll}>
          AC
        </button>
        <button
          type="button"
          className={fnBtn}
          onClick={backspace}
          aria-label="Delete"
        >
          <Delete className="h-[1.15em] w-[1.15em]" strokeWidth={2.25} />
        </button>
        <button type="button" className={fnBtn} onClick={percent}>
          %
        </button>
        <button
          type="button"
          className={opBtn(opActive('÷'))}
          onClick={() => chooseOp('÷')}
        >
          ÷
        </button>

        {(['7', '8', '9'] as const).map((d) => (
          <button key={d} type="button" className={numBtn} onClick={() => inputDigit(d)}>
            {d}
          </button>
        ))}
        <button
          type="button"
          className={opBtn(opActive('×'))}
          onClick={() => chooseOp('×')}
        >
          ×
        </button>

        {(['4', '5', '6'] as const).map((d) => (
          <button key={d} type="button" className={numBtn} onClick={() => inputDigit(d)}>
            {d}
          </button>
        ))}
        <button
          type="button"
          className={opBtn(opActive('−'))}
          onClick={() => chooseOp('−')}
        >
          −
        </button>

        {(['1', '2', '3'] as const).map((d) => (
          <button key={d} type="button" className={numBtn} onClick={() => inputDigit(d)}>
            {d}
          </button>
        ))}
        <button
          type="button"
          className={opBtn(opActive('+'))}
          onClick={() => chooseOp('+')}
        >
          +
        </button>

        <button type="button" className={numBtn} onClick={() => inputDigit('0')}>
          0
        </button>
        <button type="button" className={numBtn} onClick={inputDot}>
          .
        </button>
        <button
          type="button"
          className={`${eqBtn} col-span-2 !w-full max-w-none`}
          style={{
            width: '100%',
            height: 'min(20vw, 5.25rem)',
          }}
          onClick={equals}
        >
          =
        </button>
      </div>
    </div>
  );
};

export default Calculator;
