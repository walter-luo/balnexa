-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9101_v2_clean_group_unpaired_transfer.sql -- CLEAN-GROUP-01 (BR V2.1 BR-AI-1, BR-IN-4): the group that the Owner approves in
-- one decision holds only drafts that this approval accepts. docs/v2/CLEAN_GROUP_01_Unpaired_Transfer.md.
--   NEW    bnx.plan_holds_now(uuid): the stored holds of a draft and, for a draft that waits, COVERED as V-14 (9051, 9068) would
--          find it now. The stored holds are those of the last validation; a statement of the other account drafted later is not
--          in them.
--   NEW    bnx.intake_partner_missing(uuid[]): the drafts of a group whose transfer partner is not in it, step by step until
--          the rest is closed (cmd_approve_plan_set refuses a set with one side of a pair, PAIR_OUTSIDE_SET).
--   MODIFY bnx.intake_summary(bnx.actor, uuid) (9068) and bnx.q_approval_summary(jsonb, jsonb) (9066): both show the holds of
--          now, and take a draft whose partner is missing out of the group with the hold TRANSFER_PARTNER.
--          q_approval_summary also leaves scanned statements out (exception reason "ocr"): the set approval refuses them
--          (OCR_NOT_IN_CLEAN_GROUP, 9068). Changed lines "-- 9101"; the rest is the text of 9066 and 9068.
-- Read side only: no approval rule, stored row, table or catalog entry changes. Every check of the approval stays as it is.
set role bnx_definer;

