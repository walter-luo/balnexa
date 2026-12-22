-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9094_v2_tax_slip_name.sql -- BR V2.2 BR-TAX-2 (Owner decision 2026-12-22): bank income belongs to the person named on
-- the slip the bank issued; an income split waits for the Owner's explicit instruction. docs/v2/BR_TAX2_Slip_Name.md.
--   Until now RP-16 divided the taxable income of an account by its recorded tax allocation. Now the slips recorded for the
--   account and year decide first, per currency and tax character; the recorded tax allocation decides only for an
--   account-year without a slip, and it still decides returns of capital and the tax cost pools.
--   MODIFY bnx.tax_slip (9072): other_named_party_id (the second name printed on the slip), split and split_reason (the
--       Owner's instruction: one or two persons, shares that total 100). An instruction is a new row that supersedes the
--       slip with the same amounts, so the slip as issued, every earlier instruction and saved reports stay traceable.
--   NEW bnx.tax_slips_at(year, v): the current slips of a year, their named persons, their owners (the instruction, else the
--       one named person, else none) and the DUPLICATE numbering, by the version the slip was first recorded with, so an
--       amended or instructed slip never becomes the duplicate of a later copy.
--   NEW bnx.tax_slip_owners(account, year, currency, character, ledger amount, v): who the income belongs to, or why that is
--       not known: SLIP_NAMES_SEVERAL (two names, no instruction), SLIP_DIFFERENCE (separate slips of several persons that
--       do not add up to the ledger), SLIP_OVERLAP_UNKNOWN (they add up only if several forms of a person show separate income,
--       which no slip says), SLIP_CHARACTER_MISSING (the slips of several persons do not show this character).
--   MODIFY cmd_record_tax_slip (9082): other_named_party_id; the names must be the persons the slip's document was filed to
--       (SLIP_NAMES_DIFFER) and are persons; an amended slip keeps the second name and, for the same persons, the instruction; it may
--       correct the taxpayer; a slip already superseded cannot be superseded again.
--   NEW cmd_instruct_tax_slip_split (tier 3, app only): the Owner's instruction for one slip, or its withdrawal.
--   MODIFY q_rp16_tax_income (9082): the attribution above; attribution_basis per taxable row and slip (SLIP_NAME,
--       SPLIT_INSTRUCTION, RECORDED_SHARE, AWAITING_INSTRUCTION); a slip is compared with the account's income of its
--       currency less the other persons' slips of the same class, not with a recorded share; MISSING_EVIDENCE is raised for
--       an account-year without any slip.
--       Slips are told apart by the persons named, account, slip class, jurisdiction and currency. A slip that differs from the
--       ledger although it and the account's other forms together may show the whole income is OVERLAP_UNKNOWN, not a MISMATCH.
--   AI connections (BR-MEM-4). NEW bnx.ai_tax_all(actor): the reader is the app, or the connection is consented to every person
--       of the household. Any other connection reads its persons' own income and the slips that name them; nothing in its replies
--       depends on a slip that names only somebody else: no attribution basis, no comparison of a slip with the ledger (PARTIAL_SCOPE),
--       MISSING_EVIDENCE from the slips it reads, and one neutral line OUTSIDE_CONSENT per account and character for the income
--       that is not its persons' (somebody else's or not decided).
--   MODIFY bnx.snapshot_decision (9009): an AI connection reads a saved RP-16, RP-17 or RP-18 only when it saved it itself, a tax
--       report of an older definition only when it is consented to every person. MODIFY q_snapshot_status (9013), q_snapshot_list
--       (9075): NEW bnx.snapshot_reasons_for(actor, snapshot): for such a connection the coverage reason does not tell of slips.
--   MODIFY rpt_b16 (9076): RP-16 of the report catalog gives the figures of q_rp16_tax_income, income nobody is recorded for
--       included; its completeness covers the taxpayer's accounts of the whole year (NEW bnx.rpt_tax_scope).
--   MODIFY report definition: RP-16 version 3 (saved version 2 reports show DEFINITION_CHANGED). NEW bnx.rpt_b16_v2 keeps
--       version 2 as released, so a saved report recomputes to its own bytes; bnx.rpt_scope is not changed.

set role bnx_definer;

alter table bnx.tax_slip
  add column other_named_party_id uuid references bnx.party,
  add column split jsonb check (split is null or (jsonb_typeof(split) = 'array' and jsonb_array_length(split) between 1 and 2)),
  add column split_reason text check (length(split_reason) between 1 and 500),
  add constraint tax_slip_names_differ check (other_named_party_id <> taxpayer_party_id),
  add constraint tax_slip_split_reason check ((split is null) = (split_reason is null));

create function bnx.tax_slips_at(p_year int, p_v bigint)
returns table(id uuid, taxpayer_party_id uuid, other_named_party_id uuid, tax_year int, jurisdiction text, slip_type text,
              account_id uuid, currency char(3), amounts jsonb, explained jsonb, supersedes_slip_id uuid, discovery_id uuid,
              evidence_ref jsonb, split jsonb, named uuid[], owners jsonb, rn bigint, first_id uuid)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with recursive ch as (
         select x.id, x.recorded_version root_v, x.id root_id from bnx.tax_slip x
          where x.tax_year = p_year and x.supersedes_slip_id is null and x.recorded_version <= p_v
         union all
         select y.id, ch.root_v, ch.root_id from bnx.tax_slip y join ch on y.supersedes_slip_id = ch.id where y.recorded_version <= p_v),
       cur as (
         select x.*, ch.root_v, ch.root_id, array(select n from unnest(array[x.taxpayer_party_id, x.other_named_party_id]) n where n is not null order by n) nm
           from ch join bnx.tax_slip x on x.id = ch.id
          where not exists (select 1 from bnx.tax_slip y where y.supersedes_slip_id = x.id and y.recorded_version <= p_v))
  select c.id, c.taxpayer_party_id, c.other_named_party_id, c.tax_year, c.jurisdiction, c.slip_type, c.account_id, c.currency, c.amounts,
         c.explained, c.supersedes_slip_id, c.discovery_id, c.evidence_ref, c.split, c.nm,
         case when c.split is not null then c.split
              when c.other_named_party_id is null then jsonb_build_array(jsonb_build_object('party_id', c.taxpayer_party_id, 'share', '100')) end,
         row_number() over w, first_value(c.id) over w
    from cur c window w as (partition by c.nm, c.account_id, c.jurisdiction, c.slip_type, c.currency order by c.root_v, c.root_id, c.id)
$$;

-- the reader may read the tax facts of every person of the household: the app, or an AI connection consented to all of them
create function bnx.ai_tax_all(a bnx.actor) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select a.channel is distinct from 'mcp'
      or not exists (select 1 from bnx.party p where p.kind = 'person' and not p.id::text = any(coalesce(bnx.ai_subset_values(a, 'taxpayer'), '{}')))
$$;

