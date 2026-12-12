-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9063_v2_unresolved_funds.sql -- BR V2.0 Draft-05 WP3: Unresolved Funds and order-independent transfer sides
--   (BR-ACC-5, BR-ACC-6, BR-IN-4, BR-RPT-3; AT-BR-S03, S04, S23).
--   The clearing items of 0003 had no workflow: an item opened only for a PROJECT_HANDOFF leg (9010) and closed only through
--   cmd_match_clearing. This migration makes them the "Unresolved Funds" (待明确资金) items of BR-ACC-6.
--   ALTER  bnx.clearing_item_event: events partially_resolved and resolution_reversed; column amount (the gross amount the
--          event moved; null on legacy rows). 'resolved' still means "fully resolved", as every existing reader assumes.
--   NEW    bnx.unresolved_ledger_account(currency): the household's clearing ledger account "Unresolved Funds <CUR>".
--   NEW    bnx.clearing_item_exposure(item, as_of, version): the signed clearing balance of one item, from the clearing
--          lines of its own journals dated on or before as_of and visible at the version (a reversal journal and the
--          journal it reverses are both visible, so they cancel). Positive = money left a known account to an unknown
--          place (outgoing); negative = money arrived from an unknown place (incoming). An item is read by date, so a
--          transfer whose sides straddle a cutoff shows as one in-transit item at that cutoff.
--   NEW    cmd_open_unresolved (tier 2): one known-account movement against Unresolved Funds; kind
--          unclassified_movement (source or destination unknown) or transfer_in_transit (one side of a household transfer
--          whose other side is not loaded yet). Never income or expense (economic type transfer_to_clearing).
--   NEW    cmd_resolve_unresolved (tier 2): full or partial resolution of an item, in the item's currency, into a household
--          account (the other side of a transfer; for an in-transit item this is the second side arriving) or an income
--          or expense category. Economic type clearing_resolution: it reclassifies, it is not a second movement.
--   NEW    cmd_reverse_unresolved_resolution (tier 2): reverses one resolution journal through bnx.journal_correction;
--          the original stays. Reversing on a fully resolved item opens a new item carrying the restored amount
--          (payload.reopens), so readers that treat 'resolved' as final stay right.
--   NEW    RP-15/1 q_rp15_unresolved_funds (finance.read): items open at as_of with direction, gross open amount, age in
--          calendar days, history; per currency unresolved_out, unresolved_in and signed_clearing = out - in.
--   MODIFY bnx.insert_journal (0106): a clearing_resolution journal into an income or expense category may have no account
--          line (it reclassifies money that already moved; the 9008 rule for clearing_resolution allows X/I). Every other
--          journal still needs an account line. Changed lines are marked "-- 9063".
--   MODIFY bnx.rpt_journal_visible (9013): such a journal is visible when its item's account-currency is visible.
--   MODIFY q_rp01_net_worth (9062): per currency also unresolved_out, unresolved_in, signed_clearing and
--          provisional_net = known_net + signed_clearing (labelled provisional), complete = no open item, and the
--          completeness flag UNRESOLVED_FUNDS_OPEN. Currencies are never summed together.
-- Expand-only.
set role bnx_definer;

alter table bnx.clearing_item_event drop constraint clearing_item_event_event_check;
alter table bnx.clearing_item_event add constraint clearing_item_event_event_check
  check (event in ('opened','resolved','partially_resolved','resolution_reversed'));
alter table bnx.clearing_item_event add column amount numeric(20,4) check (amount is null or amount > 0);

create or replace function bnx.insert_journal(a bnx.actor, p_v bigint, p_batch uuid, p_type text, p_tdate date, p_pdate date,
  p_desc text, p_lines jsonb, p_orig_amount numeric, p_orig_currency text, p_rate numeric, p_plan uuid) returns uuid
