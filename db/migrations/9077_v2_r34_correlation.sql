-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9077_v2_r34_correlation.sql -- BR V2.1 WP9: R34 cross-project correlation as an optional view over authorized external
-- references (BR-INST-5, BR-RPT-5 §5.2; AT-BR-S17; V4-14). docs/v2/WP9_Reports.md.
-- The cross-project handoff of 9010 (BR-INST-4) is unchanged: a prepared outbound leg, an imported inbound leg as a local
-- draft only, replay and mismatch guards. R34 lines up the messages of one transfer (sender or recipient project and
-- transfer id) with the local journal or draft they belong to, so the household sees which legs a peer project confirmed.
-- It is not a primary RP report and is never silently dropped (it has its own definition and catalog entry).
--   A correlation is shown only when the reader may see its local side:
--     outbound  the journal it was prepared from is visible to the reader (every account line visible, the F3 rule);
--     inbound   the account-currency of its draft is visible to the reader;
--     acknowledgment and status messages follow the outbound leg of their transfer;
--     a message with no local side (a peer exception, a reversal or acknowledgment without its original) is shown to the
--     Owner in the app only, never to a member or an AI connection.
--   NEW    report definition R34/1 on bnx.q_r34_correlation (crosswalk R34).
--   NEW    bnx.q_r34_correlation (handoff.read, tier 0, account-currency subset).
-- Expand-only.
set role bnx_definer;

alter table bnx.report_definition drop constraint report_definition_report_id_check;
alter table bnx.report_definition add constraint report_definition_report_id_check
  check (report_id ~ '^(R-BAL|F[1-7]|R09|R28|R30|R31|R34|RP-(0[1-9]|1[0-8]|20))$');

insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk) values
 ('R34', 1, 'bnx.q_r34_correlation', '{"date_from":"date","date_to":"date","peer_project":"text","ledger_version":"int"}', '{R34}');

create function bnx.q_r34_correlation(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d0 date; d1 date; peer text; vis uuid[]; owner_app boolean; rows jsonb;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d0 := (q->>'date_from')::date; d1 := (q->>'date_to')::date;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date'); end;
  if d0 > d1 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date range'); end if;
  peer := q->>'peer_project';
  if peer is not null and peer !~ '^[A-Z0-9]{2,10}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'peer_project'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  owner_app := a.connection_id is null and exists (select 1 from bnx.member m where m.id = a.member_id and m.role = 'owner' and m.state = 'active');
  with m as (
    select x.*, case when x.direction = 'outbound' then x.payload->'recipient_project'->>'system_code' else x.sender_project end peer_code,
           case when x.direction = 'outbound' then x.payload->'recipient_project'->>'label' else x.payload->'sender_project'->>'label' end peer_label,
           coalesce((x.payload->'dates'->>'occurred')::date, (x.payload->'dates'->>'initiated')::date) occurred,
           coalesce(x.payload->'destination'->>'currency', x.payload->'source'->>'currency') currency,
           coalesce(nullif(x.payload->'destination'->>'amount', ''), x.payload->'source'->>'amount') amount,
           (select (p.scope->>'account_currency_id')::uuid from bnx.posting_plan p where p.id = x.plan_id) plan_acid,
           (select i.posted_journal_id from bnx.posting_plan_item i join bnx.visible_at(v) vv on vv.journal_id = i.posted_journal_id
             where i.plan_id = x.plan_id order by i.posted_journal_id limit 1) posted_journal_id
      from bnx_intake.project_handoff_message x),
  -- one correlation per transfer and side: the leg prepared here, the leg a peer proposed, or a peer message whose
  -- original is not here
  lead as (
    select distinct on (m.direction, m.peer_code, m.transfer_id) m.*
      from m
     where (m.direction = 'outbound' and m.message_type = 'PROPOSAL')
        or (m.direction = 'inbound' and m.message_type in ('PROPOSAL', 'REVERSAL'))
        or (m.direction = 'inbound' and not exists (select 1 from m o where o.direction = 'outbound' and o.transfer_id = m.transfer_id))
     order by m.direction, m.peer_code, m.transfer_id,
              case when m.message_type = 'PROPOSAL' then 0 when m.message_type = 'REVERSAL' then 1 else 2 end, m.created_at, m.message_id),
  corr as (
    select l.*,
           case when l.direction = 'outbound' then
                  (select ac.id from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                    where jl.journal_id = l.journal_id order by ac.id limit 1) else l.plan_acid end acid,
           case when l.direction = 'outbound' then l.journal_id in (select vv.journal_id from bnx.visible_at(v) vv) and bnx.rpt_journal_visible(a, l.journal_id)
                when l.plan_acid is not null then l.plan_acid = any(vis)
                else owner_app end shown
      from lead l)
  select coalesce(jsonb_agg(jsonb_build_object(
           'key', case when c.direction = 'outbound' then 'out:' else 'in:' end || c.peer_code || ':' || c.transfer_id,
           'peer_project', jsonb_build_object('system_code', c.peer_code, 'label', c.peer_label),
           'transfer_id', c.transfer_id, 'direction', c.direction, 'occurred', c.occurred,
           'amount', c.amount, 'currency', c.currency, 'account_currency_id', c.acid, 'status', c.state,
           'local', jsonb_build_object('journal_id', c.journal_id, 'plan_id', c.plan_id,
                                       'posted_journal_id', case when c.direction = 'outbound' then c.journal_id else c.posted_journal_id end,
                                       'state', case when c.direction = 'outbound' or c.posted_journal_id is not null then 'POSTED'
                                                     when c.plan_id is not null then 'DRAFT' else 'NONE' end),
           'messages', (select jsonb_agg(jsonb_build_object('message_id', x.message_id, 'message_type', x.message_type, 'direction', x.direction,
                                                            'state', x.state, 'schema_version', x.schema_version, 'recorded', x.created_at::date,
                                                            'plan_id', x.plan_id)
                                         order by x.created_at, x.message_id)
                          from m x
                         where x.transfer_id = c.transfer_id
                           and (case when c.direction = 'outbound' then x.direction = 'outbound' and x.message_id = c.message_id
                                                                        or x.direction = 'inbound' and x.message_type not in ('PROPOSAL', 'REVERSAL')
                                     else x.direction = 'inbound' and x.sender_project = c.sender_project end)
                           and (x.plan_acid is null or x.plan_acid = any(vis))))
           order by c.occurred nulls last, c.peer_code, c.transfer_id, c.direction), '[]')
    into rows
    from corr c
   where c.shown
     and (peer is null or c.peer_code = peer)
     and (d0 is null or c.occurred >= d0) and (d1 is null or c.occurred <= d1);
  return bnx.rpt_envelope(a, v, d1, null, '{}') || jsonb_build_object(
    'report', 'R34/1', 'report_code', 'R34', 'definition_version', 1, 'optional_view', true,
    'params', jsonb_strip_nulls(jsonb_build_object('date_from', d0, 'date_to', d1, 'peer_project', peer)),
    'rows', rows, 'evidence_refs', '[]'::jsonb);
end $$;

insert into bnx.function_scope values ('q_r34_correlation', 'handoff.read', false, false, true, 'handoff.correlation');
select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.q_r34_correlation(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_r34_correlation","description":"R34 cross-project correlation (optional view, not an RP report): the handoff messages of each transfer with the local journal or draft they belong to, only where the caller may see that account","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"date_from":{"format":"date","type":"string"},"date_to":{"format":"date","type":"string"},"peer_project":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"handoff.correlation","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/r34_correlation","risk_class":"RC-READ","scopes":["handoff.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
