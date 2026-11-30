// pages/tickets.tsx — the ticket desk (Yung, 30 Nov 2026). Admins and superadmins only (the database refuses anyone
// else). Every ticket sent from the app's Feedback & support form, with two SLA clocks set by its priority:
// time to first reply and time to resolve (ticket_sla_policies). Overdue tickets come first. Admins reply to the
// sender (seen under "My tickets"), add internal notes the sender never sees, and change status and priority.
import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import AppShell from '../components/layout/AppShell';
import { useRequireAuth } from '../hooks/useRequireAuth';
import SlaChip, { duration } from '../components/tickets/SlaChip';
import {
    DeskData, TicketDetail, TicketPriority, TicketRow, TicketStatus,
    fetchDesk, fetchTicket, replyToTicket, ticketError, updateTicket,
} from '../components/tickets/ticketApi';

const STATUSES: TicketStatus[] = ['open', 'in_progress', 'waiting', 'resolved'];
const PRIORITIES: TicketPriority[] = ['urgent', 'high', 'normal', 'low'];
const TYPES = ['bug', 'support', 'feedback'];

const PRIORITY_TONE: Record<TicketPriority, string> = {
    urgent: 'bg-red-600 text-white', high: 'bg-orange-100 text-orange-900', normal: 'bg-blue-100 text-blue-900', low: 'bg-gray-100 text-gray-800',
};
const STATUS_TONE: Record<TicketStatus, string> = {
    open: 'bg-blue-600 text-white', in_progress: 'bg-indigo-100 text-indigo-900', waiting: 'bg-amber-100 text-amber-900', resolved: 'bg-emerald-100 text-emerald-900',
};
const card = 'bg-white rounded-2xl shadow-md p-4 text-gray-900';
type Filter = { status: string | null; overdue: boolean; type: string | null; priority: string | null };