language plpgsql set search_path = pg_catalog, pg_temp as $$
declare j uuid := gen_random_uuid(); l jsonb; la record; n_ac int := 0; ac uuid; anc bnx.opening_anchor_version;
        n_clr int := 0;                                                                                                  -- 9063
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) < 2 or jsonb_array_length(p_lines) > 200 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lines');
  end if;
  insert into bnx.journal_entry(id, economic_type, transaction_date, posting_date, posting_date_status, description,
    original_amount, original_currency, settled_rate, ledger_version, posting_batch_id, approval_plan_id, origin_channel,
    created_by_member, confirmed_by_member, created_via_connection)
  values (j, p_type::bnx.economic_type, p_tdate, coalesce(p_pdate, p_tdate), 'estimated', p_desc, p_orig_amount, p_orig_currency,
    p_rate, case when p_batch is null then p_v end, p_batch, p_plan, case when p_batch is null then 'pwa' else 'plan' end,
    a.member_id, a.member_id, a.connection_id);
  for l in select * from jsonb_array_elements(p_lines) loop
    select la2.id, la2.kind, la2.currency, ac2.id acid into la
      from bnx.ledger_account la2 left join bnx.account_currency ac2 on ac2.ledger_account_id = la2.id
     where la2.id = (l->>'ledger_account_id')::uuid;
    if not found then perform bnx.fail('LEDGER_ACCOUNT_NOT_FOUND', 'P0422'); end if;
    if la.acid is not null then
      if p_batch is null and not bnx.actor_can_post(a, la.acid) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
      anc := bnx.anchor_at(la.acid, 9223372036854775807);
      if anc.id is not null and coalesce(p_pdate, p_tdate) < anc.anchor_date and p_type <> 'opening_balance' then
        perform bnx.fail('POSTINGS_BEFORE_ANCHOR', 'P0422');
      end if;
      n_ac := n_ac + 1;
    elsif la.kind = 'clearing' then n_clr := n_clr + 1;                                                                -- 9063
    elsif la.kind not in ('income','expense','fx_trading','clearing') and p_type <> 'opening_balance' then
      perform bnx.fail('LEDGER_ACCOUNT_NOT_POSTABLE', 'P0403');
    end if;
    insert into bnx.journal_line(id, journal_id, ledger_account_id, currency, amount)
    values (gen_random_uuid(), j, la.id, l->>'currency', bnx.dec(l, 'amount'));
  end loop;
  -- 9063: a clearing resolution into an income or expense category reclassifies money that already moved on an account
  -- (economic_type_rule 'C(-/+), ... or X/I reclassification', 9008); it is the one journal with no account line
  if n_ac = 0 and not (p_type = 'clearing_resolution' and n_clr > 0) then perform bnx.fail('NO_ACCOUNT_LINE', 'P0422'); end if;   -- 9063
  perform bnx.assert_journal_complete(j);
  return j;
end $$;

-- MODIFY bnx.rpt_journal_visible (9013): a journal with no account line (a clearing resolution into a category, see
-- insert_journal above) is visible when the account-currency of the Unresolved Funds item it resolves is visible
create or replace function bnx.rpt_journal_visible(a bnx.actor, p_journal uuid) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case when exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                            where jl.journal_id = p_journal)
    then not exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                      where jl.journal_id = p_journal and ac.id not in (select bnx.actor_visible_acs(a)))
    else exists (select 1 from bnx.clearing_item_event e join bnx.clearing_item c on c.id = e.clearing_item_id                -- 9063
                  where e.resolved_by_journal = p_journal and c.account_currency_id in (select bnx.actor_visible_acs(a)))      -- 9063
  end
$$;

insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk) values
 ('RP-15', 1, 'bnx.q_rp15_unresolved_funds', '{"as_of":"date","ledger_version":"int"}', '{F7,R30}');

create function bnx.unresolved_ledger_account(p_currency char(3)) returns uuid
language sql security definer set search_path = pg_catalog, pg_temp as $$
  select bnx.system_ledger_account('clearing', p_currency, 'Unresolved Funds ' || p_currency)
$$;

-- journals of one item: the one that opened it and every journal an event of the item names
create function bnx.clearing_item_journals(p_item uuid) returns setof uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select c.opened_journal from bnx.clearing_item c where c.id = p_item
  union
  select e.resolved_by_journal from bnx.clearing_item_event e where e.clearing_item_id = p_item and e.resolved_by_journal is not null
$$;

