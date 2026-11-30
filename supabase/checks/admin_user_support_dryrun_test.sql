-- Dry-run test for 20261130190000_admin_user_support.sql (run after it, in one transaction; always rolls back).
-- Result on 30 Nov 2026: 1:only_superadmin | 2:users=5 rep_can_link=true superadmin_can_link=false | 3:only_superadmin
--                        | 4:only_superadmin | 5:super_link_admin=<the admin's email>
DO $t$
DECLARE r text := ''; j jsonb; v_admin uuid := gen_random_uuid(); v_base uuid := gen_random_uuid(); v_sup uuid := gen_random_uuid();
        v_superadmin uuid := (SELECT id FROM public.users WHERE role = 'superadmin' AND status = 'active' LIMIT 1);
        v_real_admin uuid := (SELECT u.id FROM public.users u JOIN auth.users a ON a.id = u.id WHERE u.role = 'admin' AND u.status = 'active' LIMIT 1);
BEGIN
  INSERT INTO users (id, role, status, display_name) VALUES (v_admin, 'admin', 'active', 'TEST adm'), (v_sup, 'support', 'active', 'TEST sup');
  INSERT INTO users (id, role, status, display_name) VALUES (v_base, 'state_rep', 'active', 'TEST rep');
  -- 1. support can't open User Management
  PERFORM set_config('request.jwt.claim.sub', v_sup::text, true);
  BEGIN PERFORM um_users(); r := r || '1:FAIL_support | '; EXCEPTION WHEN others THEN r := r || '1:' || SQLERRM || ' | '; END;
  -- 2. admin sees everyone; may link a rep, not a superadmin
  PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
  j := um_users();
  r := r || '2:users=' || jsonb_array_length(j)
       || ' rep_can_link=' || (SELECT e->>'can_link' FROM jsonb_array_elements(j) e WHERE e->>'id' = v_base::text)
       || ' superadmin_can_link=' || (SELECT e->>'can_link' FROM jsonb_array_elements(j) e WHERE e->>'role' = 'superadmin' LIMIT 1) || ' | ';
  -- 3. admin can't get a link for the superadmin
  BEGIN PERFORM um_link_target(v_superadmin); r := r || '3:FAIL_admin_links_superadmin | ';
  EXCEPTION WHEN others THEN r := r || '3:' || SQLERRM || ' | '; END;
  -- 4. admin can't change accounts
  BEGIN PERFORM um_update_user(v_base, '{"status":"suspended"}'::jsonb); r := r || '4:FAIL_admin_edits | ';
  EXCEPTION WHEN others THEN r := r || '4:' || SQLERRM || ' | '; END;
  -- 5. superadmin still links anyone
  PERFORM set_config('request.jwt.claim.sub', v_superadmin::text, true);
  r := r || '5:super_link_admin=' || coalesce(um_link_target(v_real_admin)->>'email', 'none');
  RAISE EXCEPTION 'DRYRUN_RESULT %', r;
END $t$;
