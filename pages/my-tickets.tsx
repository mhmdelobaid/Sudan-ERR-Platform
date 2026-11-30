// pages/my-tickets.tsx — "My tickets": what the signed-in person sent from Feedback & support, its status, and the
// app team's replies (never their internal notes). They can answer; an answer reopens a waiting or resolved ticket.
import React, { useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import { useTranslation } from 'react-i18next';
import AppShell from '../components/layout/AppShell';
import { useRequireAuth } from '../hooks/useRequireAuth';
import { MyTicket, TicketStatus, answerMyTicket, fetchMyTickets, ticketError } from '../components/tickets/ticketApi';

const STATUS_TONE: Record<TicketStatus, string> = {
    open: 'bg-blue-600 text-white', in_progress: 'bg-indigo-100 text-indigo-900', waiting: 'bg-amber-100 text-amber-900', resolved: 'bg-emerald-100 text-emerald-900',
};
const card = 'bg-white rounded-2xl shadow-md p-4 text-gray-900';

export default function MyTicketsPage() {
    const { t, i18n } = useTranslation('ticketDesk');
    const isAr = i18n.language?.startsWith('ar');
    const { ready } = useRequireAuth();
    const [tickets, setTickets] = useState<MyTicket[] | null>(null);
    const [openId, setOpenId] = useState<string | null>(null);
    const [answer, setAnswer] = useState('');
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState<string | null>(null);

    const fmtDate = (d: string | null) => d
        ? new Date(d).toLocaleString(isAr ? 'ar-SD-u-nu-latn' : 'en-GB', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })
        : '—';
    const errText = (e: any) => t(`errors.${ticketError(e?.message)}`, { defaultValue: t('errors.server_error') });

    const load = useCallback(async () => {
        try { setError(null); setTickets(await fetchMyTickets()); } catch (e) { setError(errText(e)); }
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, []);
    useEffect(() => { if (ready) load(); }, [ready, load]);

    const send = async (id: string) => {
        if (!answer.trim()) return;
        setBusy(true);
        try { setTickets(await answerMyTicket(id, answer.trim())); setAnswer(''); }
        catch (e) { setError(errText(e)); } finally { setBusy(false); }
    };

    return (
        <AppShell title={t('mine.title')}>
            <div dir={isAr ? 'rtl' : 'ltr'} className="text-start space-y-3 pb-8 max-w-3xl mx-auto">
                <div className={`${card} flex flex-wrap items-center justify-between gap-2`}>
                    <p className="text-sm text-gray-700 mb-0">{t('mine.intro')}</p>
                    <Link href="/feedback" className="rounded-lg bg-blue-600 px-3 py-1.5 text-sm font-semibold text-white hover:bg-blue-700">{t('mine.new')}</Link>
                </div>
                {error && <div role="alert" className="rounded-xl border p-3 text-sm bg-red-50 border-red-300 text-red-900">{error}</div>}
                {!ready || !tickets ? (
                    <div className={card}>{t('loading')}</div>
                ) : tickets.length === 0 ? (
                    <div className={card}>{t('mine.empty')}</div>
                ) : tickets.map(tk => {
                    const isOpen = openId === tk.id;
                    const replies = tk.thread.filter(m => m.author_role === 'admin').length;
                    return (
                        <div key={tk.id} className={`${card} space-y-3`}>
                            <button type="button" onClick={() => { setOpenId(isOpen ? null : tk.id); setAnswer(''); }} className="w-full text-start space-y-1">
                                <div className="flex flex-wrap items-center gap-1.5">
                                    <span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${STATUS_TONE[tk.status]}`}>{t(`mine.status.${tk.status}`)}</span>
                                    <span className="rounded-full bg-gray-100 px-2 py-0.5 text-xs text-gray-700">{t(`type.${tk.ticket_type}`)}</span>
                                    {replies > 0 && <span className="rounded-full bg-brand-orange px-2 py-0.5 text-xs font-semibold text-white">{t('mine.replies', { count: replies })}</span>}
                                </div>
                                <p className="font-bold mb-0 break-words"><bdi>{tk.subject}</bdi></p>
                                <p className="text-xs text-gray-500 mb-0"><bdi dir="ltr">#{tk.id.slice(0, 8).toUpperCase()}</bdi> · {fmtDate(tk.created_at)}</p>
                            </button>
                            {isOpen && (
                                <div className="space-y-2 border-t border-gray-100 pt-3">
                                    <div className="rounded-xl bg-gray-100 p-3 text-sm">
                                        <p className="text-xs text-gray-500 mb-1"><b>{t('mine.you')}</b> · {fmtDate(tk.created_at)}</p>
                                        <p className="whitespace-pre-wrap break-words mb-0"><bdi>{tk.description}</bdi></p>
                                    </div>
                                    {tk.thread.map(m => (
                                        <div key={m.id} className={`rounded-xl p-3 text-sm ${m.author_role === 'admin' ? 'bg-blue-50' : 'bg-gray-100'}`}>
                                            <p className="text-xs text-gray-500 mb-1"><b>{m.author_role === 'admin' ? t('team') : t('mine.you')}</b> · {fmtDate(m.created_at)}</p>
                                            <p className="whitespace-pre-wrap break-words mb-0"><bdi>{m.body}</bdi></p>
                                        </div>
                                    ))}
                                    {tk.thread.length === 0 && <p className="text-sm text-gray-500 mb-0">{t('mine.noReply')}</p>}
                                    <textarea value={answer} onChange={e => setAnswer(e.target.value)} rows={3} maxLength={4000}
                                        placeholder={t('mine.answerPlaceholder')} className="w-full rounded-lg border border-gray-300 px-3 py-2 text-sm" />
                                    <button type="button" onClick={() => send(tk.id)} disabled={busy || !answer.trim()}
                                        className="w-full rounded-lg bg-blue-600 px-4 py-2 font-semibold text-white disabled:opacity-40 hover:bg-blue-700">
                                        {busy ? t('sending') : tk.status === 'resolved' ? t('mine.reopen') : t('mine.send')}
                                    </button>
                                </div>
                            )}
                        </div>
                    );
                })}
            </div>
        </AppShell>
    );
}
