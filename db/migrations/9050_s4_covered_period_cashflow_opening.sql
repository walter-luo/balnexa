-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9050_s4_covered_period_cashflow_opening.sql -- Issue-Log ISS-20261122-018 and -019 (skill work of 2026-11-22; Owner
-- confirmation 2026-11-22 10:04 America/Toronto "确认 9050"; docs/s4/S4_9050_Implementation_Notes.md).
--   NEW bnx.statement_covering: the period of a live statement of an account-currency that contains a date, or null.
--       Live: a statement Balnexa keeps (confirmed, complete, not withdrawn), or a statement draft that is not void,
--       superseded, stale or suspended (waiting for approval, approved, posting or posted).
--   MODIFY bnx.intake_validate (9049): V-14 (ISS-018). A transaction or transfer draft (AI or member) whose entry falls
--       inside the period of a live statement of an account it touches is held (HOLD:COVERED): that statement already holds
--       every transaction of its period, so the entry would be counted twice. Statement drafts keep V-05.
--   MODIFY bnx.cmd_post_transaction (9040): the same rule refuses a direct posting (COVERED_BY_STATEMENT).
--   MODIFY bnx.q_cashflow_statement (9013): R09 (ISS-019). An account that opens after the date counts as 0 for the
--       opening and closing, as in F1 and F5, with the warning BALANCE_BEFORE_OPENING; before, one such account left the
--       whole currency's opening, closing and reconciles null.
--   Changed lines of a MODIFY are marked "-- 9050".
-- Expand-only. No catalog change (signatures and tool metadata are unchanged).
set role bnx_definer;

-- ---------- NEW bnx.statement_covering ----------
create function bnx.statement_covering(p_acid uuid, p_date date) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select min(z.f::text || '..' || z.t::text)
    from (select sp.period_start f, sp.period_end t from bnx.statement_period sp
           where sp.account_currency_id = p_acid and sp.final and p_date between sp.period_start and sp.period_end
          union all
          select (o.scope->'statement'->>'period_from')::date, (o.scope->'statement'->>'period_to')::date
            from bnx.posting_plan o
           where o.scope ? 'statement' and (o.scope->>'account_currency_id')::uuid = p_acid
             and o.state not in ('void', 'superseded', 'stale', 'suspended')
             and p_date between (o.scope->'statement'->>'period_from')::date and (o.scope->'statement'->>'period_to')::date) z
   where p_acid is not null and p_date is not null
$$;

