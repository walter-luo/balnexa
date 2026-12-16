-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9079_v2_recurring_defaults.sql -- BR V2.1 WP9 (CR-07): the Owner's decision of 2026-12-16 on the recurring series defaults
-- (decision card, standard option, confirmed 18:17Z), applied in full. docs/v2/WP9_Reports.md.
--   Defaults when a proposal names none: tolerance 10 %, grace 5 days, reminder lead 7 days, and 30 days for an annual series.
--   A candidate needs at least three charges on its schedule, annual included (9078 accepted two annual charges).
--   An explicit proposal from fewer charges or from a bill stays possible (the AI or the app names the evidence; AT-BR-S37
--   proposes its annual renewal from one charge); it still waits for the Owner's confirmation.
--   The Owner can change every term per series when confirming (cmd_review_recurring_series takes them since 9078; the PWA
--   Review screen now edits them).
--   MODIFY bnx.rcr_cadence (9078): at least three dates for every cadence.
--   MODIFY bnx.cmd_propose_recurring_series (9078): lead_days default 30 for cadence annual. Catalog entry unchanged.
-- Expand-only.
set role bnx_definer;

-- a schedule a list of charge dates follows (9078), now with at least three dates for every cadence
create or replace function bnx.rcr_cadence(p_ds date[]) returns table(cadence text, interval_days int, anchor_day int)
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
declare n int := coalesce(cardinality(p_ds), 0); i int; anc int; step int; ok boolean; mends boolean := true; dd date;
begin
  if n < 3 then return; end if;
  ok := true;
  for i in 2..n loop if p_ds[i] - p_ds[i - 1] <> 7 then ok := false; end if; end loop;
  if ok then cadence := 'weekly'; interval_days := null; anchor_day := null; return next; return; end if;
  foreach dd in array p_ds loop
    if dd <> (date_trunc('month', dd::timestamp) + interval '1 month - 1 day')::date then mends := false; end if;
  end loop;
  anc := case when mends then 31 else (select max(extract(day from x))::int from unnest(p_ds) x) end;
  foreach step in array array[1, 3, 12] loop
    ok := true;
    for i in 1..n loop
      if extract(day from p_ds[i])::int <> least(anc, extract(day from (date_trunc('month', p_ds[i]::timestamp) + interval '1 month - 1 day'))::int)
         or (i > 1 and ((extract(year from p_ds[i]) - extract(year from p_ds[i - 1])) * 12
                        + extract(month from p_ds[i]) - extract(month from p_ds[i - 1]))::int <> step) then ok := false; end if;
    end loop;
    if ok then
      cadence := case step when 1 then 'monthly' when 3 then 'quarterly' else 'annual' end; interval_days := null; anchor_day := anc;
      return next; return;
    end if;
  end loop;
end $$;

