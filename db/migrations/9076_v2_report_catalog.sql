-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9076_v2_report_catalog.sql -- BR V2.1 WP9: the report catalog RP-01 ... RP-18 through one generic surface with the common
-- filters, completeness flags, drill-down to lines and source documents, and two languages (BR-RPT-1, -2, -3; AT-BR-S19;
-- V4-10). docs/v2/WP9_Reports.md.
-- Every report is a business query over the deterministic layer: it reuses the report families (F1, R09, RP-01, RP-13,
-- RP-15, RP-16, R30, investment position, tax documents) and adds the reports that had no query (RP-02, -04 ... -12, -14,
-- -17, -18). One query, bnx.q_report, runs any of them; bnx.q_report_drill opens any total down to its journals, their
-- source rows, statements and documents. Native currencies are never summed together; a reporting currency converts only
-- where the report says so.
--   Filters (BR-RPT-2), each applied the same way in every report: holder_party_id (legal or beneficial owner of the
--   account at the report date), taxpayer_party_id (tax allocation), institution_id, account_ids, currency (native),
--   jurisdiction (of the institution), category_id (the category and its subcategories; line reports only). A filter only
--   narrows what the reader may see; it never widens it. Period reports take date_from/date_to and compare = month | year.
--   Completeness (BR-RPT-3) on every result: statement coverage gaps of the account-currencies in scope within the report
--   window (from the day after the opening), open Unresolved Funds in scope, estimated or stale prices and rates used,
--   account-currencies in scope without a figure (no opening, before opening), and a partial view (grants hide accounts, or
--   an AI connection was given a subset).
--   NEW    bnx.report_label (seeded): the title of each report in English and Simplified Chinese.
--   NEW    report definitions RP-02 ... RP-09, RP-11, RP-12, RP-14, RP-17, RP-18 (version 1) and RP-01, RP-10, RP-13, RP-15,
--          RP-16 (version 2) on bnx.q_report, with their dependency classes (9075); a saved report keeps the filters.
--   NEW    bnx.q_report (finance.read, tier 0, account-currency subset) and bnx.q_report_drill (same).
--   NEW    bnx.rpt_* helpers (definer only).
--   MODIFY bnx.cmd_create_report_snapshot (9075): a definition on bnx.q_report receives its report_code and definition_version
--          in the saved params, so a recompute runs the same definition version.
--   MODIFY bnx.q_replay_snapshot (9075): a recompute of a catalog report keeps the partial-view labels it was saved with
--          (transaction-local bnx.rpt_pv_reasons; grants and consent are not versioned by the ledger); figures are recomputed.
--   NOTE   bnx.rpt_call narrows bnx.actor_visible_acs (9075 bnx.rpt_scope_limit) to the filtered scope for one family call and
--          restores the previous setting; it never widens.
-- Expand-only.
set role bnx_definer;

alter table bnx.report_definition drop constraint report_definition_report_id_check;
alter table bnx.report_definition add constraint report_definition_report_id_check
  check (report_id ~ '^(R-BAL|F[1-7]|R09|R28|R30|R31|RP-(0[1-9]|1[0-8]|20))$');

-- ---------- titles ----------
create table bnx.report_label(report_id text primary key check (report_id ~ '^RP-(0[1-9]|1[0-9]|20)$'),
  title_en text not null, title_zh text not null);
create trigger t_append_only before update or delete on bnx.report_label for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('report_label','E');
insert into bnx.report_label values
 ('RP-01', 'Net worth / balance sheet', '净资产与资产负债表'),
 ('RP-02', 'Net worth trend', '净资产趋势'),
 ('RP-03', 'Account balances', '账户余额'),
 ('RP-04', 'Transactions', '交易明细'),
 ('RP-05', 'Income and expense', '收入与支出'),
 ('RP-06', 'Income by source', '收入来源'),
 ('RP-07', 'Spending by category', '分类支出'),
 ('RP-08', 'Cash flow', '现金流'),
 ('RP-09', 'Credit cards', '信用卡'),
 ('RP-10', 'Investment holdings', '投资持仓'),
 ('RP-11', 'Investment performance', '投资表现'),
 ('RP-12', 'Loans and mortgages', '贷款与按揭'),
 ('RP-13', 'Currency position', '货币头寸'),
 ('RP-14', 'Statement coverage and reconciliation', '对账单覆盖与对账'),
 ('RP-15', 'Unresolved Funds', '未明资金'),
 ('RP-16', 'Annual banking and investment income for tax', '报税用的年度银行与投资收入'),
 ('RP-17', 'Annual tax summary', '年度税务汇总'),
 ('RP-18', 'Review and evidence trace', '审核与证据追溯');
insert into bnx.migration_seeded_table values ('bnx.report_label', '9076', 'titles of the RP reports in en and zh-Hans');