create function bnx.clearing_item_exposure(p_item uuid, p_date date, p_v bigint) returns numeric
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce(sum(jl.amount), 0.0000)
    from bnx.clearing_item c
    join lateral bnx.clearing_item_journals(c.id) j(id) on true
    join bnx.journal_entry je on je.id = j.id
    join bnx.journal_line jl on jl.journal_id = je.id
    join bnx.ledger_account la on la.id = jl.ledger_account_id and la.kind = 'clearing' and la.currency = c.currency
   where c.id = p_item and je.transaction_date <= p_date
     and (je.ledger_version <= p_v
          or exists (select 1 from bnx.posting_batch_event ev where ev.batch_id = je.posting_batch_id
                       and ev.event = 'activated' and ev.recorded_version <= p_v))
$$;

-- every clearing item an actor may see at a version (its account-currency is visible and its opening journal counts)
create function bnx.visible_clearing_items(a bnx.actor, p_v bigint) returns setof bnx.clearing_item
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select c.* from bnx.clearing_item c join bnx.journal_entry je on je.id = c.opened_journal
   where c.account_currency_id in (select bnx.actor_visible_acs(a))
     and (je.ledger_version <= p_v
          or exists (select 1 from bnx.posting_batch_event ev where ev.batch_id = je.posting_batch_id
                       and ev.event = 'activated' and ev.recorded_version <= p_v))
$$;

create function bnx.cmd_open_unresolved(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; j uuid; ci uuid := gen_random_uuid(); ac record; amt numeric;
        k text := coalesce(cmd->>'kind', 'unclassified_movement'); d date; cv text; hint jsonb := '{}'; cp record;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'open_unresolved', cmd); if rc is not null then return rc; end if;
  if k not in ('unclassified_movement', 'transfer_in_transit') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind'); end if;
  if coalesce(btrim(cmd->>'description'), '') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'description'); end if;
  begin d := (cmd->>'transaction_date')::date; exception when others then d := null; end;
  if d is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'transaction_date'); end if;
  amt := bnx.dec(cmd, 'amount');
  if amt is null or amt = 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amount'); end if;
  select x.id, x.currency, x.ledger_account_id into ac from bnx.account_currency x where x.id = (cmd->>'account_currency_id')::uuid;
  if not found or not bnx.actor_can_post(a, ac.id) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  if cmd ? 'counterpart_account_currency_id' then
    select x.id, x.currency into cp from bnx.account_currency x where x.id = (cmd->>'counterpart_account_currency_id')::uuid;
    if not found or cp.id = ac.id or not bnx.actor_can_post(a, cp.id) then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'counterpart_account_currency_id'); end if;
    hint := jsonb_build_object('account_currency_id', cp.id);
  elsif k = 'transfer_in_transit' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'counterpart_account_currency_id');
  end if;
  cv := bnx.statement_covering(ac.id, d);
  if cv is not null then perform bnx.fail('COVERED_BY_STATEMENT', 'P0409', cv); end if;
  v := bnx.next_version();
  j := bnx.insert_journal(a, v, null, 'transfer_to_clearing', d, null, cmd->>'description',
         jsonb_build_array(jsonb_build_object('ledger_account_id', ac.ledger_account_id, 'currency', ac.currency, 'amount', amt::text),
                           jsonb_build_object('ledger_account_id', bnx.unresolved_ledger_account(ac.currency), 'currency', ac.currency,
                                              'amount', (-amt)::text)),
         null, null, null, null);
  insert into bnx.clearing_item(id, account_currency_id, currency, kind, amount, origin_source_txn, counterpart_hint, opened_journal)
  values (ci, ac.id, ac.currency, k, amt, null, hint, j);
  insert into bnx.clearing_item_event(clearing_item_id, seq, event, resolved_by_journal, recorded_version, payload, amount)
  values (ci, 1, 'opened', null, v, jsonb_build_object('direction', case when amt < 0 then 'out' else 'in' end), abs(amt));
  perform bnx.audit(a, 'open_unresolved', jsonb_build_object('clearing_item_id', ci, 'journal_id', j), cmd, v);
  insert into bnx.outbox(topic, payload, created_version) values ('journal.posted', jsonb_build_object('journal_id', j), v);
  return bnx.idem_end(a, 'open_unresolved', cmd, jsonb_build_object('clearing_item_id', ci, 'journal_id', j, 'ledger_version', v,
                      'direction', case when amt < 0 then 'out' else 'in' end, 'status', 'committed'));
end $$;

