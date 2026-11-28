// GET /api/wg/projects — projects run by the caller's working groups (role lcc_wg)
import { NextApiRequest, NextApiResponse } from 'next';
import { getCaller, sendRpcError, withJsonErrors, localityAcks } from '../../../services/f2Api';
import { isComingState } from '../../../services/comingStates';
import { getAdminClient } from '../../../services/supabaseAdmin';

async function handler(req: NextApiRequest, res: NextApiResponse) {
    if (req.method !== 'GET') {
        res.setHeader('Allow', ['GET']);
        return res.status(405).json({ success: false, code: 'method_not_allowed' });
    }
    const caller = await getCaller(req, res);
    if (!caller) return;
    const { data, error } = await caller.client.rpc('wg_projects');
    if (error) return sendRpcError(res, error);
    // Coming states (not yet in the programme) are not shown
    const projects = (Array.isArray(data) ? data : []).filter((p: any) => !isComingState(p?.state));
    const acks = await localityAcks(caller.client, projects.map((p: any) => String(p.id)));
    // Is this working-group account in any working group? Without one it sees no projects, and the page says
    // so instead of «no projects passed screening yet» (bug 18 Nov 2026). Members are only readable with the
    // service role; only the caller's own membership is checked, and only a yes/no goes back.
    let in_group: boolean | null = null;
    if (caller.appUser.role === 'lcc_wg') {
        const admin = getAdminClient();
        if (admin) {
            const { count, error: memberError } = await admin
                .from('working_group_members')
                .select('working_group_id', { count: 'exact', head: true })
                .eq('user_id', caller.user.id);
            if (!memberError) in_group = (count || 0) > 0;
        }
    }
    return res.status(200).json({
        success: true,
        in_group,
        projects: projects.map((p: any) => ({ ...p, locality_ack: acks[String(p.id)] || null })),
    });
}

export default withJsonErrors(handler);
