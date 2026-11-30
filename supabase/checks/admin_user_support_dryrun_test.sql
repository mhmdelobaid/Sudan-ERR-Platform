-- Dry-run test for 20261130190000_admin_user_support.sql (run after it, in one transaction; always rolls back).
DO $t$
DECLARE r text := ''; j jsonb;
        v_admin uuid := gen_random_uuid(); v_rep uuid := gen_random_uuid(); v_sup uuid := gen_random_uuid();
        v_superadmin uuid := (SELECT id FROM public.users WHERE role = 'superadmin' AND status = 'active' LIMIT 1);
        v_real_admin uuid := (SELECT u.id FROM public.users u JOIN auth.users a ON a.id = u.id WHERE u.role = 'admin' AND u.status = 'active' LIMIT 1);
        v_room uuid := (SELECT id FROM public.emergency_rooms WHERE type = 'state' LIMIT 1);
BEGIN
  INSERT INTO users (id, role, status, display_name) VALUES (v_admin, 'admin', 'active', 'TEST adm'), (v_sup, 'support', 'active', 'TEST sup');
  INSERT INTO users (id, role, status, display_name, err_id) VALUES (v_rep, 'state_rep', 'active', 'TEST rep', v_room);
  PERFORM set_config('request.jwt.claim.sub', v_sup::text, true);
  BEGIN PERFORM um_users(); r := r || '1:FAIL_support | '; EXCEPTION WHEN others THEN r := r || '1:' || SQLERRM || ' | '; END;
  PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
  j := um_users();
  r := r || '2:rep_touch=' || (SELECT e->>'can_touch' FROM jsonb_array_elements(j) e WHERE e->>'id' = v_rep::text)
       || ' super_touch=' || (SELECT e->>'can_touch' FROM jsonb_array_elements(j) e WHERE e->>'role' = 'superadmin' LIMIT 1) || ' | ';
  r := r || '3:admin_suspends_rep=' || (um_update_user(v_rep, '{"status":"suspended"}'::jsonb)->>'status') || ' | ';
  BEGIN PERFORM um_update_user(v_superadmin, '{"display_name":"x"}'::jsonb); r := r || '4:FAIL_edit_super | ';
  EXCEPTION WHEN others THEN r := r || '4:' || SQLERRM || ' | '; END;
  BEGIN PERFORM um_update_user(v_rep, '{"role":"superadmin"}'::jsonb); r := r || '5:FAIL_promote | ';
  EXCEPTION WHEN others THEN r := r || '5:' || SQLERRM || ' | '; END;
  BEGIN PERFORM um_link_target(v_superadmin); r := r || '6:FAIL_link_super | ';
  EXCEPTION WHEN others THEN r := r || '6:' || SQLERRM || ' | '; END;
  r := r || '7:admin_links_admin=' || coalesce(um_link_target(v_real_admin)->>'email', 'none') || ' | ';
  r := r || '7b:admin_makes_admin=' || (um_update_user(v_rep, '{"role":"admin"}'::jsonb)->>'role') || ' | ';
  PERFORM set_config('request.jwt.claim.sub', v_superadmin::text, true);
  r := r || '8:super_edits_admin=' || (um_update_user(v_admin, '{"display_name":"TEST adm 2"}'::jsonb)->>'display_name');
  RAISE EXCEPTION 'DRYRUN_RESULT %', r;
END $t$;
