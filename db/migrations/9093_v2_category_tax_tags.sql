-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9093_v2_category_tax_tags.sql -- BR V2.2 BR-TAX-5: categories carry tax tags; tagged spending in the annual tax summary
-- (RP-17), per year and taxpayer; AT-BR-S39. docs/v2/BR_TAX_5_Tax_Tags.md.
--   Owner decision 2026-12-22 (option A): a transaction counts whole for one person: the person the Owner assigned to it, else
--   the only legal owner (one person, 100 percent) of every account it moves, on its transaction date; a transaction of a joint
--   account, or of an account without a recorded owner, is unassigned until the Owner assigns it. Nothing is split.
--   NEW bnx.tax_tag (class M, seeded, immutable): the closed list of tags with their English and Chinese names. A tag marks
--       spending worth looking at for a return; it states no tax rule (BR-TAX-7).
--   NEW bnx.category_tax_tag_event (class F, append-only): the tag of an expense category from a ledger version on (null: no
--       tag). A tag applies to every year as read at a ledger version; a subcategory does not inherit its parent's tag.
--   NEW bnx.journal_taxpayer_event (class F, append-only): the person the Owner assigned to a transaction (null: back to the
--       account rule). It follows a correction: the reversal counts for the person of its original, the replacement too
--       unless it has an assignment of its own, so a corrected transaction nets to zero for everyone.
--   NEW bnx.category_tax_tag_at, bnx.journal_taxpayer_at, bnx.rpt_tagged_spending (internal).
--   NEW bnx.install_default_tax_tags: tags the built-in categories (medical, donation, child care, tuition, investment fees,
--       rent and property tax). Only a category that never had a tag event is touched, so the Owner's choice, "no tag" included,
--       is never overwritten. Called by bnx.install_default_categories (MODIFY, 9045) and once here for an existing household.
--   NEW commands (app only, tier 2, CRA group tax_package): cmd_set_category_tax_tag, cmd_set_transaction_taxpayer; NEW query
--       q_transaction_taxpayer (app only): for whom a transaction counts and why, and the persons it can be assigned to.
--   MODIFY bnx.q_ledger_accounts (9045): each expense category's tax_tag and the list tax_tags, while the CRA group is on.
--   MODIFY bnx.rpt_b17 (9082), bnx.q_report (9080): RP-17 definition version 2 adds rows "tagged_spending", their totals and
--       the flag TAG_TAXPAYER_UNASSIGNED, and reads the documents and the expected slips of every account in the filters: they
--       are already the taxpayer's, whatever tax share is recorded for the account on 31 December.
--       Version 1 is unchanged, so a report saved before recomputes to the same bytes; for this NEW bnx.rpt_rp16_income_v2
--       keeps the tax income query of 9082 as it was released (saved RP-17/1 and RP-16/2 use it). An older definition version is
--       only for replaying a saved report: a live request for one is refused (VALIDATION_FAILED, R03-N01).
--       scope_account_currency_ids of these definitions names every account they read; older ones are unchanged.
--   MODIFY bnx.q_report_drill (9080): a drill key with any_taxpayer true (rows of a tax report) is not narrowed to the accounts
--       with a tax allocation of the taxpayer; the reader's own accounts still bound it.
--       Correction: a transaction that explains Unresolved Funds without an account line is no longer left out of any drill-down
--       (the rows of RP-07 and others named it, the drill-down did not show it).
--   Corrections of Unresolved Funds (older than this change; found by its tests):
--       MODIFY bnx.insert_journal (9063): an explanation into a category can be undone (it was refused, NO_ACCOUNT_LINE).
--       MODIFY bnx.rpt_journal_visible (9063), bnx.rpt_jvis (9076), NEW bnx.journal_unresolved_acs: reports show the reversal of
--       such an explanation wherever they show the explanation, so an undone one adds nothing.
--       MODIFY bnx.cmd_correct_transaction (9051): refuses an explanation (undo it instead: the plain correction left the money
--       in Unresolved Funds with no open item), the movement that opened an item something explains, and a replacement that
--       puts money into Unresolved Funds without an item.
--       MODIFY bnx.clearing_item_journals (9063): a corrected opening movement closes its item (it stayed open).
--       MODIFY bnx.snapshot_status_reasons: every saved report that depends on the ledger is stale once Unresolved Funds were
--       explained into a category, or such an explanation was undone, in its period (LEDGER_CHANGED_IN_SCOPE,
--       BACKDATED_CORRECTION). Account balances (R-BAL) do not depend on it.
--   MODIFY the output schema of bnx.q_f1_balances (9036): a holder may have the kind tax_allocation, which the report returns
--       since 9070; without it the Gateway refused fin.reports.f1 for a household with a recorded tax allocation.
--   MODIFY bnx.snapshot_status_reasons (9090): reason TAX_TAG_CHANGED for a report that depends on tags; its ledger checks also
--       use the transaction date (tagged spending is by transaction date).
--   bnx.clean_start_class: tax_tag and category_tax_tag_event KEEP (categories are kept), journal_taxpayer_event CLEAR.
set role bnx_definer;

-- ---------- NEW bnx.tax_tag ----------
create table bnx.tax_tag(
  code text primary key check (code ~ '^[a-z][a-z_]{2,39}$'),
  name_en text not null, name_zh text not null, ord int not null unique);
insert into bnx.tax_tag(code, name_en, name_zh, ord) values
 ('medical', 'Medical expenses', '医疗费用', 10),
 ('donation', 'Donations', '捐款', 20),
 ('childcare', 'Child care expenses', '托儿费用', 30),
 ('tuition', 'Tuition', '学费', 40),
 ('student_loan_interest', 'Student loan interest', '学生贷款利息', 50),
 ('union_professional_dues', 'Union and professional dues', '工会与专业会费', 60),
 ('investment_carrying', 'Investment fees and interest', '投资费用与利息', 70),
 ('moving', 'Moving expenses', '搬家费用', 80),
 ('employment_expense', 'Employment expenses', '受雇工作费用', 90),
 ('support_payment', 'Support payments', '赡养费', 100),
 ('housing_cost', 'Rent and property tax', '房租与房产税', 110),
 ('other', 'Other tax-related spending', '其他与税务有关的支出', 900);
create trigger t_append_only before update or delete on bnx.tax_tag for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('tax_tag', 'M');
insert into bnx.migration_seeded_table(table_name, seeded_by, note)
values ('bnx.tax_tag', '9093', 'the closed list of tax tags');

-- ---------- NEW bnx.category_tax_tag_event ----------
create table bnx.category_tax_tag_event(
  category_id uuid not null references bnx.ledger_account,
  recorded_version bigint not null,
  tag_code text references bnx.tax_tag,                       -- null: the category carries no tag from here on
  recorded_by uuid references bnx.member,                     -- null: the installer (built-in categories)
  recorded_at timestamptz not null default now(),
  primary key (category_id, recorded_version));
create trigger t_append_only before update or delete on bnx.category_tax_tag_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('category_tax_tag_event', 'F');

-- ---------- NEW bnx.journal_taxpayer_event ----------
create table bnx.journal_taxpayer_event(
  journal_id uuid not null references bnx.journal_entry,
  recorded_version bigint not null,
  party_id uuid references bnx.party,                         -- null: back to the account rule
  recorded_by uuid not null references bnx.member,
  recorded_at timestamptz not null default now(),
  primary key (journal_id, recorded_version));
create trigger t_append_only before update or delete on bnx.journal_taxpayer_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('journal_taxpayer_event', 'F');

insert into bnx.clean_start_class(table_name, disposition, business, reason) values
 ('bnx.tax_tag', 'KEEP', false, 'reference seed of the migration'),
 ('bnx.category_tax_tag_event', 'KEEP', false, 'tax tags of the categories, which are kept'),
 ('bnx.journal_taxpayer_event', 'CLEAR', true, 'the persons assigned to cleared transactions');

