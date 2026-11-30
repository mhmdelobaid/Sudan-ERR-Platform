-- Payment confirmation (PC) — 30 Nov 2026, decided by Yung.
--
-- After the MOU (F3) is signed, the partner (portal team, e.g. LoHub) releases the money and records each
-- transfer in the portal: one mou_payment_confirmations row per transfer (an MOU paid in several transfers
-- has several PCs), with the bank slip in mou_payment_files. Until now the PC went out on WhatsApp and the
-- finance officer signed it on paper; this moves the acknowledgement into the app.
--
-- Flow:
--   1. Portal adds a PC row (amount, currency, transfer date, recipient, slip). The existing F3 gate
--      (guard_mou_payment) still refuses it until the room's program + finance officers signed the MOU.
--      The PC is numbered per MOU (tranche_no 1, 2, …), starts 'awaiting', and the room's finance officer
--      is notified.
--   2. The room's finance officer opens it in the app and either
--        - confirms: sign_document('pc', id) with their saved signature -> status 'confirmed'. The first
--          confirmed PC makes the project 'active' and fills err_projects.date_transfer. The portal is notified.
--        - disputes: pc_dispute(id, received_amount, note) -> status 'disputed'. The portal AND the room's
--          program + finance officers are notified.
--   3. A disputed PC goes back to 'awaiting' when the portal corrects it (amount, currency, date, recipient
--      or rate changed) or calls pc_reopen(id, note) to say it stands as recorded. The finance officer is
--      notified and confirms or disputes again.
--   A confirmed PC is locked: the portal can't change its amount, date or recipient afterwards.
--
-- Status changes only go through sign_document / pc_dispute / pc_reopen. Emergency override from the SQL
-- editor only, inside one transaction:  SET LOCAL app.pc_internal = 'on';
--
-- app_notifications is new: one row per person (audience 'user') or for the portal team (audience 'portal').
-- The app reads its own with my_notifications(); the portal reads its own with portal_notifications()
-- (staff: superadmin, admin, support, partner) or directly with its service role.

-- 1. More fields on the portal's payment record ------------------------------------------------------
ALTER TABLE public.mou_payment_confirmations
  ADD COLUMN IF NOT EXISTS tranche_no      integer,
  ADD COLUMN IF NOT EXISTS amount          numeric,
  ADD COLUMN IF NOT EXISTS currency        text NOT NULL DEFAULT 'SDG',
  ADD COLUMN IF NOT EXISTS recipient_name  text,
  ADD COLUMN IF NOT EXISTS status          text NOT NULL DEFAULT 'awaiting',
  ADD COLUMN IF NOT EXISTS confirmed_by    uuid REFERENCES public.users(id),
  ADD COLUMN IF NOT EXISTS confirmed_at    timestamptz,
  ADD COLUMN IF NOT EXISTS received_amount numeric,
  ADD COLUMN IF NOT EXISTS dispute_note    text,
  ADD COLUMN IF NOT EXISTS disputed_by     uuid REFERENCES public.users(id),
  ADD COLUMN IF NOT EXISTS disputed_at     timestamptz,
  ADD COLUMN IF NOT EXISTS dispute_count   integer NOT NULL DEFAULT 0;

ALTER TABLE public.mou_payment_confirmations DROP CONSTRAINT IF EXISTS mou_payment_confirmations_currency_check;
ALTER TABLE public.mou_payment_confirmations ADD CONSTRAINT mou_payment_confirmations_currency_check
  CHECK (currency IN ('SDG', 'USD'));
ALTER TABLE public.mou_payment_confirmations DROP CONSTRAINT IF EXISTS mou_payment_confirmations_status_check;
ALTER TABLE public.mou_payment_confirmations ADD CONSTRAINT mou_payment_confirmations_status_check
  CHECK (status IN ('awaiting', 'confirmed', 'disputed'));
ALTER TABLE public.mou_payment_confirmations DROP CONSTRAINT IF EXISTS mou_payment_confirmations_amounts_check;
ALTER TABLE public.mou_payment_confirmations ADD CONSTRAINT mou_payment_confirmations_amounts_check
  CHECK ((amount IS NULL OR amount > 0) AND (received_amount IS NULL OR received_amount >= 0));
ALTER TABLE public.mou_payment_confirmations DROP CONSTRAINT IF EXISTS mou_payment_confirmations_tranche_key;
ALTER TABLE public.mou_payment_confirmations ADD CONSTRAINT mou_payment_confirmations_tranche_key
  UNIQUE (mou_id, tranche_no);
