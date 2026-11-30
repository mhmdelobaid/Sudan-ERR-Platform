// GET /api/payments/project?id=<project id> — every transfer of one project (payment confirmations), with the
// finance officer's signature on the confirmed ones. Only for someone who may see the project's contract (F3).
import { NextApiRequest, NextApiResponse } from 'next';
import { getCaller, isUuid, sendRpcError, withJsonErrors } from '../../../services/f2Api';

async function handler(req: NextApiRequest, res: NextApiResponse) {
    if (req.method !== 'GET') {
        res.setHeader('Allow', ['GET']);
        return res.status(405).json({ success: false, code: 'method_not_allowed' });
    }
    const id = String(req.query.id || '');
    if (!isUuid(id)) return res.status(400).json({ success: false, code: 'not_found' });
    const caller = await getCaller(req, res);
    if (!caller) return;
    const { data, error } = await caller.client.rpc('project_payments', { p_project_id: id });
    if (error) return sendRpcError(res, error);
    res.setHeader('Cache-Control', 'no-store');
    return res.status(200).json({ success: true, payments: data || [] });
}

export default withJsonErrors(handler);