-- ---------- NEW bnx.category_tax_tag_at ----------
create function bnx.category_tax_tag_at(p_category uuid, p_v bigint) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select e.tag_code from bnx.category_tax_tag_event e
   where e.category_id = p_category and e.recorded_version <= p_v order by e.recorded_version desc limit 1
$$;

-- ---------- NEW bnx.journal_taxpayer_at ----------
-- For whom a transaction counts at a ledger version: BASIS assigned (the Owner's assignment, also one inherited through a
-- correction), account_owner (the only legal owner of every account it moves) or unassigned (PARTY_ID null).
create function bnx.journal_taxpayer_at(p_journal uuid, p_v bigint, out party_id uuid, out basis text)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare base uuid := p_journal; j uuid; e record; td date; accs uuid[];
begin
  -- a reversal is its original with the other sign
  select c.original_journal_id into j from bnx.journal_correction c where c.reversal_journal_id = p_journal and c.recorded_version <= p_v;
  if j is not null then base := j; end if;
  j := base;
  while j is not null loop
    select t.party_id, true as found into e from bnx.journal_taxpayer_event t
     where t.journal_id = j and t.recorded_version <= p_v order by t.recorded_version desc limit 1;
    if e.found then
      if e.party_id is not null then party_id := e.party_id; basis := 'assigned'; return; end if;
      exit;                                                                  -- the Owner went back to the account rule
    end if;
    j := (select c.original_journal_id from bnx.journal_correction c where c.replacement_journal_id = j and c.recorded_version <= p_v);
  end loop;
  select je.transaction_date into td from bnx.journal_entry je where je.id = base;
  accs := array(select distinct ac.account_id from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                 where jl.journal_id = base);
  if cardinality(accs) = 0 then                                              -- explains Unresolved Funds: the item's account
    accs := array(select distinct ac.account_id from bnx.clearing_item_event ce join bnx.clearing_item ci on ci.id = ce.clearing_item_id
                    join bnx.account_currency ac on ac.id = ci.account_currency_id where ce.resolved_by_journal = base);
  end if;
  select case when count(*) = cardinality(accs) and count(distinct o.p) = 1 and bool_and(o.sole) then min(o.p::text)::uuid end into party_id
    from (select x.acc, min(w.party_id::text)::uuid p,
                 count(*) = 1 and min(w.share) = 100 and bool_and(p.kind = 'person') sole
            from unnest(accs) x(acc) cross join lateral bnx.ownership_at(x.acc, td, p_v) w join bnx.party p on p.id = w.party_id
           where w.kind = 'legal_owner' and w.share > 0 group by x.acc) o;
  basis := case when party_id is null then 'unassigned' else 'account_owner' end;
end $$;

