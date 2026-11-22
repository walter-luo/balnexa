-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9051_s4_transfer_second_side_correction_links.sql -- Issue-Log ISS-20261122-020, -021 and -022 (skill balnexa-reconcile
-- test of 2026-11-22; Owner confirmation 2026-11-22 12:13 America/Toronto "确认 9051"; docs/s4/S4_9051_Implementation_Notes.md).
--   MODIFY bnx.statement_match_problem (9049): ISS-021. A statement line may name a journal that a statement line of ANOTHER
--       account already holds: the other side of a transfer between two household accounts that both get statements links
--       to the transfer journal the first statement posted, instead of posting it again. Only a row of the same
--       account-currency holding the journal still refuses the match.
--       ISS-023: an entry posted through an approved plan (a W2 draft, another statement) counts as posted; until now only
--       direct postings could be matched, because the check read journal_entry.ledger_version alone.
--   MODIFY bnx.intake_validate (9050): ISS-021. V-14 also checks a statement draft's lines that move another household
--       account: a transfer line dated inside a live statement draft of that other account is held (HOLD:COVERED), because
--       that statement already posted the transfer; the line must name it (matches_journal_id). A statement draft with no
--       such line now shows V-14 ok instead of n/a.
--   NEW bnx.relink_corrected_source_rows + MODIFY bnx.cmd_correct_transaction (9030): ISS-020. A correction carries the
--       links of the statement rows of the corrected journal to the replacement when the replacement moves each row's
--       account by the same amount; the rows no longer show as unmatched. ISS-022: the replacement may carry its own
--       economic type (replacement.economic_type); without it the original's type is kept, as before.
--   Back-fill: statement rows still linked to a corrected journal are moved to its replacement on the same terms.
--   Changed lines of a MODIFY are marked "-- 9051".
-- Expand-only.
set role bnx_definer;

