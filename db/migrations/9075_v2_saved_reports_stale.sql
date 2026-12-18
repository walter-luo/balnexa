-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9075_v2_saved_reports_stale.sql -- BR V2.1 WP9: saved reports for the RP catalog (BR-RPT-4, BR-INT-5); every dependency
-- marks a saved report stale; revocation first (AT-BR-S28, AT-BR-INT-5; V4-07). docs/v2/WP9_Reports.md.
-- A saved report keeps its query inputs, the scope it was taken under (the grants of its audience), the ledger version,
-- the definition version and the exact result with its SHA-256. It is shown again unchanged. It is STALE when anything it
-- depends on was recorded after its ledger version (over-marking is allowed; showing a stale report as current is not):
--   LEDGER_CHANGED_IN_SCOPE  a posting in scope dated on or before its date        (9013, unchanged)
--   BACKDATED_CORRECTION     a correction of such a posting                       (9013, unchanged)
--   OPENING_REVISED          an opening baseline of an account-currency in scope  (R-BAL keeps ANCHOR_CHANGED as well)
--   OWNERSHIP_CHANGED        a legal or beneficial owner of an account in scope
--   TAX_ALLOCATION_CHANGED   who is taxed on an account in scope (account_ownership_event kind tax_allocation, 9070)
--   COVERAGE_CHANGED         a statement of an account-currency in scope, or an information slip of an account in scope
--   FX_CHANGED               an FX quote or override, for a report that converts
--   PRICE_CHANGED            a price of an instrument held in scope, for a report that values holdings
--   DEFINITION_CHANGED       a newer version of the report's definition
-- Each report definition declares what it depends on; R-BAL/1 keeps its 9013 reasons. ACCESS_REVOKED (0107 decision:
-- membership, connection, every account-currency of the saved scope still visible) comes before any status and discloses
-- nothing: no result, no metadata in the list, no artifact reference.
--   NEW    bnx.report_definition_dependency (append-only; seeded): the dependency classes of a definition version.
--   NEW    bnx.report_snapshot_result (append-only): the saved inputs, exact result and its SHA-256 for an RP snapshot.
--   MODIFY bnx.actor_visible_acs (0106): narrowed, never widened, by the transaction-local setting bnx.rpt_scope_limit, which
--          only bnx.q_replay_snapshot sets, to recompute a saved report under the scope it was taken with.
--   MODIFY bnx.cmd_create_report_snapshot (9013): report_code RP-nn runs the definition's query at the ledger version with
--          the given params and saves the result; R-BAL unchanged.
--   MODIFY bnx.snapshot_status_reasons (9013): the reasons above.
--   MODIFY bnx.q_replay_snapshot (0107): an RP snapshot returns the saved result unchanged with its digest check; with
--          recompute = true it also runs the definition again at the saved version under the saved scope and compares
--          the SHA-256 (BR-INT-5). R-BAL unchanged.
--   MODIFY bnx.q_snapshot_list (9013): a revoked snapshot shows its id and ACCESS_REVOKED only.
--   MODIFY bnx.cmd_audit_replay_snapshot (0107): an RP snapshot verifies the saved result against its digest.
--   NEW    report definitions RP-16/1 (q_rp16_tax_income, 9072) so it can be saved.
-- Expand-only.
set role bnx_definer;

-- ---------- dependency classes per definition version ----------
create table bnx.report_definition_dependency(report_id text not null, version int not null,
  depends_on text[] not null check (depends_on <@ array['ledger','opening','ownership','tax_allocation','coverage','fx','price']::text[]),
  primary key (report_id, version), foreign key (report_id, version) references bnx.report_definition);
create trigger t_append_only before update or delete on bnx.report_definition_dependency for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('report_definition_dependency','E');

insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk) values
 ('RP-16', 1, 'bnx.q_rp16_tax_income', '{"tax_year":"int","taxpayer_party_id":"uuid","reporting_currency":"char(3)","ledger_version":"int"}', '{}'),
 ('RP-10', 1, 'bnx.q_f4_investments', '{"as_of":"date","date_from":"date","reporting_currency":"char(3)","ledger_version":"int"}', '{F4,R22,R26}');

insert into bnx.report_definition_dependency values
 ('RP-01', 1, '{ledger,opening,ownership,coverage}'),
 ('RP-13', 1, '{ledger,opening,coverage,fx}'),
 ('RP-15', 1, '{ledger,opening,coverage}'),
 ('RP-16', 1, '{ledger,ownership,tax_allocation,coverage,fx}'),
 ('RP-10', 1, '{ledger,opening,coverage,fx,price}');
insert into bnx.migration_seeded_table values ('bnx.report_definition_dependency', '9075', 'dependency classes of the RP report definitions');

-- ---------- the saved result of an RP snapshot ----------
create table bnx.report_snapshot_result(snapshot_id uuid primary key references bnx.report_snapshot,
  params jsonb not null check (jsonb_typeof(params) = 'object'), result jsonb not null check (jsonb_typeof(result) = 'object'),
  result_sha256 bytea not null check (length(result_sha256) = 32), depends_on text[] not null, recorded_version bigint not null);
create trigger t_append_only before update or delete on bnx.report_snapshot_result for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('report_snapshot_result','F');

-- ---------- scope narrowing for an exact recompute (only ever narrows) ----------
create or replace function bnx.actor_visible_acs(a bnx.actor) returns setof uuid
language sql stable set search_path = pg_catalog, pg_temp as $$
  select v from bnx.visible_account_currency_ids(a.member_id) v
   where (a.channel <> 'mcp' or v = any (select unnest(account_currency_ids) from bnx.ai_connection where id = a.connection_id))
     and (coalesce(current_setting('bnx.rpt_scope_limit', true), '') = ''                                         -- 9075
          or v::text = any (string_to_array(current_setting('bnx.rpt_scope_limit', true), ',')))
$$;

-- ---------- save a report ----------
create or replace function bnx.cmd_create_report_snapshot(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); snap uuid := gen_random_uuid(); vnow bigint; v bigint; d date;
        vis uuid[]; req uuid[]; content_acs uuid[]; proj uuid[]; defv text; code text := cmd->>'report_code';
        def bnx.report_definition; deps text[]; params jsonb; res jsonb; dig bytea;