-- ---------- NEW bnx.rpt_tagged_spending ----------
-- The tagged-spending part of RP-17: expense lines of the calendar year P_TY by transaction date, of categories tagged at V,
-- that count for P_TP or for nobody yet (apart). Scope: the reader's accounts that pass the report's account filters, without
-- the narrowing to accounts with a tax allocation; P_SC (the documents' scope) is only added to the accounts whose
-- completeness the report states.
create function bnx.rpt_tagged_spending(p_vis uuid[], p_sc uuid[], p_f jsonb, p_ty int, p_tp uuid, p_lang text, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare d0 date := make_date(p_ty, 1, 1); d1 date := make_date(p_ty, 12, 31); sc uuid[]; rows jsonb; tot jsonb;
begin
  sc := bnx.rpt_scope(p_vis, p_f, d1, p_v);
  with l as (select c.journal_id, c.economic_type, c.ledger_account_id cat, c.currency::text cur, c.amount, tt.tag
               from bnx.rpt_catlines(p_vis, sc, d0, d1, p_v, 'transaction') c
               cross join lateral (select bnx.category_tax_tag_at(c.ledger_account_id, p_v) tag) tt
              where c.kind = 'expense' and tt.tag is not null),
       w as (select j.journal_id, t.party_id from (select distinct journal_id from l) j cross join lateral bnx.journal_taxpayer_at(j.journal_id, p_v) t),
       g as (select l.tag, l.cat, l.cur, case when w.party_id is null then 'unassigned' else 'taxpayer' end who, sum(l.amount) s,
                    count(distinct l.journal_id) filter (where l.economic_type <> 'correction_reversal'
                      and not exists (select 1 from bnx.journal_correction jc where jc.original_journal_id = l.journal_id
                                                                                and jc.recorded_version <= p_v)) n,
                    jsonb_agg(distinct l.journal_id) js
               from l join w on w.journal_id = l.journal_id
              where w.party_id is null or w.party_id = p_tp
              group by 1, 2, 3, 4)
  select coalesce(jsonb_agg(jsonb_build_object('key', concat_ws('|', 'tagged', g.tag, g.cat, g.cur, g.who), 'row_kind', 'tagged_spending',
           'tax_tag', g.tag, 'category_id', g.cat, 'category', bnx.rpt_cat_label(g.cat, p_lang, p_v), 'assignment_state', g.who,
           'currency', g.cur, 'amount', bnx.rpt_m(g.s, g.cur), 'transaction_count', g.n,
           'drill', jsonb_build_object('journals', g.js, 'any_taxpayer', true))
           order by t.ord, g.who, g.cur, bnx.rpt_cat_label(g.cat, 'en', p_v), g.cat), '[]')
    into rows from g join bnx.tax_tag t on t.code = g.tag where g.n > 0 or g.s <> 0;     -- a transaction corrected away leaves no row
  select coalesce(jsonb_agg(jsonb_build_object('tax_tag', z.tag, 'currency', z.cur, 'amount', bnx.rpt_m(z.a, z.cur),
           'unassigned_amount', bnx.rpt_m(z.u, z.cur)) order by t.ord, z.cur), '[]')
    into tot from (select r->>'tax_tag' tag, r->>'currency' cur,
                          coalesce(sum((r->>'amount')::numeric) filter (where r->>'assignment_state' = 'taxpayer'), 0) a,
                          coalesce(sum((r->>'amount')::numeric) filter (where r->>'assignment_state' = 'unassigned'), 0) u
                     from jsonb_array_elements(rows) r group by 1, 2) z join bnx.tax_tag t on t.code = z.tag;
  return jsonb_build_object('rows', rows, 'totals', tot,
    'acs', to_jsonb(array(select distinct x from unnest(p_sc || sc) x order by x)),
    'flags', case when exists (select 1 from jsonb_array_elements(rows) r where r->>'assignment_state' = 'unassigned')
                  then '["TAG_TAXPAYER_UNASSIGNED"]'::jsonb else '[]'::jsonb end);
end $$;

-- ---------- NEW bnx.cmd_set_category_tax_tag ----------
-- category_id (an expense category) and tax_tag (a code of bnx.tax_tag; null or empty: no tag); the key tax_tag must be given
create function bnx.cmd_set_category_tax_tag(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; cat uuid; tag text := nullif(cmd->>'tax_tag', ''); was text; v bigint;
begin
  perform bnx.require(a, 2);
  perform bnx.cra_require('tax_package');
  rc := bnx.idem_begin(a, 'set_category_tax_tag', cmd); if rc is not null then return rc; end if;
  begin cat := (cmd->>'category_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category_id'); end;
  -- one change of a category at a time, so "unchanged" is decided on the current tag
  perform 1 from bnx.ledger_account l where l.id = cat and l.kind = 'expense'
      and exists (select 1 from bnx.category_version c where c.category_id = l.id) for update;
  if not found then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category_id'); end if;
  if not cmd ? 'tax_tag' or (tag is not null and not exists (select 1 from bnx.tax_tag t where t.code = tag)) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_tag'); end if;
  was := bnx.category_tax_tag_at(cat, 9223372036854775807);
  if was is not distinct from tag then
    return bnx.idem_end(a, 'set_category_tax_tag', cmd, jsonb_build_object('category_id', cat, 'tax_tag', tag, 'changed', false)); end if;
  v := bnx.next_version();
  insert into bnx.category_tax_tag_event(category_id, recorded_version, tag_code, recorded_by) values (cat, v, tag, a.member_id);
  perform bnx.audit(a, 'set_category_tax_tag', jsonb_build_object('category_id', cat, 'from', was, 'to', tag), cmd, v);
  return bnx.idem_end(a, 'set_category_tax_tag', cmd, jsonb_build_object('category_id', cat, 'tax_tag', tag, 'changed', true, 'ledger_version', v));
end $$;

-- ---------- NEW bnx.cmd_set_transaction_taxpayer ----------
-- journal_id (a posted transaction with spending, on accounts the member can post to) and taxpayer_party_id (a person of the
-- household; null or empty: back to the account rule); the key taxpayer_party_id must be given
create function bnx.cmd_set_transaction_taxpayer(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; j uuid; p uuid; v bigint; ac uuid; vis uuid[]; et text; e record; r record;
begin
  perform bnx.require(a, 2);
  perform bnx.cra_require('tax_package');
  rc := bnx.idem_begin(a, 'set_transaction_taxpayer', cmd); if rc is not null then return rc; end if;
  begin j := (cmd->>'journal_id')::uuid; p := nullif(cmd->>'taxpayer_party_id', '')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id or taxpayer_party_id'); end;
  vis := array(select bnx.actor_visible_acs(a));
  select je.economic_type::text into et from bnx.journal_entry je join bnx.visible_at(9223372036854775807) x on x.journal_id = je.id
   where je.id = j and bnx.rpt_jvis(je.id, vis, vis) for update of je;
  if not found then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  for ac in select x.id from bnx.journal_line jl join bnx.account_currency x on x.ledger_account_id = jl.ledger_account_id where jl.journal_id = j
            union select c.account_currency_id from bnx.clearing_item_event ce join bnx.clearing_item c on c.id = ce.clearing_item_id
                   where ce.resolved_by_journal = j loop
    if not bnx.actor_can_post(a, ac) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  end loop;
  if exists (select 1 from bnx.journal_correction c where c.original_journal_id = j) then perform bnx.fail('ALREADY_CORRECTED', 'P0409'); end if;
  if et = 'correction_reversal' or not exists (select 1 from bnx.journal_line jl join bnx.ledger_account l on l.id = jl.ledger_account_id
                                                where jl.journal_id = j and l.kind = 'expense') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id'); end if;
  if not cmd ? 'taxpayer_party_id' or (p is not null and not exists (select 1 from bnx.party x where x.id = p and x.kind = 'person')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id'); end if;
  select * into r from bnx.journal_taxpayer_at(j, 9223372036854775807);
  if (p is null and r.basis <> 'assigned') or (p is not null and r.basis = 'assigned' and r.party_id = p) then
    return bnx.idem_end(a, 'set_transaction_taxpayer', cmd, jsonb_build_object('journal_id', j, 'taxpayer_party_id', r.party_id,
             'assignment_basis', r.basis, 'changed', false)); end if;
  v := bnx.next_version();
  insert into bnx.journal_taxpayer_event(journal_id, recorded_version, party_id, recorded_by) values (j, v, p, a.member_id);
  perform bnx.audit(a, 'set_transaction_taxpayer', jsonb_build_object('journal_id', j, 'taxpayer_party_id', p), cmd, v);
  select * into e from bnx.journal_taxpayer_at(j, v);
  return bnx.idem_end(a, 'set_transaction_taxpayer', cmd, jsonb_build_object('journal_id', j, 'taxpayer_party_id', e.party_id,
           'assignment_basis', e.basis, 'changed', true, 'ledger_version', v));
end $$;

-- ---------- NEW bnx.q_transaction_taxpayer ----------
-- journal_id: for whom the transaction counts, on what basis, the tax tags of its spending, and the persons to choose from
create function bnx.q_transaction_taxpayer(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); j uuid; vis uuid[]; r record;
begin
  perform bnx.require(a, 2);
  perform bnx.cra_require('tax_package');
  begin j := (q->>'journal_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id'); end;
  vis := array(select bnx.actor_visible_acs(a));
  if not exists (select 1 from bnx.visible_at(9223372036854775807) x where x.journal_id = j) or not bnx.rpt_jvis(j, vis, vis) then
    perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  select * into r from bnx.journal_taxpayer_at(j, 9223372036854775807);
  return jsonb_build_object('journal_id', j, 'taxpayer_party_id', r.party_id,
    'taxpayer_name', (select p.display_name from bnx.party p where p.id = r.party_id), 'assignment_basis', r.basis,
    'tax_tags', (select coalesce(jsonb_agg(t.code order by t.ord), '[]') from bnx.tax_tag t
                  where t.code in (select bnx.category_tax_tag_at(jl.ledger_account_id, 9223372036854775807) from bnx.journal_line jl
                                     join bnx.ledger_account l on l.id = jl.ledger_account_id and l.kind = 'expense' where jl.journal_id = j)),
    'taxpayers', (select coalesce(jsonb_agg(jsonb_build_object('party_id', p.id, 'display_name', p.display_name) order by p.display_name, p.id), '[]')
                    from bnx.party p where p.kind = 'person'));
end $$;

-- ---------- NEW bnx.install_default_tax_tags ----------
-- P_CURRENCY null: every currency. P_V: the version of the caller's own change, when it made one.
create function bnx.install_default_tax_tags(p_currency char(3) default null, p_v bigint default null) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v bigint := p_v; n int := 0; c record;
begin
  for c in select l.id, d.tag from bnx.ledger_account l
             join lateral (select cv.name_en, cv.state from bnx.category_version cv where cv.category_id = l.id
                            order by cv.valid_from_version desc limit 1) x on x.state = 'active'
             join (values ('Doctor & Dental', 'medical'), ('Pharmacy', 'medical'), ('Vision', 'medical'), ('Health Insurance', 'medical'),
                          ('Charity', 'donation'), ('Childcare', 'childcare'), ('Tuition', 'tuition'),
                          ('Investment Fees', 'investment_carrying'), ('Rent', 'housing_cost'), ('Property Tax', 'housing_cost')) d(name_en, tag)
               on lower(d.name_en) = lower(x.name_en)
            where l.kind = 'expense' and (p_currency is null or l.currency = p_currency)
              and not exists (select 1 from bnx.category_tax_tag_event e where e.category_id = l.id)
            order by l.id loop
    if v is null then v := bnx.next_version(); end if;
    insert into bnx.category_tax_tag_event(category_id, recorded_version, tag_code) values (c.id, v, c.tag);
    n := n + 1;
  end loop;
  if n > 0 then
    perform bnx.audit(row(null, null, 'installer', null, null)::bnx.actor, 'install_default_tax_tags',
                      jsonb_strip_nulls(jsonb_build_object('currency', p_currency, 'tagged', n)), '{}', v);
  end if;
  return jsonb_build_object('tagged', n, 'ledger_version', case when n > 0 then v end);
end $$;

-- ---------- MODIFY bnx.install_default_categories (9045) ----------
create or replace function bnx.install_default_categories(p_currency char(3) default null) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare cur char(3); d record; pid uuid; id_ uuid; v bigint; added int := 0; kept int := 0;
        tagged jsonb;                                                                                          -- 9093
begin
  cur := coalesce(p_currency, (select f.reporting_currency from bnx.financial_policy f order by f.version desc limit 1), 'CAD');
  if not exists (select 1 from bnx.currency where code = cur) then perform bnx.fail('UNKNOWN_CURRENCY', 'P0422', cur); end if;
  for d in select * from bnx.default_category_tree() order by ord loop
    -- an active category of the same kind, currency and English name is reused (members' own categories are never duplicated)
    select l.id into id_ from bnx.ledger_account l
      join lateral (select cv.name_en, cv.state from bnx.category_version cv where cv.category_id = l.id
                     order by cv.valid_from_version desc limit 1) c on true
     where l.kind = d.kind and l.currency = cur and c.state = 'active' and lower(c.name_en) = lower(d.name_en)
     order by l.id limit 1;
    if id_ is not null then kept := kept + 1; continue; end if;
    pid := null;
    if d.parent_en is not null then
      select l.id into pid from bnx.ledger_account l
        join lateral (select cv.name_en, cv.state from bnx.category_version cv where cv.category_id = l.id
                       order by cv.valid_from_version desc limit 1) c on true
       where l.kind = d.kind and l.currency = cur and c.state = 'active' and lower(c.name_en) = lower(d.parent_en)
       order by l.id limit 1;
    end if;
    if v is null then v := bnx.next_version(); end if;
    id_ := gen_random_uuid();
    insert into bnx.ledger_account values (id_, d.kind, cur, d.name_en);
    insert into bnx.category_version values (id_, v, pid, d.name_en, d.name_zh, 'active');
    added := added + 1;
  end loop;
  if added > 0 then
    perform bnx.audit(row(null, null, 'installer', null, null)::bnx.actor, 'install_default_categories',
                      jsonb_build_object('currency', cur, 'added', added, 'kept', kept), '{}', v);
  end if;
  tagged := bnx.install_default_tax_tags(cur, v);                                                              -- 9093
  return jsonb_build_object('currency', cur, 'added', added, 'kept', kept, 'ledger_version', coalesce((tagged->>'ledger_version')::bigint, v),
                            'tagged', tagged->'tagged');                                                       -- 9093
end $$;

-- an existing household: its built-in categories get their tags once (a new one gets them when its categories are installed)
do $$
declare r jsonb;
begin
  r := bnx.install_default_tax_tags();
  raise notice '9093: % built-in categories tagged', r->>'tagged';
end $$;

-- ---------- MODIFY bnx.q_ledger_accounts (9045) ----------
create or replace function bnx.q_ledger_accounts(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); acs jsonb; cats jsonb;
        tags boolean := (bnx.cra_features()->>'CRA.tax_package')::boolean;                                      -- 9093
begin
  perform bnx.require(a, 0);
  select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', ac.id, 'ledger_account_id', ac.ledger_account_id, 'account_id', acc.id,
           'label', acc.label, 'kind', acc.kind, 'currency', ac.currency, 'state', acc.state, 'institution_code', i.code,
           'institution', i.name_en, 'can_post', bnx.actor_can_post(a, ac.id),
           'reference_display', coalesce(acc.masked_display, acc.reference_display))                                     -- 9045
           order by acc.state, i.code nulls last, acc.label, ac.currency), '[]')
    into acs
    from bnx.actor_visible_acs(a) x join bnx.account_currency ac on ac.id = x join bnx.account acc on acc.id = ac.account_id
    left join bnx.institution i on i.id = acc.institution_id;
  select coalesce(jsonb_agg(jsonb_build_object('ledger_account_id', l.id, 'kind', l.kind, 'currency', l.currency,
           'name_en', c.name_en, 'name_zh', c.name_zh, 'parent_id', c.parent_id)                                          -- 9045
           || case when tags and l.kind = 'expense' then jsonb_build_object('tax_tag', bnx.category_tax_tag_at(l.id, 9223372036854775807))
                   else '{}'::jsonb end                                                                          -- 9093
           order by l.kind, l.currency, c.name_en), '[]')
    into cats
    from bnx.ledger_account l
    join lateral (select cv.name_en, cv.name_zh, cv.state, cv.parent_id from bnx.category_version cv where cv.category_id = l.id  -- 9045
                   order by cv.valid_from_version desc limit 1) c on true
   where l.kind in ('income','expense') and c.state = 'active';
  return jsonb_build_object('accounts', acs, 'categories', cats)
         || case when tags then jsonb_build_object('tax_tags', (select jsonb_agg(jsonb_build_object('tax_tag', t.code, 'name_en', t.name_en,
                                                                       'name_zh', t.name_zh) order by t.ord) from bnx.tax_tag t))
                 else '{}'::jsonb end;                                                                          -- 9093
end $$;

-- ---------- NEW bnx.rpt_rp16_income_v2: the tax income query of the released 9082, kept for saved reports ----------
-- The installed text under another name (it is not called by itself), so nothing can differ from the release. Only reports of
-- the older definition versions call it.
do $$
declare src text := pg_get_functiondef('bnx.q_rp16_tax_income(jsonb,jsonb)'::regprocedure);
begin
  if position('bnx.q_rp16_tax_income(cred jsonb, q jsonb)' in src) = 0 then raise exception 'unexpected text of bnx.q_rp16_tax_income'; end if;
  execute replace(src, 'FUNCTION bnx.q_rp16_tax_income(', 'FUNCTION bnx.rpt_rp16_income_v2(');
end $$;

-- ---------- MODIFY bnx.rpt_b17 (9082) ----------
create or replace function bnx.rpt_b17(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare ty int := (p->>'tax_year')::int; tp uuid := (p->>'taxpayer')::uuid; j text := coalesce(p->>'jurisdiction', 'CA');
        docs jsonb; lm jsonb; c jsonb; rows jsonb; miss jsonb; pkg jsonb;
        ts jsonb; r jsonb; two boolean := coalesce((p->>'def_version')::int, 1) >= 2; wsc uuid[] := sc;        -- 9093
begin
  perform bnx.cra_require('tax_package');                                                                        -- 9082
  -- 9093: from version 2 the documents and expected slips of every account in the filters (they are the taxpayer's already)
  if two then wsc := bnx.rpt_scope(vis, coalesce(p->'account_filters', '{}'), make_date(ty, 12, 31), v); end if;
  docs := bnx.q_tax_documents(cred, jsonb_build_object('taxpayer_party_id', tp, 'tax_year', ty, 'ledger_version', v))->'documents';
  select coalesce(jsonb_agg(e order by e->>'doc_class', e->>'issued_on', e->>'tax_document_id'), '[]') into docs
    from jsonb_array_elements(docs) e
   where e->>'state' = 'FILED' and (e->>'jurisdiction' is null or e->>'jurisdiction' = j)
     and (e->>'account_id' is null or exists (select 1 from unnest(wsc) x join bnx.account_currency ac on ac.id = x   -- 9093
                                               where ac.account_id = (e->>'account_id')::uuid));
  if j = 'CA' and (bnx.cra_features()->>'CRA.slips')::boolean then                                         -- 9082: slips hidden, none expected
    lm := (select coalesce(jsonb_agg(s), '[]') from jsonb_array_elements(
             bnx.rpt_call(case when two then 'bnx.q_rp16_tax_income' else 'bnx.rpt_rp16_income_v2' end, cred,                    -- 9093
                          jsonb_build_object('tax_year', ty, 'taxpayer_party_id', tp, 'ledger_version', v), wsc)->'slips') s
            where s->>'status' = 'MISSING_EVIDENCE');
  end if;
  c := bnx.tax_package_content(tp, ty, j, v, lm);
  select coalesce(jsonb_agg(bnx.rpt_mfix(e, e->>'currency', array['amount'])
                            || jsonb_build_object('key', 'document|' || (e->>'tax_document_id'), 'row_kind', 'document',
           'drill', jsonb_build_object('documents', jsonb_build_array(e->>'tax_document_id'))
                    || case when two then '{"any_taxpayer": true}'::jsonb else '{}'::jsonb end)), '[]')                    -- 9093
    into rows from jsonb_array_elements(docs) e;
  select coalesce(jsonb_agg(e || jsonb_build_object('key', concat_ws('|', 'missing', e->>'basis', e->>'doc_class', e->>'issuer', e->>'account'),
           'row_kind', 'expected_missing') order by e->>'basis', e->>'doc_class', e->>'issuer', e->>'account'), '[]')
    into miss from jsonb_array_elements(coalesce(c->'missing', '[]')) e;
  select jsonb_build_object('tax_package_id', t.id, 'package_sha256', encode(t.package_sha256, 'hex'), 'recorded_version', t.recorded_version)
    into pkg from bnx.tax_package t where t.taxpayer_party_id = tp and t.tax_year = ty and t.jurisdiction = j and t.recorded_version <= v
   order by t.recorded_version desc limit 1;
  r := jsonb_build_object('rows', rows || miss,                                                              -- 9093
    'totals', jsonb_build_object('documents', jsonb_array_length(rows), 'expected_missing', jsonb_array_length(miss),
                'by_class', coalesce((select jsonb_object_agg(z.k, z.x) from (
                                select dc.k, jsonb_build_object('documents', sum(dc.n),
                                         'amounts', coalesce(jsonb_object_agg(dc.cur, bnx.rpt_m(dc.s, dc.cur)) filter (where dc.cur is not null and dc.s is not null), '{}')) x
                                  from (select e->>'doc_class' k, e->>'currency' cur, count(*) n, sum((e->>'amount')::numeric) s
                                          from jsonb_array_elements(rows) e group by 1, 2) dc group by dc.k) z), '{}')),
    'extras', jsonb_build_object('jurisdiction', j, 'tax_package', pkg, 'index_rows', jsonb_array_length(coalesce(c->'rows', '[]'))),
    'quality', '[]'::jsonb, 'flags', case when jsonb_array_length(miss) > 0 then '["EXPECTED_EVIDENCE_MISSING"]'::jsonb else '[]'::jsonb end
             || case when j = 'CA' and not (bnx.cra_features()->>'CRA.slips')::boolean then '["SLIPS_HIDDEN"]'::jsonb else '[]'::jsonb end,   -- 9082
    'basis', 'filed tax documents of the taxpayer and year (evidence for deductions, credits and carry-forwards, by document class; '
             || 'no tax rule is applied, BR-TAX-7), the slips expected but missing, and the latest tax package');
  -- 9093 (BR-TAX-5): from definition version 2, the year's spending in tax-tagged categories; version 1 is unchanged
  if not two then return r; end if;
  ts := bnx.rpt_tagged_spending(vis, sc, coalesce(p->'account_filters', '{}'), ty, tp, p->>'lang', v);
  return r || jsonb_build_object('rows', (r->'rows') || (ts->'rows'),
    'totals', (r->'totals') || jsonb_build_object('tagged_spending', ts->'totals'),
    'flags', (r->'flags') || (ts->'flags'), 'acs', ts->'acs', 'scope', ts->'acs',
    'basis', (r->>'basis') || '; tagged spending: the year''s expense lines, by transaction date, of categories that carry a tax tag '
             || 'at this ledger version, in their own currencies, a refund reduces them; each transaction counts whole for the person '
             || 'the Owner assigned, else for the only legal owner of its account, else it is unassigned and kept apart; these are '
             || 'amounts to check, not amounts that can be claimed (no tax rule is applied, BR-TAX-7), and they are not added to the filed documents');
end $function$;

-- ---------- MODIFY bnx.q_report (9080) ----------
create or replace function bnx.q_report(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; code text := q->>'report_code'; def bnx.report_definition; kind text;
        d date; d0 date; d1 date; cmp text; rc text; lang text; md text; basis text; txt text; lim int; ty int; tp uuid; cat uuid;
        types jsonb; f jsonb; p jsonb; stf text; vis uuid[]; mvis uuid[]; sc uuid[]; acs uuid[]; b jsonb; na text[] := '{}'; flags text[] := '{}';
        gaps jsonb; unres jsonb; excl jsonb; pv text[] := '{}'; qual jsonb; title text; k text; applies text[];
        nb int;                                                                                          -- 9080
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
  -- 9093: an older definition answers only the recompute of a saved report (bnx.q_replay_snapshot, which checks the reader's
  -- access first and sets this label); its rules are not today's, consent included, so it is not a way to ask anew
  if exists (select 1 from bnx.report_definition x where x.report_id = code and x.version > def.version)
     and coalesce(current_setting('bnx.rpt_pv_reasons', true), '') not like 'R:%' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'definition_version: an older definition is only for saved reports'); end if;
  kind := case when code in ('RP-01', 'RP-03', 'RP-10', 'RP-13', 'RP-14', 'RP-15', 'RP-20') then 'point'
               when code in ('RP-16', 'RP-17') then 'tax' else 'period' end;
  f := bnx.rpt_filters(q);
  begin
    perform (q->>'ledger_version')::bigint, (q->>'holder_party_id')::uuid, (q->>'institution_id')::uuid, q->>'currency', q->>'jurisdiction',
            (select count(*) from jsonb_array_elements_text(q->'account_ids'));
    d := (q->>'as_of')::date; d0 := (q->>'date_from')::date; d1 := (q->>'date_to')::date;
    ty := (q->>'tax_year')::int; tp := (q->>'taxpayer_party_id')::uuid; cat := (q->>'category_id')::uuid;
    lim := coalesce((q->>'limit')::int, 500);
    cmp := q->>'compare'; rc := q->>'reporting_currency'; lang := coalesce(q->>'lang', 'en');
    md := coalesce(q->>'mode', 'list'); basis := coalesce(q->>'date_basis', 'posting'); txt := q->>'text'; stf := q->>'status';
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
          || case when code in ('RP-04', 'RP-05', 'RP-06', 'RP-07', 'RP-20') then array['category_id'] else '{}' end
          || case when code = 'RP-20' then array['status'] else '{}' end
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
  if code <> 'RP-20' then stf := null; end if;
  if stf is not null and stf not in ('active', 'paused', 'ended') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'status'); end if;
  if kind = 'point' then
    d := coalesce(d, case when code = 'RP-20' then bnx.rcr_today() else current_date end); d1 := d; if code <> 'RP-13' then d0 := null; end if;
  elsif kind = 'period' then
    d1 := coalesce(d1, d, current_date); d0 := coalesce(d0, date_trunc('year', d1)::date); d := d1;
    if d0 > d1 or d1 - d0 > 3700 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date range'); end if;
  else
    if ty is null or ty < 1990 or ty > 2100 or tp is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year and taxpayer_party_id'); end if;
    d0 := make_date(ty, 1, 1); d1 := make_date(ty, 12, 31); d := d1;
    if a.channel = 'mcp' then perform bnx.ai_taxpayer_set(a, tp); end if;                         -- 9080 (BR-MEM-4)
  end if;
  if cat is not null and not exists (select 1 from bnx.ledger_account la where la.id = cat and la.kind in ('income', 'expense')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category_id'); end if;
  p := jsonb_strip_nulls(jsonb_build_object('d', d, 'd0', d0, 'd1', d1, 'cmp', cmp, 'rc', rc, 'lang', lang, 'tax_year', ty, 'taxpayer', tp,
         'mode', md, 'basis', basis, 'text', txt, 'types', types, 'limit', lim, 'cat', cat, 'jurisdiction', f->>'jurisdiction', 'status', stf))
       || jsonb_build_object('def_version', def.version, 'account_filters', f - 'taxpayer_party_id');                  -- 9093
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
         when 'RP-17' then bnx.rpt_b17(a, cred, p, sc, vis, v) when 'RP-18' then bnx.rpt_b18(a, cred, p, sc, vis, v)
         when 'RP-20' then bnx.rpt_b20(a, cred, p, sc, vis, v) end;
  -- 9080 (BR-MEM-4): an AI connection sees the RP-17 documents of the classes it was consented to
  if code = 'RP-17' and a.channel = 'mcp' then
    nb := jsonb_array_length(coalesce(b->'rows', '[]'));
    b := jsonb_set(b, '{rows}', coalesce((select jsonb_agg(x.r order by x.o) from jsonb_array_elements(coalesce(b->'rows', '[]')) with ordinality x(r, o)
                                          where x.r->>'row_kind' <> 'document' or x.r->>'doc_class' = any(bnx.ai_subset_values(a, 'document_class'))), '[]'));
    if jsonb_array_length(b->'rows') < nb then pv := array_append(pv, 'CONSENT_SUBSET'); end if;
  end if;                                                                                          -- 9080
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
                'economic_types', types, 'limit', lim, 'status', stf)),
    'filters_applied', f || jsonb_strip_nulls(jsonb_build_object('category_id', cat)), 'filters_not_applicable', to_jsonb(na),
    'scope_account_currency_ids', coalesce(b->'scope', to_jsonb(sc)),                                  -- 9093: RP-16/3, RP-17/2
    'rows', coalesce(b->'rows', '[]'), 'totals', coalesce(b->'totals', '{}'), 'reporting', b->'reporting',
    'extras', coalesce(b->'extras', '{}') || jsonb_strip_nulls(jsonb_build_object('matched', b->'matched')), 'basis', b->>'basis',
    'completeness', jsonb_build_object(
      'statement_coverage', jsonb_build_object('complete', jsonb_array_length(gaps) = 0, 'gaps', gaps),
      'unresolved_funds', unres, 'estimated_or_stale', qual, 'excluded_accounts', excl,
      'partial_view', jsonb_build_object('value', cardinality(pv) > 0, 'reasons', to_jsonb(pv)),
      'flags', to_jsonb(flags)),
    'evidence_refs', '[]'::jsonb);
end $function$;

-- ---------- Unresolved Funds: undoing and correcting an explanation ----------
-- the account-currencies of the Unresolved Funds items that a journal explains, or whose explanation it reverses
create function bnx.journal_unresolved_acs(p_j uuid) returns setof uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select c.account_currency_id from bnx.clearing_item_event e join bnx.clearing_item c on c.id = e.clearing_item_id
   where e.resolved_by_journal = p_j
      or e.resolved_by_journal = (select x.original_journal_id from bnx.journal_correction x where x.reversal_journal_id = p_j)
$$;

-- journals of one item: the one that opened it, its reversal when it was corrected, and every journal an event of the item names
create or replace function bnx.clearing_item_journals(p_item uuid) returns setof uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select c.opened_journal from bnx.clearing_item c where c.id = p_item
  union
  select x.reversal_journal_id from bnx.clearing_item c join bnx.journal_correction x on x.original_journal_id = c.opened_journal   -- 9093
   where c.id = p_item
  union
  select e.resolved_by_journal from bnx.clearing_item_event e where e.clearing_item_id = p_item and e.resolved_by_journal is not null
$$;

create or replace function bnx.insert_journal(a bnx.actor, p_v bigint, p_batch uuid, p_type text, p_tdate date, p_pdate date,
  p_desc text, p_lines jsonb, p_orig_amount numeric, p_orig_currency text, p_rate numeric, p_plan uuid) returns uuid
language plpgsql set search_path = pg_catalog, pg_temp as $$
declare j uuid := gen_random_uuid(); l jsonb; la record; n_ac int := 0; ac uuid; anc bnx.opening_anchor_version;
        n_clr int := 0;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) < 2 or jsonb_array_length(p_lines) > 200 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lines');
  end if;
  insert into bnx.journal_entry(id, economic_type, transaction_date, posting_date, posting_date_status, description,
    original_amount, original_currency, settled_rate, ledger_version, posting_batch_id, approval_plan_id, origin_channel,
    created_by_member, confirmed_by_member, created_via_connection)
  values (j, p_type::bnx.economic_type, p_tdate, coalesce(p_pdate, p_tdate), 'estimated', p_desc, p_orig_amount, p_orig_currency,
    p_rate, case when p_batch is null then p_v end, p_batch, p_plan, case when p_batch is null then 'pwa' else 'plan' end,
    a.member_id, a.member_id, a.connection_id);
  for l in select * from jsonb_array_elements(p_lines) loop
    select la2.id, la2.kind, la2.currency, ac2.id acid into la
      from bnx.ledger_account la2 left join bnx.account_currency ac2 on ac2.ledger_account_id = la2.id
     where la2.id = (l->>'ledger_account_id')::uuid;
    if not found then perform bnx.fail('LEDGER_ACCOUNT_NOT_FOUND', 'P0422'); end if;
    if la.acid is not null then
      if p_batch is null and not bnx.actor_can_post(a, la.acid) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
      anc := bnx.anchor_at(la.acid, 9223372036854775807);
      if anc.id is not null and coalesce(p_pdate, p_tdate) < anc.anchor_date and p_type <> 'opening_balance' then
        perform bnx.fail('POSTINGS_BEFORE_ANCHOR', 'P0422');
      end if;
      n_ac := n_ac + 1;
    elsif la.kind = 'clearing' then n_clr := n_clr + 1;
    elsif la.kind not in ('income','expense','fx_trading','clearing') and p_type <> 'opening_balance' then
      perform bnx.fail('LEDGER_ACCOUNT_NOT_POSTABLE', 'P0403');
    end if;
    insert into bnx.journal_line(id, journal_id, ledger_account_id, currency, amount)
    values (gen_random_uuid(), j, la.id, l->>'currency', bnx.dec(l, 'amount'));
  end loop;
  -- 9063: a clearing resolution into an income or expense category reclassifies money that already moved on an account
  -- (economic_type_rule 'C(-/+), ... or X/I reclassification', 9008); it and its reversal (9093) are the journals with no
  -- account line
  if n_ac = 0 and not (p_type in ('clearing_resolution', 'correction_reversal') and n_clr > 0) then                         -- 9093
    perform bnx.fail('NO_ACCOUNT_LINE', 'P0422'); end if;
  perform bnx.assert_journal_complete(j);
  return j;
end $$;

-- a journal with no account line follows the item it explains; so does its reversal
create or replace function bnx.rpt_journal_visible(a bnx.actor, p_journal uuid) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case when exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                            where jl.journal_id = p_journal)
    then not exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                      where jl.journal_id = p_journal and ac.id not in (select bnx.actor_visible_acs(a)))
    else exists (select 1 from bnx.journal_unresolved_acs(p_journal) x where x in (select bnx.actor_visible_acs(a)))           -- 9093
  end
