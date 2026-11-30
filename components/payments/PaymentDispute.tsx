// "The amount is different / I didn't receive it": the finance officer writes what they actually received and why.
// The partner (portal) and the room's program and finance officers are notified; the transfer waits for the
// partner to correct it, then comes back here to confirm.
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import Icon from '../ui/Icon';
import { disputePayment, errorCode } from '../signatures/signApi';

interface Props {
    paymentId: string;
    expected: string;          // the recorded amount, already formatted with its currency
    currency: string;
    onDone: () => void;
    onClose: () => void;
}

const PaymentDispute: React.FC<Props> = ({ paymentId, expected, currency, onDone, onClose }) => {
    const { t, i18n } = useTranslation('signatures');
    const isAr = i18n.language === 'ar';
    const [notReceived, setNotReceived] = useState(false);
    const [received, setReceived] = useState('');
    const [note, setNote] = useState('');
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState<string | null>(null);

    // Accept "80,000,000" or Arabic digits
    const parsed = (() => {
        if (notReceived) return 0;
        const v = received.replace(/[٠-٩]/g, d => String('٠١٢٣٤٥٦٧٨٩'.indexOf(d))).replace(/[,\s،]/g, '');
        if (!v) return null;
        const n = Number(v);
        return Number.isFinite(n) && n >= 0 ? n : NaN;
    })();
    const canSend = !busy && note.trim().length >= 3 && !Number.isNaN(parsed as number);

    const send = async () => {
        if (!canSend) return;
        setBusy(true);
        setError(null);
        try {
            await disputePayment(paymentId, parsed as number | null, note.trim());
            onDone();
        } catch (e: any) {
            const code = errorCode(e?.message);
            setError(t(`errors.${code}`, { defaultValue: t('errors.server_error') }));
        } finally {
            setBusy(false);
        }
    };

    return (
        <div className="fixed inset-0 z-50 flex items-end sm:items-center justify-center bg-black/50 p-2" role="dialog" aria-modal="true" aria-labelledby="pc-dispute-title"
            onClick={() => { if (!busy) onClose(); }}>
            <div dir={isAr ? 'rtl' : 'ltr'} onClick={e => e.stopPropagation()}
                className="text-start w-full max-w-lg max-h-[95vh] overflow-y-auto rounded-2xl bg-white p-4 space-y-3 shadow-xl">
                <div>
                    <h2 id="pc-dispute-title" className="text-lg font-bold text-gray-900 mb-0">{t('pc.dispute.title')}</h2>
                    <p className="text-sm text-gray-600 mb-0">{t('pc.dispute.recorded', { amount: expected })}</p>
                </div>

                <label className="flex items-start gap-2 text-sm text-gray-800">
                    <input type="checkbox" className="mt-1 h-4 w-4 shrink-0" checked={notReceived} onChange={e => setNotReceived(e.target.checked)} />
                    <span>{t('pc.dispute.notReceived')}</span>
                </label>

                {!notReceived && (
                    <label className="block text-sm">
                        <span className="block font-semibold text-gray-900 mb-1">{t('pc.dispute.received', { currency })}</span>
                        <input type="text" inputMode="decimal" dir="ltr" value={received} onChange={e => setReceived(e.target.value)}
                            className="w-full rounded-lg border border-gray-300 px-3 py-2 text-start" placeholder="0" />
                        {Number.isNaN(parsed as number) && <span className="block text-xs text-red-700 mt-1">{t('errors.invalid_amount')}</span>}
                    </label>
                )}

                <label className="block text-sm">
                    <span className="block font-semibold text-gray-900 mb-1">{t('pc.dispute.note')}</span>
                    <textarea value={note} onChange={e => setNote(e.target.value)} rows={3} maxLength={2000}
                        className="w-full rounded-lg border border-gray-300 px-3 py-2" placeholder={t('pc.dispute.notePlaceholder')} />
                </label>
                <p className="text-xs text-gray-500 mb-0">{t('pc.dispute.whoIsTold')}</p>

                {error && <div role="alert" className="rounded-xl border p-3 text-sm bg-red-50 border-red-300 text-red-900">{error}</div>}

                <div className="flex gap-2">
                    <button onClick={send} disabled={!canSend}
                        className="flex-1 rounded-lg bg-amber-600 px-4 py-2 font-semibold text-white disabled:opacity-40 hover:bg-amber-700 inline-flex items-center justify-center gap-1.5">
                        <Icon name="priority_high" size={20} />{busy ? t('pc.dispute.sending') : t('pc.dispute.send')}
                    </button>
                    <button onClick={onClose} disabled={busy} className="flex-1 rounded-lg border border-gray-300 px-4 py-2 font-semibold text-gray-800 inline-flex items-center justify-center gap-1.5">
                        <Icon name="close" size={20} />{t('confirm.cancel')}
                    </button>
                </div>
            </div>
        </div>
    );
};

export default PaymentDispute;