-- who the taxable income of one account, currency and tax character of a year belongs to. {"basis", "owners": [{party_id, w}],
-- "total"} (each owner's part is w / total), or {"reason"}; "by_amount" when several persons' slip amounts decided; "named":
-- the persons on the slips. Basis RECORDED_SHARE: no slip for the account and year.
create function bnx.tax_slip_owners(p_account uuid, p_year int, p_cur text, p_ch text, p_ledger numeric, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare _all jsonb; _s jsonb; _named jsonb; _w jsonb; _total numeric; _most numeric; _by boolean := false;
begin
  select jsonb_agg(jsonb_build_object('owners', x.owners, 'split', x.split is not null, 'type', x.jurisdiction || '|' || x.slip_type,
                                      'amt', case when x.currency = p_cur then x.amounts->>p_ch end))
    into _all from bnx.tax_slips_at(p_year, p_v) x where x.account_id = p_account and x.rn = 1;
  if _all is null then return jsonb_build_object('basis', 'RECORDED_SHARE'); end if;
  select jsonb_agg(distinct n) into _named from bnx.tax_slips_at(p_year, p_v) x, unnest(x.named) n where x.account_id = p_account and x.rn = 1;
  -- the slips that show this character in this currency; none: all slips of the account and year
  select jsonb_agg(e) into _s from jsonb_array_elements(_all) e where e->>'amt' is not null;
  if exists (select 1 from jsonb_array_elements(coalesce(_s, _all)) e where jsonb_typeof(e->'owners') = 'null') then
    return jsonb_build_object('reason', 'SLIP_NAMES_SEVERAL', 'named', _named); end if;
  if (select count(distinct e->'owners') from jsonb_array_elements(coalesce(_s, _all)) e) = 1 then
    select jsonb_agg(jsonb_build_object('party_id', o->>'party_id', 'w', o->>'share')) into _w from jsonb_array_elements(coalesce(_s, _all)->0->'owners') o;
    _total := 100;
  elsif _s is null then
    return jsonb_build_object('reason', 'SLIP_CHARACTER_MISSING', 'named', _named);
  else
    -- separate slips of several persons. Two forms of a person may show the same income (a T5 and its RL3, a federal and a
    -- provincial copy) or separate income, and no slip says which: a person has at least the largest form and at most all forms
    -- together. The largest ones add up to the ledger: these are the amounts. The ledger lies between: not known
    select jsonb_agg(jsonb_build_object('party_id', z.p, 'w', z.a::text) order by z.p), sum(z.a), sum(z.b) into _w, _total, _most
      from (select y.p, max(y.a) a, sum(y.a) b
              from (select o->>'party_id' p, e->>'type' ty, sum((e->>'amt')::numeric * (o->>'share')::numeric / 100) a
                      from jsonb_array_elements(_s) e, jsonb_array_elements(e->'owners') o group by 1, 2) y group by 1) z;
    _by := true;
    if _total = 0 or bnx.r28_round(p_ledger, 4, 'HALF_EVEN') <> _total then
      return jsonb_build_object('reason', case when bnx.r28_round(p_ledger, 4, 'HALF_EVEN') > _total and bnx.r28_round(p_ledger, 4, 'HALF_EVEN') <= _most
                                               then 'SLIP_OVERLAP_UNKNOWN' else 'SLIP_DIFFERENCE' end, 'named', _named, 'by_amount', true); end if;
  end if;
  return jsonb_build_object('basis', case when exists (select 1 from jsonb_array_elements(coalesce(_s, _all)) e where (e->>'split')::boolean)
                                          then 'SPLIT_INSTRUCTION' else 'SLIP_NAME' end,
                            'owners', _w, 'total', _total::text, 'named', _named, 'by_amount', _by);
end $$;

-- cmd_record_tax_slip: the persons named on the slip
CREATE OR REPLACE FUNCTION bnx.cmd_record_tax_slip(cred jsonb, cmd jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _y int; _acc uuid; _cur char(3); _mu int; _sup bnx.tax_slip;
        _disc uuid; _k text; _x text; v bigint; nid uuid := gen_random_uuid(); _amts jsonb := '{}';
        _oth uuid; _filed uuid[]; _split jsonb;                                                          -- 9094
begin
  perform bnx.require(a, 3);
  perform bnx.cra_require('slips');                                                                                   -- 9082
  rc := bnx.idem_begin(a, 'record_tax_slip', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int; _acc := (cmd->>'account_id')::uuid;
        _disc := (cmd->>'discovery_id')::uuid; _oth := (cmd->>'other_named_party_id')::uuid;                                -- 9094
        select * into _sup from bnx.tax_slip where id = (cmd->>'supersedes_slip_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id, other_named_party_id, tax_year, account_id, discovery_id or supersedes_slip_id'); end;
  if not exists (select 1 from bnx.account x where x.id = _acc) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  _cur := cmd->>'currency';
  select minor_units into _mu from bnx.currency where code = _cur;
  if _p is null or not exists (select 1 from bnx.party where id = _p and kind = 'person') or _y is null or _y < 1990 or _y > 2100 or _mu is null
     or coalesce(cmd->>'jurisdiction', 'CA') !~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$' or coalesce(cmd->>'slip_type', '') !~ '^[A-Z0-9_]{1,40}$'
     or jsonb_typeof(cmd->'amounts') is distinct from 'object' or cmd->'amounts' = '{}'::jsonb
     or (cmd ? 'explained' and jsonb_typeof(cmd->'explained') <> 'object')
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object')
     or (_disc is not null and not exists (select 1 from bnx_doc.document_discovery where id = _disc))
     or (cmd ? 'supersedes_slip_id' and (_sup.id is null or _sup.tax_year <> _y or _sup.account_id <> _acc
                                         or _sup.slip_type <> cmd->>'slip_type')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer, tax_year, currency, jurisdiction, slip_type, amounts, explained, evidence or supersedes');
  end if;
  -- 9094: the persons named on the slip. An amended slip that does not say otherwise keeps the second name.
  if not cmd ? 'other_named_party_id' and _sup.other_named_party_id <> _p then _oth := _sup.other_named_party_id; end if;
  if _oth is not null and (_oth = _p or not exists (select 1 from bnx.party where id = _oth and kind = 'person')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'other_named_party_id'); end if;
  for _k, _x in select key, value from jsonb_each_text(cmd->'amounts') loop
    if _k not in ('interest','eligible_dividend','other_dividend','foreign_income','capital_gain_distribution','other_income',
                  'return_of_capital','withholding') or bnx.fin_dec(_x, _mu, 16) is null then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amounts: tax character and amount'); end if;
    _amts := _amts || jsonb_build_object(_k, bnx.fin_dec(_x, _mu, 16)::text);
  end loop;
  for _k, _x in select key, value from jsonb_each_text(coalesce(cmd->'explained', '{}')) loop
    if not _amts ? _k or _x not in ('issuer_timing','issuer_reclassification','ledger_correction_pending','other_documented') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'explained: a slip character and a reason code'); end if;
  end loop;
  v := bnx.next_version();
  -- 9094: after the ledger lock. One slip replaces a slip once; the names are the persons its document was filed to; one
  -- document is one slip of an account, so a second name goes on that slip and never on a second one.
  if _sup.id is not null and exists (select 1 from bnx.tax_slip y where y.supersedes_slip_id = _sup.id) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'supersedes_slip_id: already superseded'); end if;
  if _disc is not null then
    select array_agg(distinct d.taxpayer_party_id order by d.taxpayer_party_id) into _filed
      from bnx.tax_documents_at(v) d where d.discovery_id = _disc and d.hold_reason is null and d.taxpayer_party_id is not null;
    -- a document that is filed to nobody, or held for review, does not say whose income it is
    if _filed is distinct from array(select n from unnest(array[_p, _oth]) n where n is not null order by n)
       or exists (select 1 from bnx.tax_documents_at(v) d where d.discovery_id = _disc and d.hold_reason is not null)
       or exists (select 1 from bnx.tax_slips_at(_y, v) x where x.discovery_id = _disc and x.account_id = _acc and x.slip_type = cmd->>'slip_type'
                     and x.id is distinct from _sup.id and x.taxpayer_party_id <> _p) then
      perform bnx.fail('SLIP_NAMES_DIFFER', 'P0409', 'taxpayer_party_id and other_named_party_id'); end if;
  end if;
  if _sup.split is not null and _sup.taxpayer_party_id in (_p, _oth) and coalesce(_sup.other_named_party_id, _p) in (_p, _oth)
     and (_oth is null) = (_sup.other_named_party_id is null) then _split := _sup.split; end if;
  insert into bnx.tax_slip(id, taxpayer_party_id, tax_year, jurisdiction, slip_type, account_id, currency, amounts, explained,
                           supersedes_slip_id, discovery_id, evidence_ref, recorded_by, recorded_version,
                           other_named_party_id, split, split_reason)                                                     -- 9094
  values (nid, _p, _y, coalesce(cmd->>'jurisdiction', 'CA'), cmd->>'slip_type', _acc, _cur, _amts, cmd->'explained', _sup.id, _disc,
          cmd->'evidence_ref', a.member_id, v, _oth, _split, case when _split is not null then _sup.split_reason end);         -- 9094
  perform bnx.audit(a, 'record_tax_slip', jsonb_build_object('slip_id', nid, 'tax_year', _y, 'slip_type', cmd->>'slip_type'), cmd, v);
  return bnx.idem_end(a, 'record_tax_slip', cmd, jsonb_build_object('slip_id', nid, 'ledger_version', v, 'attribution_basis',         -- 9094
    case when _split is not null then 'SPLIT_INSTRUCTION' when _oth is null then 'SLIP_NAME' else 'AWAITING_INSTRUCTION' end));
end $function$;

-- The Owner's instruction for one slip: whose income it is and in which shares (one person at 100, or two persons), whatever
-- the names, the holders and the recorded tax shares say; or the withdrawal of an earlier instruction. Nothing else splits
-- slip income. The reason is kept with it (for a joint account, for example, who contributed what).
create function bnx.cmd_instruct_tax_slip_split(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _id uuid; _wd boolean; _p1 uuid; _p2 uuid; _s1 numeric; _s2 numeric; _why text;
        _split jsonb; v bigint; s bnx.tax_slip; nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 3);
  perform bnx.cra_require('slips');
  rc := bnx.idem_begin(a, 'instruct_tax_slip_split', cmd); if rc is not null then return rc; end if;
  begin _id := (cmd->>'slip_id')::uuid; _wd := coalesce((cmd->>'withdraw')::boolean, false);
        _p1 := (cmd->>'first_party_id')::uuid; _p2 := (cmd->>'second_party_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'slip_id, withdraw, first_party_id or second_party_id'); end;
  if _wd then
    if coalesce(cmd->>'first_party_id', cmd->>'second_party_id', cmd->>'first_share', cmd->>'second_share', cmd->>'reason') is not null then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'withdraw: no persons, shares or reason'); end if;
  else
    _s1 := bnx.fin_dec(cmd->>'first_share', 2, 3); _s2 := bnx.fin_dec(cmd->>'second_share', 2, 3);
    if _p1 is null or not exists (select 1 from bnx.party where id = _p1 and kind = 'person') or coalesce(_s1, 0) <= 0
       or (_p2 is null) <> (cmd->>'second_share' is null) or _p2 = _p1
       or (_p2 is not null and (not exists (select 1 from bnx.party where id = _p2 and kind = 'person') or coalesce(_s2, 0) <= 0))
       or _s1 + coalesce(_s2, 0) <> 100 then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'persons and shares: one person at 100, or two persons whose shares total 100'); end if;
    _why := bnx.gov_text(cmd->'reason', 'reason', 500, true);
    select jsonb_agg(jsonb_build_object('party_id', x.p, 'share', trim_scale(x.s)::text) order by x.p) into _split
      from (values (_p1, _s1), (_p2, _s2)) x(p, s) where x.p is not null;
  end if;
  v := bnx.next_version();
  select * into s from bnx.tax_slip where id = _id;
  if s.id is null then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if not exists (select 1 from bnx.tax_slips_at(s.tax_year, v) x where x.id = s.id and x.rn = 1) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'slip_id: superseded or a duplicate'); end if;
  if _wd and s.split is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'withdraw: no instruction'); end if;
  insert into bnx.tax_slip(id, taxpayer_party_id, other_named_party_id, tax_year, jurisdiction, slip_type, account_id, currency, amounts,
                           explained, supersedes_slip_id, discovery_id, evidence_ref, split, split_reason, recorded_by, recorded_version)
  values (nid, s.taxpayer_party_id, s.other_named_party_id, s.tax_year, s.jurisdiction, s.slip_type, s.account_id, s.currency, s.amounts,
          s.explained, s.id, s.discovery_id, s.evidence_ref, _split, _why, a.member_id, v);
  perform bnx.audit(a, 'instruct_tax_slip_split', jsonb_build_object('slip_id', nid, 'supersedes_slip_id', s.id, 'withdraw', _wd), cmd, v);
  return bnx.idem_end(a, 'instruct_tax_slip_split', cmd, jsonb_build_object('slip_id', nid, 'supersedes_slip_id', s.id, 'ledger_version', v,
    'attribution_basis', case when not _wd then 'SPLIT_INSTRUCTION' when s.other_named_party_id is null then 'SLIP_NAME' else 'AWAITING_INSTRUCTION' end));