-- ---------- NEW bnx.relink_corrected_source_rows ----------
-- moves the current link of every statement row held by p_original to p_replacement when the replacement moves the row's
-- account-currency by the same amount as the original; returns the number of rows moved
create function bnx.relink_corrected_source_rows(p_original uuid, p_replacement uuid, p_v bigint) returns int
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare r record; n int := 0;
begin
  if p_replacement is null then return 0; end if;
  for r in select l.source_txn_id, s.account_currency_id,
                  coalesce((select js.role from bnx.journal_source js where js.journal_id = p_original and js.source_txn_id = l.source_txn_id),
                           'origin') role
             from bnx.source_txn_current_link l join bnx.source_txn s on s.id = l.source_txn_id
            where l.journal_id = p_original order by l.source_txn_id loop
    if bnx.journal_movement(p_replacement, r.account_currency_id) is distinct from bnx.journal_movement(p_original, r.account_currency_id)
    then continue; end if;
    insert into bnx.source_link_event(source_txn_id, journal_id, event, batch_id, recorded_version)
    values (r.source_txn_id, p_original, 'released', null, p_v);
    insert into bnx.journal_source(journal_id, source_txn_id, role) values (p_replacement, r.source_txn_id, r.role)
    on conflict do nothing;
    insert into bnx.source_link_event(source_txn_id, journal_id, event, batch_id, recorded_version)
    values (r.source_txn_id, p_replacement, 'linked', null, p_v);
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------- MODIFY bnx.statement_match_problem (9049) ----------
create or replace function bnx.statement_match_problem(p_plan uuid, p_seq int, p_j uuid, p_v bigint) returns text
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare pl record; it record; je record; acid uuid;
begin
  select * into pl from bnx.posting_plan where id = p_plan;
  select * into it from bnx.posting_plan_item where plan_id = p_plan and seq = p_seq;
  acid := (pl.scope->>'account_currency_id')::uuid;
  select * into je from bnx.journal_entry where id = p_j;
  -- ISS-023: an entry posted through an approved plan (a draft, a statement) has its version on the activation of its   -- 9051
  --          posting batch, not on journal_entry.ledger_version; it counts as posted too                                  -- 9051
  if je.id is null or not ((je.ledger_version is not null and je.ledger_version <= p_v)                                   -- 9051
                           or exists (select 1 from bnx.posting_batch_event ev where ev.batch_id = je.posting_batch_id     -- 9051
                                        and ev.event = 'activated' and ev.recorded_version <= p_v)) then                   -- 9051
    return 'matched entry not found or not posted'; end if;                                                               -- 9051
  if exists (select 1 from bnx.journal_correction c where c.original_journal_id = p_j or c.reversal_journal_id = p_j) then
    return 'matched entry was corrected or is a reversal'; end if;
  -- ISS-021: only a row of this account-currency holds the entry; the other side of a transfer may name the journal the    -- 9051
  --          first statement's line posted                                                                               -- 9051
  if exists (select 1 from bnx.source_txn_current_link l join bnx.source_txn s on s.id = l.source_txn_id                     -- 9051
             where l.journal_id = p_j and s.account_currency_id = acid) then                                              -- 9051
    return 'matched entry already belongs to a statement line'; end if;
  if exists (select 1 from bnx.posting_plan_item o where o.plan_id = p_plan and o.seq <> p_seq
              and o.payload->>'matches_journal_id' = p_j::text) then return 'matched entry named by two lines'; end if;
  if exists (select 1 from bnx.posting_plan_item o join bnx.posting_plan op on op.id = o.plan_id
              where o.plan_id <> p_plan and o.payload->>'matches_journal_id' = p_j::text
                and op.state in ('frozen','approved','executing','sealed')) then return 'matched entry named by another draft'; end if;
  if bnx.journal_movement(p_j, acid) is distinct from (it.payload->>'amount')::numeric then
    return 'matched entry moves this account by ' || coalesce(trim_scale(bnx.journal_movement(p_j, acid))::text, 'nothing')
           || ', the line by ' || (it.payload->>'amount'); end if;
  if abs(je.transaction_date - (it.payload->>'transaction_date')::date) > 7 then
    return 'matched entry dated ' || je.transaction_date || ', more than 7 days from the line'; end if;
  return null;
end $$;

-- ---------- MODIFY bnx.intake_validate (9050) ----------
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
  -- 9051 (ISS-021): a statement draft's line that moves another household account (a transfer) is checked against that    -- 9051
  --      account's statements too; a line that names an existing entry (matches_journal_id) posts nothing and is skipped   -- 9051
  if true then                                                                                                           -- 9051
    select string_agg(z.t, '; ' order by z.seq) into cx from (                                                           -- 9050
      select distinct i.seq, 'seq ' || i.seq || ' ' || (i.payload->>'transaction_date') || ' in statement '                -- 9050
             || bnx.statement_covering(x.id, (i.payload->>'transaction_date')::date) t                                     -- 9050
        from bnx.posting_plan_item i cross join lateral jsonb_array_elements(bnx.plan_item_lines(p_plan, i.payload)) l      -- 9050
        join bnx.account_currency x on x.ledger_account_id = (l->>'ledger_account_id')::uuid                                -- 9050
       where i.plan_id = p_plan                                                                                            -- 9050
         and (st is null or (x.id <> acid and not i.payload ? 'matches_journal_id'))                                      -- 9051
         and bnx.statement_covering(x.id, (i.payload->>'transaction_date')::date) is not null) z;                          -- 9050
    if cx is not null then r := r || jsonb_build_object('V-14', 'HOLD:COVERED (' || cx || ')'); holds := array_append(holds, 'COVERED');  -- 9050
    else r := r || '{"V-14":"ok"}'; end if;                                                                             -- 9050
  end if;                                                                                                               -- 9051
  update bnx.posting_plan set validation_result = r, hold_reasons = holds, validated_at_version = last_validated_version where id = p_plan;
  return jsonb_build_object('validation_result', r, 'hold_reasons', to_jsonb(holds), 'validated_at_version', pl.last_validated_version);