$$;

create or replace function bnx.rpt_jvis(p_j uuid, p_vis uuid[], p_sc uuid[]) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case when exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                            where jl.journal_id = p_j)
    then not exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                      where jl.journal_id = p_j and not ac.id = any(p_vis))
     and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                  where jl.journal_id = p_j and ac.id = any(p_sc))
    else exists (select 1 from bnx.journal_unresolved_acs(p_j) x where x = any(p_sc))                                         -- 9093
  end
$$;

create or replace function bnx.cmd_correct_transaction(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; o record; rj uuid; nj uuid; lines jsonb; ac uuid;
        et text;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'correct_transaction', cmd); if rc is not null then return rc; end if;
  select je.* into o from bnx.journal_entry je join bnx.visible_at(9223372036854775807) vv on vv.journal_id = je.id
   where je.id = (cmd->>'journal_id')::uuid;
  if not found or o.economic_type in ('correction_reversal','opening_balance') then perform bnx.fail('NOT_CORRECTABLE', 'P0422'); end if;
  for ac in select ac2.id from bnx.journal_line jl join bnx.account_currency ac2 on ac2.ledger_account_id = jl.ledger_account_id
             where jl.journal_id = o.id loop
    if not bnx.actor_can_post(a, ac) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  end loop;
  if exists (select 1 from bnx.journal_correction where original_journal_id = o.id) then perform bnx.fail('ALREADY_CORRECTED', 'P0409'); end if;
  -- 9093: an explanation of Unresolved Funds is undone with cmd_reverse_unresolved_resolution, which opens the item again;
  --       the movement that opened an item is corrected only while nothing explains the item
  if exists (select 1 from bnx.clearing_item_event e join bnx.clearing_item c on c.id = e.clearing_item_id
              where e.event in ('resolved', 'partially_resolved') and (e.resolved_by_journal = o.id
                    or (c.opened_journal = o.id and (e.event = 'resolved' or not exists
                        (select 1 from bnx.journal_correction x where x.original_journal_id = e.resolved_by_journal))))) then
    perform bnx.fail('NOT_CORRECTABLE', 'P0422', 'unresolved_funds'); end if;
  v := bnx.next_version();
  select jsonb_agg(jsonb_build_object('ledger_account_id', ledger_account_id, 'currency', currency, 'amount', (-amount)::text))
    into lines from bnx.journal_line where journal_id = o.id;
  rj := bnx.insert_journal(a, v, null, 'correction_reversal', o.transaction_date, bnx.effective_posting_date(o.id, v),
          'Reversal: ' || o.description, lines, null, null, null, null);
  if cmd ? 'replacement' then
    -- ISS-022: the replacement may carry its own type (the original's type is kept when none is given)
    et := coalesce(nullif(cmd->'replacement'->>'economic_type', ''), 'correction_replacement');
    if et in ('opening_balance', 'correction_reversal', 'interledger_transfer', 'clearing_resolution')
       or not exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
                       where t.typname = 'economic_type' and e.enumlabel = et) then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'replacement.economic_type'); end if;
    -- 9093: money enters Unresolved Funds only with an item (cmd_open_unresolved), so that none is left there unseen
    if exists (select 1 from jsonb_array_elements(case when jsonb_typeof(cmd->'replacement'->'lines') = 'array'
                                                       then cmd->'replacement'->'lines' else '[]' end) l
                 join bnx.ledger_account la on la.id::text = l->>'ledger_account_id' where la.kind = 'clearing') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'replacement.lines'); end if;
    nj := bnx.insert_journal(a, v, null, et, (cmd->'replacement'->>'transaction_date')::date,
            (cmd->'replacement'->>'posting_date')::date, cmd->'replacement'->>'description', cmd->'replacement'->'lines',
            null, null, null, null);
  end if;
  insert into bnx.journal_correction values (o.id, rj, nj, coalesce(cmd->>'reason','correction'), v);
  perform bnx.relink_corrected_source_rows(o.id, nj, v);
  perform bnx.audit(a, 'correct_transaction', jsonb_build_object('original_journal_id', o.id, 'reversal_journal_id', rj, 'replacement_journal_id', nj), cmd, v);
  return bnx.idem_end(a, 'correct_transaction', cmd, jsonb_build_object('reversal_journal_id', rj, 'replacement_journal_id', nj, 'ledger_version', v));
