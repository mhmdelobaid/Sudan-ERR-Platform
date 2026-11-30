-- Ticket desk (30 Nov 2026, decided by Yung): an admin-only Tickets page with SLAs, and "My tickets" for senders.
--
-- Until now a ticket was saved in feedback_tickets and (if configured) copied to GitHub, and nobody could see it
-- in the app. Now:
--   - Every ticket has a status (open / in_progress / waiting / resolved) and a priority (urgent / high / normal / low).
--     New tickets get a priority from their type: bug -> high, support -> normal, feedback -> low. Admins can change it.
--   - Two SLA clocks per ticket, both set by its priority (ticket_sla_policies, editable without code):
--         priority   first reply   resolve
--         urgent        4 h          24 h
--         high         24 h          72 h    (bug)
--         normal       48 h         168 h    (support)
--         low         168 h         720 h    (feedback)
--     "First reply" stops at the first reply the sender can see (not an internal note); "resolve" stops when an
--     admin marks it resolved. Both run from the ticket's creation.
--   - Admins (admin, superadmin — not support) see every ticket on the Tickets page, reply to the sender or add an
--     internal note, and change status and priority. Only admins can read tickets of others now: the read policy no
--     longer includes the support role.
--   - The sender sees their own tickets under "My tickets" with the status and the admins' replies (never internal
--     notes), and can answer; an answer reopens a waiting or resolved ticket.
--   - Notifications (app_notifications): admins on a new ticket and on a sender's answer; the sender on a reply and
--     when it is resolved.

-- 1. Status, priority and the two clock stops ---------------------------------------------------------------
ALTER TABLE public.feedback_tickets
  ADD COLUMN IF NOT EXISTS status            text NOT NULL DEFAULT 'open',
  ADD COLUMN IF NOT EXISTS priority          text NOT NULL DEFAULT 'normal',
  ADD COLUMN IF NOT EXISTS first_response_at timestamptz,
  ADD COLUMN IF NOT EXISTS resolved_at       timestamptz,
  ADD COLUMN IF NOT EXISTS updated_at        timestamptz NOT NULL DEFAULT now();
ALTER TABLE public.feedback_tickets DROP CONSTRAINT IF EXISTS feedback_tickets_status_check;
ALTER TABLE public.feedback_tickets ADD CONSTRAINT feedback_tickets_status_check
  CHECK (status IN ('open', 'in_progress', 'waiting', 'resolved'));
ALTER TABLE public.feedback_tickets DROP CONSTRAINT IF EXISTS feedback_tickets_priority_check;
ALTER TABLE public.feedback_tickets ADD CONSTRAINT feedback_tickets_priority_check
  CHECK (priority IN ('urgent', 'high', 'normal', 'low'));
CREATE INDEX IF NOT EXISTS feedback_tickets_status_idx ON public.feedback_tickets (status, created_at DESC);
CREATE INDEX IF NOT EXISTS feedback_tickets_user_idx ON public.feedback_tickets (user_id, created_at DESC);

-- Tickets filed before today: priority from their type
UPDATE public.feedback_tickets
   SET priority = CASE ticket_type WHEN 'bug' THEN 'high' WHEN 'support' THEN 'normal' ELSE 'low' END
 WHERE first_response_at IS NULL AND status = 'open';

-- 2. SLA targets per priority ---------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.ticket_sla_policies (
  priority             text PRIMARY KEY CHECK (priority IN ('urgent', 'high', 'normal', 'low')),
  first_response_hours integer NOT NULL CHECK (first_response_hours > 0),
  resolve_hours        integer NOT NULL CHECK (resolve_hours > 0)
);
INSERT INTO public.ticket_sla_policies (priority, first_response_hours, resolve_hours) VALUES
  ('urgent', 4, 24), ('high', 24, 72), ('normal', 48, 168), ('low', 168, 720)
ON CONFLICT (priority) DO NOTHING;
ALTER TABLE public.ticket_sla_policies ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ticket_sla_policies FROM anon, authenticated;

