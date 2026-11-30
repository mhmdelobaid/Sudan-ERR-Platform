// The bank slips the partner attached to one transfer. Each opens through a 5-minute link made on request.
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import Icon from '../ui/Icon';
import { PaymentFile, errorCode, paymentFileUrl } from '../signatures/signApi';

const PaymentFiles: React.FC<{ files: PaymentFile[] | null | undefined }> = ({ files }) => {
    const { t } = useTranslation('signatures');
    const [busy, setBusy] = useState<string | null>(null);
    const [error, setError] = useState<string | null>(null);
    if (!files || files.length === 0) return <p className="text-xs text-gray-500 mb-0">{t('pc.noSlip')}</p>;

    const open = async (f: PaymentFile) => {
        setError(null);
        setBusy(f.id);
        // Open the tab first (in the click), so phone browsers don't block it as a pop-up
        const tab = window.open('', '_blank');
        if (tab) tab.opener = null;
        try {
            const url = await paymentFileUrl(f.id);
            if (tab) tab.location.href = url; else window.location.href = url;
        } catch (e: any) {
            tab?.close();
            const code = errorCode(e?.message);
            setError(t(`errors.${code}`, { defaultValue: t('pc.slipError') }));
        } finally {
            setBusy(null);
        }
    };

    return (
        <div className="space-y-1">
            <span className="block text-xs text-gray-500">{t('pc.slip')}</span>
            <div className="flex flex-wrap gap-2">
                {files.map(f => (
                    <button key={f.id} type="button" onClick={() => open(f)} disabled={busy === f.id}
                        className="inline-flex items-center gap-1 rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs font-semibold text-gray-800 hover:bg-gray-50 disabled:opacity-50">
                        <Icon name={(f.type || '').includes('pdf') ? 'picture_as_pdf' : 'image'} size={16} />
                        <bdi className="max-w-[12rem] truncate">{f.name}</bdi>
                    </button>
                ))}
            </div>
            {error && <p role="alert" className="text-xs text-red-700 mb-0">{error}</p>}
        </div>
    );
};

export default PaymentFiles;