CREATE INDEX IF NOT EXISTS mou_payment_conf_status_idx ON public.mou_payment_confirmations (status);

-- 2. Notifications -----------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.app_notifications (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  audience    text NOT NULL CHECK (audience IN ('user', 'portal')),
  user_id     uuid REFERENCES public.users(id) ON DELETE CASCADE,
  kind        text NOT NULL,
  project_id  uuid REFERENCES public.err_projects(id) ON DELETE CASCADE,
  ref_type    text,
  ref_id      uuid,
  payload     jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at  timestamptz NOT NULL DEFAULT now(),
  read_at     timestamptz,
  CHECK ((audience = 'user') = (user_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS app_notifications_user_idx   ON public.app_notifications (user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS app_notifications_portal_idx ON public.app_notifications (created_at DESC) WHERE audience = 'portal';
CREATE INDEX IF NOT EXISTS app_notifications_ref_idx    ON public.app_notifications (ref_type, ref_id);
ALTER TABLE public.app_notifications ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.app_notifications FROM anon, authenticated;

-- What a PC says, for notifications and lists.
CREATE OR REPLACE FUNCTION public.pc_summary(p_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  SELECT jsonb_build_object(
           'payment_id', c.id, 'tranche_no', c.tranche_no, 'amount', c.amount, 'currency', c.currency,
           'exchange_rate', c.exchange_rate, 'transfer_date', c.transfer_date, 'recipient_name', c.recipient_name,
           'status', c.status, 'received_amount', c.received_amount, 'dispute_note', c.dispute_note,
           'mou_id', m.id, 'mou_code', m.mou_code, 'partner_name', m.partner_name,
           'project_id', p.id, 'project_name', coalesce(p.project_name, p.project_objectives),
           'state', public.f2_project_state(p), 'room_name', er.name, 'room_name_ar', er.name_ar)
    FROM public.mou_payment_confirmations c
    JOIN public.mous m ON m.id = c.mou_id
    JOIN public.err_projects p ON p.id = c.project_id
    LEFT JOIN public.emergency_rooms er ON er.id = p.emergency_room_id
   WHERE c.id = p_id
$function$;

CREATE OR REPLACE FUNCTION public.pc_files(p_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'name', f.original_name, 'type', f.file_type, 'size', f.file_size)
                            ORDER BY f.uploaded_at), '[]'::jsonb)
    FROM public.mou_payment_files f WHERE f.payment_confirmation_id = p_id
$function$;

-- Notify the given officer positions of the PC's room (active accounts only).
CREATE OR REPLACE FUNCTION public.pc_notify_room(p_id uuid, p_positions text[], p_kind text, p_extra jsonb DEFAULT '{}'::jsonb)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v_room    text;
  v_project uuid;
  v_payload jsonb;
  n         integer;
BEGIN
  SELECT coalesce(p.emergency_room_id::text, p.err_id), p.id INTO v_room, v_project
    FROM public.mou_payment_confirmations c JOIN public.err_projects p ON p.id = c.project_id WHERE c.id = p_id;
  IF v_room IS NULL THEN RETURN 0; END IF;
  v_payload := public.pc_summary(p_id) || coalesce(p_extra, '{}'::jsonb);
  INSERT INTO public.app_notifications (audience, user_id, kind, project_id, ref_type, ref_id, payload)
  SELECT 'user', u.id, p_kind, v_project, 'pc', p_id, v_payload
    FROM public.users u
   WHERE u.err_id::text = v_room AND u.status = 'active' AND u.officer_position = ANY (p_positions);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $function$;

CREATE OR REPLACE FUNCTION public.pc_notify_portal(p_id uuid, p_kind text, p_extra jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO 'public' AS $function$
  INSERT INTO public.app_notifications (audience, kind, project_id, ref_type, ref_id, payload)
  SELECT 'portal', p_kind, c.project_id, 'pc', c.id, public.pc_summary(c.id) || coalesce(p_extra, '{}'::jsonb)
    FROM public.mou_payment_confirmations c WHERE c.id = p_id
$function$;

-- 3. Guard on the PC row ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.pc_before_write()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  internal boolean := coalesce(current_setting('app.pc_internal', true), '') = 'on';
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NOT EXISTS (SELECT 1 FROM public.err_projects p WHERE p.id = NEW.project_id AND p.mou_id = NEW.mou_id) THEN
      RAISE EXCEPTION 'payment_project_mismatch' USING ERRCODE = '22023',
        HINT = 'project_id must be a project of this MOU (err_projects.mou_id = mou_id).';
    END IF;
    -- one numbering per MOU: lock the MOU so two transfers added at once don't get the same number
    PERFORM 1 FROM public.mous WHERE id = NEW.mou_id FOR UPDATE;
    IF NEW.tranche_no IS NULL THEN
      SELECT coalesce(max(c.tranche_no), 0) + 1 INTO NEW.tranche_no
        FROM public.mou_payment_confirmations c WHERE c.mou_id = NEW.mou_id;
    END IF;
    IF NOT internal THEN
      NEW.status := 'awaiting';
      NEW.confirmed_by := NULL; NEW.confirmed_at := NULL;
      NEW.received_amount := NULL; NEW.dispute_note := NULL; NEW.disputed_by := NULL; NEW.disputed_at := NULL;
      NEW.dispute_count := 0;
    END IF;
    RETURN NEW;
  END IF;

  NEW.updated_at := now();
  IF internal THEN RETURN NEW; END IF;

  IF NEW.status IS DISTINCT FROM OLD.status
     OR NEW.confirmed_by IS DISTINCT FROM OLD.confirmed_by OR NEW.confirmed_at IS DISTINCT FROM OLD.confirmed_at
     OR NEW.received_amount IS DISTINCT FROM OLD.received_amount OR NEW.dispute_note IS DISTINCT FROM OLD.dispute_note
     OR NEW.disputed_by IS DISTINCT FROM OLD.disputed_by OR NEW.disputed_at IS DISTINCT FROM OLD.disputed_at
     OR NEW.dispute_count IS DISTINCT FROM OLD.dispute_count OR NEW.tranche_no IS DISTINCT FROM OLD.tranche_no THEN
    RAISE EXCEPTION 'payment_status_protected' USING ERRCODE = '42501',
      HINT = 'The status of a payment confirmation changes only through sign_document, pc_dispute and pc_reopen.';
  END IF;
  IF NEW.mou_id IS DISTINCT FROM OLD.mou_id OR NEW.project_id IS DISTINCT FROM OLD.project_id THEN
    RAISE EXCEPTION 'payment_project_locked' USING ERRCODE = '42501';
  END IF;
  IF OLD.status = 'confirmed'
     AND (NEW.amount, NEW.currency, NEW.transfer_date, NEW.recipient_name, NEW.exchange_rate, NEW.fsp_id)
         IS DISTINCT FROM (OLD.amount, OLD.currency, OLD.transfer_date, OLD.recipient_name, OLD.exchange_rate, OLD.fsp_id) THEN
    RAISE EXCEPTION 'payment_confirmed_locked' USING ERRCODE = '42501',
      HINT = 'The ERR finance officer already confirmed receiving this transfer.';
  END IF;
  -- The portal corrected a disputed transfer: back to the finance officer.
  IF OLD.status = 'disputed'
     AND (NEW.amount, NEW.currency, NEW.transfer_date, NEW.recipient_name, NEW.exchange_rate)
         IS DISTINCT FROM (OLD.amount, OLD.currency, OLD.transfer_date, OLD.recipient_name, OLD.exchange_rate) THEN
    NEW.status := 'awaiting';
  END IF;
  RETURN NEW;
END $function$;

CREATE OR REPLACE FUNCTION public.pc_after_write()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status = 'awaiting' THEN
    PERFORM public.pc_notify_room(NEW.id, public.doc_required_positions('pc'), 'payment_awaiting');
  ELSIF TG_OP = 'UPDATE' AND OLD.status = 'disputed' AND NEW.status = 'awaiting'
        AND coalesce(current_setting('app.pc_internal', true), '') <> 'on' THEN
    PERFORM public.pc_notify_room(NEW.id, public.doc_required_positions('pc'), 'payment_corrected',
                                  jsonb_build_object('previous_amount', OLD.amount));
  END IF;
  RETURN NULL;
END $function$;

DROP TRIGGER IF EXISTS pc_before_write ON public.mou_payment_confirmations;
CREATE TRIGGER pc_before_write BEFORE INSERT OR UPDATE ON public.mou_payment_confirmations
  FOR EACH ROW EXECUTE FUNCTION public.pc_before_write();
DROP TRIGGER IF EXISTS pc_after_write ON public.mou_payment_confirmations;
CREATE TRIGGER pc_after_write AFTER INSERT OR UPDATE ON public.mou_payment_confirmations
  FOR EACH ROW EXECUTE FUNCTION public.pc_after_write();

-- 4. 'pc' as a signed document (finance officer only) ---------------------------------------------------
ALTER TABLE public.document_signatures DROP CONSTRAINT IF EXISTS document_signatures_doc_type_check;
ALTER TABLE public.document_signatures ADD CONSTRAINT document_signatures_doc_type_check
  CHECK (doc_type IN ('f1', 'f3', 'f4', 'f5', 'pc'));

CREATE OR REPLACE FUNCTION public.doc_required_positions(p_doc_type text)
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO 'public' AS $function$
  SELECT CASE p_doc_type
    WHEN 'f1' THEN ARRAY['program', 'reporting', 'finance']
    WHEN 'f3' THEN ARRAY['program', 'finance']
    WHEN 'f4' THEN ARRAY['finance']
    WHEN 'f5' THEN ARRAY['reporting']
    WHEN 'pc' THEN ARRAY['finance']
    ELSE ARRAY[]::text[] END
$function$;

DROP TRIGGER IF EXISTS doc_signatures_cleanup ON public.mou_payment_confirmations;
CREATE TRIGGER doc_signatures_cleanup AFTER DELETE ON public.mou_payment_confirmations
  FOR EACH ROW EXECUTE FUNCTION public.doc_signatures_cleanup('pc');

-- 5. Signing: F3 as before, plus PC -------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sign_document(p_doc_type text, p_doc_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  me          public.users;
  v_png       text;
  m           public.mous;
  pc          public.mou_payment_confirmations;
  v_activated boolean := false;
BEGIN
  SELECT * INTO me FROM public.users WHERE id = auth.uid() AND status = 'active';
  IF me.id IS NULL THEN RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501'; END IF;
  IF p_doc_type IS NULL OR cardinality(public.doc_required_positions(p_doc_type)) = 0 THEN
    RAISE EXCEPTION 'invalid_document' USING ERRCODE = '22023';
  END IF;
  IF me.officer_position IS NULL OR NOT (me.officer_position = ANY (public.doc_required_positions(p_doc_type))) THEN
    RAISE EXCEPTION 'not_a_signer' USING ERRCODE = '42501';
  END IF;
  SELECT signature_png INTO v_png FROM public.user_signatures WHERE user_id = me.id;
  IF v_png IS NULL THEN RAISE EXCEPTION 'no_saved_signature' USING ERRCODE = '22023'; END IF;
  IF me.err_id IS NULL THEN RAISE EXCEPTION 'not_your_room' USING ERRCODE = '42501'; END IF;

  IF p_doc_type = 'f3' THEN
    SELECT * INTO m FROM public.mous WHERE id = p_doc_id FOR UPDATE;
    IF m.id IS NULL THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.err_projects p
                    WHERE p.mou_id = m.id AND coalesce(p.emergency_room_id::text, p.err_id) = me.err_id::text) THEN
      RAISE EXCEPTION 'not_your_room' USING ERRCODE = '42501';
    END IF;
    IF NOT public.f3_partner_signed(m) THEN RAISE EXCEPTION 'partner_not_signed' USING ERRCODE = '22023'; END IF;
  ELSIF p_doc_type = 'pc' THEN
    SELECT * INTO pc FROM public.mou_payment_confirmations WHERE id = p_doc_id FOR UPDATE;
    IF pc.id IS NULL THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.err_projects p
                    WHERE p.id = pc.project_id AND coalesce(p.emergency_room_id::text, p.err_id) = me.err_id::text) THEN
      RAISE EXCEPTION 'not_your_room' USING ERRCODE = '42501';
    END IF;
    IF pc.status <> 'awaiting' THEN RAISE EXCEPTION 'payment_not_awaiting' USING ERRCODE = '22023'; END IF;
    IF pc.amount IS NULL OR pc.transfer_date IS NULL THEN
      RAISE EXCEPTION 'payment_incomplete' USING ERRCODE = '22023';
    END IF;
  ELSE
    -- F1, F4 and F5 come in parts 2 and 3.
    RAISE EXCEPTION 'invalid_document' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (SELECT 1 FROM public.document_signatures
              WHERE doc_type = p_doc_type AND doc_id = p_doc_id AND officer_position = me.officer_position) THEN
    RAISE EXCEPTION 'already_signed' USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.document_signatures (doc_type, doc_id, officer_position, user_id, signer_name, room_id, signature_png)
  VALUES (p_doc_type, p_doc_id, me.officer_position, me.id, coalesce(nullif(btrim(me.display_name), ''), '—'), me.err_id, v_png);

  IF p_doc_type = 'pc' THEN
    PERFORM set_config('app.pc_internal', 'on', true);
    UPDATE public.mou_payment_confirmations
       SET status = 'confirmed', confirmed_by = me.id, confirmed_at = now()
     WHERE id = pc.id;
    PERFORM set_config('app.pc_internal', '', true);
    -- Money received: the project is being implemented. Only from the "contract stage" statuses.
    UPDATE public.err_projects
       SET status = 'active', date_transfer = coalesce(date_transfer, pc.transfer_date)
     WHERE id = pc.project_id AND status IN ('screened', 'approved');
    v_activated := FOUND;
    UPDATE public.err_projects SET date_transfer = pc.transfer_date
     WHERE id = pc.project_id AND date_transfer IS NULL;
    PERFORM public.pc_notify_portal(pc.id, 'payment_confirmed', jsonb_build_object('confirmed_by', me.display_name));
  END IF;

  INSERT INTO public.audit_logs (actor_user_id, action, target_type, target_id, old_values, new_values, metadata)
  VALUES (me.id, 'document_sign', p_doc_type, p_doc_id, NULL,
          jsonb_build_object('position', me.officer_position, 'room_id', me.err_id),
          jsonb_build_object('source', 'err_app', 'project_activated', v_activated));

  RETURN jsonb_build_object('doc_type', p_doc_type, 'doc_id', p_doc_id,
                            'signatures', public.doc_signatures(p_doc_type, p_doc_id),
                            'complete', public.doc_fully_signed(p_doc_type, p_doc_id),
                            'project_activated', v_activated);
END $function$;

-- 6. Dispute (finance officer) and reopen (portal staff) -------------------------------------------------
CREATE OR REPLACE FUNCTION public.pc_dispute(p_id uuid, p_received_amount numeric, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  me public.users;
  pc public.mou_payment_confirmations;
  v_note text := btrim(coalesce(p_note, ''));
BEGIN
  SELECT * INTO me FROM public.users WHERE id = auth.uid() AND status = 'active';
  IF me.id IS NULL THEN RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501'; END IF;
  IF me.officer_position IS NULL OR NOT (me.officer_position = ANY (public.doc_required_positions('pc'))) THEN
    RAISE EXCEPTION 'not_a_signer' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO pc FROM public.mou_payment_confirmations WHERE id = p_id FOR UPDATE;
  IF pc.id IS NULL THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  IF me.err_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.err_projects p
      WHERE p.id = pc.project_id AND coalesce(p.emergency_room_id::text, p.err_id) = me.err_id::text) THEN
    RAISE EXCEPTION 'not_your_room' USING ERRCODE = '42501';
  END IF;
  IF pc.status <> 'awaiting' THEN RAISE EXCEPTION 'payment_not_awaiting' USING ERRCODE = '22023'; END IF;
  IF length(v_note) < 3 OR length(v_note) > 2000 THEN RAISE EXCEPTION 'note_required' USING ERRCODE = '22023'; END IF;
  IF p_received_amount IS NOT NULL AND p_received_amount < 0 THEN
    RAISE EXCEPTION 'invalid_amount' USING ERRCODE = '22023';
  END IF;

  PERFORM set_config('app.pc_internal', 'on', true);
  UPDATE public.mou_payment_confirmations
     SET status = 'disputed', received_amount = p_received_amount, dispute_note = v_note,
         disputed_by = me.id, disputed_at = now(), dispute_count = dispute_count + 1
   WHERE id = pc.id;
  PERFORM set_config('app.pc_internal', '', true);

  INSERT INTO public.audit_logs (actor_user_id, action, target_type, target_id, old_values, new_values, metadata)
  VALUES (me.id, 'payment_dispute', 'pc', pc.id, jsonb_build_object('amount', pc.amount),
          jsonb_build_object('received_amount', p_received_amount, 'note', v_note), jsonb_build_object('source', 'err_app'));

  PERFORM public.pc_notify_portal(pc.id, 'payment_disputed', jsonb_build_object('disputed_by', me.display_name));
  PERFORM public.pc_notify_room(pc.id, ARRAY['program', 'finance'], 'payment_disputed',
                                jsonb_build_object('disputed_by', me.display_name));
  RETURN public.pc_summary(pc.id);
END $function$;

CREATE OR REPLACE FUNCTION public.pc_reopen(p_id uuid, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  pc public.mou_payment_confirmations;
BEGIN
  IF NOT public.guard_is_staff() THEN RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501'; END IF;
  SELECT * INTO pc FROM public.mou_payment_confirmations WHERE id = p_id FOR UPDATE;
  IF pc.id IS NULL THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  IF pc.status <> 'disputed' THEN RAISE EXCEPTION 'payment_not_disputed' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.pc_internal', 'on', true);
  UPDATE public.mou_payment_confirmations SET status = 'awaiting' WHERE id = pc.id;
  PERFORM set_config('app.pc_internal', '', true);
  INSERT INTO public.audit_logs (actor_user_id, action, target_type, target_id, old_values, new_values, metadata)
  VALUES ((SELECT u.id FROM public.users u WHERE u.id = auth.uid() OR u.auth_user_id = auth.uid() LIMIT 1),
          'payment_reopen', 'pc', pc.id, NULL, jsonb_build_object('note', p_note), jsonb_build_object('source', 'portal'));
  PERFORM public.pc_notify_room(pc.id, public.doc_required_positions('pc'), 'payment_corrected',
                                jsonb_build_object('portal_note', nullif(btrim(coalesce(p_note, '')), '')));
  RETURN public.pc_summary(pc.id);
END $function$;

-- 7. Reading -------------------------------------------------------------------------------------------
-- All transfers of one project, for anyone who may see its F3.
CREATE OR REPLACE FUNCTION public.project_payments(p_project_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  me public.users;
  p  public.err_projects;
  v_mine boolean;
BEGIN
  SELECT * INTO me FROM public.users WHERE id = auth.uid() AND status = 'active';
  IF me.id IS NULL THEN RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501'; END IF;
  SELECT * INTO p FROM public.err_projects WHERE id = p_project_id;
  IF p.id IS NULL OR NOT public.f3_can_view(p) THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  v_mine := me.err_id IS NOT NULL AND coalesce(p.emergency_room_id::text, p.err_id) = me.err_id::text
            AND me.officer_position = ANY (public.doc_required_positions('pc'));
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
             'id', c.id, 'tranche_no', c.tranche_no, 'amount', c.amount, 'currency', c.currency,
             'exchange_rate', c.exchange_rate, 'transfer_date', c.transfer_date, 'recipient_name', c.recipient_name,
             'status', c.status, 'received_amount', c.received_amount, 'dispute_note', c.dispute_note,
             'disputed_at', c.disputed_at, 'confirmed_at', c.confirmed_at, 'created_at', c.created_at,
             'mou_code', m.mou_code, 'partner_name', m.partner_name,
             'signatures', public.doc_signatures('pc', c.id), 'files', public.pc_files(c.id),
             'can_act', v_mine AND c.status = 'awaiting')
           ORDER BY c.tranche_no)
      FROM public.mou_payment_confirmations c JOIN public.mous m ON m.id = c.mou_id
     WHERE c.project_id = p.id), '[]'::jsonb);
END $function$;

-- Where a bank slip is stored, for the server to make a short-lived link; only for someone who may see the project.
CREATE OR REPLACE FUNCTION public.pc_file_path(p_file_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  f public.mou_payment_files;
  p public.err_projects;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.users WHERE id = auth.uid() AND status = 'active') THEN
    RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO f FROM public.mou_payment_files WHERE id = p_file_id;
  IF f.id IS NULL THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  SELECT pr.* INTO p FROM public.err_projects pr
    JOIN public.mou_payment_confirmations c ON c.project_id = pr.id WHERE c.id = f.payment_confirmation_id;
  IF p.id IS NULL OR NOT public.f3_can_view(p) THEN RAISE EXCEPTION 'not_found' USING ERRCODE = 'P0002'; END IF;
  RETURN jsonb_build_object('path', f.file_path, 'name', f.original_name, 'type', f.file_type);
END $function$;

-- "Waiting for my signature": F3 as before, plus the room's PCs awaiting the finance officer, and the
-- room's disputed PCs (for the program and finance officers to follow).
CREATE OR REPLACE FUNCTION public.my_signatures()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  me public.users;
  v_has boolean;
BEGIN
  SELECT * INTO me FROM public.users WHERE id = auth.uid() AND status = 'active';
  IF me.id IS NULL THEN RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501'; END IF;
  v_has := EXISTS (SELECT 1 FROM public.user_signatures WHERE user_id = me.id);
  RETURN jsonb_build_object(
    'me', jsonb_build_object('officer_position', me.officer_position, 'has_signature', v_has,
                             'room_name', (SELECT er.name FROM public.emergency_rooms er WHERE er.id = me.err_id),
                             'room_name_ar', (SELECT er.name_ar FROM public.emergency_rooms er WHERE er.id = me.err_id)),
    'queue', coalesce((
      SELECT jsonb_agg(q.item ORDER BY q.sort_date DESC NULLS LAST)
      FROM (
        (-- F3: contracts of my room the partner has signed and I haven't
        SELECT DISTINCT ON (m.id)
               jsonb_build_object('doc_type', 'f3', 'doc_id', m.id, 'project_id', p.id,
                                  'project_name', coalesce(p.project_name, p.project_objectives),
                                  'title', m.mou_code, 'partner_name', m.partner_name,
                                  'amount', m.total_amount, 'currency', p.currency,
                                  'room_name', er.name, 'room_name_ar', er.name_ar,
                                  'date', m.created_at, 'signatures', public.doc_signatures('f3', m.id)) AS item,
               m.created_at AS sort_date
          FROM public.mous m
          JOIN public.err_projects p ON p.mou_id = m.id
          LEFT JOIN public.emergency_rooms er ON er.id = p.emergency_room_id
         WHERE me.officer_position = ANY (public.doc_required_positions('f3'))
           AND me.err_id IS NOT NULL
           AND coalesce(p.emergency_room_id::text, p.err_id) = me.err_id::text
           AND public.f3_partner_signed(m)
           AND NOT EXISTS (SELECT 1 FROM public.document_signatures s
                            WHERE s.doc_type = 'f3' AND s.doc_id = m.id AND s.officer_position = me.officer_position)
         ORDER BY m.id, p.submitted_at DESC NULLS LAST)
        UNION ALL
        (-- PC: transfers to my room waiting for the finance officer
        SELECT jsonb_build_object('doc_type', 'pc', 'doc_id', c.id, 'project_id', p.id,
                                  'project_name', coalesce(p.project_name, p.project_objectives),
                                  'title', m.mou_code, 'partner_name', m.partner_name,
                                  'amount', c.amount, 'currency', c.currency, 'exchange_rate', c.exchange_rate,
                                  'tranche_no', c.tranche_no, 'transfer_date', c.transfer_date,
                                  'recipient_name', c.recipient_name, 'reopened', c.dispute_count > 0,
                                  'dispute_note', c.dispute_note, 'files', public.pc_files(c.id),
                                  'room_name', er.name, 'room_name_ar', er.name_ar,
                                  'date', c.created_at, 'signatures', '{}'::jsonb) AS item,
               c.created_at AS sort_date
          FROM public.mou_payment_confirmations c
          JOIN public.err_projects p ON p.id = c.project_id
          JOIN public.mous m ON m.id = c.mou_id
          LEFT JOIN public.emergency_rooms er ON er.id = p.emergency_room_id
         WHERE me.officer_position = ANY (public.doc_required_positions('pc'))
           AND me.err_id IS NOT NULL
           AND coalesce(p.emergency_room_id::text, p.err_id) = me.err_id::text
           AND c.status = 'awaiting')
      ) q), '[]'::jsonb),
    'disputed', coalesce((
      SELECT jsonb_agg(public.pc_summary(c.id) || jsonb_build_object('disputed_at', c.disputed_at) ORDER BY c.disputed_at DESC)
        FROM public.mou_payment_confirmations c
        JOIN public.err_projects p ON p.id = c.project_id
       WHERE me.officer_position IN ('program', 'finance')
         AND me.err_id IS NOT NULL
         AND coalesce(p.emergency_room_id::text, p.err_id) = me.err_id::text
         AND c.status = 'disputed'), '[]'::jsonb),
    'recent', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
               'doc_type', s.doc_type, 'doc_id', s.doc_id, 'signed_at', s.signed_at,
               'title', CASE s.doc_type
                          WHEN 'f3' THEN (SELECT m.mou_code FROM public.mous m WHERE m.id = s.doc_id)
                          WHEN 'pc' THEN (SELECT coalesce(m.mou_code, '') || ' · #' || c.tranche_no
                                            FROM public.mou_payment_confirmations c JOIN public.mous m ON m.id = c.mou_id
                                           WHERE c.id = s.doc_id) END,
               'project_id', CASE s.doc_type
                          WHEN 'f3' THEN (SELECT p.id FROM public.err_projects p WHERE p.mou_id = s.doc_id LIMIT 1)
                          WHEN 'pc' THEN (SELECT c.project_id FROM public.mou_payment_confirmations c WHERE c.id = s.doc_id) END,
               'project_name', CASE s.doc_type
                          WHEN 'f3' THEN (SELECT coalesce(p.project_name, p.project_objectives)
                                            FROM public.err_projects p WHERE p.mou_id = s.doc_id LIMIT 1)
                          WHEN 'pc' THEN (SELECT coalesce(p.project_name, p.project_objectives)
                                            FROM public.mou_payment_confirmations c JOIN public.err_projects p ON p.id = c.project_id
                                           WHERE c.id = s.doc_id) END)
             ORDER BY s.signed_at DESC)
      FROM (SELECT * FROM public.document_signatures WHERE user_id = me.id ORDER BY signed_at DESC LIMIT 10) s), '[]'::jsonb));