export default function TicketsPage() {
    const { t, i18n } = useTranslation('ticketDesk');
    const isAr = i18n.language?.startsWith('ar');
    const { ready, role } = useRequireAuth();
    const isAdmin = role === 'admin' || role === 'superadmin';

    const [filter, setFilter] = useState<Filter>({ status: 'active', overdue: false, type: null, priority: null });
    const [desk, setDesk] = useState<DeskData | null>(null);
    const [selected, setSelected] = useState<string | null>(null);
    const [detail, setDetail] = useState<TicketDetail | null>(null);
    const [error, setError] = useState<string | null>(null);
    const [notice, setNotice] = useState<string | null>(null);
    const [reply, setReply] = useState('');
    const [internal, setInternal] = useState(false);
    const [busy, setBusy] = useState(false);
    const [now, setNow] = useState(() => Date.now());

    // The clocks move while the page is open
    useEffect(() => { const id = window.setInterval(() => setNow(Date.now()), 60000); return () => window.clearInterval(id); }, []);

    const errText = (e: any) => t(`errors.${ticketError(e?.message)}`, { defaultValue: t('errors.server_error') });
    const fmtDate = (d: string | null) => d
        ? new Date(d).toLocaleString(isAr ? 'ar-SD-u-nu-latn' : 'en-GB', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })
        : '—';
    const room = (r: TicketRow) => (isAr ? r.room_name_ar || r.room_name : r.room_name || r.room_name_ar) || '';

    const loadDesk = useCallback(async () => {
        try {
            setError(null);
            setDesk(await fetchDesk(filter));
        } catch (e) { setError(errText(e)); }
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [filter]);
    useEffect(() => { if (ready && isAdmin) loadDesk(); }, [ready, isAdmin, loadDesk]);

    const open = async (id: string) => {
        setSelected(id); setDetail(null); setReply(''); setInternal(false); setNotice(null);
        try { setDetail(await fetchTicket(id)); } catch (e) { setError(errText(e)); }
    };

    const change = async (c: { status?: TicketStatus; priority?: TicketPriority }) => {
        if (!detail) return;
        setBusy(true); setNotice(null);
        try {
            setDetail(await updateTicket(detail.id, c));
            setNotice(t('saved'));
            loadDesk();
        } catch (e) { setError(errText(e)); } finally { setBusy(false); }
    };

    const send = async () => {
        if (!detail || !reply.trim()) return;
        setBusy(true); setNotice(null);
        try {
            setDetail(await replyToTicket(detail.id, reply.trim(), internal));
            setReply('');
            setNotice(internal ? t('noteSaved') : t('replySent'));
            loadDesk();
        } catch (e) { setError(errText(e)); } finally { setBusy(false); }
    };

    const counters = useMemo(() => desk ? [
        { key: 'overdue', n: desk.counts.overdue, f: { status: 'active', overdue: true }, tone: 'bg-red-600 text-white' },
        { key: 'open', n: desk.counts.open, f: { status: 'open', overdue: false }, tone: 'bg-white text-gray-900' },
        { key: 'in_progress', n: desk.counts.in_progress, f: { status: 'in_progress', overdue: false }, tone: 'bg-white text-gray-900' },
        { key: 'waiting', n: desk.counts.waiting, f: { status: 'waiting', overdue: false }, tone: 'bg-white text-gray-900' },
        { key: 'resolved', n: desk.counts.resolved, f: { status: 'resolved', overdue: false }, tone: 'bg-white text-gray-900' },
    ] : [], [desk]);

    if (!ready) return <AppShell title={t('title')}><p className="text-[#a8b6cc] text-sm">{t('loading')}</p></AppShell>;
    if (!isAdmin) return <AppShell title={t('title')}><div className={card}>{t('adminsOnly')}</div></AppShell>;

    return (
        <AppShell title={t('title')}>
            <div dir={isAr ? 'rtl' : 'ltr'} className="text-start space-y-4 pb-8">
                {/* Counters: each one filters the list */}
                <div className="grid grid-cols-2 sm:grid-cols-5 gap-2">
                    {counters.map(c => {
                        const active = c.key === 'overdue' ? filter.overdue : !filter.overdue && filter.status === c.f.status;
                        return (
                            <button key={c.key} type="button" onClick={() => { setFilter(f => ({ ...f, ...c.f })); setSelected(null); setDetail(null); }}
                                className={`rounded-2xl p-3 text-start shadow-md transition ${c.tone} ${active ? 'ring-4 ring-brand-orange' : 'opacity-90 hover:opacity-100'}`}>
                                <span className="block text-2xl font-bold tabular-nums">{c.n}</span>
                                <span className="block text-xs font-semibold">{t(`counters.${c.key}`)}</span>
                            </button>
                        );
                    })}
                </div>

                <div className={`${card} flex flex-wrap items-end gap-3`}>
                    <label className="text-sm">
                        <span className="block text-xs text-gray-500">{t('filters.status')}</span>
                        <select value={filter.overdue ? 'overdue' : filter.status || ''} className="rounded-lg border border-gray-300 px-2 py-1.5"
                            onChange={e => setFilter(f => e.target.value === 'overdue' ? { ...f, status: 'active', overdue: true } : { ...f, status: e.target.value || null, overdue: false })}>
                            <option value="active">{t('filters.active')}</option>
                            <option value="overdue">{t('counters.overdue')}</option>
                            {STATUSES.map(s => <option key={s} value={s}>{t(`status.${s}`)}</option>)}
                            <option value="">{t('filters.all')}</option>
                        </select>
                    </label>
                    <label className="text-sm">
                        <span className="block text-xs text-gray-500">{t('filters.type')}</span>
                        <select value={filter.type || ''} onChange={e => setFilter(f => ({ ...f, type: e.target.value || null }))} className="rounded-lg border border-gray-300 px-2 py-1.5">
                            <option value="">{t('filters.all')}</option>
                            {TYPES.map(x => <option key={x} value={x}>{t(`type.${x}`)}</option>)}
                        </select>
                    </label>
                    <label className="text-sm">
                        <span className="block text-xs text-gray-500">{t('filters.priority')}</span>
                        <select value={filter.priority || ''} onChange={e => setFilter(f => ({ ...f, priority: e.target.value || null }))} className="rounded-lg border border-gray-300 px-2 py-1.5">
                            <option value="">{t('filters.all')}</option>
                            {PRIORITIES.map(p => <option key={p} value={p}>{t(`priority.${p}`)}</option>)}
                        </select>
                    </label>
                    {desk?.policies && (
                        <p className="text-xs text-gray-500 mb-0 ms-auto max-w-md">
                            {t('policyIntro')}{' '}
                            {PRIORITIES.map(p => desk.policies[p] && (
                                <span key={p} className="whitespace-nowrap">
                                    <b>{t(`priority.${p}`)}</b> <bdi dir="ltr">{duration(desk.policies[p].reply_hours * 3600000)} / {duration(desk.policies[p].resolve_hours * 3600000)}</bdi>{'  '}
                                </span>
                            ))}
                        </p>
                    )}
                </div>

                {error && <div role="alert" className="rounded-xl border p-3 text-sm bg-red-50 border-red-300 text-red-900">{error}</div>}

                <div className="grid gap-4 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.25fr)]">
                    {/* List */}
                    <section className={`space-y-2 ${selected ? 'hidden lg:block' : ''}`} aria-label={t('title')}>
                        {!desk ? (
                            <div className={card}>{t('loading')}</div>
                        ) : desk.items.length === 0 ? (
                            <div className={card}>{t('empty')}</div>
                        ) : desk.items.map(tk => (
                            <button key={tk.id} type="button" onClick={() => open(tk.id)}
                                className={`${card} w-full text-start space-y-2 hover:ring-2 hover:ring-brand-orange/60 ${selected === tk.id ? 'ring-2 ring-brand-orange' : ''}`}>
                                <div className="flex flex-wrap items-center gap-1.5">
                                    <span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${PRIORITY_TONE[tk.priority]}`}>{t(`priority.${tk.priority}`)}</span>
                                    <span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${STATUS_TONE[tk.status]}`}>{t(`status.${tk.status}`)}</span>
                                    <span className="rounded-full bg-gray-100 px-2 py-0.5 text-xs text-gray-700">{t(`type.${tk.ticket_type}`)}</span>
                                    {tk.last_from_user && tk.status !== 'resolved' && tk.messages > 0 && (
                                        <span className="rounded-full bg-brand-orange px-2 py-0.5 text-xs font-semibold text-white">{t('newAnswer')}</span>
                                    )}
                                </div>
                                <p className="font-bold mb-0 break-words"><bdi>{tk.subject}</bdi></p>
                                <div className="flex flex-wrap items-center justify-between gap-2 text-xs text-gray-600">
                                    <span><bdi>{tk.sender_name || '—'}</bdi>{room(tk) && <> · <bdi>{room(tk)}</bdi></>} · {fmtDate(tk.created_at)}</span>
                                    <SlaChip ticket={tk} now={now} compact />
                                </div>
                            </button>
                        ))}
                    </section>

                    {/* Detail */}
                    {selected && (
                        <section className={`${card} space-y-4 self-start lg:sticky lg:top-20`} aria-label={detail?.subject || ''}>
                            <button type="button" onClick={() => { setSelected(null); setDetail(null); }} className="lg:hidden text-sm font-semibold text-blue-700">
                                {isAr ? '→' : '←'} {t('backToList')}
                            </button>
                            {!detail ? <p className="mb-0">{t('loading')}</p> : (
                                <>
                                    <div className="space-y-1">
                                        <p className="text-xs text-gray-500 mb-0">{t(`type.${detail.ticket_type}`)} · <bdi dir="ltr">#{detail.id.slice(0, 8).toUpperCase()}</bdi></p>
                                        <h2 className="text-lg font-bold mb-0 break-words"><bdi>{detail.subject}</bdi></h2>
                                        <p className="text-sm text-gray-600 mb-0">
                                            <bdi>{detail.sender_name || '—'}</bdi>{room(detail) && <> · <bdi>{room(detail)}</bdi></>} · {fmtDate(detail.created_at)}
                                            {detail.page && <> · <bdi dir="ltr">{detail.page}</bdi></>}
                                            {detail.rating ? <> · {'★'.repeat(detail.rating)}</> : null}
                                        </p>
                                    </div>

                                    <div className="grid grid-cols-2 gap-3">
                                        <div className="rounded-xl bg-gray-50 p-3">
                                            <span className="block text-xs text-gray-500">{t('clock.reply')}</span>
                                            {detail.first_response_at
                                                ? <span className={`text-sm font-semibold ${detail.reply_breached ? 'text-red-700' : 'text-emerald-700'}`}>{t('clock.repliedIn', { time: duration(new Date(detail.first_response_at).getTime() - new Date(detail.created_at).getTime()) })}</span>
                                                : <SlaChip ticket={{ ...detail, status: 'open' }} now={now} />}
                                            <span className="block text-xs text-gray-500 mt-1">{t('clock.target', { date: fmtDate(detail.reply_due_at) })}</span>
                                        </div>
                                        <div className="rounded-xl bg-gray-50 p-3">
                                            <span className="block text-xs text-gray-500">{t('clock.resolve')}</span>
                                            {detail.status === 'resolved'
                                                ? <SlaChip ticket={detail} now={now} />
                                                : <span className={`text-sm font-semibold ${new Date(detail.resolve_due_at).getTime() < now ? 'text-red-700' : 'text-gray-800'}`}>
                                                    {t(new Date(detail.resolve_due_at).getTime() < now ? 'sla.resolveOverdue' : 'sla.resolveDue', { time: duration(new Date(detail.resolve_due_at).getTime() - now) })}
                                                </span>}
                                            <span className="block text-xs text-gray-500 mt-1">{t('clock.target', { date: fmtDate(detail.resolve_due_at) })}</span>
                                        </div>
                                    </div>

                                    <div className="flex flex-wrap gap-3">
                                        <label className="text-sm">
                                            <span className="block text-xs text-gray-500">{t('filters.status')}</span>
                                            <select value={detail.status} disabled={busy} onChange={e => change({ status: e.target.value as TicketStatus })} className="rounded-lg border border-gray-300 px-2 py-1.5">
                                                {STATUSES.map(s => <option key={s} value={s}>{t(`status.${s}`)}</option>)}
                                            </select>
                                        </label>
                                        <label className="text-sm">
                                            <span className="block text-xs text-gray-500">{t('filters.priority')}</span>
                                            <select value={detail.priority} disabled={busy} onChange={e => change({ priority: e.target.value as TicketPriority })} className="rounded-lg border border-gray-300 px-2 py-1.5">
                                                {PRIORITIES.map(p => <option key={p} value={p}>{t(`priority.${p}`)}</option>)}
                                            </select>
                                        </label>
                                        {detail.github_issue_url && (
                                            <a href={detail.github_issue_url} target="_blank" rel="noreferrer" className="self-end text-sm font-semibold text-blue-700 underline">{t('github')}</a>
                                        )}
                                    </div>

                                    <div className="rounded-xl border border-gray-200 p-3">
                                        <span className="block text-xs text-gray-500 mb-1">{t('description')}</span>
                                        <p className="text-sm whitespace-pre-wrap break-words mb-0"><bdi>{detail.description}</bdi></p>
                                    </div>

                                    <div className="space-y-2">
                                        <h3 className="text-sm font-bold mb-0">{t('thread')}</h3>
                                        {detail.thread.length === 0 && <p className="text-sm text-gray-500 mb-0">{t('noMessages')}</p>}
                                        {detail.thread.map(m => (
                                            <div key={m.id} className={`rounded-xl p-3 text-sm ${m.internal ? 'bg-amber-50 border border-amber-200' : m.author_role === 'admin' ? 'bg-blue-50' : 'bg-gray-100'}`}>
                                                <p className="text-xs text-gray-500 mb-1">
                                                    <b><bdi>{m.author_name || t(m.author_role === 'admin' ? 'team' : 'sender')}</bdi></b>
                                                    {m.internal && <> · {t('internalNote')}</>} · {fmtDate(m.created_at)}
                                                </p>
                                                <p className="whitespace-pre-wrap break-words mb-0"><bdi>{m.body}</bdi></p>
                                            </div>
                                        ))}
                                    </div>

                                    <div className="space-y-2">
                                        <textarea value={reply} onChange={e => setReply(e.target.value)} rows={3} maxLength={4000}
                                            placeholder={internal ? t('notePlaceholder') : t('replyPlaceholder')}
                                            className={`w-full rounded-lg border px-3 py-2 text-sm ${internal ? 'border-amber-300 bg-amber-50' : 'border-gray-300'}`} />
                                        <label className="flex items-center gap-2 text-sm">
                                            <input type="checkbox" checked={internal} onChange={e => setInternal(e.target.checked)} className="h-4 w-4" />
                                            {t('internalToggle')}
                                        </label>
                                        <button type="button" onClick={send} disabled={busy || !reply.trim()}
                                            className="w-full rounded-lg bg-blue-600 px-4 py-2 font-semibold text-white disabled:opacity-40 hover:bg-blue-700">
                                            {busy ? t('sending') : internal ? t('saveNote') : t('sendReply')}
                                        </button>
                                        {notice && <p role="status" className="text-sm text-emerald-800 mb-0">{notice}</p>}
                                    </div>
                                </>
                            )}
                        </section>
                    )}
                </div>
            </div>
        </AppShell>
    );
}
