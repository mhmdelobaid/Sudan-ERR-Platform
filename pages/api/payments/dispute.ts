// POST /api/payments/dispute — the room's finance officer says a transfer didn't arrive as the partner recorded it.
// Body: { id, received_amount: number | null, note }
// The database (pc_dispute) checks the caller is the room's finance officer and the transfer is awaiting them,
// then marks it disputed and notifies the partner (portal) and the room's program and finance officers.
import { NextApiRequest, NextApiResponse } from 'next';
import { getCaller, isUuid, sendRpcError, withJsonErrors } from '../../../services/f2Api';

async function handler(req: NextApiRequest, res: NextApiResponse) {
    if (req.method !== 'POST') {
        res.setHeader('Allow', ['POST']);
        return res.status(405).json({ success: false, code: 'method_not_allowed' });
    }
    const { id, received_amount, note } = req.body || {};
    if (!isUuid(id)) return res.status(400).json({ success: false, code: 'invalid_document' });
    let amount: number | null = null;
    if (received_amount !== null && received_amount !== undefined && received_amount !== '') {
        amount = Number(received_amount);
        if (!Number.isFinite(amount) || amount < 0) return res.status(400).json({ success: false, code: 'invalid_amount' });
    }
    const text = typeof note === 'string' ? note.trim() : '';
    if (text.length < 3 || text.length > 2000) return res.status(400).json({ success: false, code: 'note_required' });

    const caller = await getCaller(req, res);
    if (!caller) return;
    const { data, error } = await caller.client.rpc('pc_dispute', { p_id: id, p_received_amount: amount, p_note: text });
    if (error) return sendRpcError(res, error);
    return res.status(200).json({ success: true, payment: data });
}

export default withJsonErrors(handler);
