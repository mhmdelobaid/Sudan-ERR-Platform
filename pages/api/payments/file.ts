// GET /api/payments/file?id=<mou_payment_files id> — a 5-minute link to one bank slip the partner attached
// to a transfer. The database (pc_file_path, run as the caller) decides whether they may see that project;
// only then does the server make the link, because the slips sit in a bucket nobody reads directly.
import { NextApiRequest, NextApiResponse } from 'next';
import { getCaller, isUuid, sendRpcError, withJsonErrors } from '../../../services/f2Api';
import { getAdminClient } from '../../../services/supabaseAdmin';

const LINK_SECONDS = 300;
// Where the portal keeps payment files. "images" unless the portal team says otherwise.
const BUCKET = process.env.PAYMENT_FILES_BUCKET?.trim() || 'images';

async function handler(req: NextApiRequest, res: NextApiResponse) {
    if (req.method !== 'GET') {
        res.setHeader('Allow', ['GET']);
        return res.status(405).json({ success: false, code: 'method_not_allowed' });
    }
    const id = String(req.query.id || '');
    if (!isUuid(id)) return res.status(400).json({ success: false, code: 'file_not_found' });
    const caller = await getCaller(req, res);
    if (!caller) return;
    const { data, error } = await caller.client.rpc('pc_file_path', { p_file_id: id });
    if (error) return sendRpcError(res, error);

    const path = String((data as any)?.path || '').replace(/^\/+/, '');
    if (!path || path.includes('..')) return res.status(404).json({ success: false, code: 'file_not_found' });
    const admin = getAdminClient();
    if (!admin) return res.status(503).json({ success: false, code: 'server_error' });
    const { data: link, error: linkError } = await admin.storage.from(BUCKET).createSignedUrl(path, LINK_SECONDS);
    if (linkError || !link?.signedUrl) return res.status(404).json({ success: false, code: 'file_not_found' });

    res.setHeader('Cache-Control', 'no-store');
    return res.status(200).json({ success: true, url: link.signedUrl, name: (data as any)?.name || null, expiresIn: LINK_SECONDS });
}

export default withJsonErrors(handler);
