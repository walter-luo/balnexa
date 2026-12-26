-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9096_v2_balance_performance.sql -- the app's Home screen and reports answer in time on a growing ledger, also before the
-- planner has statistics. No figure, message, right or table column changes. docs/v2/Balance_Performance.md.
--   Found in use (2026-12-25): every balance joined all visible journals (bnx.visible_at) to the lines of one account. On tables
--   autovacuum had never analyzed the planner expected one row and compared each journal with each line, so a balance cost the
--   square of the ledger, and a screen asks for about a hundred balances.
--   MODIFY (create or replace) bnx.balance_at (0103): starts from the lines of the account and tests each journal once. The two
--       rules are the ones of bnx.visible_at and bnx.effective_posting_date (0006), which are unchanged: a journal is visible by its
--       own ledger version or by its activated batch (never both, journal_entry_check), and the newest confirmation of its posting
--       date up to the version decides.
--   MODIFY (create or replace) bnx.rpt_b02 (9076, RP-02 net worth trend): the same two rules inline instead of one function
--       call for each ledger line, period and currency; the journals of a period are read once, not twice; the closing of a period
--       is the opening of the next one. The report is the same, byte for byte, so its definition version stays 1.
--   NEW bnx.refresh_statistics(): ANALYZE of every table of bnx_definer, and autovacuum_analyze_threshold = 5 on those without an
--       own setting, so autovacuum also analyzes small tables (the default waits for 50 changed rows). Called after the
--       migrations by db/tools/run_migrations.py and deploy/upgrade_release.py, and for a restored database by the restore.
--       No role of the app may call it.

set role bnx_definer;

-- ---------- balances ----------
create or replace function bnx.balance_at(p_ac uuid, p_date date, p_v bigint)
returns bnx.balance_result language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.opening_anchor_version; r bnx.balance_result;
begin
  a := bnx.anchor_at(p_ac, p_v);
  r.ledger_version := p_v;
  if a.id is null then r.status := 'NO_OPENING'; return r; end if;
  r.anchor := a;
  if p_date < a.anchor_date then r.status := 'BEFORE_OPENING'; return r; end if;
  select coalesce(sum(jl.amount), 0) into r.amount
    from bnx.account_currency ac
    join bnx.journal_line jl on jl.ledger_account_id = ac.ledger_account_id and jl.currency = ac.currency
    join bnx.journal_entry je on je.id = jl.journal_id
   where ac.id = p_ac
     and (je.ledger_version <= p_v                                                                  -- visible_at
          or exists (select 1 from bnx.posting_batch_event ev where ev.batch_id = je.posting_batch_id
                       and ev.event = 'activated' and ev.recorded_version <= p_v))
     and coalesce((select pc.confirmed_posting_date from bnx.posting_date_confirmation pc            -- effective_posting_date
                    where pc.journal_id = je.id and pc.recorded_version <= p_v
                    order by pc.recorded_version desc, pc.seq desc limit 1), je.posting_date) <= p_date;
  r.status := 'ok';
  return r;
end $$;