begin
  perform bnx.require(a, 0);
  if code is distinct from 'R-BAL' and not coalesce(code ~ '^RP-[0-9]{2}$', false) then
    perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  select version into vnow from bnx.ledger_state;
  begin v := coalesce((cmd->>'ledger_version')::bigint, vnow);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ledger_version'); end;
  if v < 0 or v > vnow then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ledger_version'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  if code = 'R-BAL' then
    select 'R-BAL/' || max(version) into defv from bnx.report_definition where report_id = 'R-BAL';
    d := coalesce((cmd->>'as_of')::date, current_date);
    if cmd ? 'account_currency_ids' then
      select coalesce(array_agg(x::uuid order by x::uuid), '{}') into req from jsonb_array_elements_text(cmd->'account_currency_ids') x;
      if not (req <@ vis) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;   -- no oracle on unseen accounts
    else
      req := array(select unnest(vis) order by 1);
    end if;
    req := array(select x from unnest(req) x where x in (select bnx.pol_scope_filter(a)) order by x);
    content_acs := array(select ac.id from bnx.account_currency ac order by ac.id);
    proj := array(select x from unnest(req) x order by x);
    insert into bnx.report_snapshot(id, report_code, filters_digest, ledger_version, report_definition_version, fx_policy,
      valuation_cutoff, content_account_currency_ids, content_sha256, projection_actor, projection_account_currency_ids,
      projection_sha256, canonicalization, projection_channel, projection_connection_id, projection_requested_acs, filters)
    values (snap, 'R-BAL', bnx.h(jsonb_build_object('as_of', d, 'acs', req)::text), v, defv, '{"mode":"native"}', null,
      content_acs, bnx.h(bnx.balance_rows(content_acs, d, v)::text), a.member_id, proj,
      bnx.h(bnx.balance_rows(proj, d, v)::text), 'jsonb-text/rows-sorted-by-account_currency_id',
      a.channel, a.connection_id, req, jsonb_build_object('as_of', d));
    perform bnx.audit(a, 'create_report_snapshot', jsonb_build_object('snapshot_id', snap), cmd, v);
    return jsonb_build_object('snapshot_id', snap, 'ledger_version', v, 'rows', bnx.balance_rows(proj, d, v), 'definition_version', defv,
                              'projection_sha256', encode(bnx.h(bnx.balance_rows(proj, d, v)::text), 'hex'));
  end if;
  -- 9075: an RP report of the catalog, at the ledger version, with its own params; the scope is everything this audience
  -- sees now (the saved grants); the report's own filters stay in params
  select * into def from bnx.report_definition where report_id = code order by version desc limit 1;
  if def.report_id is null then perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  select dd.depends_on into deps from bnx.report_definition_dependency dd where dd.report_id = def.report_id and dd.version = def.version;
  if deps is null then perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  params := coalesce(cmd->'params', '{}'::jsonb);
  if jsonb_typeof(params) <> 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'params'); end if;
  params := (params - 'ledger_version') || jsonb_build_object('ledger_version', v);
  execute format('select %s($1, $2)', def.query_function::regproc) using cred, params into res;
  defv := def.report_id || '/' || def.version;
  begin d := coalesce((res->>'as_of')::date, (params->>'date_to')::date, (params->>'as_of')::date,
                      case when params ? 'tax_year' then make_date((params->>'tax_year')::int, 12, 31) end, current_date);
  exception when others then d := current_date; end;
  proj := array(select x from unnest(vis) x order by x);
  dig := bnx.h(res::text);
  insert into bnx.report_snapshot(id, report_code, filters_digest, ledger_version, report_definition_version, fx_policy,
    valuation_cutoff, content_account_currency_ids, content_sha256, projection_actor, projection_account_currency_ids,
    projection_sha256, canonicalization, projection_channel, projection_connection_id, projection_requested_acs, filters)
  values (snap, code, bnx.h(params::text), v, defv,
    case when 'fx' = any(deps) or params ? 'reporting_currency' then jsonb_build_object('mode', 'converted', 'reporting_currency', coalesce(params->>'reporting_currency', res->>'reporting_currency'))
         else '{"mode":"native"}'::jsonb end,
    case when 'price' = any(deps) then d end, proj, dig, a.member_id, proj, dig, 'jsonb-text/report-result',
    a.channel, a.connection_id, proj, jsonb_build_object('as_of', d) || (params - 'ledger_version'));
  insert into bnx.report_snapshot_result values (snap, params, res, dig, deps, v);
  perform bnx.audit(a, 'create_report_snapshot', jsonb_build_object('snapshot_id', snap, 'report_code', code), cmd, v);
  return jsonb_build_object('snapshot_id', snap, 'ledger_version', v, 'rows', '[]'::jsonb, 'definition_version', defv,
                            'report_code', code, 'result', res, 'result_sha256', encode(dig, 'hex'), 'projection_sha256', encode(dig, 'hex'));
end $$;

