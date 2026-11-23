-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9052_s4_recon_correction_pairs.sql -- Issue-Log ISS-20261122-024 (skill balnexa-reconcile re-test on V1.0-R12, 2026-11-22;
-- Owner confirmation 2026-11-23 07:33 America/Toronto "9052：修 ISS-024"; docs/s4/S4_9052_Implementation_Notes.md).
--   NEW bnx.journal_leg_counts_at: a journal is a ledger leg at a version when it counts (bnx.journal_counts_at) and it is
--       not the reversal of a correction recorded at or before that version. journal_counts_at already leaves out the
--       corrected original; its reversal nets the original to zero, so the two are left out together and only the
--       replacement (if any) stays.
--   MODIFY bnx.recon_evaluate_statement (9012): RC-07, RC-02 and RC-03 (and through them the RC-14 candidate set) use
--       journal_leg_counts_at. Before, a correction inside a statement period gave two RC-03 findings that cancel each
--       other (reversal and replacement), so the item findings never closed the difference (C4) and stayed probable.
--   MODIFY bnx.match_leg_candidates (9012): a correction's reversal is no longer offered as a ledger leg for a statement row.
--   Reconciliation runs and exceptions already recorded are not changed; a new run gives the corrected findings.
--   Changed lines of a MODIFY are marked "-- 9052".
-- Expand-only.
set role bnx_definer;

-- ---------- NEW bnx.journal_leg_counts_at ----------
create function bnx.journal_leg_counts_at(p_journal uuid, p_v bigint) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select bnx.journal_counts_at(p_journal, p_v)
     and not exists (select 1 from bnx.journal_correction jc where jc.reversal_journal_id = p_journal and jc.recorded_version <= p_v)
$$;

-- ---------- MODIFY bnx.recon_evaluate_statement (9012) ----------
create or replace function bnx.recon_evaluate_statement(p_statement uuid, p_v bigint, p_accept_stage1_fail boolean default false) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare st record; sp record; prev record; ac record; mu int; eo text; bal bnx.balance_result; pre bnx.balance_result;
        rows_sum numeric; arith_diff numeric; s1 text; s1j jsonb; s2 text := 'not_evaluated'; why text; cmpv numeric; ledg numeric; d numeric;
        pend int; gap boolean := false; chain text; f jsonb := '[]'; r record; j uuid; mv numeric; other uuid; rem numeric;
        det_sum numeric := 0; det_n int := 0; cands numeric[] := '{}'; cand_ref jsonb := '[]'; ss jsonb; c2 jsonb; c3 jsonb; c4ok boolean;
        c5 jsonb; x jsonb; out jsonb := '[]'; competing boolean := false;