end $$;

-- ---------- MODIFY bnx.q_report_drill (9080) ----------
create or replace function bnx.q_report_drill(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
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
  -- 9093: rows of the tax reports are the taxpayer's on any account in the filters, not only those with a tax share at the date
  sc := bnx.rpt_scope(vis, case when dr->'any_taxpayer' = 'true'::jsonb then f - 'taxpayer_party_id' else f end, d, v);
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
                                  where jl.journal_id = j and c.account_currency_id = any(sc))
                      or exists (select 1 from bnx.journal_unresolved_acs(j) x where x = any(sc))));                               -- 9093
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
                else not partial end
       -- 9080 (BR-MEM-4): an AI connection drills only into documents of consented taxpayers and classes
       and (a.channel is distinct from 'mcp' or (t.taxpayer_party_id::text = any(bnx.ai_subset_values(a, 'taxpayer'))
                                                and t.doc_class = any(bnx.ai_subset_values(a, 'document_class'))));
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drill'); end;
  return bnx.rpt_envelope(a, v, d, null, case when n > 1000 then array['LIMIT_REACHED'] else '{}' end) || jsonb_build_object(
    'report', 'RP-drill/1', 'lang', lang, 'drill', dr, 'filters_applied', f, 'journals', jout, 'journal_count', n,
    'sum_by_currency', sums, 'statements', sout, 'documents', dout, 'evidence_refs', '[]'::jsonb);
