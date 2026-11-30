-- Admins get the whole User Management page (Yung, 30 Nov 2026): look up, edit role / room / status / name /
-- visible states / officer position, activate, suspend, import lists, and send password links — like a superadmin.
--
-- One guard so an admin can never take over or lock out a superadmin: an admin can't edit a superadmin account,
-- can't make anyone a superadmin, and can't send or copy a password link for a superadmin account (a copied link
-- signs whoever opens it into that account). Import never creates admins or superadmins (um_import_role_problem).

-- um_require_superadmin now lets admins in too (the name stays: six functions call it). Error code unchanged.
CREATE OR REPLACE FUNCTION public.um_require_superadmin()
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  IF (SELECT role FROM public.local_me()) IS NULL
     OR (SELECT role FROM public.local_me()) NOT IN ('superadmin', 'admin') THEN
    RAISE EXCEPTION 'only_superadmin' USING ERRCODE = '42501';
  END IF;
  RETURN auth.uid();
END $function$;

CREATE OR REPLACE FUNCTION public.um_is_super()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  SELECT coalesce((SELECT role FROM public.local_me()) = 'superadmin', false)
$function$;

-- May the caller act on (edit, link) an account with this role?
CREATE OR REPLACE FUNCTION public.um_can_touch(p_target_role text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
  SELECT public.um_is_super() OR coalesce(p_target_role, '') <> 'superadmin'
$function$;

CREATE OR REPLACE FUNCTION public.um_users()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$
BEGIN
  PERFORM public.um_require_superadmin();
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
             'can_touch', public.um_can_touch(u.role))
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
  PERFORM public.um_require_superadmin();
  SELECT coalesce(u.status, 'pending'), a.email, u.role INTO v_status, v_email, v_role
    FROM public.users u JOIN auth.users a ON a.id = u.id WHERE u.id = p_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'user_not_found' USING ERRCODE = 'P0002'; END IF;
  IF NOT public.um_can_touch(v_role) THEN RAISE EXCEPTION 'superadmin_only' USING ERRCODE = '42501'; END IF;
  IF v_status <> 'active' THEN RAISE EXCEPTION 'user_not_active' USING ERRCODE = '22023'; END IF;
  RETURN jsonb_build_object('email', v_email);
END $function$;