begin
  select * into sp from bnx.statement_period_at(p_v) x where x.statement_id = p_statement;
  if sp.statement_id is null then return jsonb_build_object('error', 'STATEMENT_NOT_AVAILABLE'); end if;
  select ac0.id, ac0.currency, ac0.ledger_account_id, cu.minor_units into ac from bnx.account_currency ac0
    join bnx.currency cu on cu.code = ac0.currency where ac0.id = sp.account_currency_id;
  mu := ac.minor_units;
  select e.integrity_state into eo from bnx.document dct join bnx.evidence_object e on e.id = dct.evidence_object_id where dct.id = sp.document_id;
  -- ---------- stage 1 (§D2) ----------
  select coalesce(sum(t.amount), 0) into rows_sum from bnx.source_txn t
   where t.account_currency_id = ac.id and t.posting_date between sp.period_start and sp.period_end;
  select p.* into prev from bnx.statement_period_at(p_v) p
   where p.account_currency_id = ac.id and p.final and coalesce(p.version_role, 'sole') in ('sole','authoritative')
     and p.statement_id <> p_statement and p.period_end < coalesce(sp.period_end, 'infinity')
   order by p.period_end desc limit 1;
  chain := case when prev.statement_id is null then 'first'
                when sp.period_start is null or sp.opening_balance is null then 'insufficient_data'
                when prev.period_end + 1 < sp.period_start then 'gap'
                when prev.period_end >= sp.period_start then 'overlap'
                when bnx.recon_eq(prev.closing_balance, prev.sign_convention) = bnx.recon_eq(sp.opening_balance, sp.sign_convention) then 'pass'
                else 'opening_differs' end;
  if sp.opening_balance is null or sp.closing_balance is null or sp.period_start is null or sp.period_end is null then
    s1 := 'insufficient_data';
  else
    arith_diff := bnx.recon_eq(sp.opening_balance, sp.sign_convention) + rows_sum - bnx.recon_eq(sp.closing_balance, sp.sign_convention);
    s1 := case when arith_diff = 0 then 'pass' when p_accept_stage1_fail then 'fail_accepted_by_member' else 'fail' end;
  end if;
  s1j := jsonb_build_object('S1-ARITH', case when arith_diff is null then 'insufficient_data' when arith_diff = 0 then 'pass' else 'fail' end,
                            'arith_difference', arith_diff::text, 'S1-RUNBAL', 'not_available', 'S1-CHAIN', chain,
                            'previous_statement_id', prev.statement_id, 'S1-PERIOD', 'pass', 'S1-CURRENCY', 'pass', 'rows', rows_sum::text);
  select count(distinct je.posting_batch_id) into pend from bnx.journal_entry je join bnx.journal_line jl on jl.journal_id = je.id
   where jl.ledger_account_id = ac.ledger_account_id and je.posting_batch_id is not null and not bnx.journal_counts_at(je.id, p_v)
     and not exists (select 1 from bnx.posting_batch_event ev where ev.batch_id = je.posting_batch_id and ev.event = 'voided');
  -- ---------- stage 2 (§D3) ----------
  if not sp.confirmed then why := 'not_confirmed';
  elsif coalesce(sp.version_role, 'sole') not in ('sole','authoritative') then why := 'version_role';
  elsif s1 not in ('pass','fail_accepted_by_member') then why := 'stage1_' || s1;
  else
    cmpv := bnx.recon_eq(sp.closing_balance, sp.sign_convention);
    bal := bnx.balance_at(ac.id, sp.period_end, p_v);
    if bal.status = 'NO_OPENING' then s2 := 'no_opening';
    elsif bal.status = 'BEFORE_OPENING' then s2 := 'before_opening';
    else
      ledg := bal.amount; d := cmpv - ledg;
      gap := bnx.recon_coverage_gap(ac.id, (bal.anchor).anchor_date, sp.period_end, p_v);
      s2 := case when gap then 'incomplete_history' when d = 0 then 'matched' else 'difference_open' end;
    end if;
  end if;
  -- ---------- deterministic rules (§D4) ----------
  if s2 in ('difference_open','incomplete_history','matched') then
    -- RC-01 / RC-05 (subtype) missing in ledger, RC-07 same amount and date on another account-currency, RC-08 FX settlement,
    -- RC-04 (b) row linked to a journal posted after the period, RC-02 duplicate journal
    for r in select t.* from bnx.source_txn t where t.account_currency_id = ac.id and t.posting_date between sp.period_start and sp.period_end
               order by t.posting_date, t.id loop
      j := bnx.source_link_at(r.id, p_v);
      if j is null then
        f := f || jsonb_build_object('rule', case when r.normalized_description ~* '\m(fee|fees|interest|service charge|frais|interets|intérêts)\M'
                                                  then 'RC-05' else 'RC-01' end, 'effect', r.amount, 'items', jsonb_build_array(jsonb_build_object('source_txn_id', r.id)));
        for other in select je.id from bnx.journal_entry je join bnx.journal_line jl on jl.journal_id = je.id
                       join bnx.account_currency oac on oac.ledger_account_id = jl.ledger_account_id and oac.id <> ac.id and oac.currency = ac.currency
                      where jl.amount = r.amount and bnx.effective_posting_date(je.id, p_v) = r.posting_date and bnx.journal_leg_counts_at(je.id, p_v)   -- 9052
                        and not exists (select 1 from bnx.source_link_event e where e.journal_id = je.id and e.recorded_version <= p_v
                                          and e.event = 'linked') loop
          f := f || jsonb_build_object('rule', 'RC-07', 'effect', r.amount, 'alternative', true,
                                       'items', jsonb_build_array(jsonb_build_object('source_txn_id', r.id), jsonb_build_object('journal_id', other)));
        end loop;
      else
        mv := bnx.journal_movement(j, ac.id);
        if bnx.effective_posting_date(j, p_v) > sp.period_end then
          f := f || jsonb_build_object('rule', 'RC-04', 'effect', r.amount, 'items', jsonb_build_array(jsonb_build_object('source_txn_id', r.id),
                                       jsonb_build_object('journal_id', j)), 'timing', 'ledger_after_period');
        elsif mv is distinct from r.amount and (select je.original_currency from bnx.journal_entry je where je.id = j) is not null then
          f := f || jsonb_build_object('rule', 'RC-08', 'effect', r.amount - coalesce(mv, 0), 'items',
                                       jsonb_build_array(jsonb_build_object('source_txn_id', r.id), jsonb_build_object('journal_id', j)));
        end if;
        for other in select je.id from bnx.journal_entry je join bnx.journal_line jl on jl.journal_id = je.id
                      where jl.ledger_account_id = ac.ledger_account_id and je.id <> j and jl.amount = r.amount
                        and bnx.effective_posting_date(je.id, p_v) = bnx.effective_posting_date(j, p_v) and bnx.journal_leg_counts_at(je.id, p_v)   -- 9052
                        and not exists (select 1 from bnx.source_link_event e where e.journal_id = je.id and e.recorded_version <= p_v and e.event = 'linked')
                        and (select count(*) from bnx.source_txn t2 where t2.account_currency_id = ac.id and t2.amount = r.amount
                               and t2.posting_date = r.posting_date) = 1 loop
          f := f || jsonb_build_object('rule', 'RC-02', 'effect', -r.amount, 'items', jsonb_build_array(jsonb_build_object('source_txn_id', r.id),
                                       jsonb_build_object('journal_id', j), jsonb_build_object('journal_id', other)), 'duplicate_journal_id', other);
        end loop;
      end if;
    end loop;
    -- RC-03 ledger legs in the period with no statement row (RC-04 (a) when the row is in a later statement; RC-02 duplicates excluded)
    for r in select je.id jid, bnx.journal_movement(je.id, ac.id) amt from bnx.journal_entry je
              where exists (select 1 from bnx.journal_line jl where jl.journal_id = je.id and jl.ledger_account_id = ac.ledger_account_id)
                and bnx.journal_leg_counts_at(je.id, p_v) and bnx.effective_posting_date(je.id, p_v) between sp.period_start and sp.period_end   -- 9052
                and not exists (select 1 from bnx.source_txn t where t.account_currency_id = ac.id and t.posting_date between sp.period_start
                                  and sp.period_end and bnx.source_link_at(t.id, p_v) = je.id)
                and not exists (select 1 from jsonb_array_elements(f) y where y->>'duplicate_journal_id' = je.id::text)
                and je.economic_type <> 'opening_balance'
              order by je.posting_date, je.id loop
      if exists (select 1 from bnx.source_txn t where t.account_currency_id = ac.id and t.posting_date > sp.period_end
                   and bnx.source_link_at(t.id, p_v) = r.jid) then
        f := f || jsonb_build_object('rule', 'RC-04', 'effect', -r.amt, 'items', jsonb_build_array(jsonb_build_object('journal_id', r.jid)),
                                     'timing', 'row_in_later_statement');
      else
        f := f || jsonb_build_object('rule', 'RC-03', 'effect', -r.amt, 'items', jsonb_build_array(jsonb_build_object('journal_id', r.jid)));
      end if;
    end loop;
    -- RC-06 open clearing items (transfer legs) on the account-currency
    for r in select c.id, c.amount from bnx.clearing_item c where c.account_currency_id = ac.id and bnx.journal_counts_at(c.opened_journal, p_v)
               and not exists (select 1 from bnx.clearing_item_event e where e.clearing_item_id = c.id and e.event = 'resolved'
                                 and e.recorded_version <= p_v) loop
      f := f || jsonb_build_object('rule', 'RC-06', 'effect', null, 'items', jsonb_build_array(jsonb_build_object('clearing_item_id', r.id)),
                                   'clearing_amount', r.amount);
    end loop;
    -- RC-10 the first statement's opening against the ledger on the day before the period
    if chain = 'first' and sp.opening_balance is not null then
      pre := bnx.balance_at(ac.id, sp.period_start - 1, p_v);
      if pre.status = 'ok' and bnx.recon_eq(sp.opening_balance, sp.sign_convention) <> pre.amount then
        f := f || jsonb_build_object('rule', 'RC-10', 'effect', bnx.recon_eq(sp.opening_balance, sp.sign_convention) - pre.amount,
                                     'items', jsonb_build_array(jsonb_build_object('statement_opening', p_statement), jsonb_build_object('anchor_id', (pre.anchor).id)));
      end if;
    end if;
  end if;
  if s1 in ('fail','fail_accepted_by_member') then
    f := f || jsonb_build_object('rule', 'RC-09', 'effect', null, 'items', jsonb_build_array(jsonb_build_object('statement_id', p_statement)),
                                 'arith_difference', arith_diff::text);
  end if;
  if s2 = 'incomplete_history' or chain in ('gap','overlap') then
    f := f || jsonb_build_object('rule', 'RC-11', 'effect', null, 'items', jsonb_build_array(jsonb_build_object('statement_id', p_statement)),
                                 'chain', chain);
  end if;
  -- hypotheses on the open difference: RC-12 sign, RC-13 transposition, RC-14 subset sum of the unmatched items
  if s2 in ('difference_open','incomplete_history') and d <> 0 then
    for r in select t.id, t.amount from bnx.source_txn t where t.account_currency_id = ac.id and t.posting_date between sp.period_start and sp.period_end
               and abs(2 * t.amount) = abs(d) loop
      f := f || jsonb_build_object('rule', 'RC-12', 'effect', d, 'alternative', true, 'items', jsonb_build_array(jsonb_build_object('source_txn_id', r.id)));
    end loop;
    for r in select t.id, t.amount from bnx.source_txn t where t.account_currency_id = ac.id and t.posting_date between sp.period_start and sp.period_end
               and bnx.recon_transposes(t.amount, d, mu) loop
      f := f || jsonb_build_object('rule', 'RC-13', 'effect', d, 'alternative', true, 'items', jsonb_build_array(jsonb_build_object('source_txn_id', r.id)));
    end loop;
    for x in select y from jsonb_array_elements(f) y where y->>'rule' in ('RC-01','RC-03','RC-05') loop
      cands := cands || (x->>'effect')::numeric; cand_ref := cand_ref || jsonb_build_array(x->'items');
    end loop;
    ss := bnx.recon_subset_sum(cands, d);
    -- RC-14 is a hypothesis only when the item findings do not already close the difference (otherwise it repeats them)
    if jsonb_array_length(ss->'subsets') > 0 and (select coalesce(sum((y->>'effect')::numeric), 0) from jsonb_array_elements(f) y
                                                  where y->>'rule' in ('RC-01','RC-02','RC-03','RC-04','RC-05','RC-08','RC-10')) <> d then
      f := f || jsonb_build_object('rule', 'RC-14', 'effect', d, 'alternative', true, 'subset_search', ss,
                                   'items', (select jsonb_agg(cand_ref->(i::int - 1)) from jsonb_array_elements_text(ss->'subsets'->0) i));
    end if;
  end if;
  -- ---------- classification (§D5) ----------
  select coalesce(sum((y->>'effect')::numeric), 0), count(*) into det_sum, det_n from jsonb_array_elements(f) y
   where y->>'rule' in ('RC-01','RC-02','RC-03','RC-04','RC-05','RC-08','RC-10') and y->>'effect' is not null;
  competing := exists (select 1 from jsonb_array_elements(f) y where (y->>'alternative')::boolean is true and y->>'rule' <> 'RC-14')
               or jsonb_array_length(coalesce(ss->'subsets', '[]')) > 1;
  c2 := jsonb_build_object('ok', sp.confirmed and coalesce(sp.version_role, 'sole') in ('sole','authoritative') and eo = 'verified',
                           'statement_confirmed', sp.confirmed, 'version_role', coalesce(sp.version_role, 'sole'), 'evidence_integrity', eo,
                           'page_reference', jsonb_build_object('document_id', sp.document_id, 'granularity', 'document'));
  c3 := jsonb_build_object('ok', s1 = 'pass' and not gap and chain in ('first','pass'), 'stage1', s1, 'chain', chain, 'coverage_gap', gap);
  c4ok := d is not null and det_n > 0 and det_sum = d;
  c5 := jsonb_build_object('ok', not competing, 'competing_explanations', competing, 'subset_search', ss);
  for x in select y from jsonb_array_elements(f) y loop
    if x->>'rule' in ('RC-01','RC-02','RC-04','RC-05','RC-08','RC-10') and (c2->>'ok')::boolean and (c3->>'ok')::boolean and c4ok
       and (c5->>'ok')::boolean and (x->>'rule' <> 'RC-04' or x->>'timing' = 'row_in_later_statement' or x->>'timing' = 'ledger_after_period') then
      x := x || jsonb_build_object('classification', 'confirmed', 'confirmation', 'deterministic');
    elsif x->>'rule' = 'RC-11' then x := x || jsonb_build_object('classification', 'unresolved');
    else x := x || jsonb_build_object('classification', 'probable');
    end if;
    out := out || jsonb_build_array(x || jsonb_build_object('criteria', jsonb_build_object(
             'C1', x->>'rule' in ('RC-01','RC-02','RC-04','RC-05','RC-08','RC-10'), 'C2', c2, 'C3', c3,
             'C4', jsonb_build_object('ok', c4ok, 'deterministic_sum', det_sum::text, 'difference', d::text), 'C5', c5)));
  end loop;
  rem := case when s2 = 'difference_open' then d - det_sum end;
  if rem is not null and rem <> 0 then
    out := out || jsonb_build_array(jsonb_build_object('rule', null, 'effect', rem, 'classification', 'unresolved', 'items', '[]'::jsonb,
             'remainder', true, 'criteria', jsonb_build_object('C1', false, 'remainder_of', d::text, 'explained', det_sum::text)));
  end if;
  return jsonb_build_object('statement_id', p_statement, 'account_currency_id', ac.id, 'period_start', sp.period_start, 'period_end', sp.period_end,
    'stage1_state', s1, 'stage1', s1j, 'stage2_state', s2, 'not_evaluated_reason', why, 'observed', cmpv::text, 'ledger', ledg::text,
    'difference', d::text, 'pending_batch_count', pend, 'ledger_version', p_v, 'findings', out);