-- 3. Conversation on a ticket ---------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.ticket_messages (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ticket_id   uuid NOT NULL REFERENCES public.feedback_tickets(id) ON DELETE CASCADE,
  author_id   uuid REFERENCES public.users(id) ON DELETE SET NULL,
  author_role text NOT NULL CHECK (author_role IN ('admin', 'user')),
  body        text NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 4000),
  internal    boolean NOT NULL DEFAULT false,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (NOT internal OR author_role = 'admin')
);
CREATE INDEX IF NOT EXISTS ticket_messages_ticket_idx ON public.ticket_messages (ticket_id, created_at);
ALTER TABLE public.ticket_messages ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ticket_messages FROM anon, authenticated;

-- 4. Only admins read other people's tickets (support no longer) ----------------------------------------------
DROP POLICY IF EXISTS feedback_tickets_read ON public.feedback_tickets;
CREATE POLICY feedback_tickets_read ON public.feedback_tickets FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid())
         OR EXISTS (SELECT 1 FROM public.users u
                     WHERE u.id = (SELECT auth.uid()) AND u.status = 'active' AND u.role IN ('admin', 'superadmin')));

-- 5. Helpers ----------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tickets_is_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  SELECT EXISTS (SELECT 1 FROM public.users u
                  WHERE u.id = auth.uid() AND u.status = 'active' AND u.role IN ('admin', 'superadmin'))
$function$;

-- One ticket as the list shows it, with both SLA clocks
CREATE OR REPLACE FUNCTION public.ticket_row(t public.feedback_tickets)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  SELECT jsonb_build_object(
    'id', t.id, 'created_at', t.created_at, 'updated_at', t.updated_at,
    'ticket_type', t.ticket_type, 'subject', t.subject, 'status', t.status, 'priority', t.priority,
    'language', t.language, 'page', t.page, 'rating', t.rating,
    'sender_name', u.display_name, 'sender_role', u.role,
    'room_name', coalesce(er.name, t.room_code), 'room_name_ar', er.name_ar,
    'first_response_at', t.first_response_at, 'resolved_at', t.resolved_at,
    'reply_due_at', t.created_at + make_interval(hours => s.first_response_hours),
    'resolve_due_at', t.created_at + make_interval(hours => s.resolve_hours),
    'reply_breached', coalesce(t.first_response_at, now()) > t.created_at + make_interval(hours => s.first_response_hours),
    'resolve_breached', coalesce(t.resolved_at, now()) > t.created_at + make_interval(hours => s.resolve_hours),
    'messages', (SELECT count(*) FROM public.ticket_messages m WHERE m.ticket_id = t.id),
    'last_message_at', (SELECT max(m.created_at) FROM public.ticket_messages m WHERE m.ticket_id = t.id),
    'last_from_user', coalesce((SELECT m.author_role = 'user' FROM public.ticket_messages m
                                 WHERE m.ticket_id = t.id ORDER BY m.created_at DESC LIMIT 1), false))
  FROM public.ticket_sla_policies s
  LEFT JOIN public.users u ON u.id = t.user_id
  LEFT JOIN public.emergency_rooms er ON er.id = u.err_id
  WHERE s.priority = t.priority
$function$;