end $$;

-- ---------- MODIFY bnx.cmd_correct_transaction (9030) ----------
create or replace function bnx.cmd_correct_transaction(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; o record; rj uuid; nj uuid; lines jsonb; ac uuid;
        et text;                                                                                                         -- 9051
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'correct_transaction', cmd); if rc is not null then return rc; end if;
  select je.* into o from bnx.journal_entry je join bnx.visible_at(9223372036854775807) vv on vv.journal_id = je.id
   where je.id = (cmd->>'journal_id')::uuid;
  if not found or o.economic_type in ('correction_reversal','opening_balance') then perform bnx.fail('NOT_CORRECTABLE', 'P0422'); end if;
  for ac in select ac2.id from bnx.journal_line jl join bnx.account_currency ac2 on ac2.ledger_account_id = jl.ledger_account_id
             where jl.journal_id = o.id loop
    if not bnx.actor_can_post(a, ac) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  end loop;
  if exists (select 1 from bnx.journal_correction where original_journal_id = o.id) then perform bnx.fail('ALREADY_CORRECTED', 'P0409'); end if;
  v := bnx.next_version();
  select jsonb_agg(jsonb_build_object('ledger_account_id', ledger_account_id, 'currency', currency, 'amount', (-amount)::text))
    into lines from bnx.journal_line where journal_id = o.id;
  rj := bnx.insert_journal(a, v, null, 'correction_reversal', o.transaction_date, bnx.effective_posting_date(o.id, v),
          'Reversal: ' || o.description, lines, null, null, null, null);
  if cmd ? 'replacement' then
    -- ISS-022: the replacement may carry its own type (the original's type is kept when none is given)               -- 9051
    et := coalesce(nullif(cmd->'replacement'->>'economic_type', ''), 'correction_replacement');                         -- 9051
    if et in ('opening_balance', 'correction_reversal', 'interledger_transfer', 'clearing_resolution')                    -- 9051
       or not exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid                                       -- 9051
                       where t.typname = 'economic_type' and e.enumlabel = et) then                                        -- 9051
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'replacement.economic_type'); end if;                              -- 9051
    nj := bnx.insert_journal(a, v, null, et, (cmd->'replacement'->>'transaction_date')::date,                          -- 9051
            (cmd->'replacement'->>'posting_date')::date, cmd->'replacement'->>'description', cmd->'replacement'->'lines',
            null, null, null, null);
  end if;
  insert into bnx.journal_correction values (o.id, rj, nj, coalesce(cmd->>'reason','correction'), v);
  perform bnx.relink_corrected_source_rows(o.id, nj, v);                                                               -- 9051
  perform bnx.audit(a, 'correct_transaction', jsonb_build_object('original_journal_id', o.id, 'reversal_journal_id', rj, 'replacement_journal_id', nj), cmd, v);   -- 9030
  return bnx.idem_end(a, 'correct_transaction', cmd, jsonb_build_object('reversal_journal_id', rj, 'replacement_journal_id', nj, 'ledger_version', v));
end $$;

-- ---------- back-fill (ISS-020): rows still linked to a corrected journal follow its replacement ----------
do $$
declare v bigint; c record; n int := 0; pass int := 0; moved int;
begin
  loop
    pass := pass + 1; moved := 0;
    for c in select jc.original_journal_id o, jc.replacement_journal_id nj from bnx.journal_correction jc
              where jc.replacement_journal_id is not null
                and exists (select 1 from bnx.source_txn_current_link l where l.journal_id = jc.original_journal_id)
              order by jc.recorded_version, jc.original_journal_id loop
      if v is null then v := bnx.next_version(); end if;
      moved := moved + bnx.relink_corrected_source_rows(c.o, c.nj, v);
    end loop;
    n := n + moved;
    exit when moved = 0 or pass >= 10;
  end loop;
  raise notice '9051 back-fill: % statement row link(s) moved to replacement journals', n;
end $$;

select bnx.apply_grants();