-- ---------- NEW bnx.plan_holds_now ----------
create function bnx.plan_holds_now(p_plan uuid) returns text[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select p.hold_reasons || case when p.state = 'frozen' and not 'COVERED' = any(p.hold_reasons) and exists (
           select 1 from bnx.posting_plan_item i cross join lateral jsonb_array_elements(bnx.plan_item_lines(p.id, i.payload)) l
             join bnx.account_currency x on x.ledger_account_id = (l->>'ledger_account_id')::uuid
            where i.plan_id = p.id
              and (p.scope->'statement' is null
                   or (x.id <> (p.scope->>'account_currency_id')::uuid and not i.payload ? 'matches_journal_id'))
              and bnx.intake_pair_of(p.id, i.seq) is null
              and bnx.statement_covering(x.id, (i.payload->>'transaction_date')::date) is not null)
         then array['COVERED'] else '{}'::text[] end
    from bnx.posting_plan p where p.id = p_plan
$$;

-- ---------- NEW bnx.intake_partner_missing ----------
create function bnx.intake_partner_missing(p_ids uuid[]) returns uuid[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with recursive side(plan, partner) as (
    select tp.out_plan, tp.in_plan from bnx.intake_transfer_pair tp where tp.out_plan = any(p_ids)
    union
    select tp.in_plan, tp.out_plan from bnx.intake_transfer_pair tp where tp.in_plan = any(p_ids)),
  gone(plan) as (
    select s.plan from side s where s.partner <> all(p_ids)
    union
    select s.plan from side s join gone g on g.plan = s.partner)
  select coalesce(array_agg(g.plan order by g.plan), '{}') from gone g
$$;

-- ---------- MODIFY bnx.intake_summary (9068) ----------
create or replace function bnx.intake_summary(a bnx.actor, p_batch uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare files jsonb; stm jsonb; clean uuid[]; alone uuid[];                                                                 -- 9101
begin
  select coalesce(jsonb_agg(jsonb_build_object('file_hash', encode(f.file_sha256, 'hex'), 'state', ev.state, 'attempts', ev.attempts,
           'reason', ev.detail->>'reason', 'duplicate_of_batch', ev.detail->>'of_batch', 'media_type', f.media_type,
           'origins', (select jsonb_agg(jsonb_build_object('channel', o.channel, 'origin_id', o.origin_ref) order by o.channel, o.origin_ref)
                         from bnx.intake_file_origin o where (o.batch_id, o.file_sha256) = (f.batch_id, f.file_sha256)))
           order by f.file_sha256), '[]')
    into files
    from bnx.intake_file f
    cross join lateral (select x.state, x.attempts, x.detail from bnx.intake_file_event x
                         where (x.batch_id, x.file_sha256) = (f.batch_id, f.file_sha256) order by x.seq desc limit 1) ev
   where f.batch_id = p_batch;
  select coalesce(jsonb_agg(jsonb_build_object('statement_key', s.statement_key, 'account_currency_id', s.account_currency_id,
           'period_from', s.period_from, 'period_to', s.period_to, 'status', s.status, 'amount_source', s.amount_source,
           'exceptions', to_jsonb(s.exceptions), 'findings', to_jsonb(s.findings), 'checks', s.checks, 'sources', s.sources,
           'plan_id', s.plan_id, 'plan_state', p.state, 'hold_reasons', to_jsonb(coalesce(bnx.plan_holds_now(p.id), '{}'::text[])))  -- 9101
           order by s.account_currency_id, s.period_from nulls last, s.statement_key), '[]')
    into stm
    from bnx.intake_latest_statements(p_batch) s left join bnx.posting_plan p on p.id = s.plan_id;
  clean := array(select (x->>'plan_id')::uuid from jsonb_array_elements(stm) x
                  where x->>'status' = 'drafted' and jsonb_array_length(x->'exceptions') = 0 and x->>'amount_source' <> 'ocr'
                    and (x->>'plan_state' = 'frozen' and jsonb_array_length(x->'hold_reasons') = 0
                         or x->>'plan_state' = 'sealed' and bnx.plan_live_set((x->>'plan_id')::uuid) is null      -- approved again after
                            and exists (select 1 from bnx.approval_set_item i where i.plan_id = (x->>'plan_id')::uuid))  -- its set closed
                    and bnx.actor_can_post(a, (x->>'account_currency_id')::uuid)
                  order by 1);
  -- 9101: a statement leaves the group with the other side of its transfer; the list says so
  alone := bnx.intake_partner_missing(clean);
  clean := array(select u from unnest(clean) u where u <> all(alone) order by 1);
  select coalesce(jsonb_agg(case when (e.x->>'plan_id')::uuid = any(alone) then jsonb_set(e.x, '{hold_reasons}', '["TRANSFER_PARTNER"]') else e.x end
                            order by e.n), '[]') into stm from jsonb_array_elements(stm) with ordinality e(x, n);
  return jsonb_build_object('batch_id', p_batch,
    'files', files,
    'outcomes', (select coalesce(jsonb_object_agg(s, n), '{}') from (select x->>'state' s, count(*) n from jsonb_array_elements(files) x group by 1) t),
    'unread', (select coalesce(jsonb_agg(jsonb_build_object('file_hash', x->>'file_hash', 'outcome', x->>'state', 'reason', x->>'reason',
                                                            'origins', x->'origins')), '[]')
                 from jsonb_array_elements(files) x where x->>'state' <> 'read'),
    'open_files', (select count(*) from jsonb_array_elements(files) x where x->>'state' in ('pending', 'failed')),
    'statements', stm,
    'exceptions', (select coalesce(jsonb_agg(jsonb_build_object('statement_key', x->>'statement_key', 'exceptions', x->'exceptions',
                                                                'hold_reasons', x->'hold_reasons', 'plan_id', x->'plan_id', 'checks', x->'checks')), '[]')
                     from jsonb_array_elements(stm) x
                    where jsonb_array_length(x->'exceptions') > 0 or jsonb_array_length(x->'hold_reasons') > 0
                       or (x->>'amount_source' = 'ocr' and x->>'status' = 'drafted')),
    'gaps', (select coalesce(jsonb_agg(jsonb_build_object('statement_key', x->>'statement_key', 'gap', x->'checks'->'continuity')), '[]')
               from jsonb_array_elements(stm) x where x->'findings' ? 'GAP'),
    'transfer_pairs', (select count(*) from bnx.intake_transfer_pair tp where tp.batch_id = p_batch),
    'clean_plan_ids', to_jsonb(clean),
    'set_hash', case when a.channel <> 'mcp' and cardinality(clean) > 0 then bnx.plan_set_hash(a.member_id, clean) end);
end $$;

-- ---------- MODIFY bnx.q_approval_summary (9066) ----------
create or replace function bnx.q_approval_summary(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); acf uuid; w jsonb; clean uuid[]; alone uuid[];                            -- 9101
begin
  perform bnx.require(a, 0);
  if a.channel = 'mcp' then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403'); end if;
  begin acf := (q->>'account_currency_id')::uuid;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id');
  end;
  -- waiting: frozen drafts, and sealed drafts whose approval set was closed (they are approved again in a new set)
  select coalesce(jsonb_agg(jsonb_build_object(
           'plan_id', p.id, 'account_currency_id', p.scope->>'account_currency_id', 'kind', p.kind,
           'period_from', coalesce((p.scope->'statement'->>'period_from')::date, lower((p.scope->>'range')::daterange)),
           'period_to', coalesce((p.scope->'statement'->>'period_to')::date, upper((p.scope->>'range')::daterange) - 1),
           'item_count', p.item_count, 'total', p.control_totals->>'sum', 'reapproval', p.state <> 'frozen',
           'postable', bnx.actor_can_post(a, (p.scope->>'account_currency_id')::uuid),
           'hold_reasons', to_jsonb(case when p.state = 'frozen' and p.validated_at_version is distinct from p.last_validated_version
                                         then bnx.plan_holds_now(p.id) || array['NOT_VALIDATED'] else bnx.plan_holds_now(p.id) end),  -- 9101
           'ocr', exists (select 1 from bnx.intake_statement s where s.plan_id = p.id and s.amount_source = 'ocr'))               -- 9101
           order by p.scope->>'account_currency_id', lower((p.scope->>'range')::daterange), p.id), '[]')
    into w
    from bnx.posting_plan p
   where (p.scope->>'account_currency_id')::uuid in (select bnx.actor_visible_acs(a))
     and (acf is null or (p.scope->>'account_currency_id')::uuid = acf)
     and (p.state = 'frozen'
          or p.state = 'sealed' and bnx.plan_live_set(p.id) is null
             and exists (select 1 from bnx.approval_set_item i where i.plan_id = p.id));
  clean := array(select (x->>'plan_id')::uuid from jsonb_array_elements(w) x
                  where (x->>'postable')::boolean and jsonb_array_length(x->'hold_reasons') = 0 and not (x->>'ocr')::boolean order by 1);  -- 9101
  -- 9101: a statement leaves the group with the other side of its transfer; the list says so
  alone := bnx.intake_partner_missing(clean);
  clean := array(select u from unnest(clean) u where u <> all(alone) order by 1);
  select coalesce(jsonb_agg(case when (e.x->>'plan_id')::uuid = any(alone) then jsonb_set(e.x, '{hold_reasons}', '["TRANSFER_PARTNER"]') else e.x end
                            order by e.n), '[]') into w from jsonb_array_elements(w) with ordinality e(x, n);
  return bnx.rpt_envelope(a, bnx.rpt_version(q), current_date, null, '{}') || jsonb_build_object(
    'clean', (select coalesce(jsonb_agg(x - 'hold_reasons' - 'postable' - 'ocr'), '[]') from jsonb_array_elements(w) x
               where (x->>'plan_id')::uuid = any(clean)),
    'exceptions', (select coalesce(jsonb_agg((x - 'postable' - 'ocr') || jsonb_build_object('reason',
                     case when jsonb_array_length(x->'hold_reasons') > 0 then 'held' when (x->>'ocr')::boolean then 'ocr' else 'not_postable' end)), '[]')  -- 9101
                     from jsonb_array_elements(w) x where not (x->>'plan_id')::uuid = any(clean)),
    'clean_count', cardinality(clean),
    'exception_count', jsonb_array_length(w) - cardinality(clean),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', t.acid, 'drafts', t.n, 'items', t.items,
                                                          'total', t.total::text) order by t.acid), '[]')
                 from (select x->>'account_currency_id' acid, count(*) n, sum((x->>'item_count')::int) items,
                              sum((x->>'total')::numeric) total
                         from jsonb_array_elements(w) x where (x->>'plan_id')::uuid = any(clean) group by 1) t),
    'plan_ids', to_jsonb(clean),
    'set_hash', case when cardinality(clean) > 0 then bnx.plan_set_hash(a.member_id, clean) end,
    'evidence_refs', '[]'::jsonb);
end $$;

select bnx.apply_grants();

reset role;