end $function$;

-- ---------- MODIFY bnx.snapshot_status_reasons (9090) ----------
create or replace function bnx.snapshot_status_reasons(s bnx.report_snapshot) returns text[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with x as (select coalesce((select r.depends_on from bnx.report_snapshot_result r where r.snapshot_id = s.id),
                             array['ledger','opening','ownership','fx']) deps,                         -- R-BAL/1: the 9013 set
                    s.report_code = 'R-BAL' rbal,
                    -- the report's own date: the stored result's as-of date (the date the report normalised: a period
                    -- report's end, a tax report's year end), else the saved filters' (R-BAL, reports without a result)
                    coalesce((select (r.result->>'as_of')::date from bnx.report_snapshot_result r where r.snapshot_id = s.id),
                             (s.filters->>'as_of')::date) d,                                                     -- 9090 (N13)
                    (select version from bnx.ledger_state) vnow)
  select array_remove(array[
    case when 'ledger' = any(x.deps) and exists (select 1 from bnx.journal_entry je join bnx.journal_line jl on jl.journal_id = je.id
                        join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                       where ac.id = any(s.projection_account_currency_ids)
                         and bnx.journal_counts_at(je.id, 9223372036854775807) and not exists (select 1 from bnx.visible_at(s.ledger_version) v where v.journal_id = je.id)
                         and least(bnx.effective_posting_date(je.id, x.vnow),
                                   case when 'tax_tag' = any(x.deps) then je.transaction_date end) <= x.d)       -- 9093
           or ('ledger' = any(x.deps) and not x.rbal                                       -- 9093: Unresolved Funds explained since
               and exists (select 1 from bnx.clearing_item_event e join bnx.clearing_item c on c.id = e.clearing_item_id
                             join bnx.journal_entry je on je.id = e.resolved_by_journal
                            where c.account_currency_id = any(s.projection_account_currency_ids)
                              and bnx.journal_counts_at(je.id, 9223372036854775807) and not bnx.journal_counts_at(je.id, s.ledger_version)
                              and least(bnx.effective_posting_date(je.id, x.vnow),
                                        case when 'tax_tag' = any(x.deps) then je.transaction_date end) <= x.d))
         then 'LEDGER_CHANGED_IN_SCOPE' end,
    case when 'ledger' = any(x.deps) and exists (select 1 from bnx.journal_correction jc join bnx.journal_line jl on jl.journal_id = jc.original_journal_id
                        join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                       where jc.recorded_version > s.ledger_version and ac.id = any(s.projection_account_currency_ids)
                         and least(bnx.effective_posting_date(jc.original_journal_id, s.ledger_version),
                                   case when 'tax_tag' = any(x.deps) then (select je.transaction_date from bnx.journal_entry je
                                                                            where je.id = jc.original_journal_id) end) <= x.d)   -- 9093
           or ('ledger' = any(x.deps) and not x.rbal                                       -- 9093: an explanation undone since
               and exists (select 1 from bnx.journal_correction jc join bnx.clearing_item_event e on e.resolved_by_journal = jc.original_journal_id
                             join bnx.clearing_item c on c.id = e.clearing_item_id join bnx.journal_entry je on je.id = jc.original_journal_id
                            where jc.recorded_version > s.ledger_version and c.account_currency_id = any(s.projection_account_currency_ids)
                              and bnx.journal_counts_at(je.id, s.ledger_version)
                              and least(bnx.effective_posting_date(je.id, s.ledger_version),
                                        case when 'tax_tag' = any(x.deps) then je.transaction_date end) <= x.d))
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
          and (exists (select 1 from bnx.fx_quote f where f.recorded_version > s.ledger_version
                         and (x.d is null or f.as_of <= x.d))                                                                  -- 9090
               or exists (select 1 from bnx.fx_override_event f where f.recorded_version > s.ledger_version
                         and (x.d is null or f.rate_date <= x.d)))                                                             -- 9090
         then 'FX_CHANGED' end,
    case when 'price' = any(x.deps) and exists (select 1 from bnx.valuation val where val.recorded_version > s.ledger_version
                         and val.instrument_id in (select l.instrument_id from bnx.investment_lot l where l.account_currency_id = any(s.projection_account_currency_ids)))
         then 'PRICE_CHANGED' end,
    case when not x.rbal and exists (select 1 from bnx.report_definition rd where rd.report_id = s.report_code
                         and rd.version > coalesce(nullif(split_part(s.report_definition_version, '/', 2), '')::int, 0))
         then 'DEFINITION_CHANGED' end,
    -- 9093 (BR-TAX-5): a tag of a category with spending of the report's year, or the person of a transaction of that year
    case when 'tax_tag' = any(x.deps)
          and (exists (select 1 from bnx.category_tax_tag_event t where t.recorded_version > s.ledger_version
                        and exists (select 1 from bnx.journal_line jl join bnx.journal_entry je on je.id = jl.journal_id
                                     where jl.ledger_account_id = t.category_id and extract(year from je.transaction_date) = extract(year from x.d)
                                       and bnx.rpt_jvis(je.id, s.projection_account_currency_ids, s.projection_account_currency_ids)))
               or exists (select 1 from bnx.journal_taxpayer_event t join bnx.journal_entry je on je.id = t.journal_id
                           where t.recorded_version > s.ledger_version and extract(year from je.transaction_date) = extract(year from x.d)
                             and bnx.rpt_jvis(je.id, s.projection_account_currency_ids, s.projection_account_currency_ids)))
         then 'TAX_TAG_CHANGED' end], null)
  from x
$$;

-- ---------- RP-17 definition version 2 ----------
alter table bnx.report_definition_dependency add constraint report_definition_dependency_depends_on_v2
  check (depends_on <@ array['ledger','opening','ownership','tax_allocation','coverage','fx','price','tax_tag']::text[]);
alter table bnx.report_definition_dependency drop constraint report_definition_dependency_depends_on_check;
insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk)
select report_id, 2, query_function, parameters_schema, crosswalk from bnx.report_definition where report_id = 'RP-17' and version = 1;
insert into bnx.report_definition_dependency(report_id, version, depends_on)
values ('RP-17', 2, '{ledger,ownership,tax_allocation,coverage,tax_tag}');