END $function$;

-- 8. Notification inboxes --------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.my_notifications()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE me uuid := auth.uid();
BEGIN
  IF me IS NULL OR NOT EXISTS (SELECT 1 FROM public.users WHERE id = me AND status = 'active') THEN
    RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501';
  END IF;
  RETURN jsonb_build_object(
    'unread', (SELECT count(*) FROM public.app_notifications WHERE user_id = me AND read_at IS NULL),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'project_id', n.project_id,
                                                           'ref_type', n.ref_type, 'ref_id', n.ref_id, 'payload', n.payload,
                                                           'created_at', n.created_at, 'read_at', n.read_at)
                                        ORDER BY n.created_at DESC)
                         FROM (SELECT * FROM public.app_notifications WHERE user_id = me
                                ORDER BY created_at DESC LIMIT 30) n), '[]'::jsonb));
END $function$;

CREATE OR REPLACE FUNCTION public.mark_my_notifications_read(p_ids uuid[] DEFAULT NULL)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE n integer;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501'; END IF;
  UPDATE public.app_notifications SET read_at = now()
   WHERE user_id = auth.uid() AND read_at IS NULL AND (p_ids IS NULL OR id = ANY (p_ids));
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $function$;

CREATE OR REPLACE FUNCTION public.portal_notifications(p_unread_only boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  IF NOT public.guard_is_staff() THEN RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'project_id', n.project_id,
                                                       'ref_type', n.ref_type, 'ref_id', n.ref_id, 'payload', n.payload,
                                                       'created_at', n.created_at, 'read_at', n.read_at)
                                    ORDER BY n.created_at DESC)
                     FROM (SELECT * FROM public.app_notifications
                            WHERE audience = 'portal' AND (NOT p_unread_only OR read_at IS NULL)
                            ORDER BY created_at DESC LIMIT 200) n), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.portal_mark_notifications_read(p_ids uuid[] DEFAULT NULL)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE n integer;