-- ---------- MODIFY bnx.intake_validate (9049) ----------
create or replace function bnx.intake_validate(p_plan uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare pl record; acid uuid; acc record; ac record; it record; r jsonb := '{}'; holds text[] := '{}'; et text; why text; lines jsonb;
        vnow bigint; st jsonb; n int; x text; cont jsonb;   -- 9043 cont
        dt text;                                            -- 9046
        mx text;                                                                                                         -- 9049
        cx text;                                                                                                         -- 9050
begin
  select * into pl from bnx.posting_plan where id = p_plan for update;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  acid := (pl.scope->>'account_currency_id')::uuid;
  select * into ac from bnx.account_currency where id = acid;
  select * into acc from bnx.account where id = ac.account_id;
  select version into vnow from bnx.ledger_state;
  -- V-01 identity: account active; institution eligible (grandfathered accounts keep posting) or no institution (cash)
  if acc.id is null or acc.state <> 'active' or (acc.institution_id is not null and not bnx.institution_eligible(acc.institution_id)
                                                 and not acc.institution_grandfathered) then
    r := r || '{"V-01":"HOLD:IDENTITY"}'; holds := array_append(holds, 'IDENTITY');
  else r := r || '{"V-01":"ok"}'; end if;
  -- V-02 currency agreement of every line with its ledger account and of R1 items with the plan's account
  if exists (select 1 from bnx.posting_plan_item i cross join lateral jsonb_array_elements(bnx.plan_item_lines(p_plan, i.payload)) l
              join bnx.ledger_account la on la.id = (l->>'ledger_account_id')::uuid
             where i.plan_id = p_plan and la.currency <> l->>'currency')
     or exists (select 1 from bnx.posting_plan_item i where i.plan_id = p_plan and i.payload ? 'currency' and i.payload->>'currency' <> ac.currency) then
    r := r || '{"V-02":"HOLD:CURRENCY"}'; holds := array_append(holds, 'CURRENCY');
  else r := r || '{"V-02":"ok"}'; end if;
  -- V-03 duplicates: source fingerprint repeated in the plan, already imported (source_txn) or in another live plan;
  --      evidence sha256 repeated in the plan
  if exists (select 1 from bnx.posting_plan_item i where i.plan_id = p_plan and i.payload ? 'source_fingerprint'
              group by i.payload->>'source_fingerprint' having count(*) > 1)
     or exists (select 1 from bnx.posting_plan_item i join bnx.source_txn s on s.account_currency_id = acid
                  and encode(s.source_fingerprint, 'hex') = i.payload->>'source_fingerprint' where i.plan_id = p_plan)
     or exists (select 1 from bnx.posting_plan_item i join bnx.posting_plan_item o on o.payload->>'source_fingerprint' = i.payload->>'source_fingerprint'
                  join bnx.posting_plan op on op.id = o.plan_id and op.id <> p_plan
                   and op.state not in ('void','superseded','stale','suspended') and (op.scope->>'account_currency_id')::uuid = acid
                 where i.plan_id = p_plan and i.payload ? 'source_fingerprint')
     or exists (select 1 from bnx.posting_plan_item i where i.plan_id = p_plan and i.payload ? 'evidence_sha256'
                 group by i.payload->>'evidence_sha256' having count(*) > 1) then
    r := r || '{"V-03":"HOLD:DUPLICATE"}'; holds := array_append(holds, 'DUPLICATE');
  else r := r || '{"V-03":"ok"}'; end if;
  -- V-04 statement balance chain: opening + rows = closing
  st := pl.scope->'statement';
  if st is not null then
    if (st->>'opening')::numeric + coalesce((select sum((i.payload->>'amount')::numeric) from bnx.posting_plan_item i where i.plan_id = p_plan), 0)
       <> (st->>'closing')::numeric then
      dt := 'ledger sign: opening ' || (st->>'opening') || ' + lines '                                                   -- 9046
            || trim_scale(coalesce((select sum((i.payload->>'amount')::numeric) from bnx.posting_plan_item i where i.plan_id = p_plan), 0))::text  -- 9046
            || ' = ' || trim_scale((st->>'opening')::numeric + coalesce((select sum((i.payload->>'amount')::numeric)        -- 9046
                                    from bnx.posting_plan_item i where i.plan_id = p_plan), 0))::text                       -- 9046
            || ', closing ' || (st->>'closing');                                                                            -- 9046
      r := r || jsonb_build_object('V-04', 'HOLD:BALANCE_CHAIN (' || dt || ')'); holds := array_append(holds, 'BALANCE_CHAIN');  -- 9046
    else r := r || '{"V-04":"ok"}'; end if;
  else r := r || '{"V-04":"n/a"}'; end if;
  -- V-05 coverage: a statement period overlapping an already approved/activated statement plan of the same account-currency
  if st is not null and exists (select 1 from bnx.posting_plan o where o.id <> p_plan and o.scope ? 'statement'
        and (o.scope->>'account_currency_id')::uuid = acid and o.state in ('approved','executing','sealed','activated')
        and daterange((o.scope->'statement'->>'period_from')::date, (o.scope->'statement'->>'period_to')::date, '[]')
            && daterange((st->>'period_from')::date, (st->>'period_to')::date, '[]')) then
    r := r || '{"V-05":"HOLD:COVERAGE"}'; holds := array_append(holds, 'COVERAGE');
  else r := r || jsonb_build_object('V-05', case when st is null then 'n/a' else 'ok' end); end if;
  -- V-06 fingerprints present for every row of an import
  if pl.kind = 'import' and exists (select 1 from bnx.posting_plan_item i where i.plan_id = p_plan
                                     and coalesce(i.payload->>'source_fingerprint', '') = '') and coalesce((pl.scope->>'require_fingerprints')::boolean, false) then
    r := r || '{"V-06":"HOLD:FINGERPRINT"}'; holds := array_append(holds, 'FINGERPRINT');
  else r := r || jsonb_build_object('V-06', case when coalesce((pl.scope->>'require_fingerprints')::boolean, false) then 'ok' else 'n/a' end); end if;
  -- V-07 economic-type rule pre-check (B6.1, 9008) on every item
  n := 0;
  for it in select * from bnx.posting_plan_item where plan_id = p_plan order by seq loop
    continue when it.payload ? 'matches_journal_id';     -- a matched line keeps the hand entry's type                   -- 9049
    et := bnx.plan_item_economic_type(it.payload);
    why := case when et is null then 'untyped' else bnx.economic_type_violation_lines(et, bnx.plan_item_lines(p_plan, it.payload)) end;
    if why is not null then n := n + 1; x := coalesce(x, 'seq ' || it.seq || ': ' || why); end if;
  end loop;
  if n > 0 then r := r || jsonb_build_object('V-07', 'HOLD:ECONOMIC_TYPE (' || x || ')'); holds := array_append(holds, 'ECONOMIC_TYPE');
  else r := r || '{"V-07":"ok"}'; end if;
  -- V-08 transfer pairs: both legs present (typed lines on two account-currencies) or the counter leg is a clearing account
  if exists (select 1 from bnx.posting_plan_item i where i.plan_id = p_plan
              and bnx.plan_item_economic_type(i.payload) in ('internal_transfer','card_repayment')
              and not exists (select 1 from jsonb_array_elements(bnx.plan_item_lines(p_plan, i.payload)) l
                                join bnx.ledger_account la on la.id = (l->>'ledger_account_id')::uuid where la.kind = 'clearing')
              and (select count(distinct ac2.id) from jsonb_array_elements(bnx.plan_item_lines(p_plan, i.payload)) l
                     join bnx.account_currency ac2 on ac2.ledger_account_id = (l->>'ledger_account_id')::uuid) < 2) then
    r := r || '{"V-08":"HOLD:TRANSFER_PAIR"}'; holds := array_append(holds, 'TRANSFER_PAIR');
  else r := r || '{"V-08":"ok"}'; end if;
  -- V-09 review queue: rows marked for review (uncategorized / needs_review) hold the plan
  if exists (select 1 from bnx.posting_plan_item i where i.plan_id = p_plan
              and (coalesce((i.payload->>'needs_review')::boolean, false) or (not i.payload ? 'lines' and not i.payload ? 'counter_ledger_account_id' and not i.payload ? 'matches_journal_id'))) then  -- 9049
    select string_agg(i.seq::text, ', ' order by i.seq) into dt from bnx.posting_plan_item i where i.plan_id = p_plan      -- 9046
       and (coalesce((i.payload->>'needs_review')::boolean, false) or (not i.payload ? 'lines' and not i.payload ? 'counter_ledger_account_id' and not i.payload ? 'matches_journal_id'));  -- 9049
    r := r || jsonb_build_object('V-09', 'HOLD:REVIEW_QUEUE (seq ' || dt || ')'); holds := array_append(holds, 'REVIEW_QUEUE');  -- 9046
  else r := r || '{"V-09":"ok"}'; end if;
  -- V-10 module flag of the plan's scope (9007)
  begin
    perform bnx.pol_require_module_for_ac(acid);
    r := r || '{"V-10":"ok"}';
  exception when sqlstate 'P0403' then
    r := r || jsonb_build_object('V-10', 'HOLD:SCOPE (' || sqlerrm || ')'); holds := array_append(holds, 'SCOPE');
  end;
  -- V-11 statement continuity (9043): the opening balance meets the closing balance of the nearest earlier live statement of
  --      the same account-currency. A break holds the plan unless a member recorded an explanation; a calendar gap with
  --      matching balances is a finding only (no activity is the usual cause)
  if st is not null then                                                                                                 -- 9043
    cont := bnx.statement_continuity(p_plan);                                                                            -- 9043
    if cont->>'status' = 'break' then                                                                                    -- 9043
      r := r || jsonb_build_object('V-11', 'HOLD:BALANCE_BREAK (previous closing ' || (cont->>'previous_closing') || ' on '   -- 9043
                                   || (cont->>'previous_period_to') || ', opening ' || (cont->>'opening') || ')');        -- 9043
      holds := array_append(holds, 'BALANCE_BREAK');                                                                     -- 9043
    elsif cont->>'status' = 'gap' then                                                                                   -- 9043
      r := r || jsonb_build_object('V-11', 'FINDING:GAP (' || (cont->>'gap_from') || '..' || (cont->>'gap_to') || ')');   -- 9043
    else r := r || jsonb_build_object('V-11', cont->>'status'); end if;                                                  -- 9043
  else r := r || '{"V-11":"n/a"}'; end if;                                                                               -- 9043
  -- V-12 opening anchor (9043): no item may fall before the opening anchor of a household account it touches; the posting
  --      worker would refuse it after approval (POSTINGS_BEFORE_ANCHOR). For history the anchor moves to the earliest statement
  if exists (select 1 from bnx.posting_plan_item i                                                                       -- 9043
               cross join lateral jsonb_array_elements(bnx.plan_item_lines(p_plan, i.payload)) l                          -- 9043
               join bnx.account_currency x on x.ledger_account_id = (l->>'ledger_account_id')::uuid                        -- 9043
              where i.plan_id = p_plan                                                                                    -- 9043
                and (i.payload->>'transaction_date')::date < (bnx.anchor_at(x.id, 9223372036854775807)).anchor_date) then -- 9043
    -- 9046: name the items (seq and date) and the opening date they fall before; the account is not named, since an AI
    --       connection may not see the other account
    select string_agg(z.t, '; ' order by z.seq) into dt from (                                                           -- 9046
      select distinct i.seq, 'seq ' || i.seq || ' ' || (i.payload->>'transaction_date') || ' before opening '               -- 9046
             || (bnx.anchor_at(x.id, 9223372036854775807)).anchor_date::text t                                              -- 9046
        from bnx.posting_plan_item i cross join lateral jsonb_array_elements(bnx.plan_item_lines(p_plan, i.payload)) l      -- 9046
        join bnx.account_currency x on x.ledger_account_id = (l->>'ledger_account_id')::uuid                                -- 9046
       where i.plan_id = p_plan                                                                                            -- 9046
         and (i.payload->>'transaction_date')::date < (bnx.anchor_at(x.id, 9223372036854775807)).anchor_date) z;           -- 9046
    r := r || jsonb_build_object('V-12', 'HOLD:BEFORE_OPENING (' || dt || ')'); holds := array_append(holds, 'BEFORE_OPENING');  -- 9046
  else r := r || '{"V-12":"ok"}'; end if;                                                                                -- 9043
  -- V-13 matched hand entries (ISS-014): each matched line names a posted entry that moves this account by exactly the  -- 9049
  --      line amount, lies within 7 days of the line, is not corrected, not already a statement line's and not matched twice  -- 9049
  select string_agg('seq ' || i.seq || ' ' || bnx.statement_match_problem(p_plan, i.seq, (i.payload->>'matches_journal_id')::uuid, vnow),  -- 9049
                    '; ' order by i.seq) into mx                                                                         -- 9049
    from bnx.posting_plan_item i where i.plan_id = p_plan and i.payload ? 'matches_journal_id'                           -- 9049
     and bnx.statement_match_problem(p_plan, i.seq, (i.payload->>'matches_journal_id')::uuid, vnow) is not null;         -- 9049
  if mx is not null then r := r || jsonb_build_object('V-13', 'HOLD:MATCH (' || mx || ')'); holds := array_append(holds, 'MATCH');  -- 9049
  else r := r || jsonb_build_object('V-13', case when exists (select 1 from bnx.posting_plan_item i where i.plan_id = p_plan  -- 9049
                                                                and i.payload ? 'matches_journal_id') then 'ok' else 'n/a' end); end if;  -- 9049
  -- V-14 covered period (ISS-018): an entry that is not part of a statement may not fall inside the period of a live      -- 9050
  --      statement of an account it touches; that statement already holds every transaction of its period             -- 9050
  if st is null then                                                                                                     -- 9050
    select string_agg(z.t, '; ' order by z.seq) into cx from (                                                           -- 9050
      select distinct i.seq, 'seq ' || i.seq || ' ' || (i.payload->>'transaction_date') || ' in statement '                -- 9050
             || bnx.statement_covering(x.id, (i.payload->>'transaction_date')::date) t                                     -- 9050
        from bnx.posting_plan_item i cross join lateral jsonb_array_elements(bnx.plan_item_lines(p_plan, i.payload)) l      -- 9050
        join bnx.account_currency x on x.ledger_account_id = (l->>'ledger_account_id')::uuid                                -- 9050
       where i.plan_id = p_plan                                                                                            -- 9050
         and bnx.statement_covering(x.id, (i.payload->>'transaction_date')::date) is not null) z;                          -- 9050
    if cx is not null then r := r || jsonb_build_object('V-14', 'HOLD:COVERED (' || cx || ')'); holds := array_append(holds, 'COVERED');  -- 9050
    else r := r || '{"V-14":"ok"}'; end if;                                                                             -- 9050
  else r := r || '{"V-14":"n/a"}'; end if;                                                                              -- 9050
  update bnx.posting_plan set validation_result = r, hold_reasons = holds, validated_at_version = last_validated_version where id = p_plan;
  return jsonb_build_object('validation_result', r, 'hold_reasons', to_jsonb(holds), 'validated_at_version', pl.last_validated_version);
end $$;


-- ---------- MODIFY bnx.cmd_post_transaction (9040) ----------
create or replace function bnx.cmd_post_transaction(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; j uuid;
        cv text;                                                                                                         -- 9050
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'post_transaction', cmd); if rc is not null then return rc; end if;
  if coalesce(cmd->>'economic_type','') in ('opening_balance','correction_reversal','correction_replacement','') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'economic_type'); end if;
  if coalesce(btrim(cmd->>'description'), '') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'description'); end if;   -- 9040
  -- ISS-018: a direct posting may not fall inside the period of a live statement of an account it touches         -- 9050
  select string_agg(distinct bnx.statement_covering(x.id, (cmd->>'transaction_date')::date), '; ') into cv          -- 9050
    from jsonb_array_elements(case when jsonb_typeof(cmd->'lines') = 'array' then cmd->'lines' else '[]' end) l       -- 9050
    join bnx.account_currency x on x.ledger_account_id = (l->>'ledger_account_id')::uuid                                -- 9050
   where bnx.statement_covering(x.id, (cmd->>'transaction_date')::date) is not null;                                    -- 9050
  if cv is not null then perform bnx.fail('COVERED_BY_STATEMENT', 'P0409', cv); end if;                                -- 9050
  v := bnx.next_version();
  j := bnx.insert_journal(a, v, null, cmd->>'economic_type', (cmd->>'transaction_date')::date, (cmd->>'posting_date')::date,
         cmd->>'description', cmd->'lines', case when cmd ? 'original_amount' then bnx.dec(cmd, 'original_amount') end,
         cmd->>'original_currency', case when cmd ? 'settled_rate' then (cmd->>'settled_rate')::numeric end, null);
  perform bnx.audit(a, 'post_transaction', jsonb_build_object('journal_id', j), cmd, v);
  insert into bnx.outbox(topic, payload, created_version) values ('journal.posted', jsonb_build_object('journal_id', j), v);
  return bnx.idem_end(a, 'post_transaction', cmd, jsonb_build_object('journal_id', j, 'ledger_version', v, 'status', 'committed'));