-- ---------- definitions on the generic surface ----------
insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk) values
 ('RP-01', 2, 'bnx.q_report', '{"report_code":"text","as_of":"date","reporting_currency":"char(3)","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{F5,F1,R01,R04,R16,R27}'),
 ('RP-02', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","compare":"text","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{R02}'),
 ('RP-03', 1, 'bnx.q_report', '{"report_code":"text","as_of":"date","reporting_currency":"char(3)","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{F1,R03,R11}'),
 ('RP-04', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","mode":"text","date_basis":"text","text":"text","economic_types":"text[]","limit":"int","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","category_id":"uuid","ledger_version":"int"}', '{F2,R12,R18,R24}'),
 ('RP-05', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","compare":"text","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","category_id":"uuid","ledger_version":"int"}', '{F3,R05,R06}'),
 ('RP-06', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","compare":"text","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","category_id":"uuid","ledger_version":"int"}', '{F3,R08}'),
 ('RP-07', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","compare":"text","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","category_id":"uuid","ledger_version":"int"}', '{F3,R07,R18}'),
 ('RP-08', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","compare":"text","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{R09}'),
 ('RP-09', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{F6,R17,R19,R20,R21}'),
 ('RP-10', 2, 'bnx.q_report', '{"report_code":"text","as_of":"date","reporting_currency":"char(3)","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{F4,R22,R26}'),
 ('RP-11', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","reporting_currency":"char(3)","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{F4,R23,R24,R25}'),
 ('RP-12', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{R28}'),
 ('RP-13', 2, 'bnx.q_report', '{"report_code":"text","as_of":"date","date_from":"date","reporting_currency":"char(3)","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{F1,F5,R16,R33}'),
 ('RP-14', 1, 'bnx.q_report', '{"report_code":"text","as_of":"date","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{F7,R13,R14,R15}'),
 ('RP-15', 2, 'bnx.q_report', '{"report_code":"text","as_of":"date","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{}'),
 ('RP-16', 2, 'bnx.q_report', '{"report_code":"text","tax_year":"int","taxpayer_party_id":"uuid","reporting_currency":"char(3)","holder_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{}'),
 ('RP-17', 1, 'bnx.q_report', '{"report_code":"text","tax_year":"int","taxpayer_party_id":"uuid","holder_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{}'),
 ('RP-18', 1, 'bnx.q_report', '{"report_code":"text","date_from":"date","date_to":"date","holder_party_id":"uuid","taxpayer_party_id":"uuid","institution_id":"uuid","account_ids":"uuid[]","currency":"char(3)","jurisdiction":"text","lang":"text","ledger_version":"int"}', '{R30,R31,R32}');
insert into bnx.report_definition_dependency values
 ('RP-01', 2, '{ledger,opening,ownership,coverage,price}'),
 ('RP-02', 1, '{ledger,opening,ownership,coverage,price}'),
 ('RP-03', 1, '{ledger,opening,ownership,coverage}'),
 ('RP-04', 1, '{ledger,ownership,coverage}'),
 ('RP-05', 1, '{ledger,ownership,coverage}'),
 ('RP-06', 1, '{ledger,ownership,coverage}'),
 ('RP-07', 1, '{ledger,ownership,coverage}'),
 ('RP-08', 1, '{ledger,opening,ownership,coverage}'),
 ('RP-09', 1, '{ledger,opening,ownership,coverage}'),
 ('RP-10', 2, '{ledger,opening,ownership,coverage,fx,price}'),
 ('RP-11', 1, '{ledger,opening,ownership,coverage,fx,price}'),
 ('RP-12', 1, '{ledger,opening,ownership,coverage}'),
 ('RP-13', 2, '{ledger,opening,ownership,coverage,fx}'),
 ('RP-14', 1, '{ledger,opening,ownership,coverage}'),
 ('RP-15', 2, '{ledger,opening,ownership,coverage}'),
 ('RP-16', 2, '{ledger,ownership,tax_allocation,coverage,fx}'),
 ('RP-17', 1, '{ledger,ownership,tax_allocation,coverage}'),
 ('RP-18', 1, '{ledger,ownership,coverage}');

-- ================================================================================================================ helpers
create function bnx.rpt_m(p_x numeric, p_cur text) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select bnx.fin_money(p_x, coalesce((select c.minor_units from bnx.currency c where c.code = p_cur), 2))
$$;

-- the named money fields of an object, formatted to the minor units of the currency
create function bnx.rpt_mfix(p_e jsonb, p_cur text, p_keys text[]) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce(p_e || (select jsonb_object_agg(k, bnx.rpt_m((p_e->>k)::numeric, p_cur)) from unnest(p_keys) k
                           where p_e ? k and jsonb_typeof(p_e->k) = 'string'), p_e)
$$;

-- the category (an income or expense ledger account) as known at version V: parent and names
create function bnx.rpt_cat(p_la uuid, p_v bigint) returns table(parent_id uuid, name_en text, name_zh text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select cv.parent_id, cv.name_en, cv.name_zh from bnx.category_version cv
   where cv.category_id = p_la and cv.valid_from_version <= p_v order by cv.valid_from_version desc limit 1
$$;
create function bnx.rpt_cat_label(p_la uuid, p_lang text, p_v bigint) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((select case when p_lang = 'zh-Hans' then coalesce(c.name_zh, c.name_en) else c.name_en end from bnx.rpt_cat(p_la, p_v) c),
                  (select la.name from bnx.ledger_account la where la.id = p_la))
$$;
create function bnx.rpt_cat_parent(p_la uuid, p_v bigint) returns uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select c.parent_id from bnx.rpt_cat(p_la, p_v) c
$$;
-- a category and every subcategory under it at version V
create function bnx.rpt_cat_tree(p_root uuid, p_v bigint) returns setof uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with recursive t(id) as (select p_root
                           union select la.id from bnx.ledger_account la join t on bnx.rpt_cat_parent(la.id, p_v) = t.id
                            where la.kind in ('income', 'expense'))
  select id from t
$$;
create function bnx.rpt_inst_label(p_inst uuid, p_lang text) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case when p_lang = 'zh-Hans' then coalesce(i.name_zh, i.name_en) else coalesce(i.name_en, i.name_zh) end
    from bnx.institution i where i.id = p_inst
$$;
-- what every account row carries: the account, its institution (in the language), jurisdiction and legal owners at D
create function bnx.rpt_acmeta(p_ac uuid, p_lang text, p_d date, p_v bigint) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('account_currency_id', ac.id, 'account_id', acc.id, 'account_label', acc.label, 'account_kind', acc.kind,
           'currency', ac.currency, 'institution_id', acc.institution_id, 'institution', bnx.rpt_inst_label(acc.institution_id, p_lang),
           'jurisdiction', i.jurisdiction,
           'holders', coalesce((select jsonb_agg(jsonb_build_object('party_id', o.party_id, 'share', trim_scale(o.share)::text) order by o.party_id)
                                  from bnx.ownership_at(acc.id, p_d, p_v) o where o.kind = 'legal_owner'), '[]'::jsonb))
    from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id left join bnx.institution i on i.id = acc.institution_id
   where ac.id = p_ac
$$;

-- the scope: the account-currencies the reader sees (VIS) that pass every account filter of F at date D
create function bnx.rpt_scope(p_vis uuid[], f jsonb, p_d date, p_v bigint) returns uuid[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce(array_agg(ac.id order by ac.id), '{}')
    from unnest(p_vis) x join bnx.account_currency ac on ac.id = x join bnx.account acc on acc.id = ac.account_id
    left join bnx.institution i on i.id = acc.institution_id
   where (f->>'currency' is null or ac.currency = f->>'currency')
     and (f->>'institution_id' is null or acc.institution_id = (f->>'institution_id')::uuid)
     and (f->>'jurisdiction' is null or i.jurisdiction = f->>'jurisdiction')
     and (f->'account_ids' is null or acc.id::text in (select jsonb_array_elements_text(f->'account_ids')))
     and (f->>'holder_party_id' is null or exists (select 1 from bnx.ownership_at(acc.id, p_d, p_v) o
                                                    where o.party_id = (f->>'holder_party_id')::uuid
                                                      and o.kind in ('legal_owner', 'beneficial_owner') and o.share > 0))
     and (f->>'taxpayer_party_id' is null or exists (select 1 from bnx.ownership_at(acc.id, p_d, p_v) o
                                                      where o.party_id = (f->>'taxpayer_party_id')::uuid
                                                        and o.kind = 'tax_allocation' and o.share > 0))
$$;

-- run one report family under the scope (narrows bnx.actor_visible_acs for this call only; the previous setting comes back)
create function bnx.rpt_call(p_fn text, cred jsonb, q jsonb, p_scope uuid[]) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare prev text := coalesce(current_setting('bnx.rpt_scope_limit', true), ''); r jsonb;
begin
  perform set_config('bnx.rpt_scope_limit', coalesce(array_to_string(p_scope, ','), '') || ',', true);
  execute format('select %s($1, $2)', p_fn::regproc) using cred, q into r;
  perform set_config('bnx.rpt_scope_limit', prev, true);
  return r;
end $$;

-- a journal is in a report when every account line is on an account-currency the reader sees and one is in the scope;
-- a resolution of Unresolved Funds that touches no account follows its item
create function bnx.rpt_jvis(p_j uuid, p_vis uuid[], p_sc uuid[]) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case when exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                            where jl.journal_id = p_j)
    then not exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                      where jl.journal_id = p_j and not ac.id = any(p_vis))
     and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                  where jl.journal_id = p_j and ac.id = any(p_sc))
    else exists (select 1 from bnx.clearing_item_event e join bnx.clearing_item c on c.id = e.clearing_item_id
                  where e.resolved_by_journal = p_j and c.account_currency_id = any(p_sc))
  end
$$;

-- the journals of a report: posted at V, dated (posting or transaction date) in [D0, D1], in scope
create function bnx.rpt_jset(p_vis uuid[], p_sc uuid[], p_d0 date, p_d1 date, p_v bigint, p_basis text)
returns table(journal_id uuid, d date, posting_date date, transaction_date date, economic_type text, flow_class text, description text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with j as (select je.id, je.transaction_date td, je.description, bnx.effective_posting_date(je.id, p_v) pd,
                    bnx.effective_economic_type(je.id) et
               from bnx.visible_at(p_v) x join bnx.journal_entry je on je.id = x.journal_id)
  select j.id, case when p_basis = 'transaction' then j.td else j.pd end, j.pd, j.td, j.et, r.flow_class::text, j.description
    from j join bnx.economic_type_rule r on r.economic_type::text = j.et
   where case when p_basis = 'transaction' then j.td else j.pd end between coalesce(p_d0, '-infinity'::date) and p_d1
     and bnx.rpt_jvis(j.id, p_vis, p_sc)
$$;

-- income and expense lines of those journals, positive for income earned and for money spent
create function bnx.rpt_catlines(p_vis uuid[], p_sc uuid[], p_d0 date, p_d1 date, p_v bigint, p_basis text)
returns table(journal_id uuid, d date, economic_type text, flow_class text, description text, ledger_account_id uuid, kind text,
              currency char(3), amount numeric)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select s.journal_id, s.d, s.economic_type, s.flow_class, s.description, la.id, la.kind, jl.currency,
         case when la.kind = 'income' then -jl.amount else jl.amount end
    from bnx.rpt_jset(p_vis, p_sc, p_d0, p_d1, p_v, p_basis) s join bnx.journal_line jl on jl.journal_id = s.journal_id
    join bnx.ledger_account la on la.id = jl.ledger_account_id and la.kind in ('income', 'expense')
$$;

-- account lines of those journals on account-currencies in scope (ledger sign: a liability line is negative when owed grows)
create function bnx.rpt_acclines(p_vis uuid[], p_sc uuid[], p_d0 date, p_d1 date, p_v bigint, p_basis text)
returns table(journal_id uuid, d date, economic_type text, flow_class text, description text, account_currency_id uuid,
              currency char(3), amount numeric)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select s.journal_id, s.d, s.economic_type, s.flow_class, s.description, ac.id, jl.currency, jl.amount
    from bnx.rpt_jset(p_vis, p_sc, p_d0, p_d1, p_v, p_basis) s join bnx.journal_line jl on jl.journal_id = s.journal_id
    join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(p_sc)
$$;

create function bnx.rpt_periods(p_d0 date, p_d1 date, p_cmp text) returns table(period text, p0 date, p1 date)
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select null::text, p_d0, p_d1 where p_cmp is null
  union all
  select to_char(m, 'YYYY-MM'), greatest(m::date, p_d0), least((m + interval '1 month' - interval '1 day')::date, p_d1)
    from generate_series(date_trunc('month', p_d0::timestamp), p_d1::timestamp, interval '1 month') m where p_cmp = 'month'
  union all
  select to_char(y, 'YYYY'), greatest(y::date, p_d0), least((y + interval '1 year' - interval '1 day')::date, p_d1)
    from generate_series(date_trunc('year', p_d0::timestamp), p_d1::timestamp, interval '1 year') y where p_cmp = 'year'
$$;

-- statement coverage gaps of the scope in [max(D0, opening + 1), D1]: days no final statement covers
create function bnx.rpt_coverage(p_sc uuid[], p_d0 date, p_d1 date, p_v bigint) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', g.ac, 'from', lower(g.r), 'to', upper(g.r) - 1)
                            order by g.ac, lower(g.r)), '[]')
    from (select w.ac, unnest(daterange(w.f, p_d1, '[]')::datemultirange
                   - coalesce((select range_agg(daterange(s.period_start, s.period_end, '[]')) from bnx.statement_period_at(p_v) s
                                where s.account_currency_id = w.ac and s.final), '{}'::datemultirange)) r
            from (select x ac, greatest(an.anchor_date + 1, coalesce(p_d0, an.anchor_date + 1)) f
                    from unnest(p_sc) x cross join lateral bnx.anchor_at(x, p_v) an where an.id is not null) w
           where w.f <= p_d1) g
$$;

-- the sources of a journal: its source rows on account-currencies the reader sees, and the statements covering them
create function bnx.rpt_sources(p_j uuid, p_vis uuid[], p_v bigint) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('source_txn_id', t.id, 'account_currency_id', t.account_currency_id,
           'posting_date', t.posting_date, 'amount', bnx.rpt_m(t.amount, t.currency),
           'statement_id', sp.statement_id, 'document_id', sp.document_id)) order by t.id, sp.statement_id), '[]')
    from bnx.source_txn t
    left join lateral (select s.statement_id, s.document_id from bnx.statement_period_at(p_v) s
                        where s.account_currency_id = t.account_currency_id and s.final
                          and t.posting_date between s.period_start and s.period_end) sp on true
   where t.account_currency_id = any(p_vis) and bnx.source_link_raw_at(t.id, p_v) = p_j
$$;

-- one journal as a drill-down line: in-scope account lines and categories; a line the reader cannot see is masked
create function bnx.rpt_journal_row(p_j uuid, p_vis uuid[], p_lang text, p_v bigint) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('journal_id', je.id, 'posting_date', bnx.effective_posting_date(je.id, p_v), 'transaction_date', je.transaction_date,
           'economic_type', bnx.effective_economic_type(je.id), 'description', je.description,
           'lines', (select jsonb_agg(case when ac.id is not null and not ac.id = any(p_vis) then jsonb_build_object('masked', true, 'ledger_kind', la.kind)
                                      else jsonb_strip_nulls(jsonb_build_object('account_currency_id', ac.id,
                                             'category_id', case when la.kind in ('income', 'expense') then la.id end,
                                             'label', case when la.kind in ('income', 'expense') then bnx.rpt_cat_label(la.id, p_lang, p_v) end,
                                             'ledger_kind', la.kind, 'currency', jl.currency, 'amount', bnx.rpt_m(jl.amount, jl.currency))) end
                                 order by ac.id nulls last, la.kind, la.id, jl.amount)
                       from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
                       left join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id where jl.journal_id = je.id),
           'corrected', exists (select 1 from bnx.journal_correction jc where jc.original_journal_id = je.id and jc.recorded_version <= p_v),
           'sources', bnx.rpt_sources(je.id, p_vis, p_v))
    from bnx.journal_entry je where je.id = p_j
$$;

-- ================================================================================================================ builders
-- Each builder returns {rows, totals, quality, flags, acs, basis} for one report. P holds the parsed parameters (d, d0, d1,
-- cmp, rc, lang, ...); SC is the scope (visible account-currencies that pass the filters), VIS what the reader sees.
-- Money is text at the currency's minor units (HALF_EVEN); positive amounts unless a field says it is signed.

-- RP-01 under the scope at D (the net worth family itself)
create function bnx.rpt_nw(cred jsonb, p_sc uuid[], p_d date, p_v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  return bnx.rpt_call('bnx.q_rp01_net_worth', cred, jsonb_build_object('as_of', p_d, 'ledger_version', p_v), p_sc);
end $$;

-- market value beside book value for each investment account-currency of the scope at D: {ac: {currency, market_value,
-- unrealized, cost_remaining, statuses}} (numeric text; market_value and unrealized null when a price is missing)
create function bnx.rpt_mkt(cred jsonb, p_sc uuid[], p_d date, p_v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare x uuid; r jsonb; out jsonb := '{}';
begin
  for x in select ac.id from unnest(p_sc) s join bnx.account_currency ac on ac.id = s join bnx.account acc on acc.id = ac.account_id
            where acc.kind = 'investment' and (bnx.balance_at(ac.id, p_d, p_v)).status = 'ok' order by ac.id loop
    r := bnx.rpt_call('bnx.q_investment_position', cred, jsonb_build_object('account_currency_id', x, 'as_of', p_d, 'ledger_version', p_v), p_sc);
    out := out || jsonb_build_object(x::text, jsonb_build_object('currency', r->>'currency',
             'market_value', r->'totals'->>'market_value', 'unrealized', r->'totals'->>'unrealized',
             'cost_remaining', r->'totals'->>'cost_remaining',
             'statuses', coalesce((select jsonb_agg(distinct i->'valuation'->>'status') from jsonb_array_elements(r->'instruments') i), '[]')));
  end loop;
  return out;
end $$;

-- a rate's quality as a completeness entry, or null when it is exact
create function bnx.rpt_fxq(p_from text, p_to text, p_fx jsonb) returns jsonb
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case when p_fx->>'quality' in ('STALE', 'MISSING') then
    jsonb_build_object('kind', 'fx', 'ref', p_from || '/' || p_to, 'status', p_fx->>'quality', 'date', p_fx->>'rate_date') end
$$;

-- ---------- RP-01 net worth / balance sheet ----------
create function bnx.rpt_b01(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d date := (p->>'d')::date; rc text := p->>'rc'; lang text := p->>'lang'; nw jsonb; mk jsonb; rows jsonb; tot jsonb := '{}';
        cur text; t jsonb; madj numeric; mnull boolean; fx jsonb; qual jsonb := '[]'; rep jsonb := '{}'; rsum numeric := 0;
        rmissing boolean := false; rmu int;
begin
  nw := bnx.rpt_nw(cred, sc, d, v);
  mk := bnx.rpt_mkt(cred, sc, d, v);
  select coalesce(jsonb_agg(bnx.rpt_acmeta((l->>'account_currency_id')::uuid, lang, d, v) || jsonb_build_object(
            'key', l->>'account_currency_id', 'status', l->>'status', 'class', l->>'presented_class',
            'amount', bnx.rpt_m((l->>'presented_amount')::numeric, l->>'currency'), 'eliminated_r28', l->'eliminated_r28',
            'market_value', bnx.rpt_m((mk->(l->>'account_currency_id')->>'market_value')::numeric, l->>'currency'),
            'unrealized', bnx.rpt_m((mk->(l->>'account_currency_id')->>'unrealized')::numeric, l->>'currency'),
            'drill', jsonb_build_object('acs', jsonb_build_array(l->>'account_currency_id'), 'to', d))
          order by l->>'currency', l->>'account_kind', l->>'account_currency_id'), '[]')
    into rows from jsonb_array_elements(nw->'lines') l;
  select coalesce(jsonb_agg(jsonb_build_object('kind', 'price', 'ref', e.k, 'status', s.st) order by e.k, s.st), '[]') into qual
    from jsonb_each(mk) e(k, x) cross join lateral jsonb_array_elements_text(x->'statuses') s(st)
   where s.st in ('STALE_NAV', 'MISSING_NAV', 'NAV_FX_MISSING');
  for cur, t in select key, value from jsonb_each(nw->'totals_by_currency') order by key loop
    select sum((x->>'unrealized')::numeric), bool_or(x->>'unrealized' is null) into madj, mnull
      from jsonb_each(mk) e(k, x) where x->>'currency' = cur;
    tot := tot || jsonb_build_object(cur, jsonb_build_object(
      'assets', bnx.rpt_m((t->>'assets')::numeric, cur), 'liabilities', bnx.rpt_m((t->>'liabilities')::numeric, cur),
      'known_net', bnx.rpt_m((t->>'known_net')::numeric, cur), 'eliminated_r28', bnx.rpt_m((t->>'eliminated_r28')::numeric, cur),
      'unresolved_out', bnx.rpt_m((t->>'unresolved_out')::numeric, cur), 'unresolved_in', bnx.rpt_m((t->>'unresolved_in')::numeric, cur),
      'provisional_net', bnx.rpt_m((t->>'provisional_net')::numeric, cur), 'complete', t->'complete',
      'market_adjustment', case when not coalesce(mnull, false) then bnx.rpt_m(coalesce(madj, 0), cur) end,
      'net_at_valuation', case when not coalesce(mnull, false) then bnx.rpt_m((t->>'known_net')::numeric + coalesce(madj, 0), cur) end));
    if rc is not null then
      fx := bnx.fx_rate_at(cur, rc, d, v);
      if bnx.rpt_fxq(cur, rc, fx) is not null then qual := qual || jsonb_build_array(bnx.rpt_fxq(cur, rc, fx)); end if;
      if fx->>'rate' is null then rmissing := true;
      else rsum := rsum + (t->>'known_net')::numeric * (fx->>'rate')::numeric; end if;
      rep := rep || jsonb_build_object(cur, jsonb_build_object('rate', fx->>'rate', 'rate_quality', fx->>'quality',
               'rate_date', fx->>'rate_date', 'known_net', bnx.rpt_m((t->>'known_net')::numeric * (fx->>'rate')::numeric, rc)));
    end if;
  end loop;
  return jsonb_build_object('rows', rows, 'totals', tot, 'quality', qual,
    'reporting', case when rc is not null then jsonb_build_object('currency', rc, 'by_currency', rep,
                   'known_net', case when not rmissing then bnx.rpt_m(rsum, rc) end) end,
    'flags', coalesce((select jsonb_agg(w) from jsonb_array_elements_text(nw->'scope_warnings') w where w = 'R28_COUNTERPART_NOT_VISIBLE'), '[]'),
    'basis', 'book value at the ledger version, positive for assets and for amounts owed; market value and unrealized gain of '
             || 'investments beside it (net_at_valuation = known_net + market_adjustment); Unresolved Funds beside the known net (BR-ACC-6)');
end $$;

-- ---------- RP-02 net worth trend: opening and closing net per period, the change explained ----------
create function bnx.rpt_b02(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; per record; o jsonb; c jsonb; mo jsonb; mc jsonb; eff uuid[]; rows jsonb := '[]'; cur text;
        comp jsonb; ok numeric; ck numeric; ma0 numeric; ma1 numeric; s numeric; js jsonb; prev_close jsonb := '{}';
begin
  for per in select * from bnx.rpt_periods((p->>'d0')::date, (p->>'d1')::date, coalesce(p->>'cmp', 'month')) order by p0 loop
    o := bnx.rpt_nw(cred, sc, per.p0 - 1, v); c := bnx.rpt_nw(cred, sc, per.p1, v);
    mo := bnx.rpt_mkt(cred, sc, per.p0 - 1, v); mc := bnx.rpt_mkt(cred, sc, per.p1, v);
    eff := array(select (l->>'account_currency_id')::uuid from jsonb_array_elements(c->'lines') l
                  where l->>'status' = 'ok' and not (l->>'eliminated_r28')::boolean);
    for cur in select k from (select jsonb_object_keys(o->'totals_by_currency') k union select jsonb_object_keys(c->'totals_by_currency')) z order by 1 loop
      -- every journal dated in the period that moves an account-currency counted in the net: the other side of the
      -- movement explains it (signed: a positive part raised the net)
      with j as (select distinct jl.journal_id from bnx.visible_at(v) x join bnx.journal_line jl on jl.journal_id = x.journal_id
                   join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(eff) and ac.currency = cur
                  where bnx.effective_posting_date(x.journal_id, v) between per.p0 and per.p1),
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
             coalesce(sum(amount) filter (where part = 'net'), 0)
        into comp, s from l;
      select coalesce(jsonb_agg(distinct jl.journal_id), '[]') into js
        from bnx.visible_at(v) x join bnx.journal_line jl on jl.journal_id = x.journal_id
        join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(eff) and ac.currency = cur
       where bnx.effective_posting_date(x.journal_id, v) between per.p0 and per.p1;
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

-- ---------- RP-03 account balances, with the latest statement beside the ledger ----------
create function bnx.rpt_b03(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d date := (p->>'d')::date; rc text := p->>'rc'; lang text := p->>'lang'; fr jsonb; rows jsonb; qual jsonb := '[]';
begin
  fr := bnx.rpt_call('bnx.q_f1_balances', cred, jsonb_strip_nulls(jsonb_build_object('as_of', d, 'reporting_currency', rc, 'ledger_version', v)), sc);
  with x as (select f.value e, (f.value->>'account_currency_id')::uuid ac, f.value->>'currency' cur, st.*
               from jsonb_array_elements(fr->'rows') f
               left join lateral (select s.statement_id sid, s.document_id did, s.period_start ps, s.period_end pe, s.closing_balance cb,
                                         s.sign_convention sg
                                    from bnx.statement_period_at(v) s where s.account_currency_id = (f.value->>'account_currency_id')::uuid
                                     and s.final and s.period_end <= d order by s.period_end desc, s.statement_id limit 1) st on true)
  select coalesce(jsonb_agg(bnx.rpt_acmeta(x.ac, lang, d, v) || jsonb_build_object('key', x.ac, 'status', x.e->>'status',
           'balance', bnx.rpt_m((x.e->>'balance')::numeric, x.cur),
           'owed', case when x.e->>'account_kind' in ('credit_card', 'loan_payable') then bnx.rpt_m(-(x.e->>'balance')::numeric, x.cur) end,
           'statement', case when x.sid is not null then jsonb_build_object('statement_id', x.sid,
               'document_id', x.did, 'period_start', x.ps, 'period_end', x.pe,
               'closing_balance', bnx.rpt_m(x.cb, x.cur), 'sign_convention', x.sg,
               'ledger_at_period_end', bnx.rpt_m(case when x.sg = 'owed_positive' then -1 else 1 end
                                                  * (bnx.balance_at(x.ac, x.pe, v)).amount, x.cur),
               'difference', bnx.rpt_m(x.cb - case when x.sg = 'owed_positive' then -1 else 1 end
                                                  * (bnx.balance_at(x.ac, x.pe, v)).amount, x.cur)) end,
           'reporting', x.e->'reporting',
           'drill', jsonb_strip_nulls(jsonb_build_object('acs', jsonb_build_array(x.ac), 'to', d,
                      'statements', case when x.sid is not null then jsonb_build_array(x.sid) end)))
           order by x.cur, x.e->>'account_kind', x.ac), '[]')
    into rows from x;
  if rc is not null then
    select coalesce(jsonb_agg(distinct bnx.rpt_fxq(c.cur, rc, bnx.fx_rate_at(c.cur, rc, d, v))) filter (where bnx.rpt_fxq(c.cur, rc, bnx.fx_rate_at(c.cur, rc, d, v)) is not null), '[]')
      into qual from (select distinct x->>'currency' cur from jsonb_array_elements(rows) x) c;
  end if;
  return jsonb_build_object('rows', rows,
    'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('balance', bnx.rpt_m(z.s, z.cur), 'accounts', z.n))
                          from (select x->>'currency' cur, sum((x->>'balance')::numeric) filter (where x->>'status' = 'ok') s, count(*) n
                                  from jsonb_array_elements(rows) x group by 1) z), '{}'),
    'reporting', case when rc is not null then jsonb_build_object('currency', rc, 'total', fr->'total_reporting') end,
    'quality', qual, 'flags', '[]'::jsonb,
    'basis', 'ledger balance (ledger sign: an amount owed is negative; owed shows it positive) beside the latest final statement '
             || 'up to the date, compared in the statement''s sign convention');
end $$;

-- the journals of a line report after the text, type and category filters
create function bnx.rpt_jfilter(p jsonb, vis uuid[], sc uuid[], v bigint)
returns table(journal_id uuid, d date, posting_date date, transaction_date date, economic_type text, flow_class text, description text, entry_no bigint)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select s.journal_id, s.d, s.posting_date, s.transaction_date, s.economic_type, s.flow_class, s.description, je.entry_no
    from bnx.rpt_jset(vis, sc, (p->>'d0')::date, (p->>'d1')::date, v, coalesce(p->>'basis', 'posting')) s
    join bnx.journal_entry je on je.id = s.journal_id
   where (p->>'text' is null or s.description ilike '%' || replace(replace(replace(p->>'text', '\', '\\'), '%', '\%'), '_', '\_') || '%')
     and (p->'types' is null or s.economic_type in (select jsonb_array_elements_text(p->'types')))
     and (p->>'cat' is null or exists (select 1 from bnx.journal_line jl where jl.journal_id = s.journal_id
                                          and jl.ledger_account_id in (select bnx.rpt_cat_tree((p->>'cat')::uuid, v))))
$$;

-- ---------- RP-04 transactions: list or calendar ----------
create function bnx.rpt_b04(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; lim int := (p->>'limit')::int; rows jsonb; tot jsonb; n int; flags jsonb := '[]';
begin
  select count(*) into n from bnx.rpt_jfilter(p, vis, sc, v);
  with m as (select j.journal_id, j.d, jl.currency cur, jl.amount from bnx.rpt_jfilter(p, vis, sc, v) j join bnx.journal_line jl on jl.journal_id = j.journal_id
               join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(sc))
  select coalesce(jsonb_object_agg(z.cur, jsonb_build_object('count', z.n, 'inflow', bnx.rpt_m(z.i, z.cur), 'outflow', bnx.rpt_m(z.o, z.cur),
                                                             'net', bnx.rpt_m(z.i - z.o, z.cur))), '{}')
    into tot from (select cur, count(distinct journal_id) n, coalesce(sum(amount) filter (where amount > 0), 0) i,
                          coalesce(-sum(amount) filter (where amount < 0), 0) o from m group by cur) z;
  if coalesce(p->>'mode', 'list') = 'calendar' then
    with m as (select j.journal_id, j.d, jl.currency cur, jl.amount from bnx.rpt_jfilter(p, vis, sc, v) j join bnx.journal_line jl on jl.journal_id = j.journal_id
                 join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(sc))
    select coalesce(jsonb_agg(jsonb_build_object('key', z.d || '|' || z.cur, 'date', z.d, 'currency', z.cur, 'count', z.n,
             'inflow', bnx.rpt_m(z.i, z.cur), 'outflow', bnx.rpt_m(z.o, z.cur), 'net', bnx.rpt_m(z.i - z.o, z.cur),
             'drill', jsonb_build_object('journals', z.js)) order by z.d, z.cur), '[]')
      into rows from (select d, cur, count(distinct journal_id) n, coalesce(sum(amount) filter (where amount > 0), 0) i,
                             coalesce(-sum(amount) filter (where amount < 0), 0) o,
                             jsonb_agg(distinct journal_id) js from m group by d, cur) z;
  else
    if n > lim then flags := jsonb_build_array('LIMIT_REACHED'); end if;
    select coalesce(jsonb_agg(jsonb_build_object('key', j.journal_id, 'date', j.d, 'posting_date', j.posting_date,
             'transaction_date', j.transaction_date, 'economic_type', j.economic_type, 'description', j.description,
             'amounts', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', ac.id, 'currency', jl.currency,
                                                   'amount', bnx.rpt_m(jl.amount, jl.currency)) order by ac.id, jl.amount), '[]')
                           from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(sc)
                          where jl.journal_id = j.journal_id),
             'categories', (select coalesce(jsonb_agg(jsonb_build_object('category_id', la.id, 'category', bnx.rpt_cat_label(la.id, lang, v),
                                                      'currency', jl.currency,
                                                      'amount', bnx.rpt_m(case when la.kind = 'income' then -jl.amount else jl.amount end, jl.currency))
                                                      order by la.id, jl.amount), '[]')
                              from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id and la.kind in ('income', 'expense')
                             where jl.journal_id = j.journal_id),
             'corrected', exists (select 1 from bnx.journal_correction jc where jc.original_journal_id = j.journal_id and jc.recorded_version <= v),
             'correction_of', (select jc.original_journal_id from bnx.journal_correction jc
                                where (jc.reversal_journal_id = j.journal_id or jc.replacement_journal_id = j.journal_id) and jc.recorded_version <= v limit 1),
             'sources', bnx.rpt_sources(j.journal_id, vis, v),
             'drill', jsonb_build_object('journals', jsonb_build_array(j.journal_id))) order by j.d, j.entry_no, j.journal_id), '[]')
      into rows from (select * from bnx.rpt_jfilter(p, vis, sc, v) order by d, entry_no, journal_id limit lim) j;
  end if;
  return jsonb_build_object('rows', rows, 'totals', tot, 'quality', '[]'::jsonb, 'flags', flags, 'matched', n,
    'basis', 'journals dated (' || coalesce(p->>'basis', 'posting') || ' date) in the period with every account line visible and one '
             || 'in scope; amounts are the account lines in scope (ledger sign), categories positive for income earned and money spent');
end $$;

-- ---------- RP-05 income and expense per period ----------
create function bnx.rpt_b05(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare rows jsonb; tot jsonb;
begin
  with cl as (select c.* from bnx.rpt_catlines(vis, sc, (p->>'d0')::date, (p->>'d1')::date, v, 'posting') c
               where p->>'cat' is null or c.ledger_account_id in (select bnx.rpt_cat_tree((p->>'cat')::uuid, v))),
       pr as (select * from bnx.rpt_periods((p->>'d0')::date, (p->>'d1')::date, p->>'cmp')),
       cu as (select distinct currency cur from cl),
       g as (select pr.period, pr.p0, pr.p1, cu.cur,
                    coalesce(sum(cl.amount) filter (where cl.kind = 'income'), 0) inc,
                    coalesce(sum(cl.amount) filter (where cl.kind = 'expense'), 0) exp,
                    coalesce(jsonb_agg(distinct cl.journal_id) filter (where cl.journal_id is not null), '[]') js,
                    coalesce(jsonb_agg(distinct cl.journal_id) filter (where cl.kind = 'income'), '[]') jsi,
                    coalesce(jsonb_agg(distinct cl.journal_id) filter (where cl.kind = 'expense'), '[]') jse
               from pr cross join cu left join cl on cl.currency = cu.cur and cl.d between pr.p0 and pr.p1
              group by pr.period, pr.p0, pr.p1, cu.cur),
       w as (select g.*, lag(inc) over (partition by cur order by p0) pinc, lag(exp) over (partition by cur order by p0) pexp from g)
  select coalesce(jsonb_agg(jsonb_build_object('key', coalesce(w.period, 'all') || '|' || w.cur, 'period', w.period, 'from', w.p0, 'to', w.p1,
           'currency', w.cur, 'income', bnx.rpt_m(w.inc, w.cur), 'expense', bnx.rpt_m(w.exp, w.cur), 'net', bnx.rpt_m(w.inc - w.exp, w.cur),
           'income_change', bnx.rpt_m(w.inc - w.pinc, w.cur), 'expense_change', bnx.rpt_m(w.exp - w.pexp, w.cur),
           'net_change', bnx.rpt_m((w.inc - w.exp) - (w.pinc - w.pexp), w.cur),
           'drill', jsonb_build_object('journals', w.js),
           'drills', jsonb_build_object('income', jsonb_build_object('journals', w.jsi), 'expense', jsonb_build_object('journals', w.jse))) - case when p->>'cmp' is null then '{income_change,expense_change,net_change}'::text[] else '{}'::text[] end
           order by w.cur, w.p0), '[]')
    into rows from w;
  select coalesce(jsonb_object_agg(z.cur, jsonb_build_object('income', bnx.rpt_m(z.i, z.cur), 'expense', bnx.rpt_m(z.e, z.cur),
                                                             'net', bnx.rpt_m(z.i - z.e, z.cur))), '{}')
    into tot from (select r->>'currency' cur, sum((r->>'income')::numeric) i, sum((r->>'expense')::numeric) e
                     from jsonb_array_elements(rows) r group by 1) z;
  return jsonb_build_object('rows', rows, 'totals', tot, 'quality', '[]'::jsonb, 'flags', '[]'::jsonb,
    'basis', 'income and expense category lines of the journals in scope by posting date; native currency; a refund reduces its category');
end $$;

-- the legal owners of the account-currencies in scope that a journal moves, at D: ['party', ...] or [] when unknown
create function bnx.rpt_jholders(p_j uuid, p_sc uuid[], p_d date, p_v bigint) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_agg(distinct o.party_id), '[]')
    from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(p_sc)
    cross join lateral bnx.ownership_at(ac.account_id, p_d, p_v) o
   where jl.journal_id = p_j and o.kind = 'legal_owner' and o.share > 0
$$;

-- ---------- RP-06 income by type, source and holder ----------
create function bnx.rpt_b06(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; rows jsonb; tot jsonb;
begin
  with cl as (select c.* from bnx.rpt_catlines(vis, sc, (p->>'d0')::date, (p->>'d1')::date, v, 'posting') c
               where c.kind = 'income' and (p->>'cat' is null or c.ledger_account_id in (select bnx.rpt_cat_tree((p->>'cat')::uuid, v)))),
       pr as (select * from bnx.rpt_periods((p->>'d0')::date, (p->>'d1')::date, p->>'cmp')),
       g as (select pr.period, pr.p0, pr.p1, cl.currency cur, cl.ledger_account_id cat, cl.economic_type et, cl.description src,
                    bnx.rpt_jholders(cl.journal_id, sc, cl.d, v) holders, sum(cl.amount) amt, jsonb_agg(distinct cl.journal_id) js
               from cl join pr on cl.d between pr.p0 and pr.p1
              group by pr.period, pr.p0, pr.p1, cl.currency, cl.ledger_account_id, cl.economic_type, cl.description,
                       bnx.rpt_jholders(cl.journal_id, sc, cl.d, v))
  select coalesce(jsonb_agg(jsonb_build_object('key', concat_ws('|', coalesce(g.period, 'all'), g.cur, g.cat, g.src, g.holders::text),
           'period', g.period, 'from', g.p0, 'to', g.p1, 'currency', g.cur, 'category_id', g.cat,
           'category', bnx.rpt_cat_label(g.cat, lang, v), 'income_type', g.et, 'source', g.src, 'holder_party_ids', g.holders,
           'amount', bnx.rpt_m(g.amt, g.cur), 'drill', jsonb_build_object('journals', g.js))
           order by g.cur, g.p0, bnx.rpt_cat_label(g.cat, 'en', v), g.src, g.holders::text), '[]')
    into rows from g;
  select coalesce(jsonb_object_agg(z.cur, jsonb_build_object('income', bnx.rpt_m(z.s, z.cur))), '{}')
    into tot from (select r->>'currency' cur, sum((r->>'amount')::numeric) s from jsonb_array_elements(rows) r group by 1) z;
  return jsonb_build_object('rows', rows, 'totals', tot, 'quality', '[]'::jsonb, 'flags', '[]'::jsonb,
    'basis', 'income category lines by posting date; source is the journal description; holders are the legal owners of the '
             || 'receiving accounts in scope at the date');
end $$;

-- a category and its parents up to the top, at version V
create function bnx.rpt_cat_path(p_la uuid, p_v bigint) returns setof uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with recursive t(id, n) as (select p_la, 0 union all select bnx.rpt_cat_parent(t.id, p_v), t.n + 1 from t
                              where bnx.rpt_cat_parent(t.id, p_v) is not null and t.n < 16)
  select id from t
$$;

-- expense lines of a spending report by period
create function bnx.rpt_explines(p jsonb, vis uuid[], sc uuid[], v bigint)
returns table(period text, p0 date, p1 date, cur char(3), la uuid, journal_id uuid, description text, amount numeric)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select pr.period, pr.p0, pr.p1, c.currency, c.ledger_account_id, c.journal_id, c.description, c.amount
    from bnx.rpt_catlines(vis, sc, (p->>'d0')::date, (p->>'d1')::date, v, 'posting') c
    join bnx.rpt_periods((p->>'d0')::date, (p->>'d1')::date, p->>'cmp') pr on c.d between pr.p0 and pr.p1
   where c.kind = 'expense' and (p->>'cat' is null or c.ledger_account_id in (select bnx.rpt_cat_tree((p->>'cat')::uuid, v)))
$$;

-- ---------- RP-07 spending by category (with the hierarchy) and by payee ----------
create function bnx.rpt_b07(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; rows jsonb; pay jsonb; tot jsonb;
begin
  with up as (select x.*, t.anc from bnx.rpt_explines(p, vis, sc, v) x cross join lateral bnx.rpt_cat_path(x.la, v) t(anc)),
       g as (select period, p0, p1, cur, anc, sum(amount) total, coalesce(sum(amount) filter (where la = anc), 0) own,
                    jsonb_agg(distinct journal_id) js
               from up group by period, p0, p1, cur, anc)
  select coalesce(jsonb_agg(jsonb_build_object('key', concat_ws('|', coalesce(g.period, 'all'), g.cur, g.anc), 'row_kind', 'category',
           'period', g.period, 'from', g.p0, 'to', g.p1, 'currency', g.cur, 'category_id', g.anc,
           'category', bnx.rpt_cat_label(g.anc, lang, v), 'parent_id', bnx.rpt_cat_parent(g.anc, v),
           'own', bnx.rpt_m(g.own, g.cur), 'total', bnx.rpt_m(g.total, g.cur), 'drill', jsonb_build_object('journals', g.js))
           order by g.cur, g.p0, bnx.rpt_cat_label(g.anc, 'en', v), g.anc), '[]')
    into rows from g;
  select coalesce(jsonb_agg(jsonb_build_object('key', concat_ws('|', coalesce(z.period, 'all'), z.cur, 'payee', z.description), 'row_kind', 'payee',
           'period', z.period, 'from', z.p0, 'to', z.p1, 'currency', z.cur, 'payee', z.description, 'total', bnx.rpt_m(z.s, z.cur),
           'drill', jsonb_build_object('journals', z.js)) order by z.cur, z.p0, z.description), '[]')
    into pay from (select period, p0, p1, cur, description, sum(amount) s, jsonb_agg(distinct journal_id) js
                     from bnx.rpt_explines(p, vis, sc, v) group by period, p0, p1, cur, description) z;
  select coalesce(jsonb_object_agg(z.cur, jsonb_build_object('expense', bnx.rpt_m(z.s, z.cur))), '{}')
    into tot from (select cur, sum(amount) s from bnx.rpt_explines(p, vis, sc, v) group by cur) z;
  return jsonb_build_object('rows', rows || pay, 'totals', tot, 'quality', '[]'::jsonb, 'flags', '[]'::jsonb,
    'basis', 'expense category lines by posting date; total includes subcategories, own is the category itself; a refund reduces '
             || 'its category; the payee is the journal description');
end $$;

-- ---------- RP-08 cash flow: operating, investing, financing, internal transfers ----------
create function bnx.rpt_b08(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare per record; fr jsonb; rows jsonb := '[]'; cur text; b jsonb; fc text; fl jsonb; liq uuid[]; js jsonb;
begin
  liq := array(select ac.id from unnest(sc) x join bnx.account_currency ac on ac.id = x join bnx.account acc on acc.id = ac.account_id
                where acc.kind in ('bank_deposit', 'cash', 'e_wallet') order by ac.id);
  for per in select * from bnx.rpt_periods((p->>'d0')::date, (p->>'d1')::date, p->>'cmp') order by p0 loop
    fr := bnx.rpt_call('bnx.q_cashflow_statement', cred, jsonb_build_object('date_from', per.p0, 'date_to', per.p1, 'ledger_version', v), sc);
    for cur, b in select key, value from jsonb_each(fr->'by_currency') order by key loop
      rows := rows || jsonb_build_array(jsonb_build_object('key', concat_ws('|', coalesce(per.period, 'all'), cur, 'balance'),
        'row_kind', 'balance', 'period', per.period, 'from', per.p0, 'to', per.p1, 'currency', cur,
        'opening', bnx.rpt_m((b->>'opening')::numeric, cur), 'closing', bnx.rpt_m((b->>'closing')::numeric, cur),
        'operating_net', bnx.rpt_m((b->>'operating_net')::numeric, cur), 'reconciles', b->'reconciles'));
      for fc, fl in select key, value from jsonb_each(b->'flows') order by key loop
        select coalesce(jsonb_agg(distinct x.journal_id), '[]') into js
          from bnx.visible_at(v) x join bnx.journal_line jl on jl.journal_id = x.journal_id
          join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(liq) and ac.currency = cur
          join bnx.economic_type_rule er on er.economic_type::text = bnx.effective_economic_type(x.journal_id)
         where bnx.effective_posting_date(x.journal_id, v) between per.p0 and per.p1 and er.flow_class::text = fc;
        rows := rows || jsonb_build_array(jsonb_build_object('key', concat_ws('|', coalesce(per.period, 'all'), cur, fc),
          'row_kind', 'flow', 'period', per.period, 'from', per.p0, 'to', per.p1, 'currency', cur, 'flow_class', fc,
          'inflow', bnx.rpt_m((fl->>'inflow')::numeric, cur), 'outflow', bnx.rpt_m(-(fl->>'outflow')::numeric, cur),
          'net', bnx.rpt_m((fl->>'net')::numeric, cur), 'drill', jsonb_build_object('journals', js)));
      end loop;
    end loop;
  end loop;
  return jsonb_build_object('rows', rows, 'acs', to_jsonb(liq),
    'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('opening', z.o, 'closing', z.c, 'reconciles', z.ok))
                          from (select r->>'currency' cur, (array_agg(r->>'opening' order by r->>'from'))[1] o,
                                       (array_agg(r->>'closing' order by r->>'from' desc))[1] c, bool_and((r->>'reconciles')::boolean) ok
                                  from jsonb_array_elements(rows) r where r->>'row_kind' = 'balance' group by 1) z), '{}'),
    'quality', '[]'::jsonb, 'flags', coalesce((select jsonb_agg(w) from jsonb_array_elements_text(fr->'scope_warnings') w
                                                where w = 'BALANCE_BEFORE_OPENING'), '[]'),
    'basis', 'cash movements on bank, cash and e-wallet accounts in scope by flow class of the effective economic type; an '
             || 'internal transfer between two of them shows its inflow and outflow under TRANSFER and nets to zero');
end $$;

-- ---------- RP-09 credit cards ----------
create function bnx.rpt_b09(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; d0 date := (p->>'d0')::date; d1 date := (p->>'d1')::date; rows jsonb; cards uuid[];
begin
  cards := array(select ac.id from unnest(sc) x join bnx.account_currency ac on ac.id = x join bnx.account acc on acc.id = ac.account_id
                  where acc.kind = 'credit_card' order by ac.id);
  with l as (select x.account_currency_id ac, x.journal_id, x.economic_type et, x.amount, x.currency
               from bnx.rpt_acclines(vis, cards, d0, d1, v, 'posting') x where x.economic_type <> 'opening_balance'),
       g as (select c ac, ac.currency cur, ac.account_id,
                    coalesce(-sum(l.amount) filter (where l.et in ('card_spend', 'consumption_expense')), 0) charges,
                    coalesce(sum(l.amount) filter (where l.et = 'card_repayment'), 0) payments,
                    coalesce(sum(l.amount) filter (where l.et = 'refund'), 0) refunds,
                    coalesce(-sum(l.amount) filter (where l.et in ('interest_expense', 'loan_interest')), 0) interest,
                    coalesce(-sum(l.amount) filter (where l.et = 'fee'), 0) fees,
                    coalesce(sum(l.amount) filter (where l.et not in ('card_spend', 'consumption_expense', 'card_repayment', 'refund',
                                                                     'interest_expense', 'loan_interest', 'fee')), 0) other,
                    coalesce(jsonb_agg(distinct l.journal_id) filter (where l.journal_id is not null), '[]') js
               from unnest(cards) c join bnx.account_currency ac on ac.id = c left join l on l.ac = c
              group by c, ac.currency, ac.account_id)
  select coalesce(jsonb_agg(bnx.rpt_acmeta(g.ac, lang, d1, v) || jsonb_build_object('key', g.ac,
           'status', (bnx.balance_at(g.ac, d1, v)).status,
           'owed', bnx.rpt_m(-(bnx.balance_at(g.ac, d1, v)).amount, g.cur),
           'charges', bnx.rpt_m(g.charges, g.cur), 'payments', bnx.rpt_m(g.payments, g.cur), 'refunds', bnx.rpt_m(g.refunds, g.cur),
           'interest', bnx.rpt_m(g.interest, g.cur), 'fees', bnx.rpt_m(g.fees, g.cur), 'other', bnx.rpt_m(g.other, g.cur),
           'statement', (select jsonb_build_object('statement_id', s.statement_id, 'document_id', s.document_id, 'period_end', s.period_end,
                                                   'closing_balance', bnx.rpt_m(s.closing_balance, g.cur), 'sign_convention', s.sign_convention)
                           from bnx.statement_period_at(v) s where s.account_currency_id = g.ac and s.final and s.period_end <= d1
                          order by s.period_end desc, s.statement_id limit 1),
           'due_date', null, 'annual_fee', bnx.card_fee_progress(g.account_id, d1, v),
           'drill', jsonb_build_object('journals', g.js)) order by g.cur, g.ac), '[]')
    into rows from g;
  return jsonb_build_object('rows', rows, 'acs', to_jsonb(cards),
    'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('owed', bnx.rpt_m(z.o, z.cur), 'charges', bnx.rpt_m(z.c, z.cur),
                                 'payments', bnx.rpt_m(z.p, z.cur), 'interest', bnx.rpt_m(z.i, z.cur), 'fees', bnx.rpt_m(z.f, z.cur)))
                          from (select r->>'currency' cur, sum((r->>'owed')::numeric) filter (where r->>'status' = 'ok') o,
                                       sum((r->>'charges')::numeric) c, sum((r->>'payments')::numeric) p, sum((r->>'interest')::numeric) i,
                                       sum((r->>'fees')::numeric) f from jsonb_array_elements(rows) r group by 1) z), '{}'),
    'quality', '[]'::jsonb, 'flags', case when cardinality(cards) > 0 then '["DUE_DATE_UNKNOWN"]'::jsonb else '[]'::jsonb end,
    'basis', 'owed at the end of the period (positive); charges, payments, refunds, interest and fees in the period by economic '
             || 'type; the due date is not modelled (DUE_DATE_UNKNOWN); the annual-fee progress is R21');
end $$;

-- ---------- RP-10 investment holdings ----------
create function bnx.rpt_b10(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d date := (p->>'d')::date; rc text := p->>'rc'; lang text := p->>'lang'; x uuid; fr jsonb; rows jsonb := '[]'; qual jsonb := '[]';
        inv uuid[]; i jsonb; tot jsonb; mvt jsonb;
begin
  inv := array(select ac.id from unnest(sc) s join bnx.account_currency ac on ac.id = s join bnx.account acc on acc.id = ac.account_id
                where acc.kind = 'investment' and (bnx.balance_at(ac.id, d, v)).status = 'ok' order by ac.id);
  foreach x in array inv loop
    fr := bnx.rpt_call('bnx.q_investment_position', cred, jsonb_strip_nulls(jsonb_build_object('account_currency_id', x, 'as_of', d,
           'ledger_version', v, 'reporting_currency', rc)), sc);
    for i in select e from jsonb_array_elements(fr->'instruments') e loop
      rows := rows || jsonb_build_array(bnx.rpt_acmeta(x, lang, d, v) || jsonb_build_object('key', x || '|' || (i->>'instrument_id'),
        'instrument_id', i->>'instrument_id', 'units', i->>'units_held', 'cost', i->>'cost_remaining',
        'market_value', i->>'market_value', 'unrealized', i->>'unrealized', 'price', i->'valuation'->>'price',
        'valuation_date', i->'valuation'->>'valuation_date', 'valuation_status', i->'valuation'->>'status',
        'realized', i->'realized', 'reporting', i->'reporting', 'warnings', coalesce(i->'warnings', '[]'),
        'drill', jsonb_build_object('acs', jsonb_build_array(x), 'to', d)));
      if i->'valuation'->>'status' in ('STALE_NAV', 'MISSING_NAV', 'NAV_FX_MISSING') then
        qual := qual || jsonb_build_array(jsonb_build_object('kind', 'price', 'ref', i->>'instrument_id', 'status', i->'valuation'->>'status',
                                                             'date', i->'valuation'->>'valuation_date'));
      end if;
      if coalesce((i->'realized'->>'estimated')::numeric, 0) <> 0 then
        qual := qual || jsonb_build_array(jsonb_build_object('kind', 'proceeds', 'ref', i->>'instrument_id', 'status', 'ESTIMATED'));
      end if;
    end loop;
  end loop;
  -- allocation: share of the market value of the currency (null when a price is missing)
  select jsonb_object_agg(z.cur, z.mv) into mvt
    from (select r->>'currency' cur, case when bool_and(r->>'market_value' is not null) then sum((r->>'market_value')::numeric) end mv
            from jsonb_array_elements(rows) r group by 1) z;
  select coalesce(jsonb_agg(r || jsonb_build_object('allocation_pct',
           case when (mvt->>(r->>'currency'))::numeric > 0 then
             trim_scale(round((r->>'market_value')::numeric * 100 / (mvt->>(r->>'currency'))::numeric, 2))::text end)
           order by r->>'currency', r->>'key'), '[]') into rows from jsonb_array_elements(rows) r;
  select coalesce(jsonb_object_agg(z.cur, jsonb_build_object('cost', bnx.rpt_m(z.c, z.cur), 'market_value', bnx.rpt_m(z.mv, z.cur),
                                                             'unrealized', bnx.rpt_m(z.mv - z.c, z.cur))), '{}')
    into tot from (select r->>'currency' cur, sum((r->>'cost')::numeric) c,
                          case when bool_and(r->>'market_value' is not null) then sum((r->>'market_value')::numeric) end mv
                     from jsonb_array_elements(rows) r group by 1) z;
  return jsonb_build_object('rows', rows, 'totals', tot, 'quality', qual, 'flags', '[]'::jsonb, 'acs', to_jsonb(inv),
    'basis', 'units held, remaining cost and market value at the latest valuation on or before the date (R22); allocation is the '
             || 'share of the market value in the currency');
end $$;

-- ---------- RP-11 investment performance in the period ----------
create function bnx.rpt_b11(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d0 date := (p->>'d0')::date; d1 date := (p->>'d1')::date; rc text := p->>'rc'; lang text := p->>'lang'; x uuid; cur text;
        p0 jsonb; p1 jsonb; mt jsonb; rows jsonb := '[]'; qual jsonb := '[]'; inv uuid[]; ci numeric; wd numeric; inc_t numeric; js jsonb;
begin
  inv := array(select ac.id from unnest(sc) s join bnx.account_currency ac on ac.id = s join bnx.account acc on acc.id = ac.account_id
                where acc.kind = 'investment' and (bnx.balance_at(ac.id, d1, v)).status = 'ok' order by ac.id);
  foreach x in array inv loop
    select ac.currency into cur from bnx.account_currency ac where ac.id = x;
    -- each journal of the period on the account: income when it carries income lines, otherwise money in or out
    with j as (select l.journal_id, sum(l.amount) mv from bnx.rpt_acclines(vis, array[x], d0, d1, v, 'posting') l
                where l.economic_type <> 'opening_balance' group by l.journal_id),
         k as (select j.journal_id, j.mv, (select -sum(jl.amount) from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
                                            where jl.journal_id = j.journal_id and la.kind = 'income' and jl.currency = cur) inc from j)
    select coalesce(sum(mv) filter (where inc is null and mv > 0), 0), coalesce(-sum(mv) filter (where inc is null and mv < 0), 0),
           coalesce(sum(inc), 0), coalesce(jsonb_agg(journal_id), '[]')
      into ci, wd, inc_t, js from k;
    p0 := case when (bnx.balance_at(x, d0 - 1, v)).status = 'ok' then
            bnx.rpt_call('bnx.q_investment_position', cred, jsonb_build_object('account_currency_id', x, 'as_of', d0 - 1, 'ledger_version', v), sc) end;
    p1 := bnx.rpt_call('bnx.q_investment_position', cred, jsonb_strip_nulls(jsonb_build_object('account_currency_id', x, 'as_of', d1,
            'ledger_version', v, 'reporting_currency', rc)), sc);
    mt := bnx.rpt_call('bnx.q_investment_maturities', cred, jsonb_build_object('account_currency_id', x, 'as_of', d1, 'ledger_version', v), sc);
    rows := rows || jsonb_build_array(bnx.rpt_acmeta(x, lang, d1, v) || jsonb_build_object('key', x,
      'contributions', bnx.rpt_m(ci, cur), 'withdrawals', bnx.rpt_m(wd, cur), 'income', bnx.rpt_m(inc_t, cur),
      'realized_confirmed', bnx.rpt_m((p1->'totals'->>'realized_confirmed')::numeric - coalesce((p0->'totals'->>'realized_confirmed')::numeric, 0), cur),
      'realized_estimated', bnx.rpt_m((p1->'totals'->>'realized_estimated')::numeric - coalesce((p0->'totals'->>'realized_estimated')::numeric, 0), cur),
      'unrealized_start', case when p0 is null then bnx.rpt_m(0, cur) else p0->'totals'->>'unrealized' end,
      'unrealized_end', p1->'totals'->>'unrealized',
      'unrealized_change', bnx.rpt_m((p1->'totals'->>'unrealized')::numeric - coalesce((p0->'totals'->>'unrealized')::numeric, 0), cur),
      'reporting', p1->'reporting',
      'maturities', coalesce(mt->'maturities', '[]'),
      'drill', jsonb_build_object('journals', js)));
    if coalesce((p1->'totals'->>'realized_estimated')::numeric, 0) <> 0 then
      qual := qual || jsonb_build_array(jsonb_build_object('kind', 'proceeds', 'ref', x, 'status', 'ESTIMATED')); end if;
    if (p1->'totals'->>'unrealized') is null then
      qual := qual || jsonb_build_array(jsonb_build_object('kind', 'price', 'ref', x, 'status', 'MISSING_NAV')); end if;
  end loop;
  return jsonb_build_object('rows', rows, 'acs', to_jsonb(inv), 'quality', qual, 'flags', '[]'::jsonb,
    'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('contributions', bnx.rpt_m(z.c, z.cur), 'withdrawals', bnx.rpt_m(z.w, z.cur),
                                 'income', bnx.rpt_m(z.i, z.cur), 'unrealized_change', bnx.rpt_m(z.u, z.cur)))
                          from (select r->>'currency' cur, sum((r->>'contributions')::numeric) c, sum((r->>'withdrawals')::numeric) w,
                                       sum((r->>'income')::numeric) i, sum((r->>'unrealized_change')::numeric) u
                                  from jsonb_array_elements(rows) r group by 1) z), '{}'),
    'basis', 'per investment account in the period: money in and out, income, realized gain (confirmed and estimated), the change '
             || 'in unrealized gain, FX effects in the reporting currency (R23), expected and actual maturity proceeds (R25)');
end $$;

-- ---------- RP-12 loans and mortgages ----------
create function bnx.rpt_b12(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d0 date := (p->>'d0')::date; d1 date := (p->>'d1')::date; lang text := p->>'lang'; rows jsonb; loans uuid[]; nw jsonb;
begin
  loans := array(select ac.id from unnest(sc) s join bnx.account_currency ac on ac.id = s join bnx.account acc on acc.id = ac.account_id
                  where acc.kind in ('loan_payable', 'loan_receivable') order by ac.id);
  nw := bnx.rpt_nw(cred, sc, d1, v);
  with l as (select x.account_currency_id ac, x.journal_id, x.amount from bnx.rpt_acclines(vis, loans, d0, d1, v, 'posting') x
              where x.economic_type <> 'opening_balance'),
       g as (select c ac, ac.currency cur, acc.kind, acc.id account_id,
                    coalesce(sum(l.amount) filter (where l.amount > 0), 0) up, coalesce(-sum(l.amount) filter (where l.amount < 0), 0) dn,
                    coalesce(jsonb_agg(distinct l.journal_id) filter (where l.journal_id is not null), '[]') js,
                    array_agg(distinct l.journal_id) filter (where l.journal_id is not null) ja
               from unnest(loans) c join bnx.account_currency ac on ac.id = c join bnx.account acc on acc.id = ac.account_id
               left join l on l.ac = c group by c, ac.currency, acc.kind, acc.id)
  select coalesce(jsonb_agg(bnx.rpt_acmeta(g.ac, lang, d1, v) || jsonb_build_object('key', g.ac,
           'status', (bnx.balance_at(g.ac, d1, v)).status,
           'balance', bnx.rpt_m(case when g.kind = 'loan_payable' then -1 else 1 end * (bnx.balance_at(g.ac, d1, v)).amount, g.cur),
           'principal_repaid', case when g.kind = 'loan_payable' then bnx.rpt_m(g.up, g.cur) end,
           'borrowed', case when g.kind = 'loan_payable' then bnx.rpt_m(g.dn, g.cur) end,
           'principal_collected', case when g.kind = 'loan_receivable' then bnx.rpt_m(g.dn, g.cur) end,
           'lent', case when g.kind = 'loan_receivable' then bnx.rpt_m(g.up, g.cur) end,
           'interest_and_charges', (select coalesce(jsonb_agg(jsonb_build_object('category_id', z.la, 'category', bnx.rpt_cat_label(z.la, lang, v),
                                                              'amount', bnx.rpt_m(z.s, g.cur)) order by bnx.rpt_cat_label(z.la, 'en', v)), '[]')
                                      from (select jl.ledger_account_id la, sum(case when la.kind = 'income' then -jl.amount else jl.amount end) s
                                              from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
                                             where jl.journal_id = any(g.ja) and jl.currency = g.cur
                                               and la.kind = case when g.kind = 'loan_payable' then 'expense' else 'income' end
                                             group by 1) z),
           'terms', (select jsonb_build_object('loan_id', ln.id, 'principal', bnx.rpt_m(ln.principal, ln.currency), 'start_date', ln.start_date,
                                               'maturity_date', ln.maturity_date)
                       from bnx.loan ln where g.ac in (ln.payable_account_currency_id, ln.receivable_account_currency_id) order by ln.created_at limit 1),
           'terms_status', case when exists (select 1 from bnx.loan ln where g.ac in (ln.payable_account_currency_id, ln.receivable_account_currency_id))
                                then 'DECLARED' else 'TERMS_UNVERIFIED' end,
           'eliminated_r28', coalesce((select (e->>'eliminated_r28')::boolean from jsonb_array_elements(nw->'lines') e
                                        where e->>'account_currency_id' = g.ac::text), false),
           'drill', jsonb_build_object('journals', g.js)) order by g.cur, g.ac), '[]')
    into rows from g;
  return jsonb_build_object('rows', rows, 'acs', to_jsonb(loans), 'quality', '[]'::jsonb,
    'flags', case when exists (select 1 from jsonb_array_elements(rows) r where r->>'terms_status' = 'TERMS_UNVERIFIED')
                  then '["TERMS_UNVERIFIED"]'::jsonb else '[]'::jsonb end,
    'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('owed', bnx.rpt_m(z.o, z.cur), 'receivable', bnx.rpt_m(z.r, z.cur)))
                          from (select r->>'currency' cur,
                                       coalesce(sum((r->>'balance')::numeric) filter (where r->>'account_kind' = 'loan_payable' and r->>'status' = 'ok'), 0) o,
                                       coalesce(sum((r->>'balance')::numeric) filter (where r->>'account_kind' = 'loan_receivable' and r->>'status' = 'ok'), 0) r
                                  from jsonb_array_elements(rows) r group by 1) z), '{}'),
    'basis', 'balance at the end of the period (owed positive); principal paid or collected and new borrowing in the period; '
             || 'interest and charges paid with the loan''s journals by category; declared terms (R28) or TERMS_UNVERIFIED, never zero');
end $$;

-- ---------- RP-13 currency position ----------
create function bnx.rpt_b13(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d date := (p->>'d')::date; rc text := coalesce(p->>'rc', 'CAD'); r jsonb; rows jsonb; conv jsonb;
begin
  r := bnx.rpt_call('bnx.q_rp13_currency_position', cred, jsonb_strip_nulls(jsonb_build_object('as_of', d, 'date_from', p->>'d0',
         'reporting_currency', rc, 'ledger_version', v)), sc);
  select coalesce(jsonb_agg(bnx.rpt_mfix(e, e->>'currency', array['known_net', 'unresolved_in', 'unresolved_out'])
                            || jsonb_build_object('key', 'position|' || (e->>'currency'), 'row_kind', 'position',
           'drill', jsonb_build_object('acs', (select coalesce(jsonb_agg(x order by x), '[]') from unnest(sc) x
                                                 join bnx.account_currency ac on ac.id = x where ac.currency = e->>'currency'), 'to', d))
           order by e->>'currency'), '[]') into rows from jsonb_array_elements(r->'positions') e;
  select coalesce(jsonb_agg(bnx.rpt_mfix(e, e->>'from_currency', array['from_amount'])
                            || jsonb_build_object('legs', (select coalesce(jsonb_agg(bnx.rpt_mfix(g, g->>'currency', array['amount']) order by o), '[]')
                                                             from jsonb_array_elements(e->'legs') with ordinality g(g, o)))
                            || jsonb_build_object('key', 'conversion|' || (e->>'journal_id'), 'row_kind', 'conversion',
           'drill', jsonb_build_object('journals', jsonb_build_array(e->>'journal_id'))) order by e->>'journal_id'), '[]')
    into conv from jsonb_array_elements(r->'conversions') e;
  return jsonb_build_object('rows', rows || conv, 'totals', jsonb_build_object(rc, r->'total'),
    'quality', coalesce((select jsonb_agg(jsonb_build_object('kind', 'fx', 'ref', (e->>'currency') || '/' || rc, 'status', e->>'rate_quality',
                                                             'date', e->>'rate_date')) from jsonb_array_elements(r->'positions') e
                          where e->>'rate_quality' in ('STALE', 'MISSING')), '[]'),
    'flags', '[]'::jsonb, 'reporting', jsonb_build_object('currency', rc),
    'basis', 'known net per native currency (RP-01) with Unresolved Funds beside it, valued at the reporting-currency rate of the '
             || 'date; conversions in the period with their settled rates');
end $$;

-- ---------- RP-14 statement coverage and reconciliation ----------
create function bnx.rpt_b14(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d date := (p->>'d')::date; lang text := p->>'lang'; rows jsonb;
begin
  with x as (select s ac, ac.currency cur, (bnx.anchor_at(s, v)).anchor_date anchor
               from unnest(sc) s join bnx.account_currency ac on ac.id = s)
  select coalesce(jsonb_agg(bnx.rpt_acmeta(x.ac, lang, d, v) || jsonb_build_object('key', x.ac, 'opening_date', x.anchor,
           'statements', (select coalesce(jsonb_agg(jsonb_build_object('statement_id', s.statement_id, 'document_id', s.document_id,
                                   'period_start', s.period_start, 'period_end', s.period_end) order by s.period_start, s.statement_id), '[]')
                            from bnx.statement_period_at(v) s where s.account_currency_id = x.ac and s.final and s.period_start <= d),
           'gaps', bnx.rpt_coverage(array[x.ac], null, d, v),
           'overlaps', (select coalesce(jsonb_agg(jsonb_build_array(s1.statement_id, s2.statement_id) order by s1.period_start, s1.statement_id), '[]')
                          from bnx.statement_period_at(v) s1 join bnx.statement_period_at(v) s2
                            on s2.account_currency_id = s1.account_currency_id and s2.final and s1.statement_id < s2.statement_id
                           and daterange(s1.period_start, s1.period_end, '[]') && daterange(s2.period_start, s2.period_end, '[]')
                         where s1.account_currency_id = x.ac and s1.final and s1.period_start <= d and s2.period_start <= d),
           'source_rows', (select count(*) from bnx.source_txn t where t.account_currency_id = x.ac and t.posting_date <= d),
           'unmatched_source_rows', (select count(*) from bnx.source_txn t where t.account_currency_id = x.ac and t.posting_date <= d
                                        and bnx.source_link_raw_at(t.id, v) is null),
           'open_exceptions', (select coalesce(jsonb_agg(jsonb_build_object('exception_id', e.id, 'rule_code', e.rule_code,
                                         'classification', e.classification, 'difference', bnx.rpt_m(e.difference, x.cur), 'as_of', e.as_of_at::date)
                                         order by e.as_of_at, e.id), '[]')
                                 from bnx.reconciliation_exception e where e.account_currency_id = x.ac and e.ledger_version <= v
                                  and e.as_of_at::date <= d
                                  and not exists (select 1 from bnx.reconciliation_exception n where n.supersedes_id = e.id and n.ledger_version <= v)),
           'drill', jsonb_build_object('acs', jsonb_build_array(x.ac), 'to', d,
                      'statements', (select coalesce(jsonb_agg(s.statement_id order by s.period_start, s.statement_id), '[]')
                                       from bnx.statement_period_at(v) s where s.account_currency_id = x.ac and s.final and s.period_start <= d)))
           order by x.cur, x.ac), '[]')
    into rows from x;
  select coalesce(jsonb_agg(r || jsonb_build_object('complete', r->>'opening_date' is not null and jsonb_array_length(r->'gaps') = 0
                                      and (r->>'unmatched_source_rows')::int = 0 and jsonb_array_length(r->'open_exceptions') = 0
                                      and jsonb_array_length(r->'overlaps') = 0) order by r->>'currency', r->>'key'), '[]')
    into rows from jsonb_array_elements(rows) r;
  return jsonb_build_object('rows', rows, 'quality', '[]'::jsonb, 'flags', '[]'::jsonb,
    'totals', jsonb_build_object('accounts', jsonb_array_length(rows),
                'complete', (select count(*) from jsonb_array_elements(rows) r where (r->>'complete')::boolean),
                'gaps', (select coalesce(sum(jsonb_array_length(r->'gaps')), 0) from jsonb_array_elements(rows) r),
                'unmatched_source_rows', (select coalesce(sum((r->>'unmatched_source_rows')::int), 0) from jsonb_array_elements(rows) r),
                'open_exceptions', (select coalesce(sum(jsonb_array_length(r->'open_exceptions')), 0) from jsonb_array_elements(rows) r)),
    'basis', 'per account-currency from the day after its opening to the date: final statements, days no final statement covers, '
             || 'overlapping statements, source rows not matched to a journal, open reconciliation exceptions');
end $$;

-- ---------- RP-15 Unresolved Funds ----------
create function bnx.rpt_b15(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d date := (p->>'d')::date; lang text := p->>'lang'; r jsonb; nw jsonb; rows jsonb; tot jsonb;
begin
  r := bnx.rpt_call('bnx.q_rp15_unresolved_funds', cred, jsonb_build_object('as_of', d, 'ledger_version', v), sc);
  nw := bnx.rpt_nw(cred, sc, d, v);
  select coalesce(jsonb_agg(bnx.rpt_acmeta((e->>'account_currency_id')::uuid, lang, d, v) || e
           || jsonb_build_object('key', e->>'clearing_item_id', 'open_amount', bnx.rpt_m((e->>'open_amount')::numeric, e->>'currency'),
                                 'history', (select coalesce(jsonb_agg(bnx.rpt_mfix(h, e->>'currency', array['amount']) order by o), '[]')
                                               from jsonb_array_elements(e->'history') with ordinality h(h, o)),
                                 'drill', jsonb_build_object('items', jsonb_build_array(e->>'clearing_item_id')))
           order by e->>'currency', e->>'opened', e->>'clearing_item_id'), '[]') into rows from jsonb_array_elements(r->'items') e;
  select coalesce(jsonb_object_agg(c.cur, bnx.rpt_mfix(coalesce(r->'totals_by_currency'->c.cur, '{}'::jsonb), c.cur,
                                                       array['unresolved_in', 'unresolved_out', 'signed_clearing']) || jsonb_build_object(
           'known_net', bnx.rpt_m((nw->'totals_by_currency'->c.cur->>'known_net')::numeric, c.cur),
           'provisional_net', bnx.rpt_m((nw->'totals_by_currency'->c.cur->>'provisional_net')::numeric, c.cur))), '{}')
    into tot from (select jsonb_object_keys(r->'totals_by_currency') cur) c;
  return jsonb_build_object('rows', rows, 'totals', tot, 'quality', '[]'::jsonb, 'flags', '[]'::jsonb,
    'basis', 'open Unresolved Funds with age and history; impact: known net and provisional net of the currency (BR-ACC-6)');
end $$;

-- ---------- RP-16 annual banking and investment income for tax ----------
create function bnx.rpt_b16(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; d date := (p->>'d1')::date; r jsonb; rows jsonb; slips jsonb;
begin
  r := bnx.rpt_call('bnx.q_rp16_tax_income', cred, jsonb_build_object('tax_year', (p->>'tax_year')::int, 'taxpayer_party_id', p->>'taxpayer',
         'reporting_currency', coalesce(p->>'rc', 'CAD'), 'ledger_version', v), sc);
  select coalesce(jsonb_agg(bnx.rpt_acmeta((e->>'account_currency_id')::uuid, lang, d, v) || e || jsonb_build_object(
           'key', concat_ws('|', 'income', e->>'account_currency_id', e->>'tax_character'), 'row_kind', 'income',
           'drill', jsonb_build_object('journals', coalesce(e->'journal_ids', '[]')))
           order by e->>'currency', e->>'account_currency_id', e->>'tax_character'), '[]') into rows from jsonb_array_elements(r->'taxable') e;
  select coalesce(jsonb_agg(e || jsonb_build_object('key', concat_ws('|', 'slip', e->>'slip_type', coalesce(e->>'slip_id', e->>'account_id', ''),
           e->>'status'), 'row_kind', 'slip') order by e->>'slip_type', e->>'status', coalesce(e->>'slip_id', e->>'account_id', '')), '[]')
    into slips from jsonb_array_elements(r->'slips') e;
  return jsonb_build_object('rows', rows || slips, 'totals', r->'totals',
    'extras', jsonb_strip_nulls(jsonb_build_object('return_of_capital', r->'return_of_capital', 'outside', r->'outside', 'review', r->'review',
                'unresolved', r->'unresolved', 'period', r->'period')),
    'quality', '[]'::jsonb,
    'flags', coalesce((select jsonb_agg(w) from jsonb_array_elements_text(r->'scope_warnings') w where w <> 'PARTIAL_SCOPE'), '[]'),
    'reporting', jsonb_build_object('currency', r->>'reporting_currency'),
    'basis', r->>'basis');
end $$;

-- ---------- RP-17 annual tax summary ----------
create function bnx.rpt_b17(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare ty int := (p->>'tax_year')::int; tp uuid := (p->>'taxpayer')::uuid; j text := coalesce(p->>'jurisdiction', 'CA');
        docs jsonb; lm jsonb; c jsonb; rows jsonb; miss jsonb; pkg jsonb;
begin
  docs := bnx.q_tax_documents(cred, jsonb_build_object('taxpayer_party_id', tp, 'tax_year', ty, 'ledger_version', v))->'documents';
  select coalesce(jsonb_agg(e order by e->>'doc_class', e->>'issued_on', e->>'tax_document_id'), '[]') into docs
    from jsonb_array_elements(docs) e
   where e->>'state' = 'FILED' and (e->>'jurisdiction' is null or e->>'jurisdiction' = j)
     and (e->>'account_id' is null or exists (select 1 from unnest(sc) x join bnx.account_currency ac on ac.id = x
                                               where ac.account_id = (e->>'account_id')::uuid));
  if j = 'CA' then
    lm := (select coalesce(jsonb_agg(s), '[]') from jsonb_array_elements(
             bnx.rpt_call('bnx.q_rp16_tax_income', cred, jsonb_build_object('tax_year', ty, 'taxpayer_party_id', tp, 'ledger_version', v), sc)->'slips') s
            where s->>'status' = 'MISSING_EVIDENCE');
  end if;
  c := bnx.tax_package_content(tp, ty, j, v, lm);
  select coalesce(jsonb_agg(bnx.rpt_mfix(e, e->>'currency', array['amount'])
                            || jsonb_build_object('key', 'document|' || (e->>'tax_document_id'), 'row_kind', 'document',
           'drill', jsonb_build_object('documents', jsonb_build_array(e->>'tax_document_id')))), '[]') into rows from jsonb_array_elements(docs) e;
  select coalesce(jsonb_agg(e || jsonb_build_object('key', concat_ws('|', 'missing', e->>'basis', e->>'doc_class', e->>'issuer', e->>'account'),
           'row_kind', 'expected_missing') order by e->>'basis', e->>'doc_class', e->>'issuer', e->>'account'), '[]')
    into miss from jsonb_array_elements(coalesce(c->'missing', '[]')) e;
  select jsonb_build_object('tax_package_id', t.id, 'package_sha256', encode(t.package_sha256, 'hex'), 'recorded_version', t.recorded_version)
    into pkg from bnx.tax_package t where t.taxpayer_party_id = tp and t.tax_year = ty and t.jurisdiction = j and t.recorded_version <= v
   order by t.recorded_version desc limit 1;
  return jsonb_build_object('rows', rows || miss,
    'totals', jsonb_build_object('documents', jsonb_array_length(rows), 'expected_missing', jsonb_array_length(miss),
                'by_class', coalesce((select jsonb_object_agg(z.k, z.x) from (
                                select dc.k, jsonb_build_object('documents', sum(dc.n),
                                         'amounts', coalesce(jsonb_object_agg(dc.cur, bnx.rpt_m(dc.s, dc.cur)) filter (where dc.cur is not null and dc.s is not null), '{}')) x
                                  from (select e->>'doc_class' k, e->>'currency' cur, count(*) n, sum((e->>'amount')::numeric) s
                                          from jsonb_array_elements(rows) e group by 1, 2) dc group by dc.k) z), '{}')),
    'extras', jsonb_build_object('jurisdiction', j, 'tax_package', pkg, 'index_rows', jsonb_array_length(coalesce(c->'rows', '[]'))),
    'quality', '[]'::jsonb, 'flags', case when jsonb_array_length(miss) > 0 then '["EXPECTED_EVIDENCE_MISSING"]'::jsonb else '[]'::jsonb end,
    'basis', 'filed tax documents of the taxpayer and year (evidence for deductions, credits and carry-forwards, by document class; '
             || 'no tax rule is applied, BR-TAX-7), the slips expected but missing, and the latest tax package');
end $$;

-- ---------- RP-18 review and evidence trace ----------
create function bnx.rpt_b18(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d0 date := (p->>'d0')::date; d1 date := (p->>'d1')::date; lang text := p->>'lang'; rv jsonb; corr jsonb; lin jsonb; snaps jsonb;
begin
  rv := bnx.rpt_call('bnx.q_r30_review_queue', cred, jsonb_build_object('ledger_version', v), sc);
  select coalesce(jsonb_agg(e || jsonb_build_object('key', concat_ws('|', 'review', e->>'kind', e->>'ref'), 'row_kind', 'review')
                            || case when jsonb_typeof(e->'detail') = 'object' and e->'detail' ? 'amount'
                                    then jsonb_build_object('detail', bnx.rpt_mfix(e->'detail', (select ac.currency from bnx.account_currency ac
                                                              where ac.id = (e->>'account_currency_id')::uuid), array['amount']))
                                    else '{}'::jsonb end
           order by e->>'kind', e->>'ref'), '[]') into rv
    from jsonb_array_elements(rv->'items') e where e->>'account_currency_id' is null or (e->>'account_currency_id')::uuid = any(sc);
  select coalesce(jsonb_agg(jsonb_build_object('key', 'correction|' || jc.original_journal_id, 'row_kind', 'correction',
           'original_journal_id', jc.original_journal_id, 'reversal_journal_id', jc.reversal_journal_id,
           'replacement_journal_id', jc.replacement_journal_id, 'reason', jc.reason, 'recorded_version', jc.recorded_version,
           'drill', jsonb_build_object('journals', jsonb_strip_nulls(jsonb_build_array(jc.original_journal_id, jc.reversal_journal_id, jc.replacement_journal_id))))
           order by jc.recorded_version, jc.original_journal_id), '[]') into corr
    from bnx.journal_correction jc where jc.recorded_version <= v and bnx.rpt_jvis(jc.original_journal_id, vis, sc)
     and bnx.effective_posting_date(jc.original_journal_id, v) between d0 and d1;
  select coalesce(jsonb_agg(bnx.rpt_acmeta(z.ac, lang, d1, v) || jsonb_build_object('key', 'lineage|' || z.ac, 'row_kind', 'lineage',
           'journals', z.n, 'with_source', z.ws, 'without_source', z.n - z.ws, 'drill', jsonb_build_object('journals', z.wo))
           order by z.cur, z.ac), '[]') into lin
    from (select l.account_currency_id ac, l.currency cur, count(distinct l.journal_id) n,
                 count(distinct l.journal_id) filter (where exists (select 1 from bnx.source_txn t where t.account_currency_id = l.account_currency_id
                                                                     and bnx.source_link_raw_at(t.id, v) = l.journal_id)) ws,
                 coalesce(jsonb_agg(distinct l.journal_id) filter (where not exists (select 1 from bnx.source_txn t where t.account_currency_id = l.account_currency_id
                                                                     and bnx.source_link_raw_at(t.id, v) = l.journal_id)), '[]') wo
            from bnx.rpt_acclines(vis, sc, d0, d1, v, 'posting') l where l.economic_type <> 'opening_balance' group by 1, 2) z;
  select coalesce(jsonb_agg(e || jsonb_build_object('key', 'snapshot|' || (e->>'snapshot_id'), 'row_kind', 'snapshot')
           order by e->>'snapshot_id'), '[]') into snaps
    from jsonb_array_elements(bnx.q_snapshot_list(cred, '{}')->'snapshots') e where e->>'status' <> 'ACCESS_REVOKED';
  return jsonb_build_object('rows', rv || corr || lin || snaps, 'quality', '[]'::jsonb, 'flags', '[]'::jsonb,
    'totals', jsonb_build_object('review_items', jsonb_array_length(rv), 'corrections', jsonb_array_length(corr),
                'journals_without_source', (select coalesce(sum((r->>'without_source')::int), 0) from jsonb_array_elements(lin) r),
                'saved_reports_current', (select count(*) from jsonb_array_elements(snaps) r where r->>'status' = 'CURRENT'),
                'saved_reports_stale', (select count(*) from jsonb_array_elements(snaps) r where r->>'status' = 'STALE')),
    'basis', 'the review queue (R30) in scope, corrections of journals in the period, source lineage of the journals per account '
             || '(an opening is not counted), and saved reports with their status (reproducible results, BR-RPT-4)');
end $$;

-- ================================================================================================================ queries
-- the account filters of a query, parsed (VALIDATION_FAILED on a malformed value)
create function bnx.rpt_filters(q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare f jsonb;
begin
  if q ? 'account_ids' and jsonb_typeof(q->'account_ids') <> 'array' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_ids'); end if;
  begin
    f := jsonb_strip_nulls(jsonb_build_object('holder_party_id', (q->>'holder_party_id')::uuid, 'taxpayer_party_id', (q->>'taxpayer_party_id')::uuid,
           'institution_id', (q->>'institution_id')::uuid, 'currency', q->>'currency', 'jurisdiction', q->>'jurisdiction',
           'account_ids', (select jsonb_agg(distinct x::uuid) from jsonb_array_elements_text(q->'account_ids') x)));
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'filters'); end;
  if f->>'currency' !~ '^[A-Z]{3}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'currency'); end if;
  if f->>'jurisdiction' !~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'jurisdiction'); end if;
  return f;
end $$;

-- Run one report of the catalog (BR-RPT-1/2/3). Parameters, all optional but report_code:
--   report_code RP-01 ... RP-18; ledger_version; lang en | zh-Hans (labels and titles; amounts never change)
--   as_of (point reports RP-01, -03, -10, -13, -14, -15); date_from, date_to (period reports; default: 1 January of date_to's
--   year to date_to); compare month | year (RP-02, -05, -06, -07, -08; RP-02 defaults to month); reporting_currency (RP-01,
--   -03, -10, -11, -13, -16); tax_year and taxpayer_party_id (RP-16, -17); RP-04 only: mode list | calendar, date_basis
--   posting | transaction, text, economic_types, limit (default 500)
--   filters: holder_party_id, taxpayer_party_id, institution_id, account_ids, currency, jurisdiction; category_id (RP-04 ... -07)
-- A parameter the report does not use is named in filters_not_applicable and ignored.
create function bnx.q_report(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; code text := q->>'report_code'; def bnx.report_definition; kind text;
        d date; d0 date; d1 date; cmp text; rc text; lang text; md text; basis text; txt text; lim int; ty int; tp uuid; cat uuid;
        types jsonb; f jsonb; p jsonb; vis uuid[]; mvis uuid[]; sc uuid[]; acs uuid[]; b jsonb; na text[] := '{}'; flags text[] := '{}';
        gaps jsonb; unres jsonb; excl jsonb; pv text[] := '{}'; qual jsonb; title text; k text; applies text[];
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  -- the latest definition, or the one a saved report was taken with (its recompute must use the same version)
  if q ? 'definition_version' then
    begin select * into def from bnx.report_definition where report_id = code and version = (q->>'definition_version')::int;
    exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'definition_version'); end;
  else
    select * into def from bnx.report_definition where report_id = code order by version desc limit 1;
  end if;
  if def.report_id is null or def.query_function <> 'bnx.q_report' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'report_code'); end if;
  kind := case when code in ('RP-01', 'RP-03', 'RP-10', 'RP-13', 'RP-14', 'RP-15') then 'point'
               when code in ('RP-16', 'RP-17') then 'tax' else 'period' end;
  f := bnx.rpt_filters(q);
  begin
    perform (q->>'ledger_version')::bigint, (q->>'holder_party_id')::uuid, (q->>'institution_id')::uuid, q->>'currency', q->>'jurisdiction',
            (select count(*) from jsonb_array_elements_text(q->'account_ids'));
    d := (q->>'as_of')::date; d0 := (q->>'date_from')::date; d1 := (q->>'date_to')::date;
    ty := (q->>'tax_year')::int; tp := (q->>'taxpayer_party_id')::uuid; cat := (q->>'category_id')::uuid;
    lim := coalesce((q->>'limit')::int, 500);
    cmp := q->>'compare'; rc := q->>'reporting_currency'; lang := coalesce(q->>'lang', 'en');
    md := coalesce(q->>'mode', 'list'); basis := coalesce(q->>'date_basis', 'posting'); txt := q->>'text';
    if q ? 'economic_types' then
      types := (select jsonb_agg(distinct x) from jsonb_array_elements_text(q->'economic_types') x);
    end if;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  if cmp is not null and cmp not in ('month', 'year') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'compare'); end if;
  if rc is not null and not exists (select 1 from bnx.currency c where c.code = rc) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  if lang not in ('en', 'zh-Hans') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lang'); end if;
  if md not in ('list', 'calendar') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'mode'); end if;
  if basis not in ('posting', 'transaction') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date_basis'); end if;
  if lim < 1 or lim > 5000 or length(coalesce(txt, '')) > 200 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'limit or text'); end if;
  if exists (select 1 from jsonb_array_elements_text(coalesce(types, '[]')) x
              where x not in (select r.economic_type::text from bnx.economic_type_rule r)) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'economic_types'); end if;
  -- what this report uses; the rest is named and ignored
  applies := array['report_code', 'ledger_version', 'lang', 'holder_party_id', 'taxpayer_party_id', 'institution_id', 'account_ids',
                   'currency', 'jurisdiction']
          || case kind when 'point' then array['as_of'] when 'tax' then array['tax_year'] else array['date_from', 'date_to', 'as_of'] end
          || case when code = 'RP-13' then array['date_from'] else '{}' end
          || case when code in ('RP-04', 'RP-05', 'RP-06', 'RP-07') then array['category_id'] else '{}' end
          || case when code in ('RP-02', 'RP-05', 'RP-06', 'RP-07', 'RP-08') then array['compare'] else '{}' end
          || case when code in ('RP-01', 'RP-03', 'RP-10', 'RP-11', 'RP-13', 'RP-16') then array['reporting_currency'] else '{}' end
          || case when code = 'RP-04' then array['mode', 'date_basis', 'text', 'economic_types', 'limit'] else '{}' end;
  for k in select jsonb_object_keys(q) loop
    if not k = any(applies) then na := array_append(na, k); end if;
  end loop;
  na := array(select x from unnest(na) x order by x);
  if not 'category_id' = any(applies) then cat := null; end if;
  if not 'compare' = any(applies) then cmp := null; end if;
  if not 'reporting_currency' = any(applies) then rc := null; end if;
  if code = 'RP-02' then cmp := coalesce(cmp, 'month'); end if;
  if code <> 'RP-04' then md := null; basis := null; txt := null; types := null; lim := null; end if;
  if kind = 'point' then
    d := coalesce(d, current_date); d1 := d; if code <> 'RP-13' then d0 := null; end if;
  elsif kind = 'period' then
    d1 := coalesce(d1, d, current_date); d0 := coalesce(d0, date_trunc('year', d1)::date); d := d1;
    if d0 > d1 or d1 - d0 > 3700 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date range'); end if;
  else
    if ty is null or ty < 1990 or ty > 2100 or tp is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year and taxpayer_party_id'); end if;
    d0 := make_date(ty, 1, 1); d1 := make_date(ty, 12, 31); d := d1;
  end if;
  if cat is not null and not exists (select 1 from bnx.ledger_account la where la.id = cat and la.kind in ('income', 'expense')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category_id'); end if;
  p := jsonb_strip_nulls(jsonb_build_object('d', d, 'd0', d0, 'd1', d1, 'cmp', cmp, 'rc', rc, 'lang', lang, 'tax_year', ty, 'taxpayer', tp,
         'mode', md, 'basis', basis, 'text', txt, 'types', types, 'limit', lim, 'cat', cat, 'jurisdiction', f->>'jurisdiction'));
  -- the scope: what the reader sees, narrowed by the filters at the report date
  vis := array(select bnx.actor_visible_acs(a));
  sc := bnx.rpt_scope(vis, f, d, v);
  b := case code
         when 'RP-01' then bnx.rpt_b01(a, cred, p, sc, vis, v) when 'RP-02' then bnx.rpt_b02(a, cred, p, sc, vis, v)
         when 'RP-03' then bnx.rpt_b03(a, cred, p, sc, vis, v) when 'RP-04' then bnx.rpt_b04(a, cred, p, sc, vis, v)
         when 'RP-05' then bnx.rpt_b05(a, cred, p, sc, vis, v) when 'RP-06' then bnx.rpt_b06(a, cred, p, sc, vis, v)
         when 'RP-07' then bnx.rpt_b07(a, cred, p, sc, vis, v) when 'RP-08' then bnx.rpt_b08(a, cred, p, sc, vis, v)
         when 'RP-09' then bnx.rpt_b09(a, cred, p, sc, vis, v) when 'RP-10' then bnx.rpt_b10(a, cred, p, sc, vis, v)
         when 'RP-11' then bnx.rpt_b11(a, cred, p, sc, vis, v) when 'RP-12' then bnx.rpt_b12(a, cred, p, sc, vis, v)
         when 'RP-13' then bnx.rpt_b13(a, cred, p, sc, vis, v) when 'RP-14' then bnx.rpt_b14(a, cred, p, sc, vis, v)
         when 'RP-15' then bnx.rpt_b15(a, cred, p, sc, vis, v) when 'RP-16' then bnx.rpt_b16(a, cred, p, sc, vis, v)
         when 'RP-17' then bnx.rpt_b17(a, cred, p, sc, vis, v) when 'RP-18' then bnx.rpt_b18(a, cred, p, sc, vis, v) end;
  -- completeness (BR-RPT-3) over the account-currencies the report covers
  acs := case when b ? 'acs' then array(select x::uuid from jsonb_array_elements_text(b->'acs') x) else sc end;
  gaps := bnx.rpt_coverage(acs, case when kind = 'point' then null else d0 end, d1, v);
  select coalesce(jsonb_object_agg(u.currency, jsonb_build_object('unresolved_out', bnx.rpt_m(u.o, u.currency),
                    'unresolved_in', bnx.rpt_m(u.i, u.currency), 'open_items', u.n)), '{}')
    into unres from (select currency, coalesce(sum(exposure) filter (where exposure > 0), 0) o, coalesce(-sum(exposure) filter (where exposure < 0), 0) i,
                            count(*) n from bnx.unresolved_position(a, d1, v) where exposure <> 0 and account_currency_id = any(acs) group by currency) u;
  select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', x, 'reason', (bnx.balance_at(x, d1, v)).status) order by x), '[]')
    into excl from unnest(acs) x where (bnx.balance_at(x, d1, v)).status <> 'ok';
  if coalesce(current_setting('bnx.rpt_scope_limit', true), '') <> '' and coalesce(current_setting('bnx.rpt_pv_reasons', true), '') like 'R:%' then
    -- a recompute of a saved report (bnx.q_replay_snapshot): why the view was partial is a fact of the grants and consent
    -- at save time, which the ledger does not version; the saved labels are kept, the figures are recomputed
    pv := array(select x from unnest(string_to_array(substr(current_setting('bnx.rpt_pv_reasons', true), 3), ',')) x where x <> '');
  else
    mvis := array(select bnx.visible_account_currency_ids(a.member_id));
    if exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
                where acc.state = 'active' and ac.id in (select bnx.pol_enabled_acs()) and not ac.id = any(mvis)) then pv := array_append(pv, 'GRANTS'); end if;
    if exists (select 1 from unnest(mvis) x where not x = any(vis)) then pv := array_append(pv, 'CONSENT'); end if;
  end if;
  qual := coalesce(b->'quality', '[]');
  flags := array(select jsonb_array_elements_text(coalesce(b->'flags', '[]')));
  if jsonb_array_length(gaps) > 0 then flags := array_append(flags, 'COVERAGE_GAP'); end if;
  if unres <> '{}' then flags := array_append(flags, 'UNRESOLVED_FUNDS_OPEN'); end if;
  if jsonb_array_length(excl) > 0 then flags := array_append(flags, 'ACCOUNTS_EXCLUDED'); end if;
  if cardinality(pv) > 0 then flags := array_append(flags, 'PARTIAL_VIEW'); end if;
  flags := flags || array(select distinct case when e->>'kind' = 'fx' then 'FX_' || (e->>'status')
                                               when e->>'status' = 'STALE_NAV' then 'PRICE_STALE' when e->>'status' = 'MISSING_NAV' then 'PRICE_MISSING'
                                               when e->>'status' = 'NAV_FX_MISSING' then 'FX_MISSING' when e->>'status' = 'ESTIMATED' then 'ESTIMATED_PROCEEDS' end
                          from jsonb_array_elements(qual) e where e->>'kind' in ('fx', 'price', 'proceeds'));
  flags := array(select distinct x from unnest(flags) x where x is not null order by x);
  select case when lang = 'zh-Hans' then l.title_zh else l.title_en end into title from bnx.report_label l where l.report_id = code;
  return bnx.rpt_envelope(a, v, d, rc, flags) || jsonb_build_object(
    'report', code || '/' || def.version, 'report_code', code, 'definition_version', def.version, 'title', title, 'lang', lang,
    'params', jsonb_strip_nulls(jsonb_build_object('as_of', case when kind = 'point' then d end, 'date_from', d0,
                'date_to', case when kind <> 'point' then d1 end, 'compare', cmp, 'reporting_currency', rc, 'tax_year', ty,
                'taxpayer_party_id', case when kind = 'tax' then tp end, 'mode', md, 'date_basis', basis, 'text', txt,
                'economic_types', types, 'limit', lim)),
    'filters_applied', f || jsonb_strip_nulls(jsonb_build_object('category_id', cat)), 'filters_not_applicable', to_jsonb(na),
    'scope_account_currency_ids', to_jsonb(sc),
    'rows', coalesce(b->'rows', '[]'), 'totals', coalesce(b->'totals', '{}'), 'reporting', b->'reporting',
    'extras', coalesce(b->'extras', '{}') || jsonb_strip_nulls(jsonb_build_object('matched', b->'matched')), 'basis', b->>'basis',
    'completeness', jsonb_build_object(
      'statement_coverage', jsonb_build_object('complete', jsonb_array_length(gaps) = 0, 'gaps', gaps),
      'unresolved_funds', unres, 'estimated_or_stale', qual, 'excluded_accounts', excl,
      'partial_view', jsonb_build_object('value', cardinality(pv) > 0, 'reasons', to_jsonb(pv)),
      'flags', to_jsonb(flags)),
    'evidence_refs', '[]'::jsonb);
end $$;

-- Open any figure of a report down to its journals, their source rows, statements and documents (BR-RPT-2 drill-down).
-- drill: {journals: [...]} | {acs: [...], from, to} | {items: [...]} | {statements: [...]} | {documents: [...]}, as a report row's
-- drill gives it; the same filters and grants apply: an id outside them is left out, never named.
create function bnx.q_report_drill(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; lang text; f jsonb; vis uuid[]; sc uuid[]; dr jsonb := q->'drill';
        js uuid[]; jout jsonb; sout jsonb; dout jsonb; sums jsonb; n int; partial boolean;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  f := bnx.rpt_filters(q);
  begin
    perform (q->>'ledger_version')::bigint, (q->>'holder_party_id')::uuid, (q->>'taxpayer_party_id')::uuid, (q->>'institution_id')::uuid,
            q->>'currency', q->>'jurisdiction', (select count(*) from jsonb_array_elements_text(q->'account_ids'));
    d := coalesce((q->>'as_of')::date, (q->>'date_to')::date, current_date); lang := coalesce(q->>'lang', 'en');
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  if lang not in ('en', 'zh-Hans') or jsonb_typeof(dr) is distinct from 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drill'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  sc := bnx.rpt_scope(vis, f, d, v);
  begin
    js := array(select distinct s.j from (
            select x::uuid j from jsonb_array_elements_text(case when jsonb_typeof(dr->'journals') = 'array' then dr->'journals' else '[]' end) x
            union all
            select jl.journal_id from bnx.visible_at(v) z join bnx.journal_line jl on jl.journal_id = z.journal_id
              join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(sc)
             where jsonb_typeof(dr->'acs') = 'array' and ac.id::text in (select jsonb_array_elements_text(dr->'acs'))
               and bnx.effective_posting_date(z.journal_id, v) between coalesce((dr->>'from')::date, '-infinity'::date)
                                                                  and coalesce((dr->>'to')::date, 'infinity'::date)
            union all
            select cj from jsonb_array_elements_text(case when jsonb_typeof(dr->'items') = 'array' then dr->'items' else '[]' end) it
              join bnx.clearing_item c on c.id = it::uuid and c.account_currency_id = any(sc)
              cross join lateral bnx.clearing_item_journals(c.id) cj) s);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drill'); end;
  -- a journal visible at the version that moves an account-currency in scope (or Unresolved Funds of one)
  js := array(select j from unnest(js) j
               where exists (select 1 from bnx.visible_at(v) z where z.journal_id = j)
                 and (exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                               where jl.journal_id = j and ac.id = any(sc))
                      or exists (select 1 from bnx.journal_line jl join bnx.clearing_item c on c.id = jl.clearing_item_id
                                  where jl.journal_id = j and c.account_currency_id = any(sc))));
  n := cardinality(js);
  select coalesce(jsonb_agg(bnx.rpt_journal_row(z.j, vis, lang, v) order by z.pd, z.no, z.j), '[]') into jout
    from (select j, bnx.effective_posting_date(j, v) pd, je.entry_no no from unnest(js) j join bnx.journal_entry je on je.id = j
           order by 2, 3, 1 limit 1000) z;
  select coalesce(jsonb_object_agg(z.cur, bnx.rpt_m(z.s, z.cur)), '{}') into sums
    from (select jl.currency cur, sum(jl.amount) s from unnest(js) j join bnx.journal_line jl on jl.journal_id = j
            join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(sc) group by 1) z;
  begin
    select coalesce(jsonb_agg(jsonb_build_object('statement_id', s.statement_id, 'document_id', s.document_id,
             'account_currency_id', s.account_currency_id, 'currency', s.currency, 'period_start', s.period_start, 'period_end', s.period_end,
             'opening_balance', bnx.rpt_m(s.opening_balance, s.currency), 'closing_balance', bnx.rpt_m(s.closing_balance, s.currency),
             'sign_convention', s.sign_convention, 'final', s.final) order by s.account_currency_id, s.period_start, s.statement_id), '[]')
      into sout from bnx.statement_period_at(v) s
     where s.account_currency_id = any(sc)
       and s.statement_id in (select x::uuid from jsonb_array_elements_text(case when jsonb_typeof(dr->'statements') = 'array' then dr->'statements' else '[]' end) x);
    partial := exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
                        where acc.state = 'active' and ac.id in (select bnx.pol_enabled_acs()) and not ac.id = any(vis));
    select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('tax_document_id', t.id, 'doc_class', t.doc_class, 'tax_year', t.tax_year,
             'jurisdiction', t.jurisdiction, 'issued_on', t.issued_on, 'account_id', t.account_id, 'issuer_name', t.issuer_name,
             'amount', bnx.rpt_m(t.amount, t.currency), 'currency', t.currency, 'evidence_ref', t.evidence_ref)) order by t.doc_class, t.issued_on, t.id), '[]')
      into dout from bnx.tax_documents_at(v) t
     where t.id in (select x::uuid from jsonb_array_elements_text(case when jsonb_typeof(dr->'documents') = 'array' then dr->'documents' else '[]' end) x)
       and case when t.account_id is not null then exists (select 1 from unnest(sc) x join bnx.account_currency ac on ac.id = x where ac.account_id = t.account_id)
                else not partial end;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drill'); end;
  return bnx.rpt_envelope(a, v, d, null, case when n > 1000 then array['LIMIT_REACHED'] else '{}' end) || jsonb_build_object(
    'report', 'RP-drill/1', 'lang', lang, 'drill', dr, 'filters_applied', f, 'journals', jout, 'journal_count', n,
    'sum_by_currency', sums, 'statements', sout, 'documents', dout, 'evidence_refs', '[]'::jsonb);
