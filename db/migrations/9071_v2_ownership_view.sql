-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9071_v2_ownership_view.sql -- BR V2.1 WP7: BR-ACC-10, BR-INV-4, BR-RPT-3; AT-BR-S26. docs/v2/WP7_WP8_Company_Loans_FX.md.
-- RP-01 ownership view: positions per beneficial owner and the consolidated household, side by side, per native currency.
--   NEW q_rp01_ownership (finance.read, tier 0, account-currency subset):
--     household: every visible account-currency counted once (a joint account once); a household-internal loan is
--       eliminated only when it matches: both its receivable and its payable are visible and the ownership facts name
--       the lender on the receivable and the borrower on the payable (bnx.r28_household_internal). Paired internal
--       interest (income and expense lines of equal totals in journals that touch both sides of a matched loan) is
--       eliminated with it. A loan to an outside party, an unmatched loan and a loan with a side the caller cannot see are
--       never eliminated (R28_NOT_MATCHED, R28_COUNTERPART_NOT_VISIBLE).
--     persons: each beneficial owner gets its recorded share of each balance and of the income and expense of the
--       period; internal loans and interest stay per person. A share that is not recorded stays in "unallocated" (never
--       split 50/50). Income and expense lines are attributed to the owners of the journal's receivable (income) or
--       payable (expense) account when it has one, otherwise of its only account; otherwise they are "unattributed".
--     PARTIAL_SCOPE when the caller cannot see every account-currency of the household.
-- Expand-only. No member feature (D2): beneficial owners are parties; nothing is granted or shown per member.
set role bnx_definer;