-- the proposal (9078) with the annual reminder default of the Owner's decision
create or replace function bnx.cmd_propose_recurring_series(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; v_ac uuid; v_cad text; v_iv int; v_anc int; v_fd date; v_payee text; v_pk text;
        v_cur text; v_cat uuid; v_js uuid[]; v_ds uuid[]; v_vis uuid[]; t jsonb; ex record; sid uuid; r jsonb;
begin
  perform bnx.require(a, 1);
  rc := bnx.idem_begin(a, 'propose_recurring_series', cmd); if rc is not null then return rc; end if;
  select version into v from bnx.ledger_state;
  begin
    v_ac := (cmd->>'account_currency_id')::uuid; v_cad := cmd->>'cadence'; v_iv := (cmd->>'interval_days')::int;
    v_anc := (cmd->>'anchor_day')::int; v_fd := (cmd->>'first_due')::date; v_cat := (cmd->>'category_id')::uuid;
    v_js := array(select distinct x::uuid from jsonb_array_elements_text(coalesce(cmd->'source_journal_ids', '[]')) x);
    v_ds := array(select distinct x::uuid from jsonb_array_elements_text(coalesce(cmd->'source_document_ids', '[]')) x);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  v_vis := array(select bnx.actor_visible_acs(a));
  if v_ac is null or not v_ac = any(v_vis) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  select ac.currency into v_cur from bnx.account_currency ac where ac.id = v_ac;
  v_payee := btrim(coalesce(cmd->>'payee', '')); v_pk := bnx.rcr_payee_key(v_payee);
  if length(v_payee) not between 1 and 120 or v_pk = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'payee'); end if;
  if v_cad is null or v_cad not in ('weekly', 'monthly', 'quarterly', 'annual', 'interval') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'cadence'); end if;
  if (v_cad = 'interval') <> (v_iv is not null) or coalesce(v_iv, 1) not between 1 and 366 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'interval_days'); end if;
  if v_fd is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'first_due'); end if;
  v_anc := case when v_cad in ('monthly', 'quarterly', 'annual') then coalesce(v_anc, extract(day from v_fd)::int) end;
  if coalesce(v_anc, 1) not between 1 and 31 or not exists (select 1 from bnx.rcr_dates(v_cad, v_iv, v_anc, v_fd, v_fd, v_fd)) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'first_due is not on the schedule (anchor_day)'); end if;
  if not cmd ? 'expected_amount' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'expected_amount'); end if;
  t := bnx.rcr_terms(cmd - 'first_due', v_cur);
  if cardinality(v_js) + cardinality(v_ds) = 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'source_journal_ids or source_document_ids'); end if;
  -- every source charge is posted, seen by the proposer, and a payment from this account-currency to this payee
  if exists (select 1 from unnest(v_js) j
              where not exists (select 1 from bnx.rcr_charges(v_ac, v, 'infinity') c where c.journal_id = j and c.payee_key = v_pk)
                 or not bnx.rpt_jvis(j, v_vis, array[v_ac])) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'source_journal_ids (posted payments from the account-currency to the payee)'); end if;
  if (select count(*) from bnx.document d where d.id = any(v_ds)) <> cardinality(v_ds) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'source_document_ids'); end if;
  if v_cat is null and cardinality(v_js) > 0 then
    select min(jl.ledger_account_id::text)::uuid into v_cat from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
     where jl.journal_id = any(v_js) and la.kind = 'expense' having count(distinct jl.ledger_account_id) = 1;
  end if;
  select s.id, s.status into ex from bnx.rcr_current() s
   where s.account_currency_id = v_ac and s.payee_key = v_pk and s.cadence = v_cad and s.status in ('PROPOSED', 'ACTIVE', 'PAUSED') limit 1;
  if ex.id is not null then
    return bnx.idem_end(a, 'propose_recurring_series', cmd, jsonb_build_object('series_id', ex.id, 'status', lower(ex.status), 'duplicate', true));
  end if;
  insert into bnx.recurring_series(account_currency_id, payee, payee_key, category_id, cadence, interval_days, anchor_day, first_due,
                                   expected_amount, tolerance_pct, grace_days, lead_days, source_journal_ids, source_document_ids,
                                   proposed_by, proposed_connection_id)
  values (v_ac, v_payee, v_pk, v_cat, v_cad, v_iv, v_anc, v_fd, (t->>'expected_amount')::numeric, coalesce((t->>'tolerance_pct')::numeric, 10),
          coalesce((t->>'grace_days')::int, 5),
          coalesce((t->>'lead_days')::int, case when v_cad = 'annual' then 30 else 7 end), v_js, v_ds, a.member_id, a.connection_id)
  returning id into sid;
  insert into bnx.recurring_series_event(series_id, seq, kind, by_member) values (sid, 1, 'PROPOSED', a.member_id);
  perform bnx.audit(a, 'propose_recurring_series', jsonb_build_object('series_id', sid, 'account_currency_id', v_ac, 'cadence', v_cad), cmd, null);
  r := jsonb_build_object('series_id', sid, 'status', 'proposed', 'duplicate', false);
  return bnx.idem_end(a, 'propose_recurring_series', cmd, r);
end $$;

reset role;
