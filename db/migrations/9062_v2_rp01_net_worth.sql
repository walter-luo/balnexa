-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9062_v2_rp01_net_worth.sql -- BR V2.0 Draft-05 WP2/WP9: RP-01 net worth with §4.2 presentation (BR-ACC-12, BR-RPT-1).
--   F5/1 (9013) sums liability balances in ledger sign, so a credit balance on a card (a refund after repayment) shows as a
--   negative liability. §4.2 refund row: the credit is an asset and the amount owed is 0; positive amounts express
--   increases in assets or obligations. F5/1 is kept unchanged for its existing consumers.
--   ALTER  bnx.report_definition id check: also RP-01 … RP-18 (definitions are added as each report is built).
--   NEW    RP-01/1 definition and q_rp01_net_worth (finance.read, tier 0, account-currency subset):
--          per line: presented_class (asset | liability), presented_amount (>= 0), status; per currency: assets,
--          liabilities (owed, >= 0), known_net = assets - liabilities, eliminated_r28; never a cross-currency sum.
--          Same visibility, R28 elimination and warnings as F5/1. Unresolved Funds are added in WP3.
-- Expand-only.
set role bnx_definer;

alter table bnx.report_definition drop constraint report_definition_report_id_check;
alter table bnx.report_definition add constraint report_definition_report_id_check
  check (report_id ~ '^(R-BAL|F[1-7]|R09|R28|R30|R31|RP-(0[1-9]|1[0-8]))$');
insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk) values
 ('RP-01', 1, 'bnx.q_rp01_net_worth', '{"as_of":"date","ledger_version":"int"}', '{F5,F1,R01,R04,R16,R27}');

create function bnx.q_rp01_net_worth(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; vis uuid[]; elim uuid[]; warn text[] := '{}'; lines jsonb; tot jsonb;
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
  with b as (select ac.id, ac.currency, acc.kind, bl.status st, bl.amount amt, ac.id = any(elim) eliminated,
                    acc.kind in ('credit_card','loan_payable') liab_kind
               from unnest(vis) x join bnx.account_currency ac on ac.id = x join bnx.account acc on acc.id = ac.account_id
               cross join lateral bnx.balance_at(ac.id, d, v) bl),
       p as (select b.*,
                    -- ledger sign: assets and credits positive, obligations negative. A liability-kind account with a
                    -- positive balance holds a credit (an asset); an asset-kind account below zero is an overdraft (owed).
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
  return bnx.rpt_envelope(a, v, d, null, warn) || jsonb_build_object('report', 'RP-01/1',
    'basis', 'book value at the ledger version; positive amounts for assets and for amounts owed; a credit on a card or loan is an asset (BR §4.2)',
    'lines', coalesce(lines, '[]'), 'totals_by_currency', coalesce(tot, '{}'), 'evidence_refs', '[]'::jsonb);
end $$;

insert into bnx.function_scope values
 ('q_rp01_net_worth', 'finance.read', false, false, true, 'fin.reports.rp01');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.q_rp01_net_worth(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_rp01_net_worth","description":"query rp01_net_worth","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.rp01","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/rp01_net_worth","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END