insert into bnx.function_scope values
 ('cmd_set_category_tax_tag', null, false, false, false, 'app only (tier 2)'),
 ('cmd_set_transaction_taxpayer', null, false, false, false, 'app only (tier 2)'),
 ('q_transaction_taxpayer', null, false, false, false, 'app only (tier 2)');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_set_category_tax_tag(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_category_tax_tag","description":"Set or remove (null) the tax tag of an expense category; its spending then shows under that tag in the annual tax summary (RP-17) of every year (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"category_id":{"format":"uuid","type":"string"},"tax_tag":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"pwa.set_category_tax_tag","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_category_tax_tag","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_transaction_taxpayer(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_transaction_taxpayer","description":"Assign a transaction with spending to the person it counts for in the annual tax summary (RP-17), or go back to the account's owner (null) (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"journal_id":{"format":"uuid","type":"string"},"taxpayer_party_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"pwa.set_transaction_taxpayer","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_transaction_taxpayer","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_f1_balances(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_f1_balances","description":"F1 balances report.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":true,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_currency_ids":{"description":"Account-currencies to include (default: all visible)","type":"array"},"as_of":{"description":"Date of the figures (default: today)","format":"date","type":"string"},"reporting_currency":{"description":"ISO 4217 code for converted totals (default: the household's)"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.f1","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":["string","null"]},"evidence_refs":{"description":"Evidence to cite with the figures","type":["array","null"]},"fx_policy":{"description":"How amounts were converted","type":"string"},"fx_snapshot_ref":{"description":"The FX data version used","pattern":"^fx@[0-9]+$","type":"string"},"grants_digest":{"description":"Digest of the account-currencies this view covers","pattern":"^[0-9a-f]{32,128}$","type":"string"},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"report":{"description":"Report family and definition version","pattern":"^F1/1$","type":"string"},"reporting_currency":{"description":"Currency of converted figures; null means native currencies only","type":["string","null"]},"rounding":{"type":"string"},"rows":{"description":"One row per account-currency: balance, status, latest statement, converted value","items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"account_id":{"format":"uuid","type":"string"},"account_kind":{"type":"string"},"account_label":{"type":"string"},"account_state":{"enum":["active","closed","merged_into"],"type":"string"},"balance":{"description":"Absent when status is not ok","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"holders":{"description":"Owners (and persons taxed on the account, kind tax_allocation) at the date, or the string unknown when none is recorded","items":{"properties":{"kind":{"enum":["legal_owner","beneficial_owner","tax_allocation"],"type":"string"},"party_id":{"format":"uuid","type":"string"},"share":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["party_id","kind","share"],"type":"object"},"type":["array","string"]},"institution":{"type":"string"},"latest_statement":{"description":"Printed figures of the latest final statement, shown apart from the ledger balance","properties":{"closing_balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"period_end":{"format":"date","type":"string"},"sign_convention":{"enum":["asset_positive","owed_positive"],"type":"string"},"statement_id":{"format":"uuid","type":"string"}},"required":["statement_id","period_end","closing_balance","sign_convention"],"type":"object"},"reporting":{"properties":{"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"rate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"rate_date":{"format":"date","type":"string"},"rate_quality":{"enum":["IDENTITY","OVERRIDE","EVIDENCED_SETTLEMENT","REFERENCE","STALE","MISSING"],"type":"string"},"value":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["currency"],"type":"object"},"status":{"description":"ok, or why there is no balance","enum":["ok","NO_OPENING","BEFORE_OPENING"],"type":"string"}},"required":["account_currency_id","account_id","account_label","account_kind","account_state","currency","holders","status"],"type":"object"},"type":["array","null"]},"scope_warnings":{"description":"Not empty: label the answer as partial or incomplete","items":{"type":"string"},"type":"array"},"total_reporting":{"description":"Total in the reporting currency; null when a rate is missing or no reporting currency","type":["string","null"]},"totals_by_currency":{"description":"Totals per currency (decimal strings)","type":["object","null"]}},"required":["report","ledger_version","as_of","reporting_currency","fx_policy","fx_snapshot_ref","grants_digest","scope_warnings","rounding"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/f1_balances","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_ledger_accounts(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_ledger_accounts","description":"The accounts the connection may see (with their ledger account and whether the caller may post) and the household's active income and expense categories, each expense category with its tax tag (null: none) while the tax package is on. Use the ids to classify statement lines and drafts.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.ledger.accounts","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"accounts":{"items":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"account_id":{"format":"uuid","type":"string"},"can_post":{"type":"boolean"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"institution":{"type":["string","null"]},"institution_code":{"type":["string","null"]},"kind":{"type":"string"},"label":{"type":["string","null"]},"ledger_account_id":{"format":"uuid","type":"string"},"state":{"type":"string"}},"required":["account_currency_id","ledger_account_id","currency","kind"],"type":"object"},"type":"array"},"categories":{"items":{"additionalProperties":true,"properties":{"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"kind":{"enum":["income","expense"],"type":"string"},"ledger_account_id":{"format":"uuid","type":"string"},"name_en":{"type":["string","null"]},"name_zh":{"type":["string","null"]},"tax_tag":{"type":["string","null"]}},"required":["ledger_account_id","kind","currency"],"type":"object"},"type":"array"},"tax_tags":{"items":{"additionalProperties":true,"properties":{"name_en":{"type":"string"},"name_zh":{"type":"string"},"tax_tag":{"type":"string"}},"required":["tax_tag"],"type":"object"},"type":"array"}},"required":["accounts","categories"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/ledger_accounts","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_transaction_taxpayer(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_transaction_taxpayer","description":"For whom a transaction counts in the annual tax summary and why (assigned, account owner or unassigned), its tax tags, and the household's persons (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"journal_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"pwa.transaction_taxpayer","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/transaction_taxpayer","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
