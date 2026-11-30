-- Admins can support users (Yung, 30 Nov 2026): User Management opens for admins too, read-only, plus password
-- links. Changing roles, rooms, status, officer positions and importing stay superadmin-only (um_update_user and the
-- import functions keep um_require_superadmin).
--
-- Admins may send or copy a password link only for ERR and screening accounts (base, locality, state ERR, state
-- reps, working groups). Never for admin, superadmin, support or partner accounts: a copied link signs whoever
-- opens it into that account, so an admin could otherwise take over a superadmin.

-- Superadmin or admin; returns the caller's id
CREATE OR REPLACE FUNCTION public.um_require_support()
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  IF (SELECT role FROM public.local_me()) IS NULL
     OR (SELECT role FROM public.local_me()) NOT IN ('superadmin', 'admin') THEN
    RAISE EXCEPTION 'only_superadmin' USING ERRCODE = '42501';
  END IF;
  RETURN auth.uid();
END $function$;

-- An admin (not superadmin) may only send links to these roles
CREATE OR REPLACE FUNCTION public.um_link_allowed(p_target_role text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  SELECT (SELECT role FROM public.local_me()) = 'superadmin'
      OR coalesce(p_target_role, '') IN ('base_err', 'locality_err', 'state_err', 'state_rep', 'lcc_wg')
$function$;

CREATE OR REPLACE FUNCTION public.um_users()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  PERFORM public.um_require_support();
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
             'id', u.id, 'display_name', u.display_name, 'email', a.email,
             'role', u.role, 'status', coalesce(u.status, 'pending'),
             'err_id', u.err_id, 'room_name', er.name, 'room_name_ar', er.name_ar, 'room_type', er.type, 'err_code', er.err_code,
             'locality', s.locality, 'locality_ar', s.locality_ar, 'state', s.state_name, 'state_ar', s.state_name_ar,
             'can_see_all_states', coalesce(u.can_see_all_states, false), 'visible_states', coalesce(u.visible_states, '{}'),
             'created_at', u.created_at, 'last_sign_in_at', a.last_sign_in_at,
             'position', i.position, 'officer_position', u.officer_position, 'imported_at', i.imported_at,
             'last_link_at', i.last_link_at, 'last_link_method', i.last_link_method, 'link_count', coalesce(i.link_count, 0),
             'is_me', u.id = auth.uid(),
             'can_link', public.um_link_allowed(u.role))
           ORDER BY u.created_at DESC NULLS LAST)
    FROM public.users u
    LEFT JOIN auth.users a ON a.id = u.id
    LEFT JOIN public.um_invites i ON i.user_id = u.id
    LEFT JOIN public.emergency_rooms er ON er.id = u.err_id
    LEFT JOIN public.states s ON s.id = er.state_reference), '[]'::jsonb);
END $function$;

CREATE OR REPLACE FUNCTION public.um_link_target(p_user_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE v_status text; v_email text; v_role text;
BEGIN
  PERFORM public.um_require_support();
  SELECT coalesce(u.status, 'pending'), a.email, u.role INTO v_status, v_email, v_role
    FROM public.users u JOIN auth.users a ON a.id = u.id WHERE u.id = p_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'user_not_found' USING ERRCODE = 'P0002'; END IF;
  IF NOT public.um_link_allowed(v_role) THEN RAISE EXCEPTION 'only_superadmin' USING ERRCODE = '42501'; END IF;
  IF v_status <> 'active' THEN RAISE EXCEPTION 'user_not_active' USING ERRCODE = '22023'; END IF;
  RETURN jsonb_build_object('email', v_email);
END $function$;

CREATE OR REPLACE FUNCTION public.um_link_sent(p_user_id uuid, p_method text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE actor uuid := public.um_require_support(); v_email text; v_role text; v_row public.um_invites;
BEGIN
  IF p_method NOT IN ('email', 'copy') THEN RAISE EXCEPTION 'invalid_changes' USING ERRCODE = '22023'; END IF;
  SELECT a.email, u.role INTO v_email, v_role FROM public.users u JOIN auth.users a ON a.id = u.id WHERE u.id = p_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'user_not_found' USING ERRCODE = 'P0002'; END IF;
  IF NOT public.um_link_allowed(v_role) THEN RAISE EXCEPTION 'only_superadmin' USING ERRCODE = '42501'; END IF;

  INSERT INTO public.um_invites (user_id, email, last_link_at, last_link_method, link_count)
  VALUES (p_user_id, lower(v_email), now(), p_method, 1)
  ON CONFLICT (user_id) DO UPDATE
     SET last_link_at = now(), last_link_method = p_method, link_count = public.um_invites.link_count + 1
  RETURNING * INTO v_row;

  INSERT INTO public.audit_logs (actor_user_id, action, target_type, target_id, old_values, new_values, metadata)
  VALUES (actor, 'password_link', 'user', p_user_id, NULL, jsonb_build_object('method', p_method),
          jsonb_build_object('source', 'err_app_user_management'));

  RETURN jsonb_build_object('last_link_at', v_row.last_link_at, 'last_link_method', v_row.last_link_method, 'link_count', v_row.link_count);
END $function$;

REVOKE ALL ON FUNCTION public.um_require_support() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.um_link_allowed(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.um_require_support() TO authenticated, service_role;