BEGIN
  IF NOT public.guard_is_staff() THEN RAISE EXCEPTION 'not_allowed' USING ERRCODE = '42501'; END IF;
  UPDATE public.app_notifications SET read_at = now()
   WHERE audience = 'portal' AND read_at IS NULL AND (p_ids IS NULL OR id = ANY (p_ids));
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $function$;

-- 9. Who may call what ----------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.pc_summary(uuid)                          FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.pc_files(uuid)                            FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.pc_notify_room(uuid, text[], text, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.pc_notify_portal(uuid, text, jsonb)       FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.pc_before_write()                         FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.pc_after_write()                          FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.pc_dispute(uuid, numeric, text)           FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.pc_reopen(uuid, text)                     FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.project_payments(uuid)                    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.pc_file_path(uuid)                        FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.my_notifications()                        FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.mark_my_notifications_read(uuid[])        FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.portal_notifications(boolean)             FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.portal_mark_notifications_read(uuid[])    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.pc_dispute(uuid, numeric, text)        TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.pc_reopen(uuid, text)                  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.project_payments(uuid)                 TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.pc_file_path(uuid)                     TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.my_notifications()                     TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_my_notifications_read(uuid[])     TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.portal_notifications(boolean)          TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.portal_mark_notifications_read(uuid[]) TO authenticated, service_role;