create function bnx.cmd_resolve_unresolved(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; j uuid; c bnx.clearing_item; amt numeric; open_ numeric; s numeric;
        d date; tgt uuid; tac record; tla record; cv text; seq int; rest numeric; ev text; tkind text; tref uuid;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'resolve_unresolved', cmd); if rc is not null then return rc; end if;
  select * into c from bnx.clearing_item where id = (cmd->>'clearing_item_id')::uuid for update;
  if not found or not bnx.actor_can_post(a, c.account_currency_id) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if coalesce(btrim(cmd->>'description'), '') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'description'); end if;
  begin d := (cmd->>'transaction_date')::date; exception when others then d := null; end;
  if d is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'transaction_date'); end if;
  amt := bnx.dec(cmd, 'amount');
  if amt is null or amt <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amount'); end if;
  open_ := bnx.clearing_item_exposure(c.id, 'infinity', 9223372036854775807);
  if open_ = 0 then perform bnx.fail('ALREADY_RESOLVED', 'P0409'); end if;
  if amt > abs(open_) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amount exceeds the open amount'); end if;
  s := sign(open_);                                        -- +1: outgoing item (clearing debit), -1: incoming item
  if (cmd ? 'account_currency_id') = (cmd ? 'ledger_account_id') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'one of account_currency_id or ledger_account_id'); end if;
  if cmd ? 'account_currency_id' then
    select x.id, x.currency, x.ledger_account_id into tac from bnx.account_currency x where x.id = (cmd->>'account_currency_id')::uuid;
    if not found or not bnx.actor_can_post(a, tac.id) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
    if tac.currency <> c.currency then perform bnx.fail('CURRENCY_MISMATCH', 'P0422', 'resolve in the item currency'); end if;
    if tac.id = c.account_currency_id then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id'); end if;
    cv := bnx.statement_covering(tac.id, d);
    if cv is not null then perform bnx.fail('COVERED_BY_STATEMENT', 'P0409', cv); end if;
    tgt := tac.ledger_account_id; tkind := 'account'; tref := tac.id;
  else
    select la.id, la.kind, la.currency into tla from bnx.ledger_account la where la.id = (cmd->>'ledger_account_id')::uuid;
    if not found or tla.kind not in ('income', 'expense') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ledger_account_id'); end if;
    if tla.currency <> c.currency then perform bnx.fail('CURRENCY_MISMATCH', 'P0422', 'resolve in the item currency'); end if;
    tgt := tla.id; tkind := tla.kind; tref := tla.id;
  end if;
  v := bnx.next_version();
  -- outgoing item: the clearing debit goes down, the target is debited (asset up, expense up);
  -- incoming item: the clearing credit goes down, the target is credited (asset down, income up)
  j := bnx.insert_journal(a, v, null, 'clearing_resolution', d, null, cmd->>'description',
         jsonb_build_array(jsonb_build_object('ledger_account_id', tgt, 'currency', c.currency, 'amount', (s * amt)::text),
                           jsonb_build_object('ledger_account_id', bnx.unresolved_ledger_account(c.currency), 'currency', c.currency,
                                              'amount', (-s * amt)::text)),
         null, null, null, null);
  rest := abs(open_) - amt;
  ev := case when rest = 0 then 'resolved' else 'partially_resolved' end;
  select coalesce(max(e.seq), 0) + 1 into seq from bnx.clearing_item_event e where e.clearing_item_id = c.id;
  insert into bnx.clearing_item_event(clearing_item_id, seq, event, resolved_by_journal, recorded_version, payload, amount)
  values (c.id, seq, ev, j, v, jsonb_build_object('target', tkind, 'target_ref', tref, 'open_after', rest::text), amt);
  perform bnx.audit(a, 'resolve_unresolved', jsonb_build_object('clearing_item_id', c.id, 'journal_id', j, 'event', ev), cmd, v);
  insert into bnx.outbox(topic, payload, created_version) values ('journal.posted', jsonb_build_object('journal_id', j), v);
  return bnx.idem_end(a, 'resolve_unresolved', cmd, jsonb_build_object('clearing_item_id', c.id, 'journal_id', j, 'event', ev,
                      'open_after', rest::text, 'ledger_version', v, 'status', 'committed'));
end $$;