end $$;

-- ---------- MODIFY bnx.match_leg_candidates (9012) ----------
create or replace function bnx.match_leg_candidates(p_src uuid, p_v bigint) returns table(journal_line_id uuid, journal_id uuid, leg_date date, description text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jl.id, je.id, bnx.effective_posting_date(je.id, p_v), je.description
    from bnx.source_txn t join bnx.account_currency ac on ac.id = t.account_currency_id
    join bnx.journal_line jl on jl.ledger_account_id = ac.ledger_account_id and jl.amount = t.amount
    join bnx.journal_entry je on je.id = jl.journal_id
   where t.id = p_src and bnx.journal_leg_counts_at(je.id, p_v) and abs(bnx.effective_posting_date(je.id, p_v) - t.posting_date) <= 2   -- 9052
     and not exists (select 1 from bnx.source_link_event e where e.journal_id = je.id and e.recorded_version <= p_v and e.event = 'linked'
                       and bnx.source_link_at(e.source_txn_id, p_v) = je.id)
     and not exists (select 1 from bnx.match_decision_current c join bnx.match_decision_event me on me.id = c.decision_event_id
                      where c.kind = 'ledger' and c.journal_line_id = jl.id and me.decision = 'confirmed' and c.source_txn_id <> p_src)
$$;

select bnx.apply_grants();
