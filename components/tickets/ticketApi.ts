// components/tickets/ticketApi.ts
// The ticket desk (30 Nov 2026): admins see every ticket with its SLA clocks; senders see their own under "My tickets".
// Everything goes through database functions that check who is asking (admin_* refuse anyone but admin/superadmin).
import { newSupabase } from '../../services/newSupabaseClient';

export type TicketStatus = 'open' | 'in_progress' | 'waiting' | 'resolved';
export type TicketPriority = 'urgent' | 'high' | 'normal' | 'low';
export type TicketType = 'bug' | 'feedback' | 'support';

export interface TicketRow {
    id: string; created_at: string; updated_at: string; ticket_type: TicketType; subject: string;
    status: TicketStatus; priority: TicketPriority; language: string | null; page: string | null; rating: number | null;
    sender_name: string | null; sender_role: string | null; room_name: string | null; room_name_ar: string | null;
    first_response_at: string | null; resolved_at: string | null; reply_due_at: string; resolve_due_at: string;
    reply_breached: boolean; resolve_breached: boolean; messages: number; last_message_at: string | null; last_from_user: boolean;
}
export interface ThreadMessage {
    id: string; author_role: 'admin' | 'user'; author_name: string | null; body: string; internal?: boolean; created_at: string;
}
export interface TicketDetail extends TicketRow {
    description: string; github_issue_url: string | null; sync_status: string | null; thread: ThreadMessage[];
}
export interface DeskData {
    items: TicketRow[];
    counts: { open: number; in_progress: number; waiting: number; resolved: number; overdue: number };
    policies: Record<TicketPriority, { reply_hours: number; resolve_hours: number }>;
}
export interface MyTicket {
    id: string; created_at: string; updated_at: string; ticket_type: TicketType; subject: string; description: string;
    status: TicketStatus; resolved_at: string | null; thread: ThreadMessage[];
}

const ERRORS = ['admins_only', 'not_found', 'invalid_status', 'invalid_priority', 'invalid_message', 'unauthorized'];
export const ticketError = (message?: string | null) => ERRORS.find(c => (message || '').includes(c)) || 'server_error';

async function rpc<T>(fn: string, args?: Record<string, unknown>): Promise<T> {
    const { data, error } = await newSupabase.rpc(fn, args);
    if (error) throw new Error(ticketError(error.message));
    return data as T;
}

export const fetchDesk = (f: { status?: string | null; type?: string | null; priority?: string | null; overdue?: boolean }) =>
    rpc<DeskData>('admin_tickets', {
        p_status: f.status || null, p_type: f.type || null, p_priority: f.priority || null, p_overdue_only: !!f.overdue,
    });
export const fetchTicket = (id: string) => rpc<TicketDetail>('admin_ticket', { p_id: id });
export const updateTicket = (id: string, change: { status?: TicketStatus; priority?: TicketPriority }) =>
    rpc<TicketDetail>('admin_ticket_update', { p_id: id, p_status: change.status ?? null, p_priority: change.priority ?? null });
export const replyToTicket = (id: string, body: string, internal: boolean) =>
    rpc<TicketDetail>('admin_ticket_reply', { p_id: id, p_body: body, p_internal: internal });
export const fetchMyTickets = () => rpc<MyTicket[]>('my_tickets');
export const answerMyTicket = (id: string, body: string) => rpc<MyTicket[]>('my_ticket_reply', { p_id: id, p_body: body });