create function bnx.cmd_reverse_unresolved_resolution(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; c bnx.clearing_item; e record; o record; rj uuid; lines jsonb;
        seq int; ni uuid; target_item uuid; ac uuid;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'reverse_unresolved_resolution', cmd); if rc is not null then return rc; end if;
  select * into c from bnx.clearing_item where id = (cmd->>'clearing_item_id')::uuid for update;
  if not found or not bnx.actor_can_post(a, c.account_currency_id) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  select * into e from bnx.clearing_item_event x where x.clearing_item_id = c.id and x.resolved_by_journal = (cmd->>'journal_id')::uuid
     and x.event in ('resolved', 'partially_resolved');
  if not found then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id is not a resolution of this item'); end if;
  if exists (select 1 from bnx.journal_correction where original_journal_id = e.resolved_by_journal) then
    perform bnx.fail('ALREADY_CORRECTED', 'P0409'); end if;
  for ac in select x.id from bnx.journal_line jl join bnx.account_currency x on x.ledger_account_id = jl.ledger_account_id
             where jl.journal_id = e.resolved_by_journal loop
    if not bnx.actor_can_post(a, ac) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  end loop;
  select je.* into o from bnx.journal_entry je where je.id = e.resolved_by_journal;
  v := bnx.next_version();
  select jsonb_agg(jsonb_build_object('ledger_account_id', ledger_account_id, 'currency', currency, 'amount', (-amount)::text))
    into lines from bnx.journal_line where journal_id = o.id;
  rj := bnx.insert_journal(a, v, null, 'correction_reversal', o.transaction_date, bnx.effective_posting_date(o.id, v),
          'Reversal: ' || o.description, lines, null, null, null, null);
  insert into bnx.journal_correction values (o.id, rj, null, coalesce(cmd->>'reason', 'resolution reversed'), v);
  if exists (select 1 from bnx.clearing_item_event x where x.clearing_item_id = c.id and x.event = 'resolved') then
    -- the item is closed for every reader that treats 'resolved' as final: the restored amount becomes a new item
    ni := gen_random_uuid(); target_item := ni;
    insert into bnx.clearing_item(id, account_currency_id, currency, kind, amount, origin_source_txn, counterpart_hint, opened_journal)
    values (ni, c.account_currency_id, c.currency, c.kind,
            (select sum(jl.amount) from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
              where jl.journal_id = rj and la.kind = 'clearing'), c.origin_source_txn, c.counterpart_hint, rj);
    insert into bnx.clearing_item_event(clearing_item_id, seq, event, resolved_by_journal, recorded_version, payload, amount)
    values (ni, 1, 'opened', null, v, jsonb_build_object('reopens', c.id, 'reversed_journal', o.id), e.amount);
  else
    target_item := c.id;
    select coalesce(max(x.seq), 0) + 1 into seq from bnx.clearing_item_event x where x.clearing_item_id = c.id;
    insert into bnx.clearing_item_event(clearing_item_id, seq, event, resolved_by_journal, recorded_version, payload, amount)
    values (c.id, seq, 'resolution_reversed', rj, v, jsonb_build_object('reversed_journal', o.id), e.amount);
  end if;
  perform bnx.audit(a, 'reverse_unresolved_resolution', jsonb_build_object('clearing_item_id', c.id, 'reversal_journal_id', rj,
                    'open_item_id', target_item), cmd, v);
  insert into bnx.outbox(topic, payload, created_version) values ('journal.posted', jsonb_build_object('journal_id', rj), v);
  return bnx.idem_end(a, 'reverse_unresolved_resolution', cmd, jsonb_build_object('clearing_item_id', target_item,
                      'reversal_journal_id', rj, 'ledger_version', v, 'status', 'committed'));
end $$;

-- per item and currency at (as_of, version); shared by RP-15 and RP-01
create function bnx.unresolved_position(a bnx.actor, p_date date, p_v bigint)
returns table(item_id uuid, account_currency_id uuid, currency char(3), kind text, exposure numeric, opened date)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select c.id, c.account_currency_id, c.currency, c.kind, bnx.clearing_item_exposure(c.id, p_date, p_v),
         (select min(je.transaction_date) from bnx.clearing_item_journals(c.id) j(id) join bnx.journal_entry je on je.id = j.id
           where je.transaction_date <= p_date)
    from bnx.visible_clearing_items(a, p_v) c
$$;