end $$;

-- q_rp16_tax_income: income by the name on the slip or the Owner's instruction
CREATE OR REPLACE FUNCTION bnx.q_rp16_tax_income(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _y int; _d0 date; _d1 date; _rc text; _rmu int; _who uuid; vis uuid[];
        warn text[] := '{}'; _items jsonb; _slips jsonb := '[]'; s record; _chars text[]; _c text; _l numeric; _sl numeric;
        _diff jsonb; _unexpl boolean; _st text; _regime text; _out jsonb;
        _set uuid[];                                                                                    -- 9080
        _led jsonb; _peers jsonb; _sub boolean; _gross numeric; _forms jsonb; _over boolean; _ov boolean;                  -- 9094
begin
  perform bnx.require(a, 0);
  perform bnx.cra_require('slips');                                                                                   -- 9082
  v := bnx.rpt_version(q);
  begin _y := (q->>'tax_year')::int; _who := (q->>'taxpayer_party_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year or taxpayer_party_id'); end;
  if _y is null or _y < 1990 or _y > 2100 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year'); end if;
  -- 9080 (BR-MEM-4): an AI connection reads the taxpayers it was consented to, a named one only if consented
  _set := case when _who is not null then array[_who] end;                                       -- 9080
  if a.channel = 'mcp' then                                                                        -- 9080
    _set := bnx.ai_taxpayer_set(a, _who);                                                          -- 9080
    if _who is not null then _set := array[_who]; end if;                                          -- 9094: the named one only, as in the app
  end if;                                                                                          -- 9080
  -- 9094: a connection that is not consented to every person: nothing in the reply may depend on a slip in another name
  _sub := not bnx.ai_tax_all(a);
  if _sub or (a.channel = 'mcp' and _who is null) then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;
  _rc := coalesce(q->>'reporting_currency', 'CAD');
  select minor_units into _rmu from bnx.currency where code = _rc;
  if _rmu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  _d0 := make_date(_y, 1, 1); _d1 := make_date(_y, 12, 31);
  vis := array(select bnx.actor_visible_acs(a));
  if exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
              where acc.state = 'active' and not ac.id = any(vis)) then warn := array_append(warn, 'PARTIAL_SCOPE'::text); end if;

  with j as (select x.journal_id jid, bnx.effective_economic_type(x.journal_id) et, bnx.effective_posting_date(x.journal_id, v) dt
               from bnx.visible_at(v) x
              where bnx.effective_posting_date(x.journal_id, v) between _d0 and _d1 and bnx.rpt_journal_visible(a, x.journal_id)),
       acl as (select j.jid, ac.id acid, acc.kind akind from j join bnx.journal_line jl on jl.journal_id = j.jid
                 join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id join bnx.account acc on acc.id = ac.account_id
                group by 1, 2, 3),
       dd as (select x.* from bnx.investment_distribution x where x.recorded_version <= v and x.journal_id in (select jid from j)),
       dp as (select x.id, x.journal_id, l.account_currency_id acid, x.income_component
                from bnx.investment_lot_disposal x0 join bnx.investment_lot l on l.id = x0.lot_id
                cross join lateral bnx.lot_disposals_at(l.id, v) x
               where x.id = x0.id and x0.journal_id in (select jid from j) and coalesce(x.income_component, 0) > 0),
       it as (
         select j.jid, j.dt, dd.account_currency_id acid, dd.tax_character ch, dd.amount amt, dd.withholding wh, 'distribution' src, dd.id src_id
           from j join dd on dd.journal_id = j.jid
         union all
         select j.jid, j.dt, dp.acid, 'interest', dp.income_component, 0::numeric, 'disposal', dp.id from j join dp on dp.journal_id = j.jid
         union all
         select j.jid, j.dt,
                case when j.et in ('loan_principal_collected','intra_household_loan_repayment')
                     then (select (array_agg(acl.acid))[1] from acl where acl.jid = j.jid and acl.akind = 'loan_receivable' having count(*) = 1)
                     else (select (array_agg(acl.acid))[1] from acl where acl.jid = j.jid having count(*) = 1) end,
                case when j.et = 'investment_income' then 'unknown' else 'interest' end, null::numeric, 0::numeric, 'journal', j.jid
           from j where j.et in ('interest_income','investment_income','loan_principal_collected','intra_household_loan_repayment')
            and not exists (select 1 from dd where dd.journal_id = j.jid) and not exists (select 1 from dp where dp.journal_id = j.jid)),
       it2 as (select it.*, ac.account_id,
                      coalesce(ac.currency, (select min(jl.currency) from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
                                               where jl.journal_id = it.jid and la.kind = 'income')) cur
                 from it left join bnx.account_currency ac on ac.id = it.acid),
       it3 as (select it2.jid, it2.dt, it2.acid, it2.account_id, it2.ch, it2.cur, coalesce(it2.amt, bnx.journal_income_credit(it2.jid, it2.cur)) amt,
                      it2.wh, it2.src, it2.src_id, bnx.tax_regime_at(it2.account_id, it2.dt, v) regime,
                      (select sum(ow.share) from bnx.ownership_at(it2.account_id, it2.dt, v) ow where ow.kind = 'tax_allocation') alloc
                 from it2),
       cls as (select it3.*, case when it3.acid is null then 'review:INCOME_ACCOUNT_AMBIGUOUS'
                                  when it3.ch = 'unknown' then 'review:TAX_CHARACTER_UNKNOWN'
                                  when it3.regime is null then 'review:REGIME_UNKNOWN'
                                  when it3.regime <> 'taxable' then 'outside:NOT_TAXABLE_REGIME:' || it3.regime
                                  when it3.ch = 'return_of_capital' then 'roc'
                                  else 'taxable' end bucket
                 from it3 where it3.amt > 0),
       -- 9094 (BR-TAX-2): the slips of the account and year decide whose taxable income it is, per currency and character. When
       -- several persons' slip amounts decide and the reader does not see every journal of the account, nothing is decided.
       own as materialized (
         select g.account_id, g.cur, g.ch,
                case when coalesce((o.x->>'by_amount')::boolean, false)
                          and exists (select 1 from bnx.visible_at(v) x where bnx.effective_posting_date(x.journal_id, v) between _d0 and _d1
                                         and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                                                      where jl.journal_id = x.journal_id and ac.account_id = g.account_id)
                                         and not bnx.rpt_journal_visible(a, x.journal_id))
                     then jsonb_build_object('reason', 'SLIP_PARTIAL_SCOPE', 'named', o.x->'named') else o.x end x
           from (select account_id, cur, ch, sum(amt) amt from cls where bucket = 'taxable' group by 1, 2, 3) g
           cross join lateral (select bnx.tax_slip_owners(g.account_id, _y, g.cur, g.ch, g.amt, v) x) o),
       cl2 as (select cls.*, coalesce(own.x->>'basis', case when own.x is null then 'RECORDED_SHARE' end) basis, own.x->>'reason' why, own.x->'owners' owners,
                      (own.x->>'total')::numeric total, own.x->'named' named
                 from cls left join own on cls.bucket = 'taxable' and own.account_id = cls.account_id and own.cur = cls.cur and own.ch = cls.ch),
       r as (select cls.bucket, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, (o->>'party_id')::uuid party_id,
                    cls.amt * (o->>'w')::numeric / cls.total amt, cls.wh * (o->>'w')::numeric / cls.total wh, cls.src, cls.src_id, cls.basis, cls.named
               from cl2 cls cross join lateral jsonb_array_elements(cls.owners) o
              where cls.bucket = 'taxable' and (o->>'w')::numeric > 0
             union all
             select 'unresolved:' || cls.why, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, null, cls.amt, cls.wh, cls.src, cls.src_id,
                    null, cls.named from cl2 cls where cls.why is not null
             union all                                                                             -- 9094 end; RECORDED_SHARE as before
             select cls.bucket, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, o.party_id, cls.amt * o.share / 100 amt,
                    cls.wh * o.share / 100 wh, cls.src, cls.src_id, cls.basis, null
               from cl2 cls join lateral (select ow.party_id, ow.share from bnx.ownership_at(cls.account_id, cls.dt, v) ow
                                       where ow.kind = 'tax_allocation') o on true
              where cls.bucket in ('taxable','roc') and cls.basis = 'RECORDED_SHARE'
             union all
             select case when cls.alloc is null then 'unresolved:TAX_ALLOCATION_UNKNOWN' else 'unresolved:UNALLOCATED_SHARE' end, cls.jid, cls.dt,
                    cls.acid, cls.account_id, cls.ch, cls.cur, null, cls.amt * (100 - coalesce(cls.alloc, 0)) / 100,
                    cls.wh * (100 - coalesce(cls.alloc, 0)) / 100, cls.src, cls.src_id, null, null
               from cl2 cls where cls.bucket in ('taxable','roc') and cls.basis = 'RECORDED_SHARE' and coalesce(cls.alloc, 0) < 100
             union all
             select cls.bucket, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, null, cls.amt, cls.wh, cls.src, cls.src_id, null, null
               from cls where cls.bucket not in ('taxable','roc')),
       -- 9094: for such a connection, per account, currency and character: its persons' own part, and the rest in one neutral line
       -- when the account concerns them (own income, a recorded tax share of theirs or of nobody at a date, a slip that names them)
       sb as (select c.*, coalesce((select sum(r.amt) from r where r.bucket = 'taxable' and r.src = c.src and r.src_id = c.src_id
                                       and r.ch = c.ch and r.party_id = any(_set)), 0) mine
                from cls c where _sub and c.bucket = 'taxable'),
       sg as (select account_id, cur, ch from sb group by 1, 2, 3
              having sum(amt) > sum(mine)
                 and (sum(mine) > 0
                      or bool_or(exists (select 1 from bnx.ownership_at(sb.account_id, sb.dt, v) ow where ow.kind = 'tax_allocation' and ow.party_id = any(_set))
                                 or not exists (select 1 from bnx.ownership_at(sb.account_id, sb.dt, v) ow where ow.kind = 'tax_allocation'))
                      or exists (select 1 from bnx.tax_slips_at(_y, v) x where x.account_id = sb.account_id and x.named && _set))),
       r2 as (select r.* from r where not _sub or not (r.bucket like 'unresolved:%' and r.ch <> 'return_of_capital')
              union all
              select 'unresolved:OUTSIDE_CONSENT', sb.jid, sb.dt, sb.acid, sb.account_id, sb.ch, sb.cur, null, sb.amt - sb.mine, 0, sb.src, sb.src_id, null, null
                from sb join sg on sg.account_id = sb.account_id and sg.cur = sb.cur and sg.ch = sb.ch)
  select coalesce(jsonb_agg(jsonb_build_object('bucket', r.bucket, 'jid', r.jid, 'dt', r.dt, 'acid', r.acid, 'account_id', r.account_id,
                  'ch', r.ch, 'cur', r.cur, 'party_id', r.party_id, 'amt', r.amt, 'wh', r.wh, 'src', r.src, 'src_id', r.src_id,
                  'basis', case when not _sub then r.basis end,                                                      -- 9094
                  'rate', f.x->>'rate', 'rq', f.x->>'quality',
                  'conv', bnx.fx_convert(r.amt, (f.x->>'rate')::numeric, _rc), 'conv_wh', bnx.fx_convert(r.wh, (f.x->>'rate')::numeric, _rc))), '[]'),
         -- 9094: the account's own income of the year, whoever it belongs to: what a slip is compared with
         (select coalesce(jsonb_agg(jsonb_build_object('account_id', l.account_id, 'cur', l.cur, 'ch', l.ch, 'amt', l.amt, 'wh', l.wh)), '[]')
            from (select account_id, cur, case when bucket = 'roc' then 'return_of_capital' else ch end ch, sum(amt) amt,
                         sum(case when bucket = 'taxable' then wh else 0 end) wh
                    from cls where bucket in ('taxable','roc') group by 1, 2, 3) l)
    into _items, _led
    from r2 r cross join lateral (select bnx.fx_basis_at(r.cur, _rc, r.dt, v, 'tax') x) f             -- 9094: r2
   where _set is null or r.party_id = any(_set) or r.bucket = 'unresolved:OUTSIDE_CONSENT'          -- 9080, 9094
      or (r.party_id is null and r.named is not null                                              -- 9094
          and exists (select 1 from jsonb_array_elements_text(r.named) n where n::uuid = any(_set)))  -- 9094
      or (r.party_id is null and r.named is null and (r.account_id is null                        -- 9094
          or exists (select 1 from bnx.ownership_at(r.account_id, r.dt, v) ow where ow.kind = 'tax_allocation' and ow.party_id = any(_set))  -- 9080
          or not exists (select 1 from bnx.ownership_at(r.account_id, r.dt, v) ow where ow.kind = 'tax_allocation')));

  if exists (select 1 from jsonb_array_elements(_items) e where e->>'rate' is null and e->>'bucket' = 'taxable') then
    warn := array_append(warn, 'FX_MISSING'::text); end if;
  if exists (select 1 from jsonb_array_elements(_items) e where e->>'bucket' like 'review:%') then warn := array_append(warn, 'REVIEW_REQUIRED'::text); end if;
  if exists (select 1 from jsonb_array_elements(_items) e where e->>'bucket' like 'unresolved:%' and e->>'bucket' <> 'unresolved:OUTSIDE_CONSENT') then
    warn := array_append(warn, 'ATTRIBUTION_UNRESOLVED'::text); end if;
  if exists (select 1 from jsonb_array_elements(_items) e where e->>'bucket' = 'unresolved:OUTSIDE_CONSENT') then
    warn := array_append(warn, 'INCOME_OUTSIDE_CONSENT'::text); end if;                                         -- 9094

  -- slips of the year on fully visible accounts: the first slip of a taxpayer, account and type is reconciled, a later
  -- one that does not supersede it is a DUPLICATE; amended slips replace the slip they supersede
  for s in
    select sl.* from bnx.tax_slips_at(_y, v) sl                                                          -- 9094
     where not exists (select 1 from bnx.account_currency ac where ac.account_id = sl.account_id and not ac.id = any(vis))
       -- a connection not consented to every person reads the slip of a person named on it only: income a split gives to somebody
       -- else is that person's taxable income, the slip itself is not theirs
       and (_set is null or sl.named && _set or (not _sub
            and exists (select 1 from jsonb_array_elements(sl.split) o where (o->>'party_id')::uuid = any(_set))))
    order by sl.named, sl.account_id, sl.slip_type, sl.jurisdiction, sl.currency, sl.rn
  loop
    -- 9094: such a connection reads only the names it was consented to
    if _sub then
      s.named := array(select n from unnest(s.named) n where n = any(_set));
      if not s.taxpayer_party_id = any(_set) then s.taxpayer_party_id := s.named[1]; end if;
    end if;
    if s.rn > 1 then
      _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                  'slip_type', s.slip_type, 'jurisdiction', s.jurisdiction, 'currency', s.currency, 'status', 'DUPLICATE', 'duplicate_of', s.first_id, 'differences', '[]'::jsonb));
      continue;
    end if;
    _regime := bnx.tax_regime_at(s.account_id, _d1, v);
    -- a journal of the year on this account that the actor cannot see whole: no comparison on a partial ledger
    if exists (select 1 from bnx.visible_at(v) x where bnx.effective_posting_date(x.journal_id, v) between _d0 and _d1
                  and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                               where jl.journal_id = x.journal_id and ac.account_id = s.account_id)
                  and not bnx.rpt_journal_visible(a, x.journal_id)) then
      _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                  'slip_type', s.slip_type, 'jurisdiction', s.jurisdiction, 'currency', s.currency, 'status', 'PARTIAL_SCOPE', 'differences', '[]'::jsonb));
      continue;
    end if;
    _diff := '[]'; _unexpl := false; _over := false;
    if not _sub then                                                                                                     -- 9094
      -- 9094: the slip is compared with the account's income of its currency less the other slips of the same class
      select coalesce(jsonb_agg(jsonb_build_object('form', x.jurisdiction || '|' || x.slip_type, 'amounts', x.amounts)), '[]') into _peers
        from bnx.tax_slips_at(_y, v) x where x.rn = 1 and x.account_id = s.account_id and x.currency = s.currency;
      _chars := array(select distinct k from (select jsonb_object_keys(s.amounts) k
                                               union select e->>'ch' from jsonb_array_elements(_led) e
                                                where (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency
                                               union select 'withholding' from jsonb_array_elements(_led) e
                                                where (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency and (e->>'wh')::numeric > 0) z order by 1);
      foreach _c in array _chars loop
        select bnx.r28_round(coalesce(sum(case when _c = 'withholding' then (e->>'wh')::numeric when e->>'ch' = _c then (e->>'amt')::numeric else 0 end), 0), 4, 'HALF_EVEN')
          into _gross from jsonb_array_elements(_led) e where (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency;
        -- each form's total of the character on this account
        select coalesce(jsonb_object_agg(z.form, z.t), '{}') into _forms
          from (select e->>'form' form, sum((e->'amounts'->>_c)::numeric) t from jsonb_array_elements(_peers) e where e->'amounts' ? _c group by 1) z;
        _sl := coalesce((s.amounts->>_c)::numeric, 0);
        _l := _gross - coalesce((_forms->>(s.jurisdiction || '|' || s.slip_type))::numeric, 0) + _sl;
        if _l <> _sl then
          -- no form shows the whole income and all of them together may: whether they overlap is not known
          select s.amounts ? _c and coalesce(max(z.value::numeric) < _gross and sum(z.value::numeric) >= _gross, false) into _ov from jsonb_each_text(_forms) z;
          _diff := _diff || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('tax_character', _c, 'ledger', bnx.fin_money(_l, 4),
                     'slip', bnx.fin_money(_sl, 4), 'explained', s.explained->>_c, 'overlap', case when _ov then 'UNKNOWN' end)));
          if coalesce(s.explained ? _c, false) then null; elsif _ov then _over := true; else _unexpl := true; end if;
        end if;
      end loop;
    end if;
    _st := case when _regime is not null and _regime <> 'taxable' then 'NOT_APPLICABLE'
                when s.discovery_id is null and s.evidence_ref is null then 'UNVERIFIED'
                when _sub then 'PARTIAL_SCOPE'                                                                       -- 9094
                when _diff = '[]'::jsonb then 'MATCHED' when _unexpl then 'MISMATCH' when _over then 'OVERLAP_UNKNOWN' else 'EXPLAINED_DIFFERENCE' end;
    _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                'slip_type', s.slip_type, 'jurisdiction', s.jurisdiction, 'currency', s.currency, 'status', _st, 'differences', _diff, 'supersedes_slip_id', s.supersedes_slip_id,
                'named_party_ids', to_jsonb(s.named), 'attribution_basis',                                                     -- 9094
                case when s.split is not null then 'SPLIT_INSTRUCTION' when s.owners is null then 'AWAITING_INSTRUCTION' else 'SLIP_NAME' end,
                'split', (select jsonb_agg(o) from jsonb_array_elements(s.split) o where not _sub or (o->>'party_id')::uuid = any(_set))));
  end loop;
  -- expected but missing: taxable income of a taxpayer on an account with no slip of the year (no threshold assumed); 9094: a
  -- slip in any name is the account's slip, since its name or the Owner's instruction decided the taxpayer
  select _slips || coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', m.party_id, 'account_id', m.account_id, 'currency', m.cur,
                  'status', 'MISSING_EVIDENCE', 'ledger_income', bnx.fin_money(m.amt, 4), 'differences', '[]'::jsonb)
                  order by m.party_id, m.account_id, m.cur), '[]')
    into _slips
    from (select (e->>'party_id')::uuid party_id, (e->>'account_id')::uuid account_id, e->>'cur' cur, sum((e->>'amt')::numeric) amt
            from jsonb_array_elements(_items) e where e->>'bucket' = 'taxable' group by 1, 2, 3) m
   where not exists (select 1 from bnx.tax_slips_at(_y, v) x where x.account_id = m.account_id and (not _sub or x.named && _set));
  if exists (select 1 from jsonb_array_elements(_slips) e where e->>'status' in ('MISSING_EVIDENCE','MISMATCH','OVERLAP_UNKNOWN','DUPLICATE','UNVERIFIED')) then
    warn := array_append(warn, 'SLIP_RECONCILIATION_OPEN'::text); end if;

  with it as (select * from jsonb_to_recordset(_items) as x(bucket text, jid uuid, dt date, acid uuid, account_id uuid, ch text, cur text,
                                                             party_id uuid, amt numeric, wh numeric, src text, basis text, src_id uuid, rate text, rq text,
                                                             conv numeric, conv_wh numeric))
  select jsonb_build_object(
    'taxable', (select coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', t.party_id, 'account_currency_id', t.acid, 'currency', t.cur,
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4), 'withholding', bnx.fin_money(t.wh, 4),
                     'amount_reporting', bnx.fin_money(t.conv, _rmu), 'withholding_reporting', bnx.fin_money(t.conv_wh, _rmu),
                     'fx_basis', 'tax', 'fx_quality', t.rq, 'attribution_basis', t.basis,
                     -- 9094: all journals of the account's character for such a connection: which are its persons' tells how it was decided
                     'journal_ids', case when _sub then (select jsonb_agg(distinct i.jid) from it i where i.acid = t.acid and i.ch = t.ch
                                                            and (i.bucket = 'taxable' or i.bucket = 'unresolved:OUTSIDE_CONSENT')) else t.jids end) order by t.party_id, t.acid, t.ch), '[]')
                  from (select party_id, acid, cur, ch, sum(amt) amt, sum(wh) wh, min(basis) basis,
                               case when bool_and(conv is not null) then sum(conv) end conv, case when bool_and(conv is not null) then sum(conv_wh) end conv_wh,
                               case when bool_or(rate is null) then 'MISSING' else min(rq) end rq, jsonb_agg(distinct jid) jids
                          from it where bucket = 'taxable' group by 1, 2, 3, 4) t),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', t.party_id, 'tax_character', t.ch,
                     'amount_reporting', bnx.fin_money(t.conv, _rmu), 'withholding_reporting', bnx.fin_money(t.conv_wh, _rmu)) order by t.party_id, t.ch), '[]')
                 from (select party_id, ch, case when bool_and(conv is not null) then sum(conv) end conv,
                              case when bool_and(conv is not null) then sum(conv_wh) end conv_wh
                         from it where bucket = 'taxable' group by 1, 2) t),
    'return_of_capital', (select coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', t.party_id, 'account_currency_id', t.acid,
                     'currency', t.cur, 'amount', bnx.fin_money(t.amt, 4), 'distribution_ids', t.ids) order by t.party_id, t.acid), '[]')
                 from (select party_id, acid, cur, sum(amt) amt, jsonb_agg(src_id order by dt, src_id) ids from it where bucket = 'roc' group by 1, 2, 3) t),
    'outside', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', t.acid, 'currency', t.cur, 'reason', t.reason,
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4)) order by t.acid, t.ch), '[]')
                 from (select acid, cur, substr(bucket, 9) reason, ch, sum(amt) amt from it where bucket like 'outside:%' group by 1, 2, 3, 4) t),
    'review', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', t.acid, 'currency', t.cur, 'reason', substr(t.bucket, 8),
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4), 'journal_id', t.jid, 'source', t.src)
                     order by t.dt, t.jid, t.ch), '[]')
                 from it t where t.bucket like 'review:%'),
    'unresolved', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', t.acid, 'currency', t.cur, 'reason', t.reason,
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4)) order by t.acid, t.reason, t.ch), '[]')
                 from (select acid, cur, substr(bucket, 12) reason, ch, sum(amt) amt from it where bucket like 'unresolved:%' group by 1, 2, 3, 4) t),
    'evidence_refs', (select coalesce(jsonb_agg(distinct jsonb_build_object('journal_id', jid)), '[]') from it))
    into _out;
  return bnx.rpt_envelope(a, v, _d1, _rc, warn) || jsonb_build_object('report', 'RP-16', 'tax_year', _y, 'period',
           jsonb_build_object('date_from', _d0, 'date_to', _d1), 'taxpayer_party_id', _who, 'jurisdiction_basis', 'calendar tax year',
           'basis', 'ledger income by the name on the slip or the recorded split, and regime; slips reconciled, never added', 'slips', _slips) || _out;