CREATE OR REPLACE FUNCTION public.tickets_notify_admins(p_ticket uuid, p_kind text, p_extra jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO 'public' AS $function$
  INSERT INTO public.app_notifications (audience, user_id, kind, ref_type, ref_id, payload)
  SELECT 'user', u.id, p_kind, 'ticket', t.id,
         jsonb_build_object('subject', t.subject, 'ticket_type', t.ticket_type, 'priority', t.priority) || coalesce(p_extra, '{}'::jsonb)
    FROM public.feedback_tickets t
    JOIN public.users u ON u.status = 'active' AND u.role IN ('admin', 'superadmin')
   WHERE t.id = p_ticket AND u.id IS DISTINCT FROM auth.uid()
$function$;

CREATE OR REPLACE FUNCTION public.tickets_notify_sender(p_ticket uuid, p_kind text, p_extra jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO 'public' AS $function$
  INSERT INTO public.app_notifications (audience, user_id, kind, ref_type, ref_id, payload)
  SELECT 'user', t.user_id, p_kind, 'ticket', t.id,
         jsonb_build_object('subject', t.subject, 'status', t.status) || coalesce(p_extra, '{}'::jsonb)
    FROM public.feedback_tickets t
   WHERE t.id = p_ticket AND t.user_id IS NOT NULL
     AND EXISTS (SELECT 1 FROM public.users u WHERE u.id = t.user_id)
$function$;

-- New tickets: status open, priority from type (whatever the insert said); admins notified
CREATE OR REPLACE FUNCTION public.tickets_before_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  NEW.status := 'open';
  NEW.priority := CASE NEW.ticket_type WHEN 'bug' THEN 'high' WHEN 'support' THEN 'normal' ELSE 'low' END;
  NEW.first_response_at := NULL;
  NEW.resolved_at := NULL;
  NEW.updated_at := now();
  RETURN NEW;
END $function$;
CREATE OR REPLACE FUNCTION public.tickets_after_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  PERFORM public.tickets_notify_admins(NEW.id, 'ticket_new');
  RETURN NULL;
END $function$;
DROP TRIGGER IF EXISTS tickets_before_insert ON public.feedback_tickets;
CREATE TRIGGER tickets_before_insert BEFORE INSERT ON public.feedback_tickets
  FOR EACH ROW EXECUTE FUNCTION public.tickets_before_insert();
DROP TRIGGER IF EXISTS tickets_after_insert ON public.feedback_tickets;
CREATE TRIGGER tickets_after_insert AFTER INSERT ON public.feedback_tickets
  FOR EACH ROW EXECUTE FUNCTION public.tickets_after_insert();

-- 6. Admin functions ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_tickets(p_status text DEFAULT NULL, p_type text DEFAULT NULL,
                                                p_priority text DEFAULT NULL, p_overdue_only boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE v_items jsonb;
BEGIN
  IF NOT public.tickets_is_admin() THEN RAISE EXCEPTION 'admins_only' USING ERRCODE = '42501'; END IF;
  SELECT coalesce(jsonb_agg(r ORDER BY
           (r->>'status') = 'resolved',
           ((r->>'reply_breached')::boolean AND r->>'first_response_at' IS NULL) DESC,
           (r->>'resolve_breached')::boolean DESC,
           CASE r->>'priority' WHEN 'urgent' THEN 0 WHEN 'high' THEN 1 WHEN 'normal' THEN 2 ELSE 3 END,
           r->>'created_at' DESC), '[]'::jsonb)
    INTO v_items
    FROM (SELECT public.ticket_row(t) AS r FROM public.feedback_tickets t
           WHERE (p_status IS NULL OR (p_status = 'active' AND t.status <> 'resolved') OR t.status = p_status)
             AND (p_type IS NULL OR t.ticket_type = p_type)
             AND (p_priority IS NULL OR t.priority = p_priority)
           ORDER BY t.created_at DESC LIMIT 500) x
   WHERE NOT p_overdue_only OR ((r->>'status') <> 'resolved'
         AND (((r->>'reply_breached')::boolean AND r->>'first_response_at' IS NULL) OR (r->>'resolve_breached')::boolean));
  RETURN jsonb_build_object(
    'items', v_items,
    'counts', (SELECT jsonb_build_object(
                 'open', count(*) FILTER (WHERE status = 'open'),
                 'in_progress', count(*) FILTER (WHERE status = 'in_progress'),
                 'waiting', count(*) FILTER (WHERE status = 'waiting'),
                 'resolved', count(*) FILTER (WHERE status = 'resolved'),
                 'overdue', count(*) FILTER (WHERE status <> 'resolved' AND (
                    (first_response_at IS NULL AND now() > created_at + make_interval(hours => s.first_response_hours))
                    OR now() > created_at + make_interval(hours => s.resolve_hours))))
               FROM public.feedback_tickets t JOIN public.ticket_sla_policies s ON s.priority = t.priority),
    'policies', (SELECT jsonb_object_agg(priority, jsonb_build_object('reply_hours', first_response_hours, 'resolve_hours', resolve_hours))
                   FROM public.ticket_sla_policies));
END $function$;

CREATE OR REPLACE FUNCTION public.admin_ticket(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE t public.feedback_tickets;
BEGIN
  IF NOT public.tickets_is_admin() THEN RAISE EXCEPTION 'admins_only' USING ERRCODE = '42501'; END IF;
  SELECT * INTO t FROM public.feedback_tickets WHERE id = p_id;
  IF t.id IS NULL THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  RETURN public.ticket_row(t) || jsonb_build_object(
    'description', t.description,
    'github_issue_url', t.github_issue_url, 'sync_status', t.sync_status,
    'thread', coalesce((SELECT jsonb_agg(jsonb_build_object(
                 'id', m.id, 'author_role', m.author_role, 'author_name', u.display_name,
                 'body', m.body, 'internal', m.internal, 'created_at', m.created_at) ORDER BY m.created_at)
               FROM public.ticket_messages m LEFT JOIN public.users u ON u.id = m.author_id
              WHERE m.ticket_id = t.id), '[]'::jsonb));
END $function$;

CREATE OR REPLACE FUNCTION public.admin_ticket_update(p_id uuid, p_status text DEFAULT NULL, p_priority text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE t public.feedback_tickets;
BEGIN
  IF NOT public.tickets_is_admin() THEN RAISE EXCEPTION 'admins_only' USING ERRCODE = '42501'; END IF;
  IF p_status IS NOT NULL AND p_status NOT IN ('open', 'in_progress', 'waiting', 'resolved') THEN
    RAISE EXCEPTION 'invalid_status' USING ERRCODE = '22023';
  END IF;
  IF p_priority IS NOT NULL AND p_priority NOT IN ('urgent', 'high', 'normal', 'low') THEN
    RAISE EXCEPTION 'invalid_priority' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO t FROM public.feedback_tickets WHERE id = p_id FOR UPDATE;
  IF t.id IS NULL THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  UPDATE public.feedback_tickets
     SET status = coalesce(p_status, status),
         priority = coalesce(p_priority, priority),
         resolved_at = CASE WHEN coalesce(p_status, status) = 'resolved' THEN coalesce(resolved_at, now()) ELSE NULL END,
         updated_at = now()
   WHERE id = p_id
   RETURNING * INTO t;
  INSERT INTO public.audit_logs (actor_user_id, action, target_type, target_id, old_values, new_values, metadata)
  VALUES (auth.uid(), 'ticket_update', 'ticket', p_id, NULL,
          jsonb_build_object('status', p_status, 'priority', p_priority), jsonb_build_object('source', 'err_app'));
  IF p_status = 'resolved' THEN PERFORM public.tickets_notify_sender(p_id, 'ticket_resolved'); END IF;
  RETURN public.admin_ticket(p_id);
END $function$;

CREATE OR REPLACE FUNCTION public.admin_ticket_reply(p_id uuid, p_body text, p_internal boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE t public.feedback_tickets; v_body text := btrim(coalesce(p_body, ''));
BEGIN
  IF NOT public.tickets_is_admin() THEN RAISE EXCEPTION 'admins_only' USING ERRCODE = '42501'; END IF;
  IF length(v_body) < 1 OR length(v_body) > 4000 THEN RAISE EXCEPTION 'invalid_message' USING ERRCODE = '22023'; END IF;
  SELECT * INTO t FROM public.feedback_tickets WHERE id = p_id FOR UPDATE;
  IF t.id IS NULL THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  INSERT INTO public.ticket_messages (ticket_id, author_id, author_role, body, internal)
  VALUES (p_id, auth.uid(), 'admin', v_body, coalesce(p_internal, false));
  IF NOT coalesce(p_internal, false) THEN
    -- A reply the sender sees stops the first-reply clock; an open ticket is now being worked on
    UPDATE public.feedback_tickets
       SET first_response_at = coalesce(first_response_at, now()),
           status = CASE WHEN status = 'open' THEN 'in_progress' ELSE status END,
           updated_at = now()
     WHERE id = p_id;
    PERFORM public.tickets_notify_sender(p_id, 'ticket_reply');
  ELSE
    UPDATE public.feedback_tickets SET updated_at = now() WHERE id = p_id;
  END IF;
  RETURN public.admin_ticket(p_id);
END $function$;

-- 7. Sender functions -------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.my_tickets()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.users WHERE id = auth.uid() AND status = 'active') THEN
    RAISE EXCEPTION 'unauthorized' USING ERRCODE = '42501';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
             'id', t.id, 'created_at', t.created_at, 'updated_at', t.updated_at, 'ticket_type', t.ticket_type,
             'subject', t.subject, 'description', t.description, 'status', t.status, 'resolved_at', t.resolved_at,
             'thread', coalesce((SELECT jsonb_agg(jsonb_build_object(
                          'id', m.id, 'author_role', m.author_role,
                          'author_name', CASE WHEN m.author_role = 'admin' THEN NULL ELSE u.display_name END,
                          'body', m.body, 'created_at', m.created_at) ORDER BY m.created_at)
                        FROM public.ticket_messages m LEFT JOIN public.users u ON u.id = m.author_id
                       WHERE m.ticket_id = t.id AND NOT m.internal), '[]'::jsonb))
           ORDER BY t.updated_at DESC)
      FROM (SELECT * FROM public.feedback_tickets WHERE user_id = auth.uid() ORDER BY updated_at DESC LIMIT 50) t
  ), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.my_ticket_reply(p_id uuid, p_body text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE t public.feedback_tickets; v_body text := btrim(coalesce(p_body, ''));
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.users WHERE id = auth.uid() AND status = 'active') THEN
    RAISE EXCEPTION 'unauthorized' USING ERRCODE = '42501';
  END IF;
  IF length(v_body) < 1 OR length(v_body) > 4000 THEN RAISE EXCEPTION 'invalid_message' USING ERRCODE = '22023'; END IF;
  SELECT * INTO t FROM public.feedback_tickets WHERE id = p_id FOR UPDATE;
  IF t.id IS NULL OR t.user_id IS DISTINCT FROM auth.uid() THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  INSERT INTO public.ticket_messages (ticket_id, author_id, author_role, body) VALUES (p_id, auth.uid(), 'user', v_body);
  -- An answer puts a waiting or resolved ticket back with the admins
  UPDATE public.feedback_tickets
     SET status = CASE WHEN status IN ('waiting', 'resolved') THEN 'in_progress' ELSE status END,
         resolved_at = CASE WHEN status = 'resolved' THEN NULL ELSE resolved_at END,
         updated_at = now()
   WHERE id = p_id;
  PERFORM public.tickets_notify_admins(p_id, 'ticket_user_reply');
  RETURN public.my_tickets();
END $function$;

-- 8. Who may call what --------------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.ticket_row(public.feedback_tickets)          FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.tickets_notify_admins(uuid, text, jsonb)     FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.tickets_notify_sender(uuid, text, jsonb)     FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.tickets_before_insert()                      FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.tickets_after_insert()                       FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.tickets_is_admin()                           FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_tickets(text, text, text, boolean)     FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_ticket(uuid)                           FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_ticket_update(uuid, text, text)        FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_ticket_reply(uuid, text, boolean)      FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.my_tickets()                                 FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.my_ticket_reply(uuid, text)                  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.tickets_is_admin()                        TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_tickets(text, text, text, boolean)  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_ticket(uuid)                        TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_ticket_update(uuid, text, text)     TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_ticket_reply(uuid, text, boolean)   TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.my_tickets()                              TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.my_ticket_reply(uuid, text)               TO authenticated, service_role;