-- ---------- RP-02 net worth trend: opening and closing net per period, the change explained ----------
create or replace function bnx.rpt_b02(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; per record; o jsonb; c jsonb; mo jsonb; mc jsonb; eff uuid[]; rows jsonb := '[]'; cur text;
        comp jsonb; ok numeric; ck numeric; ma0 numeric; ma1 numeric; s numeric; js jsonb; prev date;
begin
  for per in select * from bnx.rpt_periods((p->>'d0')::date, (p->>'d1')::date, coalesce(p->>'cmp', 'month')) order by p0 loop
    if prev = per.p0 - 1 then o := c; mo := mc;      -- the closing of the period before is the opening of this one
    else o := bnx.rpt_nw(cred, sc, per.p0 - 1, v); mo := bnx.rpt_mkt(cred, sc, per.p0 - 1, v); end if;
    c := bnx.rpt_nw(cred, sc, per.p1, v); mc := bnx.rpt_mkt(cred, sc, per.p1, v);
    prev := per.p1;
    eff := array(select (l->>'account_currency_id')::uuid from jsonb_array_elements(c->'lines') l
                  where l->>'status' = 'ok' and not (l->>'eliminated_r28')::boolean);
    for cur in select k from (select jsonb_object_keys(o->'totals_by_currency') k union select jsonb_object_keys(c->'totals_by_currency')) z order by 1 loop
      -- every journal dated in the period that moves an account-currency counted in the net: the other side of the
      -- movement explains it (signed: a positive part raised the net)
      with j as (select distinct je.id journal_id
                   from bnx.account_currency ac join bnx.journal_line jl on jl.ledger_account_id = ac.ledger_account_id
                   join bnx.journal_entry je on je.id = jl.journal_id
                  where ac.id = any(eff) and ac.currency = cur
                    and (je.ledger_version <= v                                                     -- visible_at
                         or exists (select 1 from bnx.posting_batch_event ev where ev.batch_id = je.posting_batch_id
                                      and ev.event = 'activated' and ev.recorded_version <= v))
                    and coalesce((select pc.confirmed_posting_date from bnx.posting_date_confirmation pc      -- effective_posting_date
                                   where pc.journal_id = je.id and pc.recorded_version <= v
                                   order by pc.recorded_version desc, pc.seq desc limit 1), je.posting_date) between per.p0 and per.p1),
           l as (select case when ac.id = any(eff) then 'net'
                             when la.kind = 'income' then 'income' when la.kind = 'expense' then 'spending'
                             when la.kind = 'clearing' then 'unresolved' when la.kind = 'fx_trading' then 'fx_conversion'
                             when la.kind = 'equity' then 'opening' else 'transfers' end part, jl.amount
                   from j join bnx.journal_line jl on jl.journal_id = j.journal_id and jl.currency = cur
                   join bnx.ledger_account la on la.id = jl.ledger_account_id
                   left join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id)
      select jsonb_build_object('income', bnx.rpt_m(coalesce(-sum(amount) filter (where part = 'income'), 0), cur),
                                'spending', bnx.rpt_m(coalesce(-sum(amount) filter (where part = 'spending'), 0), cur),
                                'unresolved', bnx.rpt_m(coalesce(-sum(amount) filter (where part = 'unresolved'), 0), cur),
                                'fx_conversion', bnx.rpt_m(coalesce(-sum(amount) filter (where part = 'fx_conversion'), 0), cur),
                                'opening', bnx.rpt_m(coalesce(-sum(amount) filter (where part = 'opening'), 0), cur),
                                'transfers', bnx.rpt_m(coalesce(-sum(amount) filter (where part = 'transfers'), 0), cur)),
             coalesce(sum(amount) filter (where part = 'net'), 0),
             (select coalesce(jsonb_agg(j.journal_id order by j.journal_id), '[]') from j)
        into comp, s, js from l;
      ok := coalesce((o->'totals_by_currency'->cur->>'known_net')::numeric, 0);
      ck := coalesce((c->'totals_by_currency'->cur->>'known_net')::numeric, 0);
      select sum((x->>'unrealized')::numeric) into ma0 from jsonb_each(mo) e(k, x) where x->>'currency' = cur;
      select sum((x->>'unrealized')::numeric) into ma1 from jsonb_each(mc) e(k, x) where x->>'currency' = cur;
      rows := rows || jsonb_build_array(jsonb_build_object('key', coalesce(per.period, 'all') || '|' || cur,
        'period', per.period, 'from', per.p0, 'to', per.p1, 'currency', cur,
        'opening_net', bnx.rpt_m(ok, cur), 'closing_net', bnx.rpt_m(ck, cur), 'change', bnx.rpt_m(ck - ok, cur),
        'components', comp, 'reconciles', ok + s = ck,
        'market_adjustment_open', bnx.rpt_m(coalesce(ma0, 0), cur), 'market_adjustment_close', bnx.rpt_m(coalesce(ma1, 0), cur),
        'market', bnx.rpt_m(coalesce(ma1, 0) - coalesce(ma0, 0), cur),
        'closing_at_valuation', bnx.rpt_m(ck + coalesce(ma1, 0), cur),
        'drill', jsonb_build_object('journals', js)));
    end loop;
  end loop;
  return jsonb_build_object('rows', rows, 'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('opening_net', z.o,
             'closing_net', z.c, 'reconciles', z.ok))
           from (select r->>'currency' cur, (array_agg(r->>'opening_net' order by r->>'from'))[1] o,
                        (array_agg(r->>'closing_net' order by r->>'from' desc))[1] c, bool_and((r->>'reconciles')::boolean) ok
                   from jsonb_array_elements(rows) r group by 1) z), '{}'),
    'quality', '[]'::jsonb, 'flags', '[]'::jsonb,
    'basis', 'known net (RP-01) at the day before each period and at its end; the change is explained by the other side of each '
             || 'movement: income, spending, Unresolved Funds opened or reversed, FX conversion, openings, transfers out of the '
             || 'reported accounts; market is the change in unrealized gain of investments, beside the book change');
end $$;

-- ---------- planner statistics ----------
-- ANALYZE and ALTER TABLE ... SET take a SHARE UPDATE EXCLUSIVE lock: reads and writes go on. bnx_audit.audit_event belongs to
-- balnexa_audit_owner and only grows; autovacuum analyzes it.
create function bnx.refresh_statistics() returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare t record; n int := 0; s int := 0;
begin
  for t in select c.oid::regclass tab, coalesce(c.reloptions::text, '') like '%autovacuum_analyze_threshold=%' has_own
             from pg_class c join pg_namespace ns on ns.oid = c.relnamespace
            where c.relkind = 'r' and c.relowner = 'bnx_definer'::regrole and ns.nspname ~ '^bnx(_|$)' order by c.oid loop
    if not t.has_own then
      execute format('alter table %s set (autovacuum_analyze_threshold = 5)', t.tab);
      s := s + 1;
    end if;
    execute format('analyze %s', t.tab);
    n := n + 1;
  end loop;
  return jsonb_build_object('analyzed', n, 'thresholds_set', s);
end $$;

select bnx.apply_grants();

reset role;