end $function$;

-- ---------- NEW bnx.rpt_tax_scope: the accounts of a scope that concern a taxpayer in a year ----------
-- a tax share recorded for them on any day of the year, or a slip of the year that names them or gives them a share
-- (p_split false, for an AI connection not consented to every person: only slips that name them)
create function bnx.rpt_tax_scope(p_sc uuid[], p_tp uuid, p_year int, p_v bigint, p_split boolean) returns uuid[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with s as (select distinct t.account_id from bnx.tax_slips_at(p_year, p_v) t
              where p_tp = any(t.named) or p_split and exists (select 1 from jsonb_array_elements(t.split) o where (o->>'party_id')::uuid = p_tp))
  select coalesce(array_agg(ac.id order by ac.id), '{}')
    from unnest(p_sc) x join bnx.account_currency ac on ac.id = x
   where ac.account_id in (select s.account_id from s)
      or exists (select 1 from (select make_date(p_year, 1, 1) d union
                                select e.effective_from from bnx.account_ownership_event e
                                 where e.account_id = ac.account_id and e.kind = 'tax_allocation' and e.recorded_version <= p_v
                                   and e.effective_from between make_date(p_year, 1, 1) and make_date(p_year, 12, 31)) z
                   cross join lateral bnx.ownership_at(ac.account_id, z.d, p_v) o
                  where o.kind = 'tax_allocation' and o.party_id = p_tp and o.share > 0)
$$;

-- ---------- RP-16 in the catalog ----------
-- Definition version 2 as released (9076), with the tax income query of 9082 (bnx.rpt_rp16_income_v2): for saved reports.
create function bnx.rpt_b16_v2(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; d date := (p->>'d1')::date; r jsonb; rows jsonb; slips jsonb;
begin
  r := bnx.rpt_call('bnx.rpt_rp16_income_v2', cred, jsonb_build_object('tax_year', (p->>'tax_year')::int, 'taxpayer_party_id', p->>'taxpayer',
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

-- MODIFY bnx.rpt_b16 (9076). Version 3 is the tax income query over every account in the filters, so it gives the same figures:
-- the recorded tax share of each item's own date counts, not the one on 31 December, and income nobody is recorded for is listed
-- as unresolved. The completeness covers the taxpayer's accounts of the year and every account in the report.
create or replace function bnx.rpt_b16(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare lang text := p->>'lang'; d date := (p->>'d1')::date; ty int := (p->>'tax_year')::int; r jsonb; rows jsonb; slips jsonb; wsc uuid[]; acs uuid[];
begin
  if coalesce((p->>'def_version')::int, 1) < 3 then return bnx.rpt_b16_v2(a, cred, p, sc, vis, v); end if;
  wsc := bnx.rpt_scope(vis, coalesce(p->'account_filters', '{}'), d, v);
  r := bnx.rpt_call('bnx.q_rp16_tax_income', cred, jsonb_build_object('tax_year', ty, 'taxpayer_party_id', p->>'taxpayer',
         'reporting_currency', coalesce(p->>'rc', 'CAD'), 'ledger_version', v), wsc);
  acs := array(select x from unnest(bnx.rpt_tax_scope(wsc, (p->>'taxpayer')::uuid, ty, v, bnx.ai_tax_all(a))) x
               union
               select (e->>'account_currency_id')::uuid
                 from jsonb_array_elements((r->'taxable') || (r->'return_of_capital') || (r->'outside') || (r->'review') || (r->'unresolved')) e
                where e->>'account_currency_id' is not null
               order by 1);
  select coalesce(jsonb_agg(bnx.rpt_acmeta((e->>'account_currency_id')::uuid, lang, d, v) || e || jsonb_build_object(
           'key', concat_ws('|', 'income', e->>'account_currency_id', e->>'tax_character'), 'row_kind', 'income',
           'drill', jsonb_build_object('journals', coalesce(e->'journal_ids', '[]'), 'any_taxpayer', true))
           order by e->>'currency', e->>'account_currency_id', e->>'tax_character'), '[]') into rows from jsonb_array_elements(r->'taxable') e;
  select coalesce(jsonb_agg(e || jsonb_build_object('key', concat_ws('|', 'slip', e->>'slip_type', coalesce(e->>'slip_id', e->>'account_id', ''),
           e->>'status'), 'row_kind', 'slip') order by e->>'slip_type', e->>'status', coalesce(e->>'slip_id', e->>'account_id', '')), '[]')
    into slips from jsonb_array_elements(r->'slips') e;
  return jsonb_build_object('rows', rows || slips, 'totals', r->'totals',
    'extras', jsonb_strip_nulls(jsonb_build_object('return_of_capital', r->'return_of_capital', 'outside', r->'outside', 'review', r->'review',
                'unresolved', r->'unresolved', 'period', r->'period')),
    'quality', '[]'::jsonb,
    'flags', coalesce((select jsonb_agg(w) from jsonb_array_elements_text(r->'scope_warnings') w where w <> 'PARTIAL_SCOPE'), '[]'),
    'acs', to_jsonb(acs), 'scope', to_jsonb(acs),
    'reporting', jsonb_build_object('currency', r->>'reporting_currency'),
    'basis', r->>'basis');
end $$;

-- ---------- saved reports and AI connections (BR-MEM-4) ----------
create or replace function bnx.snapshot_decision(a bnx.actor, p_snapshot uuid) returns text
language plpgsql stable set search_path = pg_catalog, pg_temp as $$
declare s bnx.report_snapshot; vis uuid[]; c record;
begin
  select * into s from bnx.report_snapshot where id = p_snapshot;
  if s.id is null or s.projection_actor is distinct from a.member_id then return 'NOT_AVAILABLE'; end if;
  if a.channel = 'mcp' and s.projection_connection_id is not null and s.projection_connection_id <> a.connection_id then
    return 'NOT_AVAILABLE';
  end if;
  -- 9094: a tax report shows what its reader was consented to when it was saved: the app's is the household's. RP-18 lists the
  -- saved reports themselves. A tax report of an older definition followed other rules of consent.
  if a.channel = 'mcp' and s.report_code in ('RP-16', 'RP-17', 'RP-18') then
    if s.projection_connection_id is distinct from a.connection_id then return 'NOT_AVAILABLE'; end if;
    if s.report_code <> 'RP-18' and not bnx.ai_tax_all(a)
       and split_part(s.report_definition_version, '/', 2)::int < (case s.report_code when 'RP-16' then 3 else 2 end) then return 'NOT_AVAILABLE'; end if;
  end if;
  if not exists (select 1 from bnx.member m where m.id = a.member_id and m.state = 'active') then return 'ACCESS_REVOKED'; end if;
  if a.channel = 'mcp' then
    select * into c from bnx.ai_connection where id = a.connection_id;
    if c.id is null or c.revoked_at is not null
       or not (case when c.legacy then 'read' = any(c.scopes) else c.scopes && array['reports.read','finance.read'] end) then
      return 'ACCESS_REVOKED';
    end if;
    if c.legacy and s.report_code not in ('R-BAL','F1') then return 'NOT_AVAILABLE'; end if;
  end if;
  vis := array(select bnx.actor_visible_acs(a));
  if s.projection_requested_acs is null or not (s.projection_requested_acs <@ vis)
     or not (s.projection_account_currency_ids <@ vis) then
    return 'ACCESS_REVOKED';
  end if;
  return 'ok';
end $$;

-- why a saved report is stale, for this reader. A later tax slip is a coverage reason of every report that covers its account
-- (9075); a connection not consented to every person is not told of it: its tax reports are marked after any later record
-- (over-marking is allowed), the other reports, which no slip changes, only for a statement.
create function bnx.snapshot_reasons_for(a bnx.actor, s bnx.report_snapshot) returns text[]
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare why text[] := bnx.snapshot_status_reasons(s); sr bnx.report_snapshot_result; vnow bigint;
begin
  if bnx.ai_tax_all(a) then return why; end if;
  why := array_remove(why, 'COVERAGE_CHANGED');
  select * into sr from bnx.report_snapshot_result where snapshot_id = s.id;
  if sr.snapshot_id is null or not 'coverage' = any(sr.depends_on) then return why; end if;
  select version into vnow from bnx.ledger_state;
  if (s.report_code in ('RP-16', 'RP-17') and vnow > s.ledger_version)
     or exists (select 1 from bnx.statement_period_at(vnow) sp where sp.account_currency_id = any(s.projection_account_currency_ids)
                   and sp.last_event_version > s.ledger_version
                   and sp.period_start <= coalesce((sr.result->>'as_of')::date, (s.filters->>'as_of')::date)) then
    why := array_append(why, 'COVERAGE_CHANGED'); end if;
  return why;
end $$;

create or replace function bnx.q_snapshot_status(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); sid uuid; dec text; s bnx.report_snapshot; why text[];
begin
  perform bnx.require(a, 0);
  begin sid := (q->>'snapshot_id')::uuid; exception when others then sid := null; end;
  dec := bnx.snapshot_decision(a, sid);
  if dec = 'NOT_AVAILABLE' then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if dec = 'ACCESS_REVOKED' then
    return jsonb_build_object('snapshot_id', sid, 'status', 'ACCESS_REVOKED');                -- nothing else is disclosed
  end if;
  select * into s from bnx.report_snapshot where id = sid;
  why := bnx.snapshot_reasons_for(a, s);                                                                                -- 9094
  return jsonb_build_object('snapshot_id', sid, 'status', case when cardinality(why) = 0 then 'CURRENT' else 'STALE' end, 'reasons', to_jsonb(why),
    'ledger_version', s.ledger_version, 'current_ledger_version', (select version from bnx.ledger_state),
    'definition_version', s.report_definition_version);
end $$;

create or replace function bnx.q_snapshot_list(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 0);
  return jsonb_build_object('snapshots', coalesce((select jsonb_agg(
           case when bnx.snapshot_decision(a, s.id) = 'ACCESS_REVOKED' then jsonb_build_object('snapshot_id', s.id, 'status', 'ACCESS_REVOKED')   -- 9075
                else jsonb_build_object('snapshot_id', s.id, 'report_code', s.report_code,
                       'definition_version', s.report_definition_version, 'ledger_version', s.ledger_version, 'as_of', s.filters->>'as_of',
                       'status', case when cardinality(bnx.snapshot_reasons_for(a, s)) = 0 then 'CURRENT' else 'STALE' end) end                  -- 9094
           order by s.created_at, s.id)
      from bnx.report_snapshot s where bnx.snapshot_decision(a, s.id) <> 'NOT_AVAILABLE'
       and (q->>'report_code' is null or (s.report_code = q->>'report_code' and bnx.snapshot_decision(a, s.id) = 'ok'))), '[]'));
end $$;

insert into bnx.function_scope(function_name, scope, legacy_read, legacy_propose, needs_ac_subset, note) values
 ('cmd_instruct_tax_slip_split', null, false, false, false, 'app only (tier 3)');

insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk)
  select report_id, 3, query_function, parameters_schema, crosswalk from bnx.report_definition where report_id = 'RP-16' and version = 2;
insert into bnx.report_definition_dependency
  select report_id, 3, depends_on from bnx.report_definition_dependency where report_id = 'RP-16' and version = 2;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_instruct_tax_slip_split(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_instruct_tax_slip_split","description":"The Owner's instruction for one tax slip (BR-TAX-2): whose income it is and in which shares, one person at 100 or two persons whose shares total 100, with the reason; withdraw true ends an earlier instruction. Without it nothing on a slip is split (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"first_party_id":{"format":"uuid","type":"string"},"first_share":{},"reason":{},"second_party_id":{"format":"uuid","type":"string"},"second_share":{},"slip_id":{"format":"uuid","type":"string"},"withdraw":{"enum":[true,false,"true","false"],"type":["boolean","string"]}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.slips"],"name":"pwa.instruct_tax_slip_split","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/instruct_tax_slip_split","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_tax_slip(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_tax_slip","description":"Record a tax slip as issued: the income of the account and year belongs to the person named on it. When two persons are named, give the second as other_named_party_id: the income then waits for the Owner's split instruction (cmd_instruct_tax_slip_split). The names must be the persons the slip's document was filed to (SLIP_NAMES_DIFFER) (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"amounts":{},"currency":{},"discovery_id":{"format":"uuid","type":"string"},"evidence_ref":{},"explained":{},"jurisdiction":{},"other_named_party_id":{"format":"uuid","type":"string"},"slip_type":{},"supersedes_slip_id":{"format":"uuid","type":"string"},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.slips"],"name":"pwa.record_tax_slip","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_tax_slip","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
