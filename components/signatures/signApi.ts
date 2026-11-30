// components/signatures/signApi.ts
// Talking to the signature functions: what's waiting for me, and signing one document.
import { newSupabase } from '../../services/newSupabaseClient';

export type DocType = 'f1' | 'f3' | 'f4' | 'f5' | 'pc';
export type OfficerPosition = 'program' | 'finance' | 'reporting';
export interface DocSignature { name: string; signed_at: string; image: string }

export const SIGN_ERRORS = [
    'not_a_signer', 'no_saved_signature', 'not_your_room', 'partner_not_signed', 'already_signed',
    'invalid_signature', 'invalid_document', 'not_active', 'unauthorized',
    // Payment confirmation (PC)
    'payment_not_awaiting', 'payment_incomplete', 'note_required', 'invalid_amount',
    'not_found',
];

/** The known error code inside a Supabase / API error message, or 'server_error'. */
export const errorCode = (message?: string | null) =>
    SIGN_ERRORS.find(c => (message || '').includes(c)) || 'server_error';

async function token() {
    const { data: { session } } = await newSupabase.auth.getSession();
    return session?.access_token || null;
}

export async function fetchMySignatures() {
    const tk = await token();
    if (!tk) throw new Error('unauthorized');
    const res = await fetch('/api/signatures', { headers: { Authorization: `Bearer ${tk}` } });
    const data = await res.json().catch(() => ({}));
    if (!res.ok || !data.success) throw new Error(data.code || 'server_error');
    return data.signatures as {
        me: { officer_position: OfficerPosition | null; has_signature: boolean; room_name: string | null; room_name_ar: string | null };
        queue: any[];
        disputed?: any[];
        recent: any[];
    };
}

export async function signDocument(docType: DocType, docId: string) {
    const tk = await token();
    if (!tk) throw new Error('unauthorized');
    const res = await fetch('/api/signatures/sign', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${tk}` },
        body: JSON.stringify({ doc_type: docType, doc_id: docId }),
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok || !data.success) throw new Error(data.code || 'server_error');
    return data.result as { doc_type: DocType; doc_id: string; signatures: Record<string, DocSignature>; complete: boolean; project_activated?: boolean };
}

/** Save (or replace) the caller's own signature. */
export async function saveMySignature(png: string) {
    const { data, error } = await newSupabase.rpc('me_set_signature', { p_png: png });
    if (error) throw new Error(errorCode(error.message));
    return data as { has_signature: boolean; signature_png: string; signature_updated_at: string };
}

// ---------- Payment confirmation (PC): one per transfer the partner records in the portal ----------

export type PaymentStatus = 'awaiting' | 'confirmed' | 'disputed';
export interface PaymentFile { id: string; name: string; type: string | null; size: number | null }
export interface ProjectPayment {
    id: string; tranche_no: number; amount: number | string | null; currency: string; exchange_rate: number | string | null;
    transfer_date: string | null; recipient_name: string | null; status: PaymentStatus;
    received_amount: number | string | null; dispute_note: string | null; disputed_at: string | null;
    confirmed_at: string | null; created_at: string; mou_code: string | null; partner_name: string | null;
    signatures: Record<string, DocSignature>; files: PaymentFile[]; can_act: boolean;
}

async function authed(path: string, init: RequestInit = {}) {
    const tk = await token();
    if (!tk) throw new Error('unauthorized');
    const res = await fetch(path, { ...init, headers: { ...(init.headers || {}), Authorization: `Bearer ${tk}` } });
    const data = await res.json().catch(() => ({}));
    if (!res.ok || !data.success) throw new Error(data.code || 'server_error');
    return data;
}

/** The finance officer says the transfer didn't arrive as recorded. The partner and the room's officers are notified. */
export async function disputePayment(id: string, receivedAmount: number | null, note: string) {
    const data = await authed('/api/payments/dispute', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ id, received_amount: receivedAmount, note }),
    });
    return data.payment;
}

/** Every transfer of one project, for anyone who may see its contract. */
export async function fetchProjectPayments(projectId: string) {
    const data = await authed(`/api/payments/project?id=${encodeURIComponent(projectId)}`);
    return (data.payments || []) as ProjectPayment[];
}

/** A link to one bank slip that works for 5 minutes. */
export async function paymentFileUrl(fileId: string) {
    const data = await authed(`/api/payments/file?id=${encodeURIComponent(fileId)}`);
    return data.url as string;
}