end $$;

-- ---------- MODIFY bnx.q_cashflow_statement (9013) ----------
create or replace function bnx.q_cashflow_statement(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d0 date; d1 date; liq uuid[]; res jsonb := '{}'; c text; op numeric; cl numeric;
        fl jsonb; s numeric; ok boolean; warn text[] := '{}';
        bo boolean;                                                                                                      -- 9050
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d0 := (q->>'date_from')::date; d1 := (q->>'date_to')::date;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date_from or date_to'); end;
  if d0 is null or d1 is null or d1 < d0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'range'); end if;
  liq := array(select ac.id from bnx.actor_visible_acs(a) x join bnx.account_currency ac on ac.id = x join bnx.account acc on acc.id = ac.account_id
                where acc.kind in ('bank_deposit','cash','e_wallet'));
  for c in select distinct ac.currency from bnx.account_currency ac where ac.id = any(liq) order by 1 loop
    ok := true;
    -- ISS-019: an account that opens after the date counts as 0, as in F1 and F5, and is named by a warning; only     -- 9050
    --          another status (no opening at all) leaves the opening or closing unavailable                             -- 9050
    select coalesce(sum(b.amount) filter (where b.status = 'ok'), 0), bool_and(b.status in ('ok', 'BEFORE_OPENING')),     -- 9050
           bool_or(b.status = 'BEFORE_OPENING') into op, ok, bo                                                          -- 9050
      from unnest(liq) x join bnx.account_currency ac on ac.id = x and ac.currency = c                                   -- 9050
      cross join lateral bnx.balance_at(x, d0 - 1, v) b;                                                                  -- 9050
    select coalesce(sum(b.amount) filter (where b.status = 'ok'), 0), ok and bool_and(b.status in ('ok', 'BEFORE_OPENING')),  -- 9050
           bo or bool_or(b.status = 'BEFORE_OPENING') into cl, ok, bo                                                    -- 9050
      from unnest(liq) x join bnx.account_currency ac on ac.id = x and ac.currency = c                                   -- 9050
      cross join lateral bnx.balance_at(x, d1, v) b;                                                                      -- 9050
    if bo and not ('BALANCE_BEFORE_OPENING' = any(warn)) then warn := array_append(warn, 'BALANCE_BEFORE_OPENING'::text); end if;  -- 9050
    select coalesce(jsonb_object_agg(f.flow_class, jsonb_build_object('inflow', f.i::text, 'outflow', f.o::text, 'net', (f.i + f.o)::text)), '{}'),
           coalesce(sum(f.i + f.o), 0) into fl, s
      from (select r.flow_class, sum(greatest(jl.amount, 0)) i, sum(least(jl.amount, 0)) o
              from bnx.visible_at(v) x join bnx.journal_line jl on jl.journal_id = x.journal_id
              join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(liq) and ac.currency = c
              join bnx.economic_type_rule r on r.economic_type::text = bnx.effective_economic_type(x.journal_id)
             where bnx.effective_posting_date(x.journal_id, v) between d0 and d1 group by 1) f;
    if not ok and not ('BALANCE_NOT_AVAILABLE' = any(warn)) then warn := array_append(warn, 'BALANCE_NOT_AVAILABLE'::text); end if;  -- 9050
    res := res || jsonb_build_object(c, jsonb_build_object('opening', case when ok then op::text end, 'closing', case when ok then cl::text end,
             'flows', fl, 'operating_net', coalesce(fl->'OPERATING'->>'net', '0'),
             'reconciles', case when ok then op + s = cl end));
  end loop;
  return bnx.rpt_envelope(a, v, d1, null, warn) || jsonb_build_object('report', 'R09/1', 'date_from', d0, 'date_to', d1,
    'basis', 'cash movements on visible bank, cash and e-wallet accounts, classed by bnx.economic_type_rule.flow_class of the effective type',
    'by_currency', res, 'evidence_refs', '[]'::jsonb);
end $$;

select bnx.apply_grants();
