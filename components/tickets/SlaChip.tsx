// The SLA clock of one ticket: until the first reply the reply clock runs, then the resolve clock.
// Red when the running clock is past its target, amber in its last quarter, green otherwise.
import React from 'react';
import { useTranslation } from 'react-i18next';
import { TicketRow } from './ticketApi';

/** "3d 4h", "5h 20m", "12m" */
export function duration(ms: number) {
    const m = Math.max(0, Math.round(Math.abs(ms) / 60000));
    const d = Math.floor(m / 1440), h = Math.floor((m % 1440) / 60), min = m % 60;
    if (d > 0) return `${d}d${h ? ` ${h}h` : ''}`;
    if (h > 0) return `${h}h${min ? ` ${min}m` : ''}`;
    return `${min}m`;
}

const SlaChip: React.FC<{ ticket: TicketRow; now: number; compact?: boolean }> = ({ ticket: tk, now, compact }) => {
    const { t } = useTranslation('ticketDesk');
    const created = new Date(tk.created_at).getTime();

    if (tk.status === 'resolved' && tk.resolved_at) {
        const took = new Date(tk.resolved_at).getTime() - created;
        const late = tk.resolve_breached;
        return (
            <span dir="ltr" className={`inline-flex items-center rounded-full px-2 py-0.5 text-xs font-semibold ${late ? 'bg-red-100 text-red-900' : 'bg-emerald-100 text-emerald-900'}`}>
                {t(late ? 'sla.resolvedLate' : 'sla.resolvedOnTime', { time: duration(took) })}
            </span>
        );
    }

    const replyClock = !tk.first_response_at;
    const due = new Date(replyClock ? tk.reply_due_at : tk.resolve_due_at).getTime();
    const left = due - now;
    const total = due - created;
    const tone = left < 0 ? 'bg-red-600 text-white' : left < total / 4 ? 'bg-amber-100 text-amber-900' : 'bg-emerald-100 text-emerald-900';
    const key = `${replyClock ? 'reply' : 'resolve'}${left < 0 ? 'Overdue' : 'Due'}`;
    return (
        <span className={`inline-flex items-center rounded-full px-2 py-0.5 text-xs font-semibold ${tone}`}>
            {t(`sla.${compact ? 'short.' : ''}${key}`, { time: duration(left) })}
        </span>
    );
};

export default SlaChip;
