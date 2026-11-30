// pages/signatures.tsx
// "Waiting for my signature": the documents of the officer's room that need their signature (F3 now; F1, F4
// and F5 as they are added), each opened in the project file first and signed with one tap, plus what they
// signed recently. Only the room's program, finance and reporting officers sign.
// Payment confirmations (PC, 30 Nov 2026): each transfer the partner records waits here for the room's finance
// officer, who confirms it arrived (signs) or says the amount is different (dispute). Disputed transfers are
// listed for the program and finance officers until the partner corrects them.
import React, { useCallback, useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import { useTranslation } from 'react-i18next';
import AppShell from '../components/layout/AppShell';
import Button from '../components/ui/Button';
import ProjectFileLink from '../components/ui/ProjectFileLink';
import SignConfirm from '../components/signatures/SignConfirm';
import PaymentDispute from '../components/payments/PaymentDispute';
import PaymentFiles from '../components/payments/PaymentFiles';
import { DocType, PaymentFile, errorCode, fetchMySignatures } from '../components/signatures/signApi';
import Icon from '../components/ui/Icon';

interface QueueItem {
    doc_type: DocType; doc_id: string; project_id: string | null; project_name: string | null;
    title: string | null; partner_name?: string | null; amount?: number | string | null; currency?: string | null;
    room_name: string | null; room_name_ar: string | null; date: string | null;
    signatures?: Record<string, { name: string; signed_at: string }>;
    // payment confirmations only
    tranche_no?: number; transfer_date?: string | null; recipient_name?: string | null; exchange_rate?: number | string | null;
    files?: PaymentFile[]; reopened?: boolean; dispute_note?: string | null;
}
interface DisputedItem {
    payment_id: string; tranche_no: number; amount: number | string | null; currency: string; received_amount: number | string | null;
    dispute_note: string | null; disputed_at: string | null; mou_code: string | null; partner_name: string | null;
    project_id: string; project_name: string | null; room_name: string | null; room_name_ar: string | null;
}
interface RecentItem { doc_type: DocType; doc_id: string; signed_at: string; title: string | null; project_id: string | null; project_name: string | null }

const card = 'bg-white rounded-2xl shadow-md p-4';
// The project file has no separate PC step: transfers are shown under the contract (F3)
const fileStep = (d: DocType) => (d === 'pc' ? 'f3' : d);

const SignaturesPage: React.FC = () => {
    const router = useRouter();
    const { t, i18n } = useTranslation('signatures');
    const isAr = i18n.language === 'ar';
    const fmt = (n: number | string | null | undefined) => (n === null || n === undefined || n === '' ? '—' : Number(n).toLocaleString('en-US'));
    const fmtDate = (d: string | null | undefined) =>
        d ? new Date(d).toLocaleDateString(isAr ? 'ar-SD' : 'en-GB', { year: 'numeric', month: 'short', day: 'numeric' }) : '—';

    const [data, setData] = useState<Awaited<ReturnType<typeof fetchMySignatures>> | null>(null);
    const [error, setError] = useState<string | null>(null);
    const [notice, setNotice] = useState<string | null>(null);
    const [signing, setSigning] = useState<QueueItem | null>(null);
    const [disputing, setDisputing] = useState<QueueItem | null>(null);

    const load = useCallback(async () => {
        try {
            setError(null);
            setData(await fetchMySignatures());
        } catch (e: any) {
            const code = errorCode(e?.message);
            if (code === 'unauthorized') { router.push('/login'); return; }
            setError(t(`errors.${code}`, { defaultValue: t('errors.server_error') }));
        }
    // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [router]);
    useEffect(() => { load(); }, [load]);

    const roomName = (it: { room_name: string | null; room_name_ar: string | null }) =>
        (isAr ? it.room_name_ar || it.room_name : it.room_name || it.room_name_ar) || '—';

    const me = data?.me;
    const queue = (data?.queue || []) as QueueItem[];
    const recent = (data?.recent || []) as RecentItem[];
    const disputed = (data?.disputed || []) as DisputedItem[];
    const money = (n: number | string | null | undefined, cur?: string | null) => `${fmt(n)} ${cur || ''}`.trim();
    const transferLabel = (n?: number) => t('pc.transferN', { n: n ?? 1 });

    return (
        <div dir={isAr ? 'rtl' : 'ltr'} className="text-start">
            <div className="max-w-3xl mx-auto pb-8 space-y-4">
                <header className={`${card} space-y-1`}>
                    <h1 className="text-xl font-bold text-gray-900 mb-0">{t('title')}</h1>
                    <p className="text-sm text-gray-600 mb-0">{t('subtitle')}</p>
                    {me?.officer_position && (
                        <p className="text-sm font-semibold text-blue-800 mb-0">{t('youSignAs', { position: t(`position.${me.officer_position}`) })}</p>
                    )}
                    {me && me.officer_position && !me.has_signature && (
                        <p className="text-xs text-gray-600 mb-0">
                            {t('noSavedSignature')}{' '}
                            <button type="button" className="font-semibold text-blue-700 underline inline-flex items-center justify-center gap-1.5" onClick={() => router.push('/profile')}><Icon name="account_circle" size={16} />{t('goToProfile')}</button>
                        </p>
                    )}
                </header>

                {error && <div role="status" className="rounded-xl border p-3 text-sm bg-red-50 border-red-300 text-red-900">{error}</div>}
                {notice && <div role="status" className="rounded-xl border p-3 text-sm bg-emerald-50 border-emerald-300 text-emerald-900">{notice}</div>}

                {!data && !error ? (
                    <div className={`${card} text-gray-600`}>{t('loading')}</div>
                ) : me && !me.officer_position ? (
                    <div className={`${card} text-sm text-gray-700`}>{t('notOfficer')}</div>
                ) : (
                    <section className="space-y-3" aria-labelledby="sig-queue">
                        <h2 id="sig-queue" className="sr-only">{t('title')}</h2>
                        {queue.length === 0 ? (
                            <div className={`${card} text-gray-600`}>{t('empty')}</div>
                        ) : (
                            <ul className="space-y-3">
                                {queue.map(it => {
                                    const others = Object.values(it.signatures || {}).map(s => s.name);
                                    if (it.doc_type === 'pc') return (
                                        <li key={`pc-${it.doc_id}`} className={`${card} space-y-3 border-s-4 border-emerald-500`}>
                                            <div className="min-w-0">
                                                <span className="inline-block rounded-full bg-emerald-100 px-2 py-0.5 text-xs font-semibold text-emerald-900">{t('docType.pc')} · {transferLabel(it.tranche_no)}</span>
                                                <p className="font-bold text-gray-900 mb-0 mt-1 break-words">{it.project_name || '—'}</p>
                                                <p className="text-sm text-gray-600 mb-0"><bdi>{roomName(it)}</bdi></p>
                                            </div>
                                            {it.reopened && (
                                                <p className="rounded-lg bg-blue-50 px-3 py-2 text-xs text-blue-900 mb-0">{t('pc.reopened')}</p>
                                            )}
                                            <div className="rounded-xl bg-emerald-50 p-3">
                                                <span className="block text-xs text-emerald-900">{t('pc.amountSent')}</span>
                                                <bdi dir="ltr" className="block text-2xl font-bold text-emerald-950 tabular-nums">{money(it.amount, it.currency)}</bdi>
                                            </div>
                                            <div className="grid grid-cols-2 sm:grid-cols-3 gap-3 text-sm">
                                                <div><span className="block text-xs text-gray-500">{t('pc.transferDate')}</span><span className="font-semibold">{fmtDate(it.transfer_date)}</span></div>
                                                <div><span className="block text-xs text-gray-500">{t('pc.recipient')}</span><bdi className="font-semibold">{it.recipient_name || '—'}</bdi></div>
                                                {it.partner_name && <div><span className="block text-xs text-gray-500">{t('partner')}</span><span className="font-semibold">{it.partner_name}</span></div>}
                                                {it.title && <div><span className="block text-xs text-gray-500">{t('code')}</span><bdi dir="ltr" className="font-semibold break-all">{it.title}</bdi></div>}
                                                {it.exchange_rate !== null && it.exchange_rate !== undefined && it.exchange_rate !== '' && (
                                                    <div><span className="block text-xs text-gray-500">{t('pc.rate')}</span><bdi dir="ltr" className="font-semibold">{fmt(it.exchange_rate)}</bdi></div>
                                                )}
                                            </div>
                                            <PaymentFiles files={it.files} />
                                            {(it.amount === null || it.amount === undefined || !it.transfer_date) && (
                                                <p className="text-xs text-amber-800 mb-0">{t('errors.payment_incomplete')}</p>
                                            )}
                                            <div className="flex flex-col sm:flex-row gap-2">
                                                <button onClick={() => { setNotice(null); setSigning(it); }}
                                                    disabled={it.amount === null || it.amount === undefined || !it.transfer_date}
                                                    className="flex-1 rounded-lg bg-emerald-600 px-4 py-2 text-sm font-semibold text-white hover:bg-emerald-700 disabled:opacity-40 inline-flex items-center justify-center gap-1.5">
                                                    <Icon name="check_circle" size={18} />{t('pc.confirm')}
                                                </button>
                                                <button onClick={() => { setNotice(null); setDisputing(it); }}
                                                    className="flex-1 rounded-lg border border-amber-500 bg-white px-4 py-2 text-sm font-semibold text-amber-800 hover:bg-amber-50 inline-flex items-center justify-center gap-1.5">
                                                    <Icon name="priority_high" size={18} />{t('pc.differs')}
                                                </button>
                                            </div>
                                            {it.project_id && <ProjectFileLink projectId={it.project_id} step="f3" />}
                                        </li>
                                    );
                                    return (
                                        <li key={`${it.doc_type}-${it.doc_id}`} className={`${card} space-y-3`}>
                                            <div className="flex items-start justify-between gap-3">
                                                <div className="min-w-0">
                                                    <span className="inline-block rounded-full bg-blue-100 px-2 py-0.5 text-xs font-semibold text-blue-900">{t(`docType.${it.doc_type}`)}</span>
                                                    <p className="font-bold text-gray-900 mb-0 mt-1 break-words">{it.project_name || '—'}</p>
                                                    <p className="text-sm text-gray-600 mb-0"><bdi>{roomName(it)}</bdi></p>
                                                </div>
                                                <button onClick={() => { setNotice(null); setSigning(it); }}
                                                    className="shrink-0 rounded-lg bg-blue-600 px-5 py-2 text-sm font-semibold text-white hover:bg-blue-700 inline-flex items-center justify-center gap-1.5"><Icon name="signature" size={18} />
                                                    {t('sign')}
                                                </button>
                                            </div>
                                            <div className="grid grid-cols-2 sm:grid-cols-3 gap-3 text-sm">
                                                {it.title && <div><span className="block text-xs text-gray-500">{t('code')}</span><bdi dir="ltr" className="font-semibold break-all">{it.title}</bdi></div>}
                                                {it.partner_name && <div><span className="block text-xs text-gray-500">{t('partner')}</span><span className="font-semibold">{it.partner_name}</span></div>}
                                                {it.amount !== undefined && it.amount !== null && <div><span className="block text-xs text-gray-500">{t('amount')}</span><bdi className="font-semibold">{fmt(it.amount)} {it.currency || 'USD'}</bdi></div>}
                                            </div>
                                            {others.length > 0 && <p className="text-xs text-emerald-800 mb-0">{t('alsoSigned', { names: others.join(isAr ? '، ' : ', ') })}</p>}
                                            {it.project_id && <ProjectFileLink projectId={it.project_id} step={fileStep(it.doc_type)} />}
                                        </li>
                                    );
                                })}
                            </ul>
                        )}
                    </section>
                )}

                {disputed.length > 0 && (
                    <section className={`${card} space-y-3 border-s-4 border-amber-500`} aria-labelledby="pc-disputed">
                        <div>
                            <h2 id="pc-disputed" className="text-base font-bold text-gray-900 mb-0">{t('pc.disputedTitle')}</h2>
                            <p className="text-xs text-gray-600 mb-0">{t('pc.disputedHint')}</p>
                        </div>
                        <ul className="divide-y divide-gray-100">
                            {disputed.map(d => (
                                <li key={d.payment_id} className="py-2 space-y-1 text-sm">
                                    <p className="font-semibold text-gray-900 mb-0"><bdi>{d.project_name || '—'}</bdi> · {transferLabel(d.tranche_no)}</p>
                                    <p className="text-gray-700 mb-0">
                                        {t('pc.recorded')}: <bdi dir="ltr" className="font-semibold">{money(d.amount, d.currency)}</bdi>
                                        {' · '}{t('pc.receivedShort')}: <bdi dir="ltr" className="font-semibold">{d.received_amount === null || d.received_amount === undefined ? '—' : money(d.received_amount, d.currency)}</bdi>
                                    </p>
                                    {d.dispute_note && <p className="text-xs text-gray-600 mb-0">“<bdi>{d.dispute_note}</bdi>”</p>}
                                    <p className="text-xs text-gray-500 mb-0">{t('pc.disputedOn', { date: fmtDate(d.disputed_at) })}</p>
                                </li>
                            ))}
                        </ul>
                    </section>
                )}

                {me?.officer_position && (
                    <section className={`${card} space-y-2`} aria-labelledby="sig-recent">
                        <h2 id="sig-recent" className="text-base font-bold text-gray-900 mb-0">{t('recentTitle')}</h2>
                        {recent.length === 0 ? (
                            <p className="text-sm text-gray-600 mb-0">{t('recentEmpty')}</p>
                        ) : (
                            <ul className="divide-y divide-gray-100">
                                {recent.map(r => (
                                    <li key={`${r.doc_type}-${r.doc_id}`} className="py-2 flex items-center justify-between gap-2 text-sm">
                                        <div className="min-w-0">
                                            <span className="font-semibold text-gray-900">{t(`docType.${r.doc_type}`)}</span>
                                            <span className="text-gray-600"> · <bdi>{r.project_name || r.title || '—'}</bdi></span>
                                        </div>
                                        <span className="shrink-0 text-xs text-gray-500">{t('signedOn', { date: fmtDate(r.signed_at) })}</span>
                                    </li>
                                ))}
                            </ul>
                        )}
                    </section>
                )}

                <Button icon="arrow_back" text={t('backToMenu')} onClick={() => router.push('/home')} className="w-full" />
            </div>

            {signing && (
                <SignConfirm
                    docType={signing.doc_type}
                    docId={signing.doc_id}
                    projectId={signing.project_id}
                    title={signing.project_name || signing.title || ''}
                    roomName={roomName(signing)}
                    summary={signing.doc_type === 'pc' ? (
                        <div className="grid grid-cols-2 gap-3 text-sm">
                            <div><span className="block text-xs text-gray-500">{t('pc.amountSent')}</span><bdi dir="ltr" className="font-bold">{money(signing.amount, signing.currency)}</bdi></div>
                            <div><span className="block text-xs text-gray-500">{t('pc.transferDate')}</span><span className="font-semibold">{fmtDate(signing.transfer_date)}</span></div>
                            <div><span className="block text-xs text-gray-500">{t('pc.recipient')}</span><bdi className="font-semibold">{signing.recipient_name || '—'}</bdi></div>
                            <div><span className="block text-xs text-gray-500">{t('docType.pc')}</span><span className="font-semibold">{transferLabel(signing.tranche_no)}</span></div>
                        </div>
                    ) : signing.title ? (
                        <div className="grid grid-cols-2 gap-3 text-sm">
                            <div><span className="block text-xs text-gray-500">{t('code')}</span><bdi dir="ltr" className="font-semibold break-all">{signing.title}</bdi></div>
                            {signing.amount !== undefined && signing.amount !== null && (
                                <div><span className="block text-xs text-gray-500">{t('amount')}</span><bdi className="font-semibold">{fmt(signing.amount)} {signing.currency || 'USD'}</bdi></div>
                            )}
                        </div>
                    ) : undefined}
                    onClose={() => setSigning(null)}
                    onSigned={(complete, activated) => {
                        const wasPc = signing.doc_type === 'pc';
                        setSigning(null);
                        setNotice(wasPc ? (activated ? t('pc.doneActive') : t('pc.done')) : complete ? t('doneComplete') : t('done'));
                        load();
                    }}
                />
            )}

            {disputing && (
                <PaymentDispute
                    paymentId={disputing.doc_id}
                    expected={money(disputing.amount, disputing.currency)}
                    currency={disputing.currency || 'SDG'}
                    onClose={() => setDisputing(null)}
                    onDone={() => { setDisputing(null); setNotice(t('pc.dispute.sent')); load(); }}
                />
            )}
        </div>
    );
};

/** Inside the app's frame (menu bar, language, sign out) */
const SignaturesPageInShell: React.FC = () => {
    const { t: tApp } = useTranslation('app');
    return (
        <AppShell title={tApp('cards.signatures.title')}>
            <SignaturesPage />
        </AppShell>
    );
};

export default SignaturesPageInShell;
