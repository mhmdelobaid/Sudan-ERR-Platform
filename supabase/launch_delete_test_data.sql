-- Launch: delete the test data from the launch database (ygjwdoptcegapipnukgh)
-- Written 28 Nov 2026. Run in the SQL editor (or via the Supabase tool) as one statement.
--
--   dry_run = true   -> does everything, prints the before/after counts, then throws an error so
--                       NOTHING is kept. Safe to run any time.
--   dry_run = false  -> keeps the changes. Only after Yung has approved the dry-run result,
--                       and only after a backup exists.
--
--   with_reference   -> also delete the test donors, partners, funding cycles, grant calls and
--                       their allocations (all named "Test"/"(TEST)" on 28 Nov).
--   drop_backup      -> also drop the schema backup_other_app_20260930 (website leftovers).
--
-- Test data is recognised with the same rules as checks/launch_test_data.sql. Kept on purpose:
-- non-test logins (Yung's superadmin and any other real email), Yung's saved signature,
-- the working groups "Direct Fund" and "Sudan Humanitarian Fund" with their states,
-- states/localities, planned activities, expense categories.
-- Storage files (bucket "images") are NOT touched here: delete them in the Storage page.

DO $cleanup$
DECLARE
  dry_run        boolean := true;
  with_reference boolean := true;
  drop_backup    boolean := true;
  drop_empty     boolean := true;
  empty_tables   text[] := ARRAY['activities_merged','activities_raw_import','aid_clusters','allocations_by_date','allocations_by_decision','app_feedback','approved_beneficiaries','compliance_screening_events','compliance_screenings','cycle_grant_inclusions','cycle_tranches','distribution_decision_maker','distribution_decision_master_sheet_1','distribution_restriction_options','donor_forecasts','donor_users','donors_grid_view','err_import_staging','flow_oversight_options','fsps','fund_request_decisions','fund_request_grid_view_2','fund_requests','grant_ids','grant_project_commitment_ledger','grant_table_audit','grants_grid_view','historical_financial_reports','lohub_historical_2024_25','n8n_user_context','ops_partners','partners_grid_view','project_activities','project_activity_expenses','project_grant_history','role_permission_defaults','rollup_cache','transfer_segment_partner_grouping_1','transfer_segments','user_permission_overrides','wrappers_fdw_stats'];
  t              text;
  n              bigint;
  dropped        text[] := '{}';
  before_counts  jsonb;
  after_counts   jsonb;
  kept           jsonb;
BEGIN
  -- ---------- what counts as test ----------
  CREATE TEMP TABLE t_logins ON COMMIT DROP AS
    SELECT id FROM auth.users
     WHERE email ILIKE '%@err.test' OR email ILIKE '%@err.local'
        OR email ILIKE '%@example.org' OR email ILIKE '%@example.com';
  CREATE TEMP TABLE t_users ON COMMIT DROP AS
    SELECT id FROM public.users
     WHERE id IN (SELECT id FROM t_logins) OR auth_user_id IN (SELECT id FROM t_logins);
  CREATE TEMP TABLE t_rooms ON COMMIT DROP AS
    SELECT id FROM public.emergency_rooms
     WHERE name ILIKE '%(TEST)%' OR coalesce(name_ar, '') LIKE '%تجريبي%'
        OR coalesce(err_code, '') ILIKE 'TEST-%' OR coalesce(err_code, '') ~* '-T2?$';
  CREATE TEMP TABLE t_projects ON COMMIT DROP AS
    SELECT p.id FROM public.err_projects p
     WHERE coalesce(p.project_name, '') ~* '(تجريبي|\(TEST\)|\mtest\M)'
        OR coalesce(p.project_objectives, '') LIKE '%تجريبي%'
        OR p.emergency_room_id IN (SELECT id FROM t_rooms)
        OR p.err_id IN (SELECT id::text FROM t_rooms);
  CREATE TEMP TABLE t_mous ON COMMIT DROP AS
    SELECT id FROM public.mous
     WHERE coalesce(partner_name, '') ILIKE '%test%' OR coalesce(mou_code, '') ILIKE '%TPO%';
  CREATE TEMP TABLE t_summaries ON COMMIT DROP AS
    SELECT id FROM public.err_summary WHERE project_id IN (SELECT id FROM t_projects);
  CREATE TEMP TABLE t_expenses ON COMMIT DROP AS
    SELECT expense_id AS id FROM public.err_expense
     WHERE project_id IN (SELECT id FROM t_projects) OR summary_id IN (SELECT id FROM t_summaries);
  CREATE TEMP TABLE t_reports ON COMMIT DROP AS
    SELECT id FROM public.err_program_report WHERE project_id IN (SELECT id FROM t_projects);
  CREATE TEMP TABLE t_feedback ON COMMIT DROP AS
    SELECT id FROM public.project_feedback WHERE project_id IN (SELECT id FROM t_projects);

  SELECT jsonb_build_object(
    'logins', (SELECT count(*) FROM auth.users), 'users', (SELECT count(*) FROM public.users),
    'rooms', (SELECT count(*) FROM public.emergency_rooms), 'projects', (SELECT count(*) FROM public.err_projects),
    'f4', (SELECT count(*) FROM public.err_summary), 'f4_expenses', (SELECT count(*) FROM public.err_expense),
    'f5', (SELECT count(*) FROM public.err_program_report), 'f5_reach', (SELECT count(*) FROM public.err_program_reach),
    'mous', (SELECT count(*) FROM public.mous), 'payments', (SELECT count(*) FROM public.mou_payment_confirmations),
    'project_donors', (SELECT count(*) FROM public.project_donors), 'project_partners', (SELECT count(*) FROM public.project_partners),
    'working_groups', (SELECT count(*) FROM public.working_groups), 'audit_logs', (SELECT count(*) FROM public.audit_logs),
    'donors', (SELECT count(*) FROM public.donors), 'partners', (SELECT count(*) FROM public.partners),
    'funding_cycles', (SELECT count(*) FROM public.funding_cycles), 'cycle_allocations', (SELECT count(*) FROM public.cycle_state_allocations),
    'grant_calls', (SELECT count(*) FROM public.grant_calls), 'grant_serials', (SELECT count(*) FROM public.grant_serials),
    'backup_schema_tables', (SELECT count(*) FROM pg_tables WHERE schemaname = 'backup_other_app_20260930'))
  INTO before_counts;

  -- ---------- 1. detach real rows from test rooms/users ----------
  UPDATE public.users SET err_id = NULL
   WHERE id NOT IN (SELECT id FROM t_users) AND err_id IN (SELECT id FROM t_rooms);
  UPDATE public.working_groups       SET created_by = NULL WHERE created_by IN (SELECT id FROM t_users);
  UPDATE public.working_group_states SET added_by   = NULL WHERE added_by   IN (SELECT id FROM t_users);
  UPDATE public.working_group_members SET added_by  = NULL WHERE added_by   IN (SELECT id FROM t_users);
  UPDATE public.funding_cycles       SET created_by = NULL WHERE created_by IN (SELECT id FROM t_users);
  UPDATE public.cycle_state_allocations SET created_by = NULL WHERE created_by IN (SELECT id FROM t_users);
  UPDATE public.err_projects SET current_feedback_id = NULL, mou_id = NULL WHERE id IN (SELECT id FROM t_projects);

  -- ---------- 2. everything hanging off the test projects ----------
  DELETE FROM public.f2_decisions      WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.f2_votes          WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.lcc_reviews       WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.f1_locality_acks  WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.project_comments  WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.project_working_groups WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.file_uploads      WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.project_feedback_fields WHERE feedback_id IN (SELECT id FROM t_feedback);
  DELETE FROM public.project_feedback  WHERE id IN (SELECT id FROM t_feedback);

  DELETE FROM public.err_expense_receipts WHERE expense_id IN (SELECT id FROM t_expenses);
  DELETE FROM public.receipts             WHERE expense_id IN (SELECT id FROM t_expenses);
  DELETE FROM public.err_expense          WHERE expense_id IN (SELECT id FROM t_expenses);
  DELETE FROM public.err_summary_attachments WHERE summary_id IN (SELECT id FROM t_summaries);
  DELETE FROM public.err_summary          WHERE id IN (SELECT id FROM t_summaries);

  DELETE FROM public.err_program_files  WHERE report_id IN (SELECT id FROM t_reports);
  DELETE FROM public.err_program_reach  WHERE report_id IN (SELECT id FROM t_reports);
  DELETE FROM public.err_program_report WHERE id IN (SELECT id FROM t_reports);

  DELETE FROM public.err_project_documents       WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.compliance_screening_events WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.compliance_screenings       WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.project_activity_expenses
   WHERE project_activity_id IN (SELECT id FROM public.project_activities WHERE project_id IN (SELECT id FROM t_projects));
  DELETE FROM public.project_activities      WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.project_donors          WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.project_partners        WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.project_grant_history   WHERE project_id IN (SELECT id FROM t_projects);
  DELETE FROM public.grant_project_commitment_ledger WHERE workplan_id IN (SELECT id FROM t_projects);

  DELETE FROM public.mou_payment_files
   WHERE payment_confirmation_id IN (SELECT id FROM public.mou_payment_confirmations
                                      WHERE project_id IN (SELECT id FROM t_projects) OR mou_id IN (SELECT id FROM t_mous));
  DELETE FROM public.mou_payment_confirmations
   WHERE project_id IN (SELECT id FROM t_projects) OR mou_id IN (SELECT id FROM t_mous);
  DELETE FROM public.document_signatures
   WHERE room_id IN (SELECT id FROM t_rooms) OR user_id IN (SELECT id FROM t_users);

  -- ---------- 3. the projects, MOUs, test working group ----------
  DELETE FROM public.err_projects   WHERE id IN (SELECT id FROM t_projects);
  DELETE FROM public.mous           WHERE id IN (SELECT id FROM t_mous);
  DELETE FROM public.working_groups WHERE coalesce(name_en, '') ILIKE '%test%' OR coalesce(name_ar, '') LIKE '%تجريبي%';

  -- ---------- 4. test users, then rooms ----------
  DELETE FROM public.audit_logs           WHERE actor_user_id IN (SELECT id FROM t_users);
  DELETE FROM public.feedback_tickets     WHERE user_id IN (SELECT id FROM t_users);
  DELETE FROM public.approved_beneficiaries WHERE created_by IN (SELECT id FROM t_users);
  DELETE FROM public.state_locality_reviews WHERE flagged_by IN (SELECT id FROM t_users) OR cleared_by IN (SELECT id FROM t_users);
  DELETE FROM public.role_permission_defaults WHERE updated_by IN (SELECT id FROM t_users);
  DELETE FROM public.user_permission_overrides WHERE user_id IN (SELECT id FROM t_users);
  DELETE FROM public.cycle_grant_inclusions WHERE created_by IN (SELECT id FROM t_users);
  DELETE FROM public.users           WHERE id IN (SELECT id FROM t_users);   -- cascades invites, signatures, wg members
  DELETE FROM public.emergency_rooms WHERE id IN (SELECT id FROM t_rooms);

  -- ---------- 5. test reference data (optional) ----------
  IF with_reference THEN
    CREATE TEMP TABLE t_cycles ON COMMIT DROP AS
      SELECT id FROM public.funding_cycles WHERE name ~* '\mtest\M';
    CREATE TEMP TABLE t_calls ON COMMIT DROP AS
      SELECT id FROM public.grant_calls WHERE name ~* '\mtest\M';
    DELETE FROM public.grant_workplan_seq WHERE funding_cycle_id IN (SELECT id FROM t_cycles)
       OR grant_serial IN (SELECT grant_serial FROM public.grant_serials
                            WHERE funding_cycle_id IN (SELECT id FROM t_cycles) OR grant_call_id IN (SELECT id FROM t_calls));
    DELETE FROM public.grant_serials WHERE funding_cycle_id IN (SELECT id FROM t_cycles) OR grant_call_id IN (SELECT id FROM t_calls);
    DELETE FROM public.cycle_grant_inclusions WHERE cycle_id IN (SELECT id FROM t_cycles) OR grant_call_id IN (SELECT id FROM t_calls);
    DELETE FROM public.cycle_tranches WHERE cycle_id IN (SELECT id FROM t_cycles);
    DELETE FROM public.cycle_state_allocations WHERE cycle_id IN (SELECT id FROM t_cycles);
    DELETE FROM public.funding_cycles WHERE id IN (SELECT id FROM t_cycles);
    DELETE FROM public.grant_call_state_allocations WHERE grant_call_id IN (SELECT id FROM t_calls);
    DELETE FROM public.grant_calls WHERE id IN (SELECT id FROM t_calls);
    DELETE FROM public.donors   WHERE name ~* '\mtest\M';
    DELETE FROM public.partners WHERE name ~* '\mtest\M';
  END IF;

  -- ---------- 6. test logins ----------
  DELETE FROM auth.users WHERE id IN (SELECT id FROM t_logins);

  -- ---------- 7. website leftovers (optional) ----------
  IF drop_backup THEN
    EXECUTE 'DROP SCHEMA IF EXISTS backup_other_app_20260930 CASCADE';
  END IF;

  -- ---------- 8. unused empty tables (optional) ----------
  -- 41 tables (portal/MAG era) that no app code reads or writes. Kept on purpose because the app
  -- uses them: receipts, sectors, grant_segments. A table is only dropped if it is still empty.
  -- CASCADE removes the foreign-key constraints pointing at them (the columns stay) and their rules.
  IF drop_empty THEN
    FOREACH t IN ARRAY empty_tables LOOP
      IF to_regclass('public.' || t) IS NOT NULL THEN
        EXECUTE format('SELECT count(*) FROM public.%I', t) INTO n;
        IF n = 0 THEN
          EXECUTE format('DROP TABLE public.%I CASCADE', t);
          dropped := dropped || t;
        ELSE
          RAISE EXCEPTION 'Table % is not empty (% rows), stopping.', t, n;
        END IF;
      END IF;
    END LOOP;
  END IF;

  SELECT jsonb_build_object(
    'logins', (SELECT count(*) FROM auth.users), 'users', (SELECT count(*) FROM public.users),
    'rooms', (SELECT count(*) FROM public.emergency_rooms), 'projects', (SELECT count(*) FROM public.err_projects),
    'f4', (SELECT count(*) FROM public.err_summary), 'f4_expenses', (SELECT count(*) FROM public.err_expense),
    'f5', (SELECT count(*) FROM public.err_program_report), 'f5_reach', (SELECT count(*) FROM public.err_program_reach),
    'mous', (SELECT count(*) FROM public.mous), 'payments', (SELECT count(*) FROM public.mou_payment_confirmations),
    'project_donors', (SELECT count(*) FROM public.project_donors), 'project_partners', (SELECT count(*) FROM public.project_partners),
    'working_groups', (SELECT count(*) FROM public.working_groups), 'audit_logs', (SELECT count(*) FROM public.audit_logs),
    'donors', (SELECT count(*) FROM public.donors), 'partners', (SELECT count(*) FROM public.partners),
    'funding_cycles', (SELECT count(*) FROM public.funding_cycles), 'cycle_allocations', (SELECT count(*) FROM public.cycle_state_allocations),
    'grant_calls', (SELECT count(*) FROM public.grant_calls), 'grant_serials', (SELECT count(*) FROM public.grant_serials),
    'backup_schema_tables', (SELECT count(*) FROM pg_tables WHERE schemaname = 'backup_other_app_20260930'))
  INTO after_counts;

  SELECT jsonb_build_object(
    'logins_left', (SELECT jsonb_agg(email ORDER BY email) FROM auth.users),
    'users_left', (SELECT jsonb_agg(jsonb_build_object('role', role, 'name', display_name, 'room', err_id)) FROM public.users),
    'signatures_left', (SELECT count(*) FROM public.user_signatures),
    'working_groups_left', (SELECT jsonb_agg(name_en) FROM public.working_groups),
    'wg_states_left', (SELECT count(*) FROM public.working_group_states),
    'states', (SELECT count(*) FROM public.states), 'activities', (SELECT count(*) FROM public.planned_activities),
    'expense_categories', (SELECT count(*) FROM public.expense_categories),
    'tables_dropped', coalesce(array_length(dropped, 1), 0),
    'public_tables_left', (SELECT count(*) FROM pg_tables WHERE schemaname = 'public'),
    'kept_used_tables', (SELECT jsonb_agg(tablename) FROM pg_tables WHERE schemaname = 'public' AND tablename IN ('receipts','sectors','grant_segments')))
  INTO kept;

  IF dry_run THEN
    RAISE EXCEPTION 'DRY RUN, nothing kept. before=% after=% kept=%', before_counts, after_counts, kept;
  ELSE
    RAISE NOTICE 'DONE. before=% after=% kept=%', before_counts, after_counts, kept;
  END IF;
END
$cleanup$;