create function bnx.q_rp01_ownership(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; d0 date; vis uuid[]; warn text[] := '{}'; elim uuid[] := '{}';
        ej uuid[] := '{}'; loans jsonb := '[]'; l record; matched boolean; seen int; reason text; inc numeric; exp numeric;
        lj uuid[]; bal jsonb; hh jsonb; per jsonb; un jsonb; ua jsonb;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d := coalesce((q->>'as_of')::date, current_date); d0 := coalesce((q->>'date_from')::date, date_trunc('year', d)::date);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of or date_from'); end;
  if d0 > d then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date_from after as_of'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  if exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
              where acc.state = 'active' and not ac.id = any(vis)) then warn := array_append(warn, 'PARTIAL_SCOPE'::text); end if;

  -- loans with at least one visible side: matched internal loans are eliminated with their paired interest
  for l in select * from bnx.loan x where x.receivable_account_currency_id = any(vis) or x.payable_account_currency_id = any(vis)
            order by x.start_date, x.id loop
    seen := (select count(*) from unnest(array[l.receivable_account_currency_id, l.payable_account_currency_id]) s where s = any(vis));
    matched := false; reason := null; lj := '{}';
    if l.receivable_account_currency_id is null or l.payable_account_currency_id is null then reason := 'OUTSIDE_PARTY';
    elsif seen < 2 then reason := 'R28_COUNTERPART_NOT_VISIBLE';
    elsif not bnx.r28_household_internal(l.id, d, v) then reason := 'R28_NOT_MATCHED';
    else
      matched := true;
      lj := array(select x.journal_id from bnx.visible_at(v) x
                   where bnx.effective_posting_date(x.journal_id, v) between d0 and d
                     and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                                  where jl.journal_id = x.journal_id and ac.id = l.receivable_account_currency_id)
                     and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                                  where jl.journal_id = x.journal_id and ac.id = l.payable_account_currency_id));
      select -coalesce(sum(jl.amount) filter (where la.kind = 'income'), 0), coalesce(sum(jl.amount) filter (where la.kind = 'expense'), 0)
        into inc, exp from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id where jl.journal_id = any(lj);
      if inc = exp then ej := ej || lj;
      else warn := array_append(warn, 'R28_INTEREST_NOT_PAIRED'::text); end if;
    end if;
    if reason in ('R28_COUNTERPART_NOT_VISIBLE', 'R28_NOT_MATCHED') then warn := array_append(warn, reason); end if;
    if matched then elim := elim || l.receivable_account_currency_id || l.payable_account_currency_id; end if;
    loans := loans || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('loan_id', l.id, 'currency', l.currency,
               'household_internal_matched', matched, 'eliminated', matched, 'reason', reason,
               'paired_interest_eliminated', case when matched then bnx.fin_money(case when inc = exp then inc else 0 end, 4) end)));
  end loop;

  -- balances of the visible account-currencies, with the beneficial shares on as_of
  with b as (select ac.id, ac.currency, acc.id account_id, acc.kind, bl.status st, bl.amount amt, ac.id = any(elim) eliminated,
                    acc.kind in ('credit_card','loan_payable') liab
               from unnest(vis) x join bnx.account_currency ac on ac.id = x join bnx.account acc on acc.id = ac.account_id
               cross join lateral bnx.balance_at(ac.id, d, v) bl),
       o as (select b.id, ow.party_id, ow.share from b cross join lateral bnx.ownership_at(b.account_id, d, v) ow where ow.kind = 'beneficial_owner'),
       sh as (select b.*, o.party_id, o.share from b join o on o.id = b.id where b.st = 'ok'
              union all
              select b.*, null, 100 - coalesce((select sum(o.share) from o where o.id = b.id), 0) from b
               where b.st = 'ok' and coalesce((select sum(o.share) from o where o.id = b.id), 0) < 100)
  select (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'assets', bnx.fin_money(t.assets, 4),
                                    'liabilities', bnx.fin_money(t.liab, 4), 'known_net', bnx.fin_money(t.assets - t.liab, 4),
                                    'eliminated_receivables', bnx.fin_money(t.er, 4), 'eliminated_payables', bnx.fin_money(t.ep, 4))
                                    order by t.currency), '[]')
            from (select currency, coalesce(sum(amt) filter (where not liab and not eliminated), 0) assets,
                         coalesce(sum(-amt) filter (where liab and not eliminated), 0) liab,
                         coalesce(sum(amt) filter (where not liab and eliminated), 0) er, coalesce(sum(-amt) filter (where liab and eliminated), 0) ep
                    from b where st = 'ok' group by currency) t),
         (select coalesce(jsonb_agg(jsonb_build_object('party_id', t.party_id, 'currency', t.currency, 'assets', bnx.fin_money(t.assets, 4),
                                    'liabilities', bnx.fin_money(t.liab, 4), 'net', bnx.fin_money(t.assets - t.liab, 4)) order by t.party_id, t.currency), '[]')
            from (select party_id, currency, coalesce(sum(amt * share / 100) filter (where not liab), 0) assets,
                         coalesce(sum(-amt * share / 100) filter (where liab), 0) liab
                    from sh where party_id is not null group by party_id, currency) t),
         (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'assets', bnx.fin_money(t.assets, 4),
                                    'liabilities', bnx.fin_money(t.liab, 4), 'net', bnx.fin_money(t.assets - t.liab, 4)) order by t.currency), '[]')
            from (select currency, coalesce(sum(amt * share / 100) filter (where not liab), 0) assets,
                         coalesce(sum(-amt * share / 100) filter (where liab), 0) liab
                    from sh where party_id is null group by currency) t),
         (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', b.id, 'status', b.st) order by b.id), '[]') from b where b.st <> 'ok')
    into hh, per, un, bal;
  if bal is not null and bal <> '[]' then warn := array_append(warn, 'BALANCE_NOT_AVAILABLE'::text); end if;
  if un is not null and un <> '[]' then warn := array_append(warn, 'SHARES_NOT_RECORDED'::text); end if;

  -- income and expense of the period: household (paired internal interest eliminated) and per beneficial owner
  with j as (select x.journal_id from bnx.visible_at(v) x join bnx.journal_entry je on je.id = x.journal_id
              where je.economic_type <> 'opening_balance' and bnx.effective_posting_date(x.journal_id, v) between d0 and d
                and bnx.rpt_journal_visible(a, x.journal_id)),      -- every account line visible (AT-GRANT-01)
       il as (select jl.journal_id, jl.currency, la.kind, case when la.kind = 'income' then -jl.amount else jl.amount end amt,
                     jl.journal_id = any(ej) eliminated
                from j join bnx.journal_line jl on jl.journal_id = j.journal_id join bnx.ledger_account la on la.id = jl.ledger_account_id
               where la.kind in ('income','expense')),
       acl as (select jl.journal_id, ac.id acid, acc.id account_id, acc.kind from bnx.journal_line jl
                 join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id join bnx.account acc on acc.id = ac.account_id
                where jl.journal_id in (select journal_id from j) and ac.id = any(vis)),   -- never attribute through an unseen account
       tgt as (select il.*, coalesce(
                 (select array_agg(distinct acl.account_id) from acl where acl.journal_id = il.journal_id
                     and acl.kind = case il.kind when 'income' then 'loan_receivable' else 'loan_payable' end),
                 (select array_agg(distinct acl.account_id) from acl where acl.journal_id = il.journal_id
                   having count(distinct acl.acid) = 1)) accts
                 from il),
       at as (select tgt.*, case when cardinality(tgt.accts) = 1 then tgt.accts[1] end acct from tgt),
       po as (select at.currency, at.kind, at.amt, ow.party_id, ow.share from at
                cross join lateral bnx.ownership_at(at.acct, bnx.effective_posting_date(at.journal_id, v), v) ow
               where at.acct is not null and ow.kind = 'beneficial_owner'),
       rest as (select at.currency, at.kind, at.amt * (100 - coalesce((select sum(ow.share) from bnx.ownership_at(at.acct,
                       bnx.effective_posting_date(at.journal_id, v), v) ow where ow.kind = 'beneficial_owner'), 0)) / 100 amt
                  from at where at.acct is not null
                union all select at.currency, at.kind, at.amt from at where at.acct is null)
  select jsonb_build_object(
    'household', (select coalesce(jsonb_object_agg(t.currency, jsonb_build_object(
                     'income', bnx.fin_money(t.i, 4), 'expense', bnx.fin_money(t.e, 4),
                     'eliminated_income', bnx.fin_money(t.ei, 4), 'eliminated_expense', bnx.fin_money(t.ee, 4))), '{}')
                    from (select currency, coalesce(sum(amt) filter (where kind = 'income' and not eliminated), 0) i,
                                 coalesce(sum(amt) filter (where kind = 'expense' and not eliminated), 0) e,
                                 coalesce(sum(amt) filter (where kind = 'income' and eliminated), 0) ei,
                                 coalesce(sum(amt) filter (where kind = 'expense' and eliminated), 0) ee from il group by currency) t),
    'persons', (select coalesce(jsonb_agg(jsonb_build_object('party_id', t.party_id, 'currency', t.currency, 'income', bnx.fin_money(t.i, 4),
                     'expense', bnx.fin_money(t.e, 4)) order by t.party_id, t.currency), '[]')
                  from (select party_id, currency, coalesce(sum(amt * share / 100) filter (where kind = 'income'), 0) i,
                               coalesce(sum(amt * share / 100) filter (where kind = 'expense'), 0) e from po group by 1, 2) t),
    'unattributed', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'income', bnx.fin_money(t.i, 4),
                     'expense', bnx.fin_money(t.e, 4)) order by t.currency), '[]')
                  from (select currency, coalesce(sum(amt) filter (where kind = 'income'), 0) i, coalesce(sum(amt) filter (where kind = 'expense'), 0) e
                          from rest group by currency having sum(abs(amt)) <> 0) t))
    into ua;

  return bnx.rpt_envelope(a, v, d, null, warn) || jsonb_build_object('report', 'RP-01/ownership',
    'basis', 'book value at the ledger version; beneficial shares on as_of; income and expense of the period by journal date',
    'period', jsonb_build_object('date_from', d0, 'date_to', d),
    'household', hh, 'household_income', ua->'household', 'persons', per, 'person_income', ua->'persons',
    'unallocated', un, 'unattributed_income', ua->'unattributed', 'balances_not_available', bal, 'loans', loans,
    'evidence_refs', '[]'::jsonb);
end $$;

insert into bnx.function_scope values ('q_rp01_ownership', 'finance.read', false, false, true, 'fin.reports.ownership');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.q_rp01_ownership(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_rp01_ownership","description":"query rp01_ownership","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"date_from":{"format":"date","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.ownership","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/rp01_ownership","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