create function bnx.q_rp15_unresolved_funds(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; items jsonb; tot jsonb; warn text[] := '{}';
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d := coalesce((q->>'as_of')::date, current_date); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of'); end;
  with p as (select * from bnx.unresolved_position(a, d, v) where exposure <> 0)
  select coalesce(jsonb_agg(jsonb_build_object('clearing_item_id', p.item_id, 'account_currency_id', p.account_currency_id,
                   'currency', p.currency, 'kind', p.kind, 'direction', case when p.exposure > 0 then 'out' else 'in' end,
                   'open_amount', abs(p.exposure)::text, 'opened', p.opened, 'age_days', d - p.opened,
                   'history', (select jsonb_agg(jsonb_build_object('seq', e.seq, 'event', e.event, 'amount', e.amount::text,
                                                'journal_id', e.resolved_by_journal, 'recorded_version', e.recorded_version) order by e.seq)
                                 from bnx.clearing_item_event e where e.clearing_item_id = p.item_id and e.recorded_version <= v))
                   order by p.currency, p.opened, p.item_id), '[]'),
         (select coalesce(jsonb_object_agg(t.currency, jsonb_build_object('unresolved_out', t.o::text, 'unresolved_in', t.i::text,
                                           'signed_clearing', (t.o - t.i)::text, 'open_items', t.n)), '{}')
            from (select currency, coalesce(sum(exposure) filter (where exposure > 0), 0.0000) o,
                         coalesce(-sum(exposure) filter (where exposure < 0), 0.0000) i, count(*) n
                    from p group by currency) t)
    into items, tot from p;
  if jsonb_array_length(items) > 0 then warn := array_append(warn, 'UNRESOLVED_FUNDS_OPEN'::text); end if;
  return bnx.rpt_envelope(a, v, d, null, warn) || jsonb_build_object('report', 'RP-15/1',
    'basis', 'open Unresolved Funds items at as_of and the ledger version; amounts gross per direction and currency, never netted across currencies',
    'items', items, 'totals_by_currency', tot, 'evidence_refs', '[]'::jsonb);
end $$;

create or replace function bnx.q_rp01_net_worth(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; vis uuid[]; elim uuid[]; warn text[] := '{}'; lines jsonb; tot jsonb;
        unres jsonb;                                                                                                       -- 9063
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d := coalesce((q->>'as_of')::date, current_date); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of'); end;
  vis := array(select bnx.actor_visible_acs(a));
  elim := array(select x from bnx.loan l, unnest(array[l.receivable_account_currency_id, l.payable_account_currency_id]) x
                 where l.receivable_account_currency_id = any(vis) and l.payable_account_currency_id = any(vis));
  if exists (select 1 from bnx.loan l where (l.receivable_account_currency_id = any(vis)) <> (l.payable_account_currency_id = any(vis))
                                         and l.receivable_account_currency_id is not null and l.payable_account_currency_id is not null) then
    warn := array_append(warn, 'R28_COUNTERPART_NOT_VISIBLE'::text); end if;
  with b as (select ac.id, ac.currency, acc.kind, bl.status st, bl.amount amt, ac.id = any(elim) eliminated
               from unnest(vis) x join bnx.account_currency ac on ac.id = x join bnx.account acc on acc.id = ac.account_id
               cross join lateral bnx.balance_at(ac.id, d, v) bl),
       p as (select b.*,
                    case when b.st <> 'ok' then null when b.amt >= 0 then 'asset' else 'liability' end pclass,
                    case when b.st = 'ok' then abs(b.amt) end pamt
               from b)
  select jsonb_agg(jsonb_build_object('account_currency_id', p.id, 'account_kind', p.kind, 'currency', p.currency, 'status', p.st,
                   'presented_class', p.pclass, 'presented_amount', p.pamt::text, 'eliminated_r28', p.eliminated) order by p.kind, p.id),
         (select jsonb_object_agg(t.currency, jsonb_build_object('assets', t.assets::text, 'liabilities', t.liab::text,
                                  'known_net', (t.assets - t.liab)::text, 'eliminated_r28', t.el::text))
            from (select currency,
                         coalesce(sum(pamt) filter (where not eliminated and pclass = 'asset'), 0.0000) assets,
                         coalesce(sum(pamt) filter (where not eliminated and pclass = 'liability'), 0.0000) liab,
                         coalesce(sum(amt) filter (where eliminated), 0.0000) el
                    from p where st = 'ok' group by currency) t)
    into lines, tot from p;
  if exists (select 1 from jsonb_array_elements(coalesce(lines, '[]')) x where x->>'status' <> 'ok') then
    warn := array_append(warn, 'BALANCE_NOT_AVAILABLE'::text); end if;
  -- 9063: Unresolved Funds beside the known position, per currency (BR-ACC-6 items 1-4)
  select coalesce(jsonb_object_agg(u.currency, jsonb_build_object('o', u.o, 'i', u.i)), '{}') into unres                -- 9063
    from (select currency, coalesce(sum(exposure) filter (where exposure > 0), 0) o,                                     -- 9063
                 coalesce(-sum(exposure) filter (where exposure < 0), 0) i                                               -- 9063
            from bnx.unresolved_position(a, d, v) where exposure <> 0 group by currency) u;                              -- 9063
  select coalesce(jsonb_object_agg(cur, coalesce(tot->cur, jsonb_build_object('assets', '0.0000', 'liabilities', '0.0000',   -- 9063
                    'known_net', '0.0000', 'eliminated_r28', '0.0000'))                                                     -- 9063
                  || jsonb_build_object('unresolved_out', uo::text, 'unresolved_in', ui::text, 'signed_clearing', (uo - ui)::text,   -- 9063
                       'provisional_net', (coalesce((tot->cur->>'known_net')::numeric, 0) + uo - ui)::text,                -- 9063
                       'complete', uo = 0 and ui = 0)), '{}')                                                              -- 9063
    into tot                                                                                                               -- 9063
    from (select c.cur, coalesce((unres->c.cur->>'o')::numeric, 0.0000) uo, coalesce((unres->c.cur->>'i')::numeric, 0.0000) ui  -- 9063
            from (select jsonb_object_keys(coalesce(tot, '{}')) cur union select jsonb_object_keys(unres)) c) z;            -- 9063
  if unres <> '{}' then warn := array_append(warn, 'UNRESOLVED_FUNDS_OPEN'::text); end if;                                 -- 9063
  return bnx.rpt_envelope(a, v, d, null, warn) || jsonb_build_object('report', 'RP-01/1',
    'basis', 'book value at the ledger version; positive amounts for assets and for amounts owed; a credit on a card or loan is an asset (BR §4.2); '   -- 9063
             || 'known_net excludes Unresolved Funds, provisional_net = known_net + signed_clearing and is provisional, never final (BR-ACC-6)',   -- 9063
    'lines', coalesce(lines, '[]'), 'totals_by_currency', coalesce(tot, '{}'), 'evidence_refs', '[]'::jsonb);
end $$;

insert into bnx.function_scope values
 ('cmd_open_unresolved', null, false, false, false, 'app only (tier 2)'),
 ('cmd_resolve_unresolved', null, false, false, false, 'app only (tier 2)'),
 ('cmd_reverse_unresolved_resolution', null, false, false, false, 'app only (tier 2)'),
 ('q_rp15_unresolved_funds', 'finance.read', false, false, true, 'fin.reports.rp15');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_open_unresolved(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_open_unresolved","description":"command open_unresolved","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"amount":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"counterpart_account_currency_id":{"format":"uuid","type":"string"},"description":{},"kind":{},"transaction_date":{"format":"date","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.open_unresolved","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/open_unresolved","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_resolve_unresolved(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_resolve_unresolved","description":"command resolve_unresolved","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"amount":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"clearing_item_id":{"format":"uuid","type":"string"},"description":{},"ledger_account_id":{"format":"uuid","type":"string"},"transaction_date":{"format":"date","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.resolve_unresolved","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/resolve_unresolved","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_reverse_unresolved_resolution(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_reverse_unresolved_resolution","description":"command reverse_unresolved_resolution","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"clearing_item_id":{"format":"uuid","type":"string"},"journal_id":{"format":"uuid","type":"string"},"reason":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.reverse_unresolved_resolution","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/reverse_unresolved_resolution","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_rp15_unresolved_funds(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_rp15_unresolved_funds","description":"query rp15_unresolved_funds","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.rp15","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/rp15_unresolved_funds","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END
