-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9064_v2_fx_conversion_currency_position.sql -- BR V2.0 Draft-05 WP8: currency conversion and currency position
--   (BR-ACC-7, BR-ACC-12; AT-BR-S05).
--   Until now an fx_conversion journal needed fx_trading ledger accounts that no app command could name, so a conversion could
--   only be posted by a test through the definer.
--   NEW  cmd_record_fx_conversion (tier 2): one conversion between two household account-currencies at the source document's
--        settlement rate. One fx_conversion journal: from -x, FX bridge(from) +x, FX bridge(to) -y, to +y; an optional bank fee
--        is its own expense line in the same journal (BR §4.2: the fee is spending, the conversion is not). The settlement
--        rate is checked against the amounts and stored as an EVIDENCED_SETTLEMENT quote linked to the journal. Never income,
--        never a valuation posting.
--   NEW  bnx.fx_bridge_account(currency): the system fx_trading ledger account "FX conversion <CUR>".
--   NEW  RP-13/1 q_rp13_currency_position (finance.read): per native currency the known position (RP-01 rules) and its
--        valuation in the reporting currency (default CAD) with rate, quality, rate date and source; a missing rate is
--        labelled, never zero; the reporting total is given only when every rate exists and states its FX basis, with
--        Unresolved Funds beside it (BR-ACC-6). The conversions of the period are listed with native amounts, settlement
--        rate, fee, source and dates. A valuation is a report figure, never a journal.
-- Expand-only.
set role bnx_definer;

insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk) values
 ('RP-13', 1, 'bnx.q_rp13_currency_position', '{"as_of":"date","date_from":"date","ledger_version":"int","reporting_currency":"char(3)"}',
  '{F1,F5,R16,R33}');

create function bnx.fx_bridge_account(p_currency char(3)) returns uuid
language sql security definer set search_path = pg_catalog, pg_temp as $$
  select bnx.system_ledger_account('fx_trading', p_currency, 'FX conversion ' || p_currency)
$$;

create function bnx.cmd_record_fx_conversion(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; j uuid; q uuid := gen_random_uuid(); f record; t record; d date;
        x numeric; y numeric; r numeric; mu int; fee numeric; fla record; lines jsonb; cv text; src text;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_fx_conversion', cmd); if rc is not null then return rc; end if;
  if coalesce(btrim(cmd->>'description'), '') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'description'); end if;
  begin d := (cmd->>'transaction_date')::date; exception when others then d := null; end;
  if d is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'transaction_date'); end if;
  select ac.id, ac.currency, ac.ledger_account_id, acc.kind into f from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
   where ac.id = (cmd->>'from_account_currency_id')::uuid;
  if not found or not bnx.actor_can_post(a, f.id) then perform bnx.fail('NOT_POSTABLE', 'P0403', 'from_account_currency_id'); end if;
  select ac.id, ac.currency, ac.ledger_account_id, acc.kind into t from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
   where ac.id = (cmd->>'to_account_currency_id')::uuid;
  if not found or not bnx.actor_can_post(a, t.id) then perform bnx.fail('NOT_POSTABLE', 'P0403', 'to_account_currency_id'); end if;
  if f.currency = t.currency then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'a conversion changes currency'); end if;
  if f.kind in ('credit_card', 'loan_payable') or t.kind in ('credit_card', 'loan_payable') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'a conversion moves cash between asset accounts'); end if;
  x := bnx.dec(cmd, 'from_amount'); y := bnx.dec(cmd, 'to_amount'); r := bnx.dec(cmd, 'settlement_rate');
  if x is null or x <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'from_amount'); end if;
  if y is null or y <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'to_amount'); end if;
  if r is null or r <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'settlement_rate'); end if;
  select minor_units into mu from bnx.currency where code = t.currency;
  -- the settlement rate is "to per from" as the source document states it; the amounts must agree with it to the minor unit
  if bnx.r28_round(x * r, mu, 'HALF_EVEN') <> y then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'to_amount does not equal from_amount x settlement_rate'); end if;
  src := coalesce(nullif(btrim(cmd->>'source'), ''), 'settlement');
  if src !~ '^[A-Za-z0-9][A-Za-z0-9 ._:/-]{0,63}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'source'); end if;
  if jsonb_typeof(cmd->'evidence_ref') is distinct from 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'evidence_ref'); end if;
  for cv in select bnx.statement_covering(z, d) from unnest(array[f.id, t.id]) z where bnx.statement_covering(z, d) is not null loop
    perform bnx.fail('COVERED_BY_STATEMENT', 'P0409', cv);
  end loop;
  lines := jsonb_build_array(
    jsonb_build_object('ledger_account_id', f.ledger_account_id, 'currency', f.currency, 'amount', (-x)::text),
    jsonb_build_object('ledger_account_id', bnx.fx_bridge_account(f.currency), 'currency', f.currency, 'amount', x::text),
    jsonb_build_object('ledger_account_id', bnx.fx_bridge_account(t.currency), 'currency', t.currency, 'amount', (-y)::text),
    jsonb_build_object('ledger_account_id', t.ledger_account_id, 'currency', t.currency, 'amount', y::text));
  if cmd ? 'fee_amount' then
    fee := bnx.dec(cmd, 'fee_amount');
    select la.id, la.kind, la.currency into fla from bnx.ledger_account la where la.id = (cmd->>'fee_ledger_account_id')::uuid;
    if fee is null or fee <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'fee_amount'); end if;
    if not found or fla.kind <> 'expense' or fla.currency <> t.currency then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'fee_ledger_account_id: an expense category in the settlement currency'); end if;
    lines := lines || jsonb_build_array(
      jsonb_build_object('ledger_account_id', fla.id, 'currency', t.currency, 'amount', fee::text),
      jsonb_build_object('ledger_account_id', t.ledger_account_id, 'currency', t.currency, 'amount', (-fee)::text));
  end if;
  v := bnx.next_version();
  j := bnx.insert_journal(a, v, null, 'fx_conversion', d, null, cmd->>'description', lines, x, f.currency, r, null);
  insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, journal_id, recorded_by, recorded_version)
  values (q, f.currency, t.currency, r, d, src, 'EVIDENCED_SETTLEMENT', cmd->'evidence_ref', j, a.member_id, v);
  perform bnx.audit(a, 'record_fx_conversion', jsonb_build_object('journal_id', j, 'quote_id', q), cmd, v);
  insert into bnx.outbox(topic, payload, created_version) values ('journal.posted', jsonb_build_object('journal_id', j), v);
  return bnx.idem_end(a, 'record_fx_conversion', cmd, jsonb_build_object('journal_id', j, 'quote_id', q, 'ledger_version', v,
                      'status', 'committed'));