end $$;

-- ---------- a saved report of the catalog keeps its report code in its params ----------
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
  if def.query_function = 'bnx.q_report' then params := (params - 'report_code') || jsonb_build_object('report_code', code, 'definition_version', def.version); end if;   -- 9076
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

-- ---------- a recompute keeps the partial-view labels the report was saved with (see bnx.q_report) ----------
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
    perform set_config('bnx.rpt_pv_reasons', case when fn = 'bnx.q_report' then 'R:' || coalesce((select string_agg(x, ',')
             from jsonb_array_elements_text(sr.result->'completeness'->'partial_view'->'reasons') x), '') else '' end, true);   -- 9076
    execute format('select %s($1, $2)', fn::regproc) using cred, sr.params into again;
    perform set_config('bnx.rpt_scope_limit', '', true);
    perform set_config('bnx.rpt_pv_reasons', '', true);                                                              -- 9076
    out := out || jsonb_build_object('recomputed_sha256', encode(bnx.h(again::text), 'hex'), 'recompute_matches', bnx.h(again::text) = sr.result_sha256);
  end if;
  return out;
end $$;

insert into bnx.function_scope values
 ('q_report', 'finance.read', false, false, true, 'fin.reports.catalog'),
 ('q_report_drill', 'finance.read', false, false, true, 'fin.reports.drill');
select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.q_report(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_report","description":"Report catalog RP-01 to RP-18 (BR \u00a75.1): one report by report_code with its filters, en or zh-Hans titles, completeness flags and drill keys, at a ledger version","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_ids":{"type":"array"},"as_of":{"format":"date","type":"string"},"category_id":{"format":"uuid","type":"string"},"compare":{},"currency":{},"date_basis":{},"date_from":{"format":"date","type":"string"},"date_to":{"format":"date","type":"string"},"definition_version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"economic_types":{"type":"array"},"holder_party_id":{"format":"uuid","type":"string"},"institution_id":{"format":"uuid","type":"string"},"jurisdiction":{},"lang":{},"ledger_version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"limit":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"mode":{},"report_code":{},"reporting_currency":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"},"text":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.catalog","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/report","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_report_drill(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_report_drill","description":"Open a report figure down to its journals, source rows, statements and documents, within the caller's scope","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_ids":{"type":"array"},"as_of":{"format":"date","type":"string"},"currency":{},"date_to":{"format":"date","type":"string"},"drill":{},"holder_party_id":{"format":"uuid","type":"string"},"institution_id":{"format":"uuid","type":"string"},"jurisdiction":{},"lang":{},"ledger_version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.drill","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/report_drill","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
