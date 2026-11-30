-- Dry-run test for 20261130180000_ticket_desk.sql. Run AFTER the migration in the same transaction.
-- Always ends with RAISE EXCEPTION 'DRYRUN_RESULT …', so everything is rolled back.
DO $test$
DECLARE
  v_admin uuid := gen_random_uuid(); v_user uuid := gen_random_uuid(); v_support uuid := gen_random_uuid();
  v_t1 uuid; v_t2 uuid; r text := ''; j jsonb;
BEGIN
  INSERT INTO public.users (id, role, status, display_name) VALUES
    (v_admin, 'admin', 'active', 'TEST Admin'), (v_user, 'base_err', 'active', 'TEST Sender'), (v_support, 'support', 'active', 'TEST Support');

  -- 1. a bug ticket that tries to set its own priority/status: forced to high/open
  INSERT INTO public.feedback_tickets (user_id, ticket_type, subject, description, priority, status)
    VALUES (v_user, 'bug', 'TEST bug', 'TEST description of the bug', 'urgent', 'resolved') RETURNING id INTO v_t1;
  r := r || '1:' || (SELECT priority || '/' || status FROM public.feedback_tickets WHERE id = v_t1) || ' | ';
  r := r || '2:admin_notified=' || (SELECT count(*) FROM public.app_notifications WHERE user_id = v_admin AND kind = 'ticket_new' AND ref_id = v_t1) || ' | ';

  -- 3. non-admins (sender, support) can't open the desk
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_support)::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_support::text, true);
  BEGIN PERFORM public.admin_tickets(); r := r || '3:FAIL_support_in | ';
  EXCEPTION WHEN others THEN r := r || '3:' || SQLERRM || ' | '; END;

  -- 4. admin sees it with SLA
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
  j := public.admin_tickets();
  r := r || '4:open=' || (j->'counts'->>'open') || ' breached=' || (SELECT e->>'reply_breached' FROM jsonb_array_elements(j->'items') e WHERE e->>'id' = v_t1::text) || ' | ';

  -- 5. internal note doesn't stop the reply clock
  PERFORM public.admin_ticket_reply(v_t1, 'TEST internal note', true);
  r := r || '5:first_resp=' || coalesce((SELECT first_response_at::text FROM public.feedback_tickets WHERE id = v_t1), 'null') || ' | ';

  -- 6. a reply does; open -> in_progress; sender notified
  PERFORM public.admin_ticket_reply(v_t1, 'TEST reply to sender', false);
  r := r || '6:' || (SELECT status || ' first_resp_set=' || (first_response_at IS NOT NULL) FROM public.feedback_tickets WHERE id = v_t1)
         || ' sender_notified=' || (SELECT count(*) FROM public.app_notifications WHERE user_id = v_user AND kind = 'ticket_reply') || ' | ';

  -- 7. sender sees the reply, not the internal note
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_user)::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_user::text, true);
  j := public.my_tickets();
  r := r || '7:my_tickets=' || jsonb_array_length(j) || ' thread=' || jsonb_array_length(j->0->'thread') || ' | ';
  BEGIN PERFORM public.admin_ticket(v_t1); r := r || '7b:FAIL_sender_admin | ';
  EXCEPTION WHEN others THEN r := r || '7b:' || SQLERRM || ' | '; END;

  -- 8. admin resolves
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
  PERFORM public.admin_ticket_update(v_t1, 'resolved', NULL);
  r := r || '8:' || (SELECT status || ' resolved_set=' || (resolved_at IS NOT NULL) FROM public.feedback_tickets WHERE id = v_t1)
         || ' sender_told=' || (SELECT count(*) FROM public.app_notifications WHERE user_id = v_user AND kind = 'ticket_resolved') || ' | ';

  -- 9. sender answers: reopened, admins told
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_user)::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_user::text, true);
  PERFORM public.my_ticket_reply(v_t1, 'TEST still broken');
  r := r || '9:' || (SELECT status || ' resolved_cleared=' || (resolved_at IS NULL) FROM public.feedback_tickets WHERE id = v_t1)
         || ' admin_told=' || (SELECT count(*) FROM public.app_notifications WHERE user_id = v_admin AND kind = 'ticket_user_reply') || ' | ';

  -- 10. an old feedback ticket with no reply is overdue on the reply clock (low = 7 days)
  INSERT INTO public.feedback_tickets (user_id, ticket_type, subject, description)
    VALUES (v_user, 'feedback', 'TEST old idea', 'TEST an idea from last week') RETURNING id INTO v_t2;
  UPDATE public.feedback_tickets SET created_at = now() - interval '8 days' WHERE id = v_t2;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin)::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_admin::text, true);
  j := public.admin_tickets(NULL, NULL, NULL, true);
  r := r || '10:overdue_items=' || (SELECT count(*) FROM jsonb_array_elements(j->'items') e WHERE e->>'id' = v_t2::text)
         || ' priority=' || (SELECT priority FROM public.feedback_tickets WHERE id = v_t2)
         || ' first_in_list=' || coalesce((j->'items'->0->>'subject'), 'none') || ' | ';
  BEGIN PERFORM public.admin_ticket_update(v_t2, 'bogus', NULL); r := r || '11:FAIL_bad_status | ';
  EXCEPTION WHEN others THEN r := r || '11:' || SQLERRM || ' | '; END;
  j := public.admin_ticket(v_t1);
  r := r || '12:thread=' || jsonb_array_length(j->'thread') || ' has_description=' || (j ? 'description');

  RAISE EXCEPTION 'DRYRUN_RESULT %', r;
END $test$;
