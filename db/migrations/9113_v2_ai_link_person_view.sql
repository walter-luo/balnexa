-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9113_v2_ai_link_person_view.sql -- CR-FAM: each person's AI link, one AI for the instance, the individual view (BR V2.3, BR-MEM-7, BR-MEM-8)
-- NEW ai_setup (household setting), cmd_set_ai_setup, cmd_set_my_ai, q_my_ai, q_person_view
-- MODIFY (create or replace; changed lines are marked 9113)
--   cmd_approve_ai_connection, q_whoami, q_f2_transactions

set role bnx_definer;

-- ---------------------------------------------------------------------------------------------------- one AI per person, or one AI
alter table bnx.household_setting drop constraint household_setting_key_v3;
alter table bnx.household_setting add constraint household_setting_key_v4 check (key in ('require_dual_copy_before_approval',
  'coverage_alert_hours', 'data_class', 'authorization_ref', 'plan_chunk_size', 'retention_daily', 'retention_weekly', 'retention_monthly',
  'cra_slips', 'cra_tax_package', 'cra_cost_pools', 'ai_setup'));

-- per_person (the default): everybody links their own AI. one_ai: only the Owner's connections, under the Owner's rights
create or replace function bnx.ai_setup() returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((select value #>> '{}' from bnx.household_setting where key = 'ai_setup'), 'per_person') $$;

create or replace function bnx.cmd_set_ai_setup(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; s text := cmd->>'ai_setup'; ended uuid[] := '{}';
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner decides'); end if;
  rc := bnx.idem_begin(a, 'set_ai_setup', cmd); if rc is not null then return rc; end if;
  if coalesce(s, '') not in ('per_person', 'one_ai') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ai_setup'); end if;
  insert into bnx.household_setting values ('ai_setup', to_jsonb(s), a.member_id, now())
    on conflict (key) do update set value = excluded.value, set_by = excluded.set_by, set_at = now();
  if s = 'one_ai' then
    with x as (update bnx.ai_connection c set revoked_at = now() from bnx.member m
                where m.id = c.member_id and m.role <> 'owner' and c.revoked_at is null returning c.id)
    select coalesce(array_agg(id), '{}') into ended from x;
    update bnx.ai_connection_token set revoked_at = now() where connection_id = any(ended) and revoked_at is null;
  end if;
  perform bnx.audit(a, 'set_ai_setup', jsonb_build_object('ai_setup', s, 'connections_ended', cardinality(ended)), cmd, null);
  return bnx.idem_end(a, 'set_ai_setup', cmd, jsonb_build_object('ai_setup', s, 'connections_ended', cardinality(ended)));
end $$;

-- the person's own choice: it follows their Google sign-in, so every phone of that person offers the same AI
create or replace function bnx.cmd_set_my_ai(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; role text; nt text := nullif(btrim(coalesce(cmd->>'ai_note', '')), '');
begin
  role := bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'set_my_ai', cmd); if rc is not null then return rc; end if;
  if coalesce(cmd->>'ai_host', '') not in ('claude', 'chatgpt') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ai_host'); end if;
  if length(nt) > 120 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ai_note'); end if;
  if role <> 'owner' and bnx.ai_setup() = 'one_ai' then perform bnx.fail('AI_SETUP_ONE', 'P0403', 'this household uses one AI, the Owner''s'); end if;
  update bnx.member set ai_host = cmd->>'ai_host', ai_note = case when cmd ? 'ai_note' then nt else ai_note end where id = a.member_id;
  perform bnx.audit(a, 'set_my_ai', jsonb_build_object('ai_host', cmd->>'ai_host'), cmd - 'ai_note', null);
  return bnx.idem_end(a, 'set_my_ai', cmd, jsonb_build_object('ai_host', cmd->>'ai_host'));
end $$;

create or replace function bnx.q_my_ai(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); m record;
begin
  perform bnx.require(a, 0);
  if a.channel <> 'pwa' then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403'); end if;
  select * into m from bnx.member where id = a.member_id;
  return jsonb_build_object('member_id', m.id, 'display_name', m.display_name, 'ai_setup', bnx.ai_setup(),
    'may_connect', m.role = 'owner' or (m.role <> 'viewer' and bnx.ai_setup() = 'per_person'), 'ai_host', m.ai_host, 'ai_note', m.ai_note,
    'connections', (select coalesce(jsonb_agg(jsonb_build_object('connection_id', c.id, 'client_name', o.display_name,
        'ai_host', case coalesce(c.host_profile, o.host_profile) when 'claude_remote_mcp' then 'claude' when 'chatgpt_plugin_mcp' then 'chatgpt' else 'other' end,
        'approved_at', c.approved_at, 'last_used_at', (select max(t.issued_at) from bnx.ai_connection_token t where t.connection_id = c.id),
        'accounts', cardinality(c.account_currency_ids)) order by c.approved_at desc, c.id), '[]')
      from bnx.ai_connection c join bnx.oauth_client o on o.client_id = c.client_id where c.member_id = a.member_id and c.revoked_at is null));
end $$;

-- ---------------------------------------------------------------------------------------------------- the individual view
-- One person's accounts and the part of each balance that is theirs. The share is the recorded beneficial share; where an account
-- has no beneficial record it is the recorded holder share. An account without any recorded holder is listed apart, never counted.
-- The Owner may ask for any person and gets the family beside it, every account once; everybody else gets themselves.
create or replace function bnx.q_person_view(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; rc text := q->>'reporting_currency'; rmu int; pid uuid; p record; r record;
        b bnx.balance_result; fx jsonb; conv numeric; cnt numeric; rws jsonb := '[]'; apart jsonb := '[]'; warn text[] := '{}';
        mine jsonb := '{}'; fam jsonb := '{}'; mrc numeric := 0; frc numeric := 0; mok boolean := true; fok boolean := true; x jsonb; lim boolean;
        vis uuid[];
begin
  perform bnx.require(a, 0);
  if a.channel <> 'pwa' then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403'); end if;
  v := bnx.rpt_version(q); lim := bnx.actor_limited(a);
  begin d := coalesce((q->>'as_of')::date, current_date); pid := nullif(q->>'party_id', '')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of or party_id'); end;
  if rc is not null then select minor_units into rmu from bnx.currency where code = rc;
    if rmu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if; end if;
  pid := coalesce(pid, (select o from bnx.actor_own_persons(a) o order by o limit 1));
  select id, display_name into p from bnx.party where id = pid and kind = 'person' and (not lim or id in (select bnx.actor_own_persons(a)));
  if not found then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  for r in
    select ac.id acid, ac.currency, acc.id account_id, acc.kind, acc.label, acc.state, i.name_en inst, cu.minor_units mu, h.held, h.basis, h.share, h.n
      from unnest(vis) u join bnx.account_currency ac on ac.id = u join bnx.account acc on acc.id = ac.account_id
      left join bnx.institution i on i.id = acc.institution_id join bnx.currency cu on cu.code = ac.currency
      cross join lateral (
        select count(*) > 0 held, count(distinct o.party_id)::int n, case when bool_or(o.kind = 'beneficial_owner') then 'beneficial_owner' else 'legal_owner' end basis,
               sum(o.share) filter (where o.party_id = p.id and o.kind = case when z.ben then 'beneficial_owner' else 'legal_owner' end) share
          from bnx.ownership_at(acc.id, d, v) o
          cross join (select exists (select 1 from bnx.ownership_at(acc.id, d, v) y where y.kind = 'beneficial_owner') ben) z
         where o.kind in ('legal_owner', 'beneficial_owner')) h
     order by i.name_en nulls last, acc.label, acc.id, ac.currency loop
    -- an account somebody else holds is not part of this person's view; the Owner still needs it for the family
    if lim and r.held and r.share is null then continue; end if;
    b := bnx.balance_at(r.acid, d, v); conv := null; fx := null;
    if rc is not null and b.status = 'ok' then
      fx := bnx.fx_rate_at(r.currency, rc, d, v); conv := b.amount * (fx->>'rate')::numeric;
    end if;
    if not lim then
      if b.status = 'ok' then fam := fam || jsonb_build_object(r.currency, coalesce((fam->>r.currency)::numeric, 0) + b.amount); end if;
      if conv is null then fok := false; else frc := frc + conv; end if;
    end if;
    if r.held and r.share is null then continue; end if;
    if b.status <> 'ok' then warn := array_append(warn, 'BALANCE_' || b.status); end if;
    if fx->>'quality' in ('MISSING', 'STALE') then warn := array_append(warn, 'FX_' || (fx->>'quality')); end if;
    x := jsonb_strip_nulls(jsonb_build_object('account_currency_id', r.acid, 'account_id', r.account_id, 'institution', r.inst, 'account_label', r.label,
           'account_kind', r.kind, 'account_state', r.state, 'currency', r.currency, 'status', b.status, 'balance', bnx.fin_money(b.amount, r.mu)));
    if not r.held then
      apart := apart || jsonb_build_array(x); warn := array_append(warn, 'SHARES_NOT_RECORDED'::text); continue;
    end if;
    cnt := b.amount * r.share / 100;
    if b.status = 'ok' then mine := mine || jsonb_build_object(r.currency, coalesce((mine->>r.currency)::numeric, 0) + cnt); end if;
    if conv is null then mok := false; else mrc := mrc + conv * r.share / 100; end if;
    rws := rws || jsonb_build_array(x || jsonb_strip_nulls(jsonb_build_object('share', trim_scale(r.share)::text, 'share_basis', r.basis, 'joint', r.n > 1,
             'counted', bnx.fin_money(cnt, r.mu),
             'counted_reporting', case when rc is not null then bnx.fin_money(conv * r.share / 100, rmu) end)));
  end loop;
  if exists (select 1 from bnx.account acc join bnx.account_currency ac on ac.account_id = acc.id cross join lateral bnx.ownership_at(acc.id, d, v) o
              where o.party_id = p.id and o.kind in ('legal_owner', 'beneficial_owner') and not ac.id = any(vis)) then
    warn := array_append(warn, 'PARTIAL_SCOPE'::text); end if;
  return bnx.rpt_envelope(a, v, d, rc, warn) || jsonb_strip_nulls(jsonb_build_object('report', 'PERSON/1',
    'person', jsonb_build_object('party_id', p.id, 'display_name', p.display_name), 'accounts', rws, 'accounts_without_share', apart,
    'totals_by_currency', (select coalesce(jsonb_object_agg(t.key, bnx.fin_money(t.value::numeric, c.minor_units)), '{}')
                             from jsonb_each_text(mine) t join bnx.currency c on c.code = t.key),
    'total_reporting', case when rc is not null and mok then bnx.fin_money(mrc, rmu) end,
    'family', case when not lim then jsonb_build_object(
        'totals_by_currency', (select coalesce(jsonb_object_agg(t.key, bnx.fin_money(t.value::numeric, c.minor_units)), '{}')
                                 from jsonb_each_text(fam) t join bnx.currency c on c.code = t.key),
        'total_reporting', case when rc is not null and fok then bnx.fin_money(frc, rmu) end) end));
end $$;

insert into bnx.function_scope(function_name, scope, legacy_read, legacy_propose, needs_ac_subset, note) values
  ('cmd_set_ai_setup', null, false, false, false, 'app only (Owner)'),
  ('cmd_set_my_ai', null, false, false, false, 'app only (tier 2)'),
  ('q_my_ai', null, false, false, false, 'app only'),
  ('q_person_view', null, false, false, false, 'app only');

create or replace function bnx.cmd_approve_ai_connection(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); c uuid := gen_random_uuid(); code text := bnx.new_secret();
        acs uuid[]; scopes text[]; cl record; tp text[]; dc text[];
begin
  if bnx.require(a, 2) <> 'owner' and bnx.ai_setup() = 'one_ai' then                                         -- 9113
    perform bnx.fail('AI_SETUP_ONE', 'P0403', 'this household uses one AI, the Owner''s'); end if;
  select * into cl from bnx.oauth_client where client_id = cmd->>'client_id';
  if not found or not (coalesce(cmd->>'redirect_uri', '') = any(cl.redirect_uris)) then perform bnx.fail('INVALID_CLIENT', 'P0422'); end if;
  if coalesce(cmd->>'code_challenge','') !~ '^[A-Za-z0-9_-]{43}$' then perform bnx.fail('PKCE_REQUIRED', 'P0422'); end if;
  select coalesce(array_agg(x::uuid), '{}') into acs from jsonb_array_elements_text(coalesce(cmd->'account_currency_ids','[]')) x;
  select coalesce(array_agg(distinct x), '{}') into scopes from jsonb_array_elements_text(coalesce(cmd->'scopes','[]')) x;
  if cardinality(scopes) = 0 or scopes = array['offline_access'] then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'scopes'); end if;
  if scopes && array['read','propose'] then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'legacy scopes read/propose are not granted to new consents'); end if;
  if not (scopes <@ array['finance.read','finance.draft','documents.read','documents.propose','tax.read','tax.propose','reports.read',
                          'handoff.read','handoff.prepare','alerts.summary.read','offline_access','review.write']) then        -- 9055
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown scope'); end if;
  -- 9057: review.write may be combined with finance.draft (one connection per AI host, the member chooses the role per
  --       conversation); independence stays in cmd_review_record: the connection that prepared a draft never reviews it.
  if scopes && array['finance.read','finance.draft','reports.read','review.write'] and cardinality(acs) = 0 then          -- 9055
    perform bnx.fail('SUBSET_REQUIRED', 'P0422', 'account_currency_ids'); end if;
  select coalesce(array_agg(x), '{}') into tp from jsonb_array_elements_text(coalesce(cmd->'taxpayer_ids','[]')) x;
  select coalesce(array_agg(x), '{}') into dc from jsonb_array_elements_text(coalesce(cmd->'document_classes','[]')) x;
  if 'tax.read' = any(scopes) and cardinality(tp) = 0 then perform bnx.fail('SUBSET_REQUIRED', 'P0422', 'taxpayer_ids'); end if;
  -- 9080 (BR-MEM-4): a taxpayer is a person of this household; a document class is a class code
  if exists (select 1 from unnest(tp) x where x !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                          or not exists (select 1 from bnx.party p where p.id = x::uuid and p.kind = 'person'
                                                          and (not bnx.actor_limited(a) or p.member_id = a.member_id))) then  -- 9110: a member consents for themselves
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_ids'); end if;
  if exists (select 1 from unnest(dc) x where x !~ '^[A-Za-z0-9_]{1,40}$') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'document_classes'); end if;
  if cardinality(tp) > 0 and not 'tax.read' = any(scopes) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_ids need tax.read'); end if;
  if 'documents.read' = any(scopes) and cardinality(dc) = 0 then perform bnx.fail('SUBSET_REQUIRED', 'P0422', 'document_classes'); end if;
  if exists (select 1 from unnest(acs) x where x not in (select bnx.actor_visible_acs(a))) then
    perform bnx.fail('NOT_VISIBLE', 'P0403');
  end if;
  insert into bnx.ai_connection(id, member_id, client_id, scopes, account_currency_ids, resource, host_profile)
  values (c, a.member_id, cl.client_id, scopes, acs, cmd->>'resource', cl.host_profile);
  insert into bnx.ai_connection_subset(connection_id, kind, value)
  select c, 'account_currency', x::text from unnest(acs) x
  union all select c, 'taxpayer', x from unnest(tp) x
  union all select c, 'document_class', x from unnest(dc) x;
  insert into bnx.oauth_code values (bnx.h(code), c, cmd->>'code_challenge', cmd->>'redirect_uri', now() + interval '2 minutes', null);
  perform bnx.audit(a, 'approve_ai_connection', jsonb_build_object('connection_id', c, 'client_id', cl.client_id,
          'scopes', scopes, 'account_currency_ids', acs, 'taxpayer_ids', tp, 'document_classes', dc), cmd, null);   -- 9080
  return jsonb_build_object('code', code, 'connection_id', c);
end $$;

create or replace function bnx.q_whoami(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); m record; idt record;                                                   -- 9056
begin
  perform bnx.require(a, 0);
  select * into m from bnx.member where id = a.member_id;
  select * into idt from bnx.instance_identity;                                                                          -- 9056
  return jsonb_build_object('member_id', m.id, 'display_name', m.display_name, 'role', m.role, 'channel', a.channel,
                            'connection_id', a.connection_id, 'scopes', to_jsonb(a.scopes), 'preference', m.preference,
                            'account_type', m.account_type, 'ai_host', m.ai_host, 'ai_setup', bnx.ai_setup(),           -- 9113
                            'project_id', idt.project_id,                                                               -- 9056
                            'features', bnx.cra_features(),                                                             -- 9082
                            'data_class', (select value #>> '{}' from bnx.household_setting where key = 'data_class'));   -- 9056
end $$;

create or replace function bnx.q_f2_transactions(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d0 date; d1 date; acid uuid; lim int; rws jsonb; vis uuid[];
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d0 := (q->>'date_from')::date; d1 := (q->>'date_to')::date; acid := (q->>'account_currency_id')::uuid; lim := coalesce((q->>'limit')::int, 500);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date_from, date_to, account_currency_id or limit'); end;
  if d0 is null or d1 is null or d1 < d0 or lim not between 1 and 5000 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'range or limit'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  if acid is not null and not acid = any(vis) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  with j as (select je.id, je.transaction_date, je.description, je.origin_channel, bnx.effective_posting_date(je.id, v) pd,
                    bnx.effective_economic_type(je.id) et
               from bnx.journal_entry je
              where exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                             where jl.journal_id = je.id and ac.id = any(vis) and (acid is null or ac.id = acid))
                and exists (select 1 from bnx.visible_at(v) x where x.journal_id = je.id))
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('journal_id', j.id, 'posting_date', j.pd, 'transaction_date', j.transaction_date,
           'economic_type', j.et, 'flow_class', r.flow_class, 'description', j.description, 'origin_channel', j.origin_channel,
           -- a line on an account-currency the reader cannot see is masked (the journal shows because one of its lines is visible)
           'lines', (select jsonb_agg(case when ac.id is not null and not ac.id = any(vis) then jsonb_build_object('masked', true, 'ledger_kind', la.kind)
                                        -- 9113 (BR-MEM-1): the other side of a transfer belongs to a family member; not who, not where
                                        || case when exists (select 1 from bnx.ownership_at(ac.account_id, j.pd, v) o join bnx.party p on p.id = o.party_id  -- 9113
                                                              where o.kind = 'legal_owner' and p.member_id <> a.member_id)                                 -- 9113
                                                then '{"family_member": true}'::jsonb else '{}'::jsonb end                                                -- 9113
                                      else jsonb_strip_nulls(jsonb_build_object('account_currency_id', ac.id, 'ledger_account', case when ac.id is null then la.name end,
                                       'ledger_kind', la.kind, 'currency', la.currency, 'amount', jl.amount::text)) end order by ac.id nulls last, la.name)
                       from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
                       left join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id where jl.journal_id = j.id),
           'corrected', exists (select 1 from bnx.journal_correction jc where jc.original_journal_id = j.id and jc.recorded_version <= v),
           'correction_of', (select jc.original_journal_id from bnx.journal_correction jc
                              where (jc.reversal_journal_id = j.id or jc.replacement_journal_id = j.id) and jc.recorded_version <= v limit 1),
           'source_txn_ids', (select jsonb_agg(t.id order by t.id) from bnx.source_txn t join bnx.account_currency ac on ac.id = t.account_currency_id
                               where ac.id = any(vis) and bnx.source_link_at(t.id, v) = j.id)))
           order by j.pd, j.id), '[]')
    into rws from (select * from j where j.pd between d0 and d1 order by j.pd, j.id limit lim) j
    join bnx.economic_type_rule r on r.economic_type::text = j.et;
  return bnx.rpt_envelope(a, v, d1, null, case when jsonb_array_length(rws) >= lim then array['LIMIT_REACHED'] else '{}' end)
    || jsonb_build_object('report', 'F2/1', 'date_from', d0, 'date_to', d1, 'rows', rws,
    'calendar', coalesce((select jsonb_agg(jsonb_build_object('date', c.dt, 'currency', c.cur, 'inflow', c.i::text, 'outflow', c.o::text) order by c.dt, c.cur)
                 from (select (x->>'posting_date')::date dt, l->>'currency' cur,
                              sum(greatest((l->>'amount')::numeric, 0)) i, sum(least((l->>'amount')::numeric, 0)) o
                         from jsonb_array_elements(rws) x, jsonb_array_elements(x->'lines') l
                        where l ? 'account_currency_id' and (acid is null or l->>'account_currency_id' = acid::text) group by 1, 2) c), '[]'),
    'evidence_refs', coalesce((select jsonb_agg(distinct s) from jsonb_array_elements(rws) x, jsonb_array_elements(x->'source_txn_ids') s), '[]'));
end $$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_change_member(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_change_member","description":"command change_member","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_type":{},"display_name":{},"member_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.change_member","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/change_member","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_define_member(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_define_member","description":"command define_member","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_type":{},"ai_host":{},"ai_note":{},"display_name":{},"gmail":{},"new_person":{},"party_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.define_member","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/define_member","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_member_invite(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_member_invite","description":"command member_invite","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"action":{},"gmail":{},"member_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.member_invite","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/member_invite","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_ownership(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_ownership","description":"command record_ownership","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"events":{"type":"array"},"evidence_kind":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_ownership","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_ownership","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_ai_setup(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_ai_setup","description":"command set_ai_setup","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"ai_setup":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_ai_setup","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_ai_setup","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_my_ai(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_my_ai","description":"command set_my_ai","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"ai_host":{},"ai_note":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_my_ai","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_my_ai","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_members(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_members","description":"query members","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.members","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/members","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_my_ai(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_my_ai","description":"query my_ai","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.my_ai","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/my_ai","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_person_view(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_person_view","description":"query person_view","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"party_id":{},"reporting_currency":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.person_view","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/person_view","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