CREATE OR REPLACE FUNCTION public.um_link_sent(p_user_id uuid, p_method text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE actor uuid := public.um_require_superadmin(); v_email text; v_role text; v_row public.um_invites;
BEGIN
  IF p_method NOT IN ('email', 'copy') THEN RAISE EXCEPTION 'invalid_changes' USING ERRCODE = '22023'; END IF;
  SELECT a.email, u.role INTO v_email, v_role FROM public.users u JOIN auth.users a ON a.id = u.id WHERE u.id = p_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'user_not_found' USING ERRCODE = 'P0002'; END IF;
  IF NOT public.um_can_touch(v_role) THEN RAISE EXCEPTION 'superadmin_only' USING ERRCODE = '42501'; END IF;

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

CREATE OR REPLACE FUNCTION public.um_update_user(p_user_id uuid, p_changes jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  actor   uuid := public.um_require_superadmin();
  old_u   public.users;
  new_u   public.users;
  v_role  text;
  v_room  uuid;
  v_type  text;
  bad_key text;
BEGIN
  SELECT * INTO old_u FROM public.users WHERE id = p_user_id FOR UPDATE;
  IF old_u.id IS NULL THEN
    RAISE EXCEPTION 'user_not_found' USING ERRCODE = 'P0002';
  END IF;
  IF jsonb_typeof(p_changes) <> 'object' THEN
    RAISE EXCEPTION 'invalid_changes' USING ERRCODE = '22023';
  END IF;
  SELECT k INTO bad_key FROM jsonb_object_keys(p_changes) k
   WHERE k NOT IN ('role','status','err_id','display_name','can_see_all_states','visible_states','officer_position') LIMIT 1;
  IF bad_key IS NOT NULL THEN
    RAISE EXCEPTION 'invalid_changes' USING ERRCODE = '22023', DETAIL = bad_key;
  END IF;
  -- Nobody locks themselves out
  IF p_user_id = actor AND (p_changes ? 'role' OR p_changes ? 'status') THEN
    RAISE EXCEPTION 'cannot_change_self' USING ERRCODE = '42501';
  END IF;

  v_role := coalesce(p_changes->>'role', old_u.role);
  -- An admin can't edit a superadmin or make anyone a superadmin
  IF NOT public.um_is_super() AND (old_u.role = 'superadmin' OR v_role = 'superadmin') THEN
    RAISE EXCEPTION 'superadmin_only' USING ERRCODE = '42501';
  END IF;
  IF v_role NOT IN ('base_err','locality_err','state_err','state_rep','lcc_wg','support','admin','superadmin','partner') THEN
    RAISE EXCEPTION 'invalid_role' USING ERRCODE = '22023';
  END IF;
  IF p_changes ? 'status' AND (p_changes->>'status') NOT IN ('pending','active','suspended') THEN
    RAISE EXCEPTION 'invalid_status' USING ERRCODE = '22023';
  END IF;

  v_room := CASE WHEN p_changes ? 'err_id' THEN nullif(p_changes->>'err_id', '')::uuid ELSE old_u.err_id END;
  IF v_room IS NOT NULL THEN
    SELECT type INTO v_type FROM public.emergency_rooms WHERE id = v_room;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'room_not_found' USING ERRCODE = 'P0002';
    END IF;
  END IF;
  IF p_changes ? 'role' OR p_changes ? 'err_id' THEN
    IF v_role IN ('base_err','locality_err','state_err','state_rep') AND v_room IS NULL THEN
      RAISE EXCEPTION 'room_required' USING ERRCODE = '22023';
    END IF;
    IF (v_role = 'base_err' AND v_type <> 'base')
       OR (v_role = 'locality_err' AND v_type <> 'locality')
       OR (v_role = 'state_err' AND v_type <> 'state') THEN
      RAISE EXCEPTION 'room_type_mismatch' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF nullif(p_changes->>'officer_position', '') IS NOT NULL
     AND (p_changes->>'officer_position') NOT IN ('program','finance','reporting') THEN
    RAISE EXCEPTION 'invalid_position' USING ERRCODE = '22023';
  END IF;

  UPDATE public.users SET
    role               = v_role,
    status             = CASE WHEN p_changes ? 'status' THEN p_changes->>'status' ELSE status END,
    err_id             = v_room,
    display_name       = CASE WHEN p_changes ? 'display_name' THEN nullif(btrim(p_changes->>'display_name'), '') ELSE display_name END,
    can_see_all_states = CASE WHEN p_changes ? 'can_see_all_states' THEN (p_changes->>'can_see_all_states')::boolean ELSE can_see_all_states END,
    visible_states     = CASE WHEN p_changes ? 'visible_states'
                              THEN ARRAY(SELECT jsonb_array_elements_text(p_changes->'visible_states')) ELSE visible_states END,
    officer_position   = CASE WHEN p_changes ? 'officer_position' THEN nullif(p_changes->>'officer_position', '') ELSE officer_position END,
    updated_at         = now()
  WHERE id = p_user_id
  RETURNING * INTO new_u;

  INSERT INTO public.audit_logs (actor_user_id, action, target_type, target_id, old_values, new_values, metadata)
  VALUES (actor, 'user_update', 'user', p_user_id,
          jsonb_build_object('role', old_u.role, 'status', old_u.status, 'err_id', old_u.err_id, 'display_name', old_u.display_name,
                             'can_see_all_states', old_u.can_see_all_states, 'visible_states', old_u.visible_states, 'officer_position', old_u.officer_position),
          jsonb_build_object('role', new_u.role, 'status', new_u.status, 'err_id', new_u.err_id, 'display_name', new_u.display_name,
                             'can_see_all_states', new_u.can_see_all_states, 'visible_states', new_u.visible_states, 'officer_position', new_u.officer_position),
          jsonb_build_object('source', 'err_app_user_management'));

  RETURN jsonb_build_object('id', new_u.id, 'role', new_u.role, 'status', new_u.status, 'err_id', new_u.err_id,
                            'display_name', new_u.display_name, 'can_see_all_states', new_u.can_see_all_states,
                            'visible_states', new_u.visible_states, 'officer_position', new_u.officer_position);
END $function$;

REVOKE ALL ON FUNCTION public.um_is_super() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.um_can_touch(text) FROM PUBLIC, anon, authenticated;
