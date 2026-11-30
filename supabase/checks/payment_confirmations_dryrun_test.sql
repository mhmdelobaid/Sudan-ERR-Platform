-- Dry-run test for 20261130090000_payment_confirmations.sql. Run AFTER the migration in the same transaction.
-- It always ends with RAISE EXCEPTION 'DRYRUN_RESULT …', so everything (migration + test data) is rolled back.
DO $test$
DECLARE
  v_room uuid;
  v_fin  uuid := gen_random_uuid();
  v_prog uuid := gen_random_uuid();
  v_proj uuid := gen_random_uuid();
  v_mou  uuid := gen_random_uuid();
  v_pc1  uuid; v_pc2 uuid;
  r text := ''; j jsonb; s text;
  png text := 'data:image/png;base64,' || repeat('A', 300);
BEGIN
  INSERT INTO public.emergency_rooms (name, type, status) VALUES ('TEST PC room', 'base', 'active') RETURNING id INTO v_room;
  INSERT INTO public.users (id, role, status, err_id, display_name, officer_position) VALUES
    (v_fin,  'base_err', 'active', v_room, 'Test Finance', 'finance'),
    (v_prog, 'base_err', 'active', v_room, 'Test Program', 'program');
  INSERT INTO public.user_signatures (user_id, signature_png) VALUES (v_fin, png), (v_prog, png);
  INSERT INTO public.mous (id, mou_code, partner_name, err_name, total_amount, signatures)
    VALUES (v_mou, 'TEST-PC-1', 'Localization Hub', 'TEST PC room', 100000, '{"partner":"signed"}');
  INSERT INTO public.err_projects (id, status, emergency_room_id, err_id, is_draft, project_name, currency, mou_id)
    VALUES (v_proj, 'approved', v_room, v_room::text, false, 'TEST pc project', 'SDG', v_mou);

  -- 1. F3 gate still blocks a payment before the room signed the MOU
  BEGIN
    INSERT INTO public.mou_payment_confirmations (mou_id, project_id, amount, transfer_date) VALUES (v_mou, v_proj, 1, current_date);
    r := r || '1:FAIL_no_gate | ';
  EXCEPTION WHEN others THEN r := r || '1:' || SQLERRM || ' | ';
  END;
  INSERT INTO public.document_signatures (doc_type, doc_id, officer_position, user_id, signer_name, room_id, signature_png)
    VALUES ('f3', v_mou, 'program', v_prog, 'P', v_room, png), ('f3', v_mou, 'finance', v_fin, 'F', v_room, png);

  -- 2. Portal records transfer 1
  INSERT INTO public.mou_payment_confirmations (mou_id, project_id, amount, currency, transfer_date, recipient_name, exchange_rate, status)
    VALUES (v_mou, v_proj, 83073300, 'SDG', '2026-11-08', 'Mohamed Ahmed Ibrahim', 2600, 'confirmed') RETURNING id INTO v_pc1;
  SELECT tranche_no || '/' || status INTO s FROM public.mou_payment_confirmations WHERE id = v_pc1;
  r := r || '2:tranche/status=' || s || ' | ';
  r := r || '3:notified fin=' || (SELECT count(*) FROM public.app_notifications WHERE user_id = v_fin AND kind = 'payment_awaiting')
         || ' prog=' || (SELECT count(*) FROM public.app_notifications WHERE user_id = v_prog) || ' | ';

  -- as the finance officer
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_fin, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_fin::text, true);
  j := public.my_signatures();
  r := r || '4:queue_pc=' || (SELECT count(*) FROM jsonb_array_elements(j->'queue') e WHERE e->>'doc_type' = 'pc') || ' | ';
  BEGIN PERFORM public.pc_dispute(v_pc1, 80000000, 'x'); r := r || '5:FAIL_no_note_check | ';
  EXCEPTION WHEN others THEN r := r || '5:' || SQLERRM || ' | '; END;
  PERFORM public.pc_dispute(v_pc1, 80000000, 'Received 80,000,000 only');
  r := r || '6:' || (SELECT status FROM public.mou_payment_confirmations WHERE id = v_pc1)
         || ' portal=' || (SELECT count(*) FROM public.app_notifications WHERE audience = 'portal' AND kind = 'payment_disputed' AND ref_id = v_pc1)
         || ' room=' || (SELECT count(*) FROM public.app_notifications WHERE audience = 'user' AND kind = 'payment_disputed' AND ref_id = v_pc1) || ' | ';
  j := public.my_signatures();
  r := r || '7:disputed=' || jsonb_array_length(j->'disputed') || ' queue=' || jsonb_array_length(j->'queue') || ' | ';
  BEGIN PERFORM public.sign_document('pc', v_pc1); r := r || '8:FAIL_signed_disputed | ';
  EXCEPTION WHEN others THEN r := r || '8:' || SQLERRM || ' | '; END;

  -- as the portal (no app login)
  PERFORM set_config('request.jwt.claims', '', true); PERFORM set_config('request.jwt.claim.sub', '', true);
  BEGIN UPDATE public.mou_payment_confirmations SET status = 'confirmed' WHERE id = v_pc1; r := r || '9:FAIL_status_open | ';
  EXCEPTION WHEN others THEN r := r || '9:' || SQLERRM || ' | '; END;
  UPDATE public.mou_payment_confirmations SET amount = 80000000 WHERE id = v_pc1;
  r := r || '10:' || (SELECT status FROM public.mou_payment_confirmations WHERE id = v_pc1)
         || ' corrected_notif=' || (SELECT count(*) FROM public.app_notifications WHERE kind = 'payment_corrected' AND ref_id = v_pc1) || ' | ';

  -- the program officer can't confirm
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_prog, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_prog::text, true);
  BEGIN PERFORM public.sign_document('pc', v_pc1); r := r || '11:FAIL_program_signed | ';
  EXCEPTION WHEN others THEN r := r || '11:' || SQLERRM || ' | '; END;

  -- the finance officer confirms
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_fin, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_fin::text, true);
  j := public.sign_document('pc', v_pc1);
  r := r || '12:activated=' || (j->>'project_activated') || ' complete=' || (j->>'complete')
         || ' pc=' || (SELECT status FROM public.mou_payment_confirmations WHERE id = v_pc1)
         || ' project=' || (SELECT status || '/' || coalesce(date_transfer::text, 'null') FROM public.err_projects WHERE id = v_proj)
         || ' portal_confirmed=' || (SELECT count(*) FROM public.app_notifications WHERE audience = 'portal' AND kind = 'payment_confirmed') || ' | ';

  -- portal can't change a confirmed transfer
  PERFORM set_config('request.jwt.claims', '', true); PERFORM set_config('request.jwt.claim.sub', '', true);
  BEGIN UPDATE public.mou_payment_confirmations SET amount = 1 WHERE id = v_pc1; r := r || '13:FAIL_not_locked | ';
  EXCEPTION WHEN others THEN r := r || '13:' || SQLERRM || ' | '; END;

  -- second transfer of the same MOU
  INSERT INTO public.mou_payment_confirmations (mou_id, project_id, amount, currency, transfer_date, recipient_name)
    VALUES (v_mou, v_proj, 5000000, 'SDG', '2026-11-25', 'Mohamed Ahmed Ibrahim') RETURNING id INTO v_pc2;
  r := r || '14:tranche2=' || (SELECT tranche_no FROM public.mou_payment_confirmations WHERE id = v_pc2) || ' | ';

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_fin, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_fin::text, true);
  j := public.project_payments(v_proj);
  r := r || '15:payments=' || jsonb_array_length(j) || ' can_act=' || (j->0->>'can_act') || '/' || (j->1->>'can_act')
         || ' sig1=' || (CASE WHEN j->0->'signatures' ? 'finance' THEN 'yes' ELSE 'no' END) || ' | ';
  j := public.my_notifications();
  r := r || '16:unread=' || (j->>'unread') || ' | ';
  j := public.my_signatures();
  r := r || '17:recent=' || coalesce((SELECT e->>'title' FROM jsonb_array_elements(j->'recent') e WHERE e->>'doc_type' = 'pc' LIMIT 1), 'none')
         || ' queue_pc=' || (SELECT count(*) FROM jsonb_array_elements(j->'queue') e WHERE e->>'doc_type' = 'pc');

  RAISE EXCEPTION 'DRYRUN_RESULT %', r;
END $test$;