end $$;

create function bnx.q_rp13_currency_position(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; d0 date; rc text := coalesce(q->>'reporting_currency', 'CAD'); rmu int;
        nw jsonb; pos jsonb; conv jsonb; warn text[] := '{}'; total numeric; allrates boolean;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d := coalesce((q->>'as_of')::date, current_date); d0 := coalesce((q->>'date_from')::date, d);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of or date_from'); end;
  select minor_units into rmu from bnx.currency where code = rc;
  if rmu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  -- the known position per currency follows RP-01 exactly (same actor, version and date)
  nw := bnx.q_rp01_net_worth(cred, jsonb_build_object('as_of', d, 'ledger_version', v));
  select coalesce(jsonb_agg(jsonb_build_object('currency', c.key, 'known_net', c.value->>'known_net',
                  'unresolved_out', c.value->>'unresolved_out', 'unresolved_in', c.value->>'unresolved_in',
                  'rate', fx->>'rate', 'rate_quality', coalesce(fx->>'quality', 'MISSING'), 'rate_date', fx->>'rate_date',
                  'rate_source', fx->>'source',
                  'value', case when fx->>'rate' is not null then bnx.fin_money((c.value->>'known_net')::numeric * (fx->>'rate')::numeric, rmu) end)
                  order by c.key), '[]')
    into pos
    from jsonb_each(nw->'totals_by_currency') c
    cross join lateral (select case when (bnx.fx_rate_at(c.key, rc, d, v))->>'rate' is not null then bnx.fx_rate_at(c.key, rc, d, v) end fx) z;
  select bool_and(x->>'value' is not null), sum((x->>'value')::numeric) into allrates, total from jsonb_array_elements(pos) x;
  if not coalesce(allrates, true) then warn := array_append(warn, 'FX_MISSING'::text); total := null; end if;
  warn := warn || array(select jsonb_array_elements_text(nw->'scope_warnings'));
  select coalesce(jsonb_agg(jsonb_build_object('journal_id', je.id, 'transaction_date', je.transaction_date,
                  'posting_date', je.posting_date, 'from_currency', je.original_currency, 'from_amount', je.original_amount::text,
                  'settlement_rate', trim_scale(je.settled_rate)::text, 'rate_source', fq.source, 'evidence_ref', fq.evidence_ref,
                  'legs', (select jsonb_agg(jsonb_build_object('currency', jl.currency, 'kind', la.kind, 'amount', jl.amount::text)
                                            order by la.kind, jl.currency, jl.amount)
                             from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id where jl.journal_id = je.id))
                  order by je.transaction_date, je.id), '[]')
    into conv
    from bnx.visible_at(v) vv join bnx.journal_entry je on je.id = vv.journal_id
    left join bnx.fx_quote fq on fq.journal_id = je.id and fq.quality = 'EVIDENCED_SETTLEMENT'
   where je.economic_type = 'fx_conversion' and je.transaction_date between d0 and d and bnx.rpt_journal_visible(a, je.id);
  return bnx.rpt_envelope(a, v, d, rc, array(select distinct x from unnest(warn) x)) || jsonb_build_object('report', 'RP-13/1',
    'basis', 'native known positions (RP-01); valuation at the rate of fx_rate_at for as_of: override, evidenced settlement of that day, '
             || 'else the latest reference on or before it (STALE after 7 days); a valuation is never posted',
    'positions', pos, 'total', case when total is not null then jsonb_build_object('currency', rc, 'value', bnx.fin_money(total, rmu),
             'fx_basis', 'per position rate above', 'excludes', 'Unresolved Funds (shown per currency beside each position)') end,
    'conversions', conv, 'evidence_refs', '[]'::jsonb);
end $$;

insert into bnx.function_scope values
 ('cmd_record_fx_conversion', null, false, false, false, 'app only (tier 2)'),
 ('q_rp13_currency_position', 'finance.read', false, false, true, 'fin.reports.rp13');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_record_fx_conversion(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_fx_conversion","description":"command record_fx_conversion","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"description":{},"evidence_ref":{},"fee_amount":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"fee_ledger_account_id":{"format":"uuid","type":"string"},"from_account_currency_id":{"format":"uuid","type":"string"},"from_amount":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"settlement_rate":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"source":{},"to_account_currency_id":{"format":"uuid","type":"string"},"to_amount":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"transaction_date":{"format":"date","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_fx_conversion","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_fx_conversion","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_rp13_currency_position(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_rp13_currency_position","description":"query rp13_currency_position","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"date_from":{"format":"date","type":"string"},"reporting_currency":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.rp13","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/rp13_currency_position","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END