-- ---------- why a saved report is stale ----------
create or replace function bnx.snapshot_status_reasons(s bnx.report_snapshot) returns text[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with x as (select coalesce((select r.depends_on from bnx.report_snapshot_result r where r.snapshot_id = s.id),
                             array['ledger','opening','ownership','fx']) deps,                         -- R-BAL/1: the 9013 set
                    s.report_code = 'R-BAL' rbal,
                    (s.filters->>'as_of')::date d,
                    (select version from bnx.ledger_state) vnow)
  select array_remove(array[
    case when 'ledger' = any(x.deps) and exists (select 1 from bnx.journal_entry je join bnx.journal_line jl on jl.journal_id = je.id
                        join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                       where ac.id = any(s.projection_account_currency_ids)
                         and bnx.journal_counts_at(je.id, 9223372036854775807) and not exists (select 1 from bnx.visible_at(s.ledger_version) v where v.journal_id = je.id)
                         and bnx.effective_posting_date(je.id, x.vnow) <= x.d)
         then 'LEDGER_CHANGED_IN_SCOPE' end,
    case when 'ledger' = any(x.deps) and exists (select 1 from bnx.journal_correction jc join bnx.journal_line jl on jl.journal_id = jc.original_journal_id
                        join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                       where jc.recorded_version > s.ledger_version and ac.id = any(s.projection_account_currency_ids)
                         and bnx.effective_posting_date(jc.original_journal_id, s.ledger_version) <= x.d)
         then 'BACKDATED_CORRECTION' end,
    case when x.rbal and exists (select 1 from bnx.opening_anchor_version o where o.account_currency_id = any(s.projection_account_currency_ids)
                        and o.valid_from_version > s.ledger_version) then 'ANCHOR_CHANGED' end,
    case when 'opening' = any(x.deps) and exists (select 1 from bnx.opening_anchor_version o where o.account_currency_id = any(s.projection_account_currency_ids)
                        and o.valid_from_version > s.ledger_version) then 'OPENING_REVISED' end,
    case when 'ownership' = any(x.deps) and exists (select 1 from bnx.account_ownership_event e join bnx.account_currency ac on ac.account_id = e.account_id
                       where ac.id = any(s.projection_account_currency_ids) and e.recorded_version > s.ledger_version
                         and (x.rbal or e.kind <> 'tax_allocation')) then 'OWNERSHIP_CHANGED' end,
    case when 'tax_allocation' = any(x.deps) and exists (select 1 from bnx.account_ownership_event e join bnx.account_currency ac on ac.account_id = e.account_id
                       where ac.id = any(s.projection_account_currency_ids) and e.recorded_version > s.ledger_version
                         and e.kind = 'tax_allocation') then 'TAX_ALLOCATION_CHANGED' end,
    case when 'coverage' = any(x.deps)
          and (exists (select 1 from bnx.statement_period_at(x.vnow) sp where sp.account_currency_id = any(s.projection_account_currency_ids)
                        and sp.last_event_version > s.ledger_version and sp.period_start <= x.d)   -- a statement of a period the report covers
               or exists (select 1 from bnx.tax_slip ts join bnx.account_currency ac on ac.account_id = ts.account_id
                           where ac.id = any(s.projection_account_currency_ids) and ts.recorded_version > s.ledger_version
                             and ts.tax_year <= extract(year from x.d)))
         then 'COVERAGE_CHANGED' end,
    case when s.fx_policy->>'mode' is distinct from 'native'                     -- R-BAL: always native (9013 behaviour)
          and (exists (select 1 from bnx.fx_quote f where f.recorded_version > s.ledger_version)
               or exists (select 1 from bnx.fx_override_event f where f.recorded_version > s.ledger_version))
         then 'FX_CHANGED' end,
    case when 'price' = any(x.deps) and exists (select 1 from bnx.valuation val where val.recorded_version > s.ledger_version
                         and val.instrument_id in (select l.instrument_id from bnx.investment_lot l where l.account_currency_id = any(s.projection_account_currency_ids)))
         then 'PRICE_CHANGED' end,
    case when not x.rbal and exists (select 1 from bnx.report_definition rd where rd.report_id = s.report_code
                         and rd.version > coalesce(nullif(split_part(s.report_definition_version, '/', 2), '')::int, 0))
         then 'DEFINITION_CHANGED' end], null)
  from x
$$;

-- ---------- show a saved report again ----------
create or replace function bnx.q_replay_snapshot(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); sid uuid; decision text; s bnx.report_snapshot; r_rows jsonb;
        sr bnx.report_snapshot_result; fn text; again jsonb; out jsonb;
begin
  perform bnx.require(a, 0);
  begin sid := (q->>'snapshot_id')::uuid; exception when others then sid := null; end;
  decision := bnx.snapshot_decision(a, sid);
  if decision = 'NOT_AVAILABLE' then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if decision = 'ACCESS_REVOKED' then perform bnx.fail('ACCESS_REVOKED', 'P0403'); end if;
  select * into s from bnx.report_snapshot where id = sid;
  select * into sr from bnx.report_snapshot_result where snapshot_id = sid;
  if sr.snapshot_id is null then                                                   -- R-BAL (0107, unchanged)
    r_rows := bnx.balance_rows(s.projection_account_currency_ids, (s.filters->>'as_of')::date, s.ledger_version);
    return jsonb_build_object('snapshot_id', sid, 'ledger_version', s.ledger_version, 'rows', r_rows,
      'projection_digest_verified', bnx.h(r_rows::text) = s.projection_sha256);
  end if;
  -- 9075: the saved result, byte for byte, and its digest
  out := jsonb_build_object('snapshot_id', sid, 'ledger_version', s.ledger_version, 'rows', '[]'::jsonb, 'report_code', s.report_code,
    'definition_version', s.report_definition_version, 'params', sr.params - 'ledger_version', 'result', sr.result,
    'result_sha256', encode(sr.result_sha256, 'hex'), 'projection_digest_verified', bnx.h(sr.result::text) = sr.result_sha256);
  if coalesce(q->>'recompute', 'false') = 'true' then
    -- the same definition version, at the saved ledger version, under the saved scope (never wider than today's grants:
    -- the decision above already required every saved account-currency to be visible now)
    select rd.query_function into fn from bnx.report_definition rd
     where rd.report_id = s.report_code and rd.version = split_part(s.report_definition_version, '/', 2)::int;
    perform set_config('bnx.rpt_scope_limit', coalesce(array_to_string(s.projection_account_currency_ids, ','), '') || ',', true);
    execute format('select %s($1, $2)', fn::regproc) using cred, sr.params into again;
    perform set_config('bnx.rpt_scope_limit', '', true);
    out := out || jsonb_build_object('recomputed_sha256', encode(bnx.h(again::text), 'hex'), 'recompute_matches', bnx.h(again::text) = sr.result_sha256);
  end if;
  return out;
end $$;

-- ---------- a revoked snapshot discloses nothing but its id in the list ----------
create or replace function bnx.q_snapshot_list(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 0);
  return jsonb_build_object('snapshots', coalesce((select jsonb_agg(
           case when bnx.snapshot_decision(a, s.id) = 'ACCESS_REVOKED' then jsonb_build_object('snapshot_id', s.id, 'status', 'ACCESS_REVOKED')   -- 9075
                else jsonb_build_object('snapshot_id', s.id, 'report_code', s.report_code,
                       'definition_version', s.report_definition_version, 'ledger_version', s.ledger_version, 'as_of', s.filters->>'as_of',
                       'status', case when cardinality(bnx.snapshot_status_reasons(s)) = 0 then 'CURRENT' else 'STALE' end) end
           order by s.created_at, s.id)
      from bnx.report_snapshot s where bnx.snapshot_decision(a, s.id) <> 'NOT_AVAILABLE'
       and (q->>'report_code' is null or (s.report_code = q->>'report_code' and bnx.snapshot_decision(a, s.id) = 'ok'))), '[]'));
end $$;

-- ---------- Owner audit replay: an RP snapshot verifies its saved result ----------
create or replace function bnx.cmd_audit_replay_snapshot(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; s bnx.report_snapshot; ok boolean; sr bnx.report_snapshot_result;
begin
  role := bnx.require(a, 3);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  select * into s from bnx.report_snapshot where id = (cmd->>'snapshot_id')::uuid;
  if s.id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  select * into sr from bnx.report_snapshot_result where snapshot_id = s.id;
  if sr.snapshot_id is not null then                                               -- 9075
    ok := bnx.h(sr.result::text) = s.content_sha256 and sr.result_sha256 = s.content_sha256;
  else
    ok := bnx.h(bnx.balance_rows(s.content_account_currency_ids, (s.filters->>'as_of')::date, s.ledger_version)::text) = s.content_sha256;
  end if;
  perform bnx.audit(a, 'audit_replay_snapshot', jsonb_build_object('snapshot_id', s.id, 'content_digest_verified', ok),
                    coalesce(cmd, '{}'), s.ledger_version);
  return jsonb_build_object('snapshot_id', s.id, 'content_digest_verified', ok, 'ledger_version', s.ledger_version);
end $$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_create_report_snapshot(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_create_report_snapshot","description":"command create_report_snapshot","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_currency_ids":{"type":"array"},"as_of":{"format":"date","type":"string"},"ledger_version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"params":{},"report_code":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":true},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.create_snapshot","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/create_report_snapshot","risk_class":"RC-READ","scopes":["reports.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_replay_snapshot(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_replay_snapshot","description":"Replay a report snapshot exactly as it was taken.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"recompute":{"description":"RP reports: also recompute at the saved ledger version under the saved scope and compare SHA-256 (default false)","type":"boolean"},"snapshot_id":{"description":"A report snapshot (from reports.snapshot.list)","format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":true},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.replay_snapshot","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"definition_version":{"type":["string","null"]},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"projection_digest_verified":{"description":"True when the replayed rows match the snapshot's recorded digest; if false, say the replay differs","type":["boolean","null"]},"recompute_matches":{"description":"True when the recompute gives the saved SHA-256; if false, say the replay differs","type":["boolean","null"]},"recomputed_sha256":{"pattern":"^[0-9a-f]{64}$","type":["string","null"]},"report_code":{"type":["string","null"]},"result":{"description":"RP reports: the saved result, byte for byte as it was saved","type":["object","null"]},"result_sha256":{"pattern":"^[0-9a-f]{64}$","type":["string","null"]},"rows":{"items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"amount":{"description":"Decimal string in the currency; null when status is not ok","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"status":{"description":"ok, or why there is no figure (for example NO_OPENING)","type":"string"}},"required":["account_currency_id","currency","status"],"type":"object"},"type":"array"},"snapshot_id":{"format":"uuid","type":"string"}},"required":["snapshot_id","ledger_version","rows","projection_digest_verified"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/replay_snapshot","risk_class":"RC-READ","scopes":["reports.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_snapshot_list(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_snapshot_list","description":"Report snapshots, newest first.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"report_code":{"description":"Report code, e.g. R-BAL or RP-01; only snapshots the caller may still open are listed under a code"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"reports.snapshot.list","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"snapshots":{"items":{"description":"A snapshot whose access was revoked shows only snapshot_id and status ACCESS_REVOKED (no metadata)","properties":{"as_of":{"format":"date","type":["string","null"]},"definition_version":{"type":["string","null"]},"ledger_version":{"type":["integer","null"]},"report_code":{"description":"Absent when status is ACCESS_REVOKED","type":"string"},"snapshot_id":{"format":"uuid","type":"string"},"status":{"enum":["CURRENT","STALE","ACCESS_REVOKED"],"type":"string"}},"required":["snapshot_id","status"],"type":"object"},"type":"array"}},"required":["snapshots"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/snapshot_list","risk_class":"RC-READ","scopes":["reports.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END
