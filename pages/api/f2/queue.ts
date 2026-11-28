// GET /api/f2/queue — F-1s waiting for the reps' F-2 decision (plus ones already decided)
import { NextApiRequest, NextApiResponse } from 'next';
import { getCaller, sendRpcError, withJsonErrors, localityAcks } from '../../../services/f2Api';

/** Objectives of the listed F1s, read as the caller (access rules apply). Never throws: titles fall back to «—». */
async function projectObjectives(client: any, ids: string[]): Promise<Record<string, string | null>> {
    const out: Record<string, string | null> = {};
    if (ids.length === 0) return out;
    const { data, error } = await client.from('err_projects').select('id, project_objectives').in('id', ids);
    if (error) { console.error('f2 queue objectives:', error.message); return out; }
    (data || []).forEach((r: any) => { out[String(r.id)] = r.project_objectives ?? null; });
    return out;
}

async function handler(req: NextApiRequest, res: NextApiResponse) {
    if (req.method !== 'GET') {
        res.setHeader('Allow', ['GET']);
        return res.status(405).json({ success: false, code: 'method_not_allowed' });
    }
    const caller = await getCaller(req, res);
    if (!caller) return;

    const { data, error } = await caller.client.rpc('f2_queue');
    if (error) return sendRpcError(res, error);
    const ids = (data || []).map((p: any) => String(p.id));
    const [acks, objectives] = await Promise.all([localityAcks(caller.client, ids), projectObjectives(caller.client, ids)]);
    const projects = (data || []).map((p: any) => ({
        ...p,
        project_objectives: objectives[String(p.id)] ?? null,   // card title when the F1 has no name
        locality_ack: acks[String(p.id)] || null,
    }));
    return res.status(200).json({ success: true, projects });
}

export default withJsonErrors(handler);
