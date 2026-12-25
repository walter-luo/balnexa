-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9114_v2_member_own_records.sql -- CR-FAM: members do their own tax slips, tax documents, mail reading and side of a transfer (BR V2.3, BR-MEM-1)
-- NEW actor_can_post_account, own_account_or_fail, own_person_or_fail, mail_box, q_transfer_sides, cmd_match_transfer_sides
-- MODIFY (create or replace; changed lines are marked 9114)
--   cmd_record_tax_slip, cmd_file_tax_document, cmd_create_tax_package, cmd_record_party_alias, cmd_record_tax_regime,
--   cmd_set_opening, q_tax_documents, mail_read_of, cmd_mail_read_start, cmd_mail_record_message, cmd_mail_record_page,
--   cmd_open_unresolved, clearing_item_exposure

set role bnx_definer;

-- ---------------------------------------------------------------------------------------------------- whose is it
create or replace function bnx.actor_can_post_account(a bnx.actor, p_acc uuid) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select exists (select 1 from bnx.account_currency ac where ac.account_id = p_acc and bnx.actor_can_post(a, ac.id)) $$;

-- a member's tax and account records: on an account they may post to. What they cannot see does not exist for them
create or replace function bnx.own_account_or_fail(a bnx.actor, p_acc uuid) returns void
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not bnx.actor_limited(a) then return; end if;
  if not exists (select 1 from bnx.account_currency ac where ac.account_id = p_acc and ac.id in (select bnx.actor_visible_acs(a))) then
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if not bnx.actor_can_post_account(a, p_acc) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
end $$;

-- a member's own name; a Standard (Canada) member keeps to Canadian tax (BR-MEM-3)
create or replace function bnx.own_person_or_fail(a bnx.actor, p_party uuid, p_jurisdiction text) returns void
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not bnx.actor_limited(a) then return; end if;
  if p_party is null or not p_party in (select bnx.actor_own_persons(a)) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if coalesce(p_jurisdiction, 'CA') !~ '^CA(-|$)' and not bnx.account_type_allows(a.member_id, 'FOREIGN', array['CAD']) then
    perform bnx.fail('ACCOUNT_TYPE_STANDARD', 'P0422', 'Standard (Canada): Canadian tax only; the Owner can change the account type'); end if;
end $$;

-- a mailbox label is chosen by the person who reads: two members may use the same one without meeting each other's messages
create or replace function bnx.mail_box(r bnx.mail_read) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.mailbox_ref || case when exists (select 1 from bnx.member m where m.id = r.started_by and m.role in ('owner', 'admin'))
                               then '' else '/' || r.started_by end $$;

create or replace function bnx.cmd_record_tax_slip(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _y int; _acc uuid; _cur char(3); _mu int; _sup bnx.tax_slip;
        _disc uuid; _k text; _x text; v bigint; nid uuid := gen_random_uuid(); _amts jsonb := '{}';
        _oth uuid; _filed uuid[]; _split jsonb;                                                          -- 9094
begin
  perform bnx.require(a, 2);                                                                       -- 9114: a member, for the own name
  perform bnx.cra_require('slips');                                                                                   -- 9082
  rc := bnx.idem_begin(a, 'record_tax_slip', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int; _acc := (cmd->>'account_id')::uuid;
        _disc := (cmd->>'discovery_id')::uuid; _oth := (cmd->>'other_named_party_id')::uuid;                                -- 9094
        select * into _sup from bnx.tax_slip where id = (cmd->>'supersedes_slip_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id, other_named_party_id, tax_year, account_id, discovery_id or supersedes_slip_id'); end;
  if not exists (select 1 from bnx.account x where x.id = _acc) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if bnx.actor_limited(a) then                                                                                       -- 9114 (BR-MEM-1)
    perform bnx.own_account_or_fail(a, _acc);
    -- the slip carries the member's own name; a second name is somebody they already see on their accounts
    perform bnx.own_person_or_fail(a, case when _oth in (select bnx.actor_own_persons(a)) then _oth else _p end, cmd->>'jurisdiction');
    if exists (select 1 from unnest(array[_p, _oth]) n where n is not null and not n in (select bnx.actor_persons(a))) then
      perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
    if cmd->>'supersedes_slip_id' is not null
       and not exists (select 1 from bnx.actor_own_persons(a) o where o in (_sup.taxpayer_party_id, _sup.other_named_party_id)) then
      perform bnx.fail('NOT_FOUND', 'P0404'); end if;
    if _disc is not null and not exists (select 1 from bnx.tax_document d where d.discovery_id = _disc
                                          and d.taxpayer_party_id in (select bnx.actor_own_persons(a))) then
      perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  end if;                                                                                                            -- 9114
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
end $$;

create or replace function bnx.cmd_file_tax_document(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; r jsonb; _disc uuid; _p uuid; _y int; _iss date; _inst uuid; _acc uuid;
        _rev uuid; _sup uuid; _names text[];
begin
  perform bnx.require(a, 2);                                                                       -- 9114: a member, for the own name
  perform bnx.cra_require('tax_package');                                                                             -- 9082
  rc := bnx.idem_begin(a, 'file_tax_document', cmd); if rc is not null then return rc; end if;
  begin _disc := (cmd->>'discovery_id')::uuid; _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int;
        _iss := (cmd->>'issued_on')::date; _inst := (cmd->>'issuer_institution_id')::uuid; _acc := (cmd->>'account_id')::uuid;
        _rev := (cmd->>'revision_of')::uuid; _sup := (cmd->>'supersedes_id')::uuid;
        if cmd ? 'printed_names' then                                                                                   -- 9074
          if jsonb_typeof(cmd->'printed_names') <> 'array'
             or exists (select 1 from jsonb_array_elements(cmd->'printed_names') e where jsonb_typeof(e) <> 'string') then
            raise exception 'printed_names'; end if;
          _names := array(select e from jsonb_array_elements_text(cmd->'printed_names') e);
        end if;
        if (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object') or (cmd ? 'amount' and jsonb_typeof(cmd->'amount') <> 'string')
           or (cmd ? 'issuer_name' and jsonb_typeof(cmd->'issuer_name') <> 'string') then raise exception 'types'; end if;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ids, tax_year, issued_on, printed_names or amount'); end;
  if bnx.actor_limited(a) then                                                                                       -- 9114 (BR-MEM-1)
    -- by name only the Owner files: a printed name could be another person's
    perform bnx.own_person_or_fail(a, _p, cmd->>'jurisdiction');
    if _acc is not null then perform bnx.own_account_or_fail(a, _acc); end if;
    if _disc is not null and not exists (select 1 from bnx.tax_document d where d.discovery_id = _disc
                                          and d.taxpayer_party_id in (select bnx.actor_own_persons(a)))
       or exists (select 1 from unnest(array[_rev, _sup]) x where x is not null and not exists (select 1 from bnx.tax_document d
                     where d.id = x and d.taxpayer_party_id in (select bnx.actor_own_persons(a)))) then
      perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  end if;                                                                                                            -- 9114
  r := bnx.tax_file(_disc, cmd->'evidence_ref', cmd->>'doc_class', _p, _names, _y, cmd->>'jurisdiction', _iss, _inst, cmd->>'issuer_name',
                    _acc, cmd->>'amount', cmd->>'currency', _rev, _sup, a.member_id, 'app', false);
  perform bnx.audit(a, 'file_tax_document', jsonb_build_object('filings', jsonb_array_length(r->'filings'), 'doc_class', cmd->>'doc_class',
                                                               'state', r->>'state'),
                    case when cmd ? 'revision_of' then (cmd - 'revision_of') || jsonb_build_object('revision_of_id', cmd->'revision_of')  -- 9088
                         else cmd end, (r->>'ledger_version')::bigint);
  return bnx.idem_end(a, 'file_tax_document', cmd, r || jsonb_build_object('tax_document_id', r->'filings'->0->'tax_document_id'));
end $$;

create or replace function bnx.cmd_create_tax_package(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _y int; _j text := coalesce(cmd->>'jurisdiction', 'CA'); v bigint;
        c jsonb; _lm jsonb; _ih bytea; _mh bytea; _ph bytea; _files jsonb; prev bnx.tax_package; nid uuid := gen_random_uuid(); out jsonb;
begin
  perform bnx.require(a, 2);                                                                       -- 9114: a member, for the own name
  perform bnx.cra_require('tax_package');                                                                             -- 9082
  rc := bnx.idem_begin(a, 'create_tax_package', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id or tax_year'); end;
  perform bnx.own_person_or_fail(a, _p, _j);                                                                         -- 9114
  if _p is null or not exists (select 1 from bnx.party where id = _p) or _y is null or _y < 1990 or _y > 2100
     or _j !~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id, tax_year or jurisdiction'); end if;
  select version into v from bnx.ledger_state;
  -- RP-16's expected-but-missing slips of this taxpayer-year (CA only: RP-16 is the Canadian calendar-year report)
  if _j = 'CA' and (bnx.cra_features()->>'CRA.slips')::boolean then                                     -- 9082: slips hidden, none expected
    _lm := (select coalesce(jsonb_agg(s), '[]') from jsonb_array_elements(
              bnx.q_rp16_tax_income(cred, jsonb_build_object('tax_year', _y, 'taxpayer_party_id', _p, 'ledger_version', v))->'slips') s
             where s->>'status' = 'MISSING_EVIDENCE');
  end if;
  c := bnx.tax_package_content(_p, _y, _j, v, _lm);
  _ih := sha256(convert_to(c->>'index_csv', 'UTF8')); _mh := sha256(convert_to(c->>'missing_csv', 'UTF8'));
  _ph := sha256(_ih || _mh);
  _files := (select coalesce(jsonb_agg(r - 'issuer' - 'revision' - 'amount' - 'currency' order by n), '[]')
               from jsonb_array_elements(c->'rows') with ordinality x(r, n));
  -- unchanged inputs: the same package, never a second copy
  select * into prev from bnx.tax_package where taxpayer_party_id = _p and tax_year = _y and jurisdiction = _j
   order by recorded_version desc limit 1;
  if prev.id is not null and prev.package_sha256 = _ph then
    out := jsonb_build_object('package_id', prev.id, 'reused', true, 'ledger_version', prev.recorded_version);
  else
    v := bnx.next_version();
    insert into bnx.tax_package(id, taxpayer_party_id, tax_year, jurisdiction, index_csv, index_sha256, missing_csv, missing_sha256, files,
                                package_sha256, recorded_by, recorded_version)
    values (nid, _p, _y, _j, c->>'index_csv', _ih, c->>'missing_csv', _mh, _files, _ph, a.member_id, v);
    perform bnx.audit(a, 'create_tax_package', jsonb_build_object('package_id', nid, 'tax_year', _y, 'documents', jsonb_array_length(_files),
                                                                  'missing', jsonb_array_length(c->'missing')), cmd, v);
    out := jsonb_build_object('package_id', nid, 'reused', false, 'ledger_version', v);
  end if;
  out := out || jsonb_build_object('index_sha256', encode(_ih, 'hex'), 'missing_sha256', encode(_mh, 'hex'), 'package_sha256', encode(_ph, 'hex'),
                                   'documents', jsonb_array_length(_files), 'missing', jsonb_array_length(c->'missing'),
                                   'without_original', c->'without_original',
                                   'next_step', 'the Executor copies the originals into a restricted Drive folder; the Owner shares it');
  return bnx.idem_end(a, 'create_tax_package', cmd, out);
end $$;

create or replace function bnx.cmd_record_party_alias(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _k text; _ev text := coalesce(cmd->>'event', 'set'); v bigint;
        nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 2);                                                                       -- 9114: a member, for the own name
  rc := bnx.idem_begin(a, 'record_party_alias', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'party_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'party_id'); end;
  perform bnx.own_person_or_fail(a, _p, null);                                                                       -- 9114
  _k := bnx.name_key(cmd->>'alias');
  if _p is null or not exists (select 1 from bnx.party where id = _p and kind = 'person') or _k is null
     or length(cmd->>'alias') > 200 or _ev not in ('set','ended') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'party_id (a person), alias or event'); end if;
  v := bnx.next_version();
  insert into bnx.party_alias(id, party_id, alias, alias_key, event, recorded_by, recorded_version)
  values (nid, _p, cmd->>'alias', _k, _ev, a.member_id, v);
  perform bnx.audit(a, 'record_party_alias', jsonb_build_object('party_id', _p, 'event', _ev), cmd, v);
  return bnx.idem_end(a, 'record_party_alias', cmd, jsonb_build_object('party_id', _p, 'event', _ev, 'ledger_version', v));
end $$;

create or replace function bnx.cmd_record_tax_regime(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; acc uuid; d date; v bigint; nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 2);                                                                       -- 9114: a member, for the own name
  perform bnx.cra_require('cost_pools');                                                                              -- 9082
  rc := bnx.idem_begin(a, 'record_tax_regime', cmd); if rc is not null then return rc; end if;
  begin acc := (cmd->>'account_id')::uuid; d := (cmd->>'effective_from')::date;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_id or effective_from'); end;
  if not exists (select 1 from bnx.account x where x.id = acc and x.kind in ('investment','bank_deposit')) then             -- 9072
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  perform bnx.own_account_or_fail(a, acc);                                                                           -- 9114
  if d is null or coalesce(cmd->>'regime', '') not in ('taxable','tfsa','rrsp','rrif','resp','fhsa','lira','other_registered')
     or coalesce(cmd->>'evidence_kind', 'owner_confirmed') not in ('statement_header','member_declared','owner_confirmed','document')
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'regime, effective_from, evidence_kind or evidence_ref'); end if;
  v := bnx.next_version();
  insert into bnx.account_tax_regime_event(id, account_id, regime, effective_from, evidence_kind, evidence_ref, recorded_version, actor)
  values (nid, acc, cmd->>'regime', d, coalesce(cmd->>'evidence_kind', 'owner_confirmed'), cmd->'evidence_ref', v, a.member_id);
  perform bnx.audit(a, 'record_tax_regime', jsonb_build_object('account_id', acc, 'regime', cmd->>'regime'), cmd, v);
  return bnx.idem_end(a, 'record_tax_regime', cmd, jsonb_build_object('event_id', nid, 'ledger_version', v));
end $$;

create or replace function bnx.cmd_set_opening(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; acid uuid := (cmd->>'account_currency_id')::uuid;
        ac record; prev bnx.opening_anchor_version; amt numeric; d date := (cmd->>'anchor_date')::date; eq uuid; j uuid; rj uuid;
begin
  select ac2.*, la.kind lkind into ac from bnx.account_currency ac2 join bnx.ledger_account la on la.id = ac2.ledger_account_id where ac2.id = acid;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  prev := bnx.anchor_at(acid, 9223372036854775807);
  perform bnx.require(a, 2);                                                  -- 9114: whoever may post there also revises the opening
  if not bnx.actor_can_post(a, acid) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'set_opening', cmd); if rc is not null then return rc; end if;
  amt := bnx.dec(cmd, 'amount');
  if exists (select 1 from bnx.visible_at(9223372036854775807) vv join bnx.journal_entry je on je.id = vv.journal_id
              join bnx.journal_line jl on jl.journal_id = je.id
             where jl.ledger_account_id = ac.ledger_account_id and je.economic_type not in ('opening_balance','correction_reversal')
               and bnx.effective_posting_date(je.id, 9223372036854775807) < d) then
    perform bnx.fail('ANCHOR_WOULD_EXCLUDE_POSTINGS', 'P0422');
  end if;
  v := bnx.next_version();
  eq := bnx.system_ledger_account('equity', ac.currency, 'Opening Balances');
  if prev.journal_id is not null then
    rj := bnx.insert_journal(a, v, null, 'opening_balance', prev.anchor_date, prev.anchor_date, 'Reverse opening',
      jsonb_build_array(jsonb_build_object('ledger_account_id', ac.ledger_account_id, 'currency', ac.currency, 'amount', (-prev.amount)::text),
                        jsonb_build_object('ledger_account_id', eq, 'currency', ac.currency, 'amount', prev.amount::text)), null, null, null, null);
  end if;
  if amt <> 0 then
    j := bnx.insert_journal(a, v, null, 'opening_balance', d, d, 'Opening',
      jsonb_build_array(jsonb_build_object('ledger_account_id', ac.ledger_account_id, 'currency', ac.currency, 'amount', amt::text),
                        jsonb_build_object('ledger_account_id', eq, 'currency', ac.currency, 'amount', (-amt)::text)), null, null, null, null);
  end if;
  insert into bnx.opening_anchor_version(id, account_currency_id, anchor_date, amount, journal_id, reversed_journal_id, source,
    certainty, revision, reason, valid_from_version, recorded_by)
  values (gen_random_uuid(), acid, d, amt, j, rj, 'manual_declaration', coalesce(cmd->>'certainty','declared'),
          coalesce(prev.revision, 0) + 1, coalesce(cmd->>'reason','opening'), v, a.member_id);
  perform bnx.audit(a, 'set_opening', jsonb_build_object('account_currency_id', acid, 'revision', coalesce(prev.revision, 0) + 1), cmd, v);
  return bnx.idem_end(a, 'set_opening', cmd, jsonb_build_object('ledger_version', v, 'journal_id', j));
end $$;

create or replace function bnx.q_tax_documents(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _p uuid; _y int; vis uuid[]; _partial boolean; warn text[] := '{}'; _docs jsonb;
        _set uuid[]; _cls text[]; _dc text; _own boolean;                                                -- 9080, 9110
begin
  perform bnx.require(a, 0);
  perform bnx.cra_require('tax_package');                                                                             -- 9082
  v := bnx.rpt_version(q);
  begin _p := (q->>'taxpayer_party_id')::uuid; _y := (q->>'tax_year')::int;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id or tax_year'); end;
  _dc := q->>'doc_class';                                                                          -- 9080
  if _dc is not null and _dc !~ '^[A-Z0-9_]{1,40}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'doc_class'); end if;
  -- 9080 (BR-MEM-4): an AI connection reads only the taxpayers and document classes it was consented to; a named
  -- taxpayer or class outside the consent is refused, the rest of the index is narrowed and labelled CONSENT_SUBSET
  _own := a.channel <> 'mcp' and bnx.actor_limited(a);                                              -- 9110: a member in the app
  if _own then _set := bnx.ai_taxpayer_set(a, _p); end if;                                          -- 9110
  if a.channel = 'mcp' then
    _set := bnx.ai_taxpayer_set(a, _p);
    _cls := bnx.ai_subset_values(a, 'document_class');
    if _dc is not null and not _dc = any(_cls) then perform bnx.fail('SCOPE_NOT_CONSENTED', 'P0403', 'document_class'); end if;
    if _p is null or _dc is null then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;
  end if;                                                                                          -- 9080
  vis := array(select bnx.actor_visible_acs(a));
  _partial := _own or exists (                                                                      -- 9110
select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
                       where acc.state = 'active' and not ac.id = any(vis));
  if _partial then warn := array_append(warn, 'PARTIAL_SCOPE'::text); end if;
  with d as (select x.* from bnx.tax_documents_at(v) x
              where (_p is null or x.taxpayer_party_id = _p) and (_y is null or x.tax_year = _y)
                and (_dc is null or x.doc_class = _dc)                                                -- 9080
                and (_set is null or x.taxpayer_party_id = any(_set))                                 -- 9080
                and (_cls is null or x.doc_class = any(_cls))                                         -- 9080
                -- a partial view: only filed documents tied to an account whose every account-currency it sees
                -- 9110: a member reads every filed document in their own name, on whatever account
                and (not _partial or (_own and (x.tax_year is not null or x.recorded_by = a.member_id)) or (x.taxpayer_party_id is not null and x.tax_year is not null and x.account_id is not null
                      and not exists (select 1 from bnx.account_currency ac where ac.account_id = x.account_id and not ac.id = any(vis))))),
       r as (select d.*, bnx.tax_document_revision(d.id) revision, s.sha256, dc.original_name, dc.name_withheld
               from d left join bnx_doc.document_discovery dc on dc.id = d.discovery_id
               left join lateral (select * from bnx.doc_latest_scan(d.discovery_id)) s on d.discovery_id is not null)
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('tax_document_id', r.id, 'doc_class', r.doc_class,
           'state', case when r.taxpayer_party_id is null or r.tax_year is null then 'HELD_FOR_REVIEW' else 'FILED' end,
           'taxpayer_party_id', r.taxpayer_party_id, 'tax_year', r.tax_year, 'jurisdiction', r.jurisdiction, 'issued_on', r.issued_on,
           'issuer_institution_id', r.issuer_institution_id, 'account_id',
             case when not _own or not exists (select 1 from bnx.account_currency ac where ac.account_id = r.account_id and not ac.id = any(vis))  -- 9110
                  then r.account_id end, 'amount', bnx.fin_money(r.amount, 4), 'currency', r.currency,
           'revision_of', r.revision_of, 'revision', r.revision, 'discovery_id', r.discovery_id,
           'issuer_name', r.issuer_name, 'hold_reason', r.hold_reason, 'recorded_via', r.recorded_via,                      -- 9074
           'printed_names', case when not _partial then to_jsonb(r.printed_names) end,                                     -- 9074
           'original_sha256', encode(r.sha256, 'hex'), 'original_name', case when not coalesce(r.name_withheld, false) then r.original_name end,
           'evidence_ref', r.evidence_ref))
           order by r.taxpayer_party_id nulls first, r.tax_year nulls first, r.doc_class, r.issued_on, r.recorded_version, r.id), '[]')
    into _docs from r;
  if exists (select 1 from jsonb_array_elements(_docs) e where e->>'state' = 'HELD_FOR_REVIEW') then
    warn := array_append(warn, 'HELD_FOR_REVIEW'::text); end if;
  return bnx.rpt_envelope(a, v, current_date, null, warn) || jsonb_build_object('report', 'BR-TAX-4/index', 'documents', _docs,
           'evidence_refs', '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------------------------------- the own mailbox

create or replace function bnx.mail_read_of(a bnx.actor, p_role text, p_id text) returns bnx.mail_read language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare r bnx.mail_read;
begin
  if p_role = 'viewer' then                                                                        -- 9114: the own reads (intake_batch_of)
    perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  begin select * into r from bnx.mail_read where id = p_id::uuid;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'read_id'); end;
  if r.id is null then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  perform bnx.intake_batch_of(a, r.batch_id::text);
  return r;
end $$;

create or replace function bnx.cmd_mail_read_start(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; rc jsonb; b bnx.intake_batch; r bnx.mail_read; v bigint; k text;
begin
  role := bnx.require(a, 1);
  if role = 'viewer' then                                                                          -- 9114
    perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'mail_read_start', cmd); if rc is not null then return rc; end if;
  for k in select jsonb_object_keys(cmd) loop
    if k not in ('batch_id', 'mailbox_ref', 'provider', 'idempotency_key') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'field ' || k); end if;
  end loop;
  b := bnx.intake_batch_of(a, cmd->>'batch_id');
  if coalesce(cmd->>'mailbox_ref', '') !~ '^[a-z0-9][a-z0-9-]{1,39}$' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'mailbox_ref: a label of 2 to 40 lowercase letters, digits or dashes, never the address'); end if;
  if coalesce(cmd->>'provider', '') not in ('gmail', 'outlook') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'provider (gmail, outlook)'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.mail_read:' || b.id || ':' || (cmd->>'mailbox_ref')));
  select * into r from bnx.mail_read where batch_id = b.id and mailbox_ref = cmd->>'mailbox_ref';
  if found then
    if r.provider <> cmd->>'provider' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'provider differs from the read already started'); end if;
    return bnx.idem_end(a, 'mail_read_start', cmd, jsonb_build_object('read_id', r.id, 'resumed', true, 'folders_to_read', to_jsonb(bnx.mail_folders()))
                                                   || bnx.mail_read_progress(r.id));
  end if;
  v := bnx.next_version();
  insert into bnx.mail_read(id, batch_id, mailbox_ref, provider, started_by, started_via, recorded_version)
  values (gen_random_uuid(), b.id, cmd->>'mailbox_ref', cmd->>'provider', a.member_id, case when a.channel = 'mcp' then 'mcp' else 'pwa' end, v)
  returning * into r;
  perform bnx.audit(a, 'mail_read_start', jsonb_build_object('read_id', r.id, 'batch_id', b.id), cmd, v);
  return bnx.idem_end(a, 'mail_read_start', cmd, jsonb_build_object('read_id', r.id, 'resumed', false, 'folders_to_read', to_jsonb(bnx.mail_folders()),
                                                                     'ledger_version', v) || bnx.mail_read_progress(r.id));
end $$;

create or replace function bnx.cmd_mail_record_message(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; rc jsonb; r bnx.mail_read; mk bytea; kd text := cmd->>'kind'; old bnx.mail_message;
        att jsonb := coalesce(cmd->'attachments', '[]'); clu jsonb := coalesce(cmd->'clues', '[]'); kn jsonb := coalesce(cmd->'knowledge', '[]');
        e jsonb; k text; i int; v bigint; files jsonb := '[]'; parts text[] := '{}'; h bytea; acid uuid; ac record; d date; amt numeric;
        rcv date; reg jsonb; okey text;
begin
  role := bnx.require(a, 1);
  rc := bnx.idem_begin(a, 'mail_record_message', cmd); if rc is not null then return rc; end if;
  for k in select jsonb_object_keys(cmd) loop
    if k not in ('read_id', 'message_ref', 'kind', 'received_on', 'attachments', 'clues', 'knowledge', 'idempotency_key') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'field ' || k); end if;
  end loop;
  r := bnx.mail_read_of(a, role, cmd->>'read_id');
  mk := bnx.mail_message_key(bnx.mail_box(r), cmd->>'message_ref');                                 -- 9114
  -- a message is read only when a page of this read listed it: nothing outside the two folders is ever recorded
  if not exists (select 1 from bnx.mail_read_page p where p.read_id = r.id and mk = any(p.message_keys)) then
    perform bnx.fail('MESSAGE_NOT_LISTED', 'P0422', 'the message is in no recorded page of this read'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.mail_message:' || encode(mk, 'hex')));
  select * into old from bnx.mail_message where message_key = mk;
  if found then                                       -- read before (this run or an earlier one): nothing new is recorded
    return bnx.idem_end(a, 'mail_record_message', cmd, jsonb_build_object('read_id', r.id, 'changed', false, 'kind', old.kind,
             'recorded_in_read', old.read_id, 'attachments', (select count(*) from bnx.mail_attachment x where x.message_key = mk)));
  end if;
  if exists (select 1 from bnx.mail_read_end x where x.read_id = r.id) then perform bnx.fail('READ_ENDED', 'P0409'); end if;
  if coalesce(kd, '') not in ('document', 'transaction_notice', 'other_notice', 'not_financial') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind: document, transaction_notice, other_notice or not_financial'); end if;
  if cmd ? 'received_on' then
    begin rcv := (cmd->>'received_on')::date; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'received_on'); end;
  end if;
  if jsonb_typeof(att) <> 'array' or jsonb_array_length(att) > 50 or jsonb_typeof(clu) <> 'array' or jsonb_array_length(clu) > 20
     or jsonb_typeof(kn) <> 'array' or jsonb_array_length(kn) > 20 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'attachments (0 to 50), clues (0 to 20), knowledge (0 to 20)'); end if;
  if kd = 'document' and jsonb_array_length(att) = 0 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'a document message has its statement as an attachment (an HTML body statement is saved as one, part body)'); end if;
  if (kd = 'transaction_notice') <> (jsonb_array_length(clu) > 0) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'clues: one or more on a transaction notice, and only there'); end if;
  if kd = 'not_financial' and (jsonb_array_length(att) > 0 or jsonb_array_length(kn) > 0) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'a message that is not financial keeps nothing'); end if;
  if kd <> 'other_notice' and jsonb_array_length(kn) > 0 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'knowledge: on a notice that is not a transaction (maturity, rate, fee) only'); end if;
  -- attachments: every one archived by the host in the managed mail-intake folder, then registered as a file of the batch with
  -- two origins (the message part and the archive copy); bytes already known from Drive or an earlier run stay one file
  for e in select * from jsonb_array_elements(att) loop
    if jsonb_typeof(e) <> 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'attachment'); end if;
    for k in select jsonb_object_keys(e) loop
      if k not in ('part', 'file_hash', 'media_type', 'size_bytes', 'archive_ref') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'attachment field ' || k); end if;
    end loop;
    if coalesce(e->>'part', '') !~ '^[A-Za-z0-9._-]{1,40}$' or e->>'part' = any(parts) then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'attachment part: a distinct part id (body for an HTML body statement)'); end if;
    if coalesce(e->>'archive_ref', '') !~ '^[A-Za-z0-9_-]{1,100}$' then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'archive_ref: the id of the copy in the managed mail-intake folder'); end if;
    perform bnx.intake_hash(e->>'file_hash');
    parts := parts || (e->>'part');
    okey := 'mail:' || r.mailbox_ref || ':' || left(encode(mk, 'hex'), 16) || ':' || (e->>'part');
    files := files || jsonb_build_array(
      jsonb_strip_nulls(jsonb_build_object('file_hash', e->>'file_hash', 'media_type', e->>'media_type', 'size_bytes', e->'size_bytes',
                                           'channel', 'mail', 'origin_id', okey)),
      jsonb_strip_nulls(jsonb_build_object('file_hash', e->>'file_hash', 'media_type', e->>'media_type', 'size_bytes', e->'size_bytes',
                                           'channel', 'drive', 'origin_id', e->>'archive_ref')));
  end loop;
  if jsonb_array_length(files) > 0 then
    -- nested: the bulk-intake registration decides duplicates exactly as for Drive files (9068); letters-only key (9047)
    reg := bnx.cmd_intake_register_files(cred, jsonb_build_object('batch_id', r.batch_id, 'files', files, 'idempotency_key',
             'mail-' || translate(md5(random()::text || clock_timestamp()::text), '0123456789', 'ghijklmnop')));
  end if;
  v := bnx.next_version();
  insert into bnx.mail_message(message_key, read_id, kind, received_on, recorded_by, recorded_version) values (mk, r.id, kd, rcv, a.member_id, v);
  for e in select * from jsonb_array_elements(att) loop
    insert into bnx.mail_attachment values (mk, e->>'part', r.batch_id, bnx.intake_hash(e->>'file_hash'), e->>'archive_ref', v);
  end loop;
  i := 0;
  for e in select * from jsonb_array_elements(clu) loop
    i := i + 1;
    if jsonb_typeof(e) <> 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'clue'); end if;
    for k in select jsonb_object_keys(e) loop
      if k not in ('account_currency_id', 'date', 'amount') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'clue field ' || k); end if;
    end loop;
    begin acid := (e->>'account_currency_id')::uuid; d := (e->>'date')::date;
    exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'clue: account_currency_id, date'); end;
    if acid is null or d is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'clue: account_currency_id, date'); end if;
    if not (acid in (select bnx.actor_visible_acs(a))) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
    select * into ac from bnx.account_currency where id = acid;
    amt := bnx.intake_amount(e->>'amount', 'clue amount');
    perform bnx.assert_scale(amt, ac.currency, 'clue amount');
    insert into bnx.mail_clue values (mk, i, acid, d, amt, v);
  end loop;
  i := 0;
  for e in select * from jsonb_array_elements(kn) loop
    i := i + 1;
    if jsonb_typeof(e) <> 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'knowledge'); end if;
    for k in select jsonb_object_keys(e) loop
      if k not in ('kind', 'account_currency_id', 'effective_on', 'note') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'knowledge field ' || k); end if;
    end loop;
    if coalesce(e->>'kind', '') not in ('maturity', 'rate_change', 'fee_change', 'other') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'knowledge kind: maturity, rate_change, fee_change, other'); end if;
    acid := null; d := null;
    begin acid := (e->>'account_currency_id')::uuid; d := (e->>'effective_on')::date;
    exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'knowledge: account_currency_id, effective_on'); end;
    if acid is not null and not (acid in (select bnx.actor_visible_acs(a))) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
    if length(btrim(coalesce(e->>'note', ''))) not between 1 and 200 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'knowledge note: 1 to 200 characters'); end if;
    insert into bnx.mail_knowledge values (mk, i, e->>'kind', acid, d, btrim(e->>'note'), v);
  end loop;
  perform bnx.audit(a, 'mail_record_message', jsonb_build_object('read_id', r.id, 'kind', kd, 'attachments', jsonb_array_length(att),
                    'clues', jsonb_array_length(clu), 'knowledge', jsonb_array_length(kn)),
                    jsonb_build_object('read_id', r.id, 'kind', kd, 'received_on', rcv), v);
  return bnx.idem_end(a, 'mail_record_message', cmd, jsonb_build_object('read_id', r.id, 'changed', true, 'kind', kd,
           'attachments', jsonb_array_length(att), 'new_files', coalesce((reg->>'new_files')::int, 0),
           'duplicates', coalesce((reg->>'duplicates')::int, 0), 'clues', jsonb_array_length(clu), 'knowledge', jsonb_array_length(kn),
           'ledger_version', v));
end $$;

create or replace function bnx.cmd_mail_record_page(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; rc jsonb; r bnx.mail_read; f text := cmd->>'folder'; pno int; last boolean;
        keys bytea[] := '{}'; x text; v bigint; old bnx.mail_read_page; mx int; prev_last boolean; k text; todo jsonb;
begin
  role := bnx.require(a, 1);
  rc := bnx.idem_begin(a, 'mail_record_page', cmd); if rc is not null then return rc; end if;
  for k in select jsonb_object_keys(cmd) loop
    if k not in ('read_id', 'folder', 'page_no', 'message_refs', 'is_last', 'idempotency_key') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'field ' || k); end if;
  end loop;
  r := bnx.mail_read_of(a, role, cmd->>'read_id');
  -- BR-IN-6: only the two folders named exactly so; any other folder or label is outside the scope the Owner allowed
  if f is null or not (f = any(bnx.mail_folders())) then
    perform bnx.fail('OUT_OF_SCOPE_FOLDER', 'P0422', 'only the folders named exactly @Banking and @Banking International'); end if;
  if coalesce(cmd->>'page_no', '') !~ '^[0-9]{1,5}$' or (cmd->>'page_no')::int not between 1 and 10000 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'page_no: 1 to 10000'); end if;
  pno := (cmd->>'page_no')::int;
  if jsonb_typeof(cmd->'is_last') is distinct from 'boolean' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'is_last: a boolean'); end if;
  last := (cmd->>'is_last')::boolean;
  if jsonb_typeof(cmd->'message_refs') is distinct from 'array' or jsonb_array_length(cmd->'message_refs') > 500 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'message_refs: 0 to 500 provider message ids'); end if;
  for x in select jsonb_array_elements_text(cmd->'message_refs') loop
    if bnx.mail_message_key(bnx.mail_box(r), x) = any(keys) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'message_refs: a message listed twice'); end if;
    keys := keys || bnx.mail_message_key(bnx.mail_box(r), x);                                       -- 9114
  end loop;
  perform pg_advisory_xact_lock(hashtext('bnx.mail_page:' || r.id));
  todo := (select coalesce(jsonb_agg(i - 1 order by i), '[]') from unnest(keys) with ordinality u(kk, i)
            where not exists (select 1 from bnx.mail_message m where m.message_key = u.kk));
  select * into old from bnx.mail_read_page where read_id = r.id and folder = f and page_no = pno;
  if found then                                       -- a page retried: the same listing changes nothing; another listing conflicts
    if old.message_keys <> keys or old.is_last <> last then perform bnx.fail('PAGE_CONFLICT', 'P0409', f || ' page ' || pno); end if;
    return bnx.idem_end(a, 'mail_record_page', cmd, jsonb_build_object('read_id', r.id, 'folder', f, 'page_no', pno, 'changed', false,
                                                                         'listed', cardinality(keys), 'to_read', todo));
  end if;
  if exists (select 1 from bnx.mail_read_end e where e.read_id = r.id) then perform bnx.fail('READ_ENDED', 'P0409'); end if;
  select max(p.page_no), bool_or(p.is_last) into mx, prev_last from bnx.mail_read_page p where p.read_id = r.id and p.folder = f;
  if coalesce(prev_last, false) then perform bnx.fail('PAGE_ORDER', 'P0409', f || ' already ended on page ' || mx); end if;
  if pno <> coalesce(mx, 0) + 1 then perform bnx.fail('PAGE_ORDER', 'P0409', f || ': next page is ' || (coalesce(mx, 0) + 1)); end if;
  v := bnx.next_version();
  insert into bnx.mail_read_page values (r.id, f, pno, keys, last, v);
  perform bnx.audit(a, 'mail_record_page', jsonb_build_object('read_id', r.id, 'folder', f, 'page_no', pno, 'listed', cardinality(keys), 'is_last', last),
                    cmd - 'message_refs', v);
  return bnx.idem_end(a, 'mail_record_page', cmd, jsonb_build_object('read_id', r.id, 'folder', f, 'page_no', pno, 'changed', true,
                                                                       'listed', cardinality(keys), 'to_read', todo, 'ledger_version', v));
end $$;

-- ---------------------------------------------------------------------------------------------------- a transfer between two members

create or replace function bnx.cmd_open_unresolved(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; j uuid; ci uuid := gen_random_uuid(); ac record; amt numeric;
        k text := coalesce(cmd->>'kind', 'unclassified_movement'); d date; cv text; hint jsonb := '{}'; cp record;
        fam boolean := coalesce(cmd->'family_transfer' = 'true'::jsonb, false);                                        -- 9114
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'open_unresolved', cmd); if rc is not null then return rc; end if;
  if k not in ('unclassified_movement', 'transfer_in_transit') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind'); end if;
  if coalesce(btrim(cmd->>'description'), '') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'description'); end if;
  begin d := (cmd->>'transaction_date')::date; exception when others then d := null; end;
  if d is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'transaction_date'); end if;
  amt := bnx.dec(cmd, 'amount');
  if amt is null or amt = 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amount'); end if;
  select x.id, x.currency, x.ledger_account_id into ac from bnx.account_currency x where x.id = (cmd->>'account_currency_id')::uuid;
  if not found or not bnx.actor_can_post(a, ac.id) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  if fam then                                                                                                        -- 9114
    -- the own side of a transfer with a family member: whose account the other side is on, the member does not know and is not told
    if k <> 'transfer_in_transit' or cmd ? 'counterpart_account_currency_id' then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'family_transfer: a transfer in transit without a counterpart account'); end if;
    hint := '{"family_member": true}';
  elsif cmd ? 'counterpart_account_currency_id' then
    select x.id, x.currency into cp from bnx.account_currency x where x.id = (cmd->>'counterpart_account_currency_id')::uuid;
    if not found or cp.id = ac.id or not bnx.actor_can_post(a, cp.id) then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'counterpart_account_currency_id'); end if;
    hint := jsonb_build_object('account_currency_id', cp.id);
  elsif k = 'transfer_in_transit' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'counterpart_account_currency_id');
  end if;
  cv := bnx.statement_covering(ac.id, d);
  if cv is not null then perform bnx.fail('COVERED_BY_STATEMENT', 'P0409', cv); end if;
  v := bnx.next_version();
  j := bnx.insert_journal(a, v, null, 'transfer_to_clearing', d, null, cmd->>'description',
         jsonb_build_array(jsonb_build_object('ledger_account_id', ac.ledger_account_id, 'currency', ac.currency, 'amount', amt::text),
                           jsonb_build_object('ledger_account_id', bnx.unresolved_ledger_account(ac.currency), 'currency', ac.currency,
                                              'amount', (-amt)::text)),
         null, null, null, null);
  insert into bnx.clearing_item(id, account_currency_id, currency, kind, amount, origin_source_txn, counterpart_hint, opened_journal)
  values (ci, ac.id, ac.currency, k, amt, null, hint, j);
  insert into bnx.clearing_item_event(clearing_item_id, seq, event, resolved_by_journal, recorded_version, payload, amount)
  values (ci, 1, 'opened', null, v, jsonb_build_object('direction', case when amt < 0 then 'out' else 'in' end), abs(amt));
  perform bnx.audit(a, 'open_unresolved', jsonb_build_object('clearing_item_id', ci, 'journal_id', j), cmd, v);
  insert into bnx.outbox(topic, payload, created_version) values ('journal.posted', jsonb_build_object('journal_id', j), v);
  return bnx.idem_end(a, 'open_unresolved', cmd, jsonb_build_object('clearing_item_id', ci, 'journal_id', j, 'ledger_version', v,
                      'direction', case when amt < 0 then 'out' else 'in' end, 'status', 'committed'));
end $$;

create or replace function bnx.clearing_item_exposure(p_item uuid, p_date date, p_v bigint) returns numeric language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  -- 9114: from the day both sides of a family transfer are entered, a matched item is closed (cmd_match_transfer_sides)
  select case when exists (select 1 from bnx.clearing_item_event e where e.clearing_item_id = p_item and e.event = 'resolved'
                              and e.payload->>'target' = 'transfer_side' and (e.payload->>'matched_on')::date <= p_date
                              and e.recorded_version <= p_v) then 0.0000 else
         coalesce(sum(jl.amount), 0.0000) end
    from bnx.clearing_item c
    join lateral bnx.clearing_item_journals(c.id) j(id) on true
    join bnx.journal_entry je on je.id = j.id
    join bnx.journal_line jl on jl.journal_id = je.id
    join bnx.ledger_account la on la.id = jl.ledger_account_id and la.kind = 'clearing' and la.currency = c.currency
   where c.id = p_item and je.transaction_date <= p_date
     and (je.ledger_version <= p_v
          or exists (select 1 from bnx.posting_batch_event ev where ev.batch_id = je.posting_batch_id
                       and ev.event = 'activated' and ev.recorded_version <= p_v))
$$;

-- open items of opposite amounts on two accounts the caller may post to: each entered by its own holder. The Owner, in practice
create or replace function bnx.q_transfer_sides(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; days int := 30;
begin
  perform bnx.require(a, 0);
  if a.channel <> 'pwa' then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403'); end if;
  select version into v from bnx.ledger_state;
  return jsonb_build_object('ledger_version', v, 'days', days, 'pairs', (
    with p as (select u.*, je.description from bnx.unresolved_position(a, 'infinity', v) u join bnx.clearing_item c on c.id = u.item_id
                 join bnx.journal_entry je on je.id = c.opened_journal
                where u.exposure <> 0 and bnx.actor_can_post(a, u.account_currency_id))
    select coalesce(jsonb_agg(jsonb_build_object('currency', o.currency, 'amount', bnx.fin_money(o.exposure, cu.minor_units),
             'out', jsonb_build_object('clearing_item_id', o.item_id, 'account_currency_id', o.account_currency_id, 'date', o.opened, 'description', o.description),
             'in', jsonb_build_object('clearing_item_id', i.item_id, 'account_currency_id', i.account_currency_id, 'date', i.opened, 'description', i.description))
             order by abs(o.opened - i.opened), o.opened, o.item_id, i.item_id), '[]')
      from p o join p i on i.currency = o.currency and i.exposure = -o.exposure and i.account_currency_id <> o.account_currency_id
                       and abs(o.opened - i.opened) <= days
      join bnx.currency cu on cu.code = o.currency where o.exposure > 0));
end $$;

-- both sides are in the ledger already, each on its own account: nothing is posted, the two open items close each other
create or replace function bnx.cmd_match_transfer_sides(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; o bnx.clearing_item; i bnx.clearing_item; xo numeric; xi numeric; v bigint; on_ date; x record;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'match_transfer_sides', cmd); if rc is not null then return rc; end if;
  begin
    perform 1 from bnx.clearing_item where id in ((cmd->>'out_clearing_item_id')::uuid, (cmd->>'in_clearing_item_id')::uuid) order by id for update;
    select * into o from bnx.clearing_item where id = (cmd->>'out_clearing_item_id')::uuid;
    select * into i from bnx.clearing_item where id = (cmd->>'in_clearing_item_id')::uuid;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'out_clearing_item_id or in_clearing_item_id'); end;
  if o.id is null or i.id is null or not bnx.actor_can_post(a, o.account_currency_id) or not bnx.actor_can_post(a, i.account_currency_id) then
    perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  v := bnx.next_version();
  xo := bnx.clearing_item_exposure(o.id, 'infinity', v); xi := bnx.clearing_item_exposure(i.id, 'infinity', v);
  if o.currency <> i.currency or o.account_currency_id = i.account_currency_id or xo <= 0 or xo <> -xi then
    perform bnx.fail('TRANSFER_SIDES_DIFFER', 'P0409', 'two open items of the same amount and currency, one out and one in, on two accounts'); end if;
  select max(je.transaction_date) into on_ from unnest(array[o.id, i.id]) c(id) cross join lateral bnx.clearing_item_journals(c.id) j(id)
    join bnx.journal_entry je on je.id = j.id;
  for x in select * from (values (o.id, i.id), (i.id, o.id)) t(me, other) loop
    insert into bnx.clearing_item_event(clearing_item_id, seq, event, resolved_by_journal, recorded_version, payload, amount)
    select x.me, max(e.seq) + 1, 'resolved', null, v, jsonb_build_object('target', 'transfer_side', 'target_ref', x.other, 'matched_on', on_), xo
      from bnx.clearing_item_event e where e.clearing_item_id = x.me;
  end loop;
  perform bnx.audit(a, 'match_transfer_sides', jsonb_build_object('out_clearing_item_id', o.id, 'in_clearing_item_id', i.id), cmd, v);
  return bnx.idem_end(a, 'match_transfer_sides', cmd, jsonb_build_object('out_clearing_item_id', o.id, 'in_clearing_item_id', i.id,
                      'matched_on', on_, 'ledger_version', v));
end $$;

insert into bnx.function_scope(function_name, scope, legacy_read, legacy_propose, needs_ac_subset, note) values
  ('cmd_match_transfer_sides', null, false, false, false, 'app only (tier 2, both accounts)'),
  ('q_transfer_sides', null, false, false, false, 'app only');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_change_member(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_change_member","description":"command change_member","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_type":{},"display_name":{},"member_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.change_member","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/change_member","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_create_tax_package(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_create_tax_package","description":"command create_tax_package","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"jurisdiction":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"pwa.create_tax_package","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/create_tax_package","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_define_member(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_define_member","description":"command define_member","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_type":{},"ai_host":{},"ai_note":{},"display_name":{},"gmail":{},"new_person":{},"party_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.define_member","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/define_member","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_file_tax_document(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_file_tax_document","description":"command file_tax_document","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"amount":{},"currency":{},"discovery_id":{"format":"uuid","type":"string"},"doc_class":{},"evidence_ref":{},"issued_on":{"format":"date","type":"string"},"issuer_institution_id":{"format":"uuid","type":"string"},"issuer_name":{},"jurisdiction":{},"printed_names":{"type":"array"},"revision_of":{"format":"uuid","type":"string"},"supersedes_id":{"format":"uuid","type":"string"},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"pwa.file_tax_document","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/file_tax_document","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_match_transfer_sides(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_match_transfer_sides","description":"command match_transfer_sides","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"in_clearing_item_id":{"format":"uuid","type":"string"},"out_clearing_item_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.match_transfer_sides","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/match_transfer_sides","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_member_invite(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_member_invite","description":"command member_invite","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"action":{},"gmail":{},"member_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.member_invite","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/member_invite","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_open_unresolved(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_open_unresolved","description":"command open_unresolved","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"amount":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"counterpart_account_currency_id":{"format":"uuid","type":"string"},"description":{},"family_transfer":{},"kind":{},"transaction_date":{"format":"date","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.open_unresolved","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/open_unresolved","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_ownership(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_ownership","description":"command record_ownership","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"events":{"type":"array"},"evidence_kind":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_ownership","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_ownership","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_party_alias(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_party_alias","description":"command record_party_alias","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"alias":{},"event":{},"party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_party_alias","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_party_alias","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_tax_regime(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_tax_regime","description":"command record_tax_regime","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"effective_from":{"format":"date","type":"string"},"evidence_kind":{},"evidence_ref":{},"regime":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.cost_pools"],"name":"pwa.record_tax_regime","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_tax_regime","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_tax_slip(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_tax_slip","description":"Record a tax slip as issued: the income of the account and year belongs to the person named on it. When two persons are named, give the second as other_named_party_id: the income then waits for the Owner's split instruction (cmd_instruct_tax_slip_split). The names must be the persons the slip's document was filed to (SLIP_NAMES_DIFFER) (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"amounts":{},"currency":{},"discovery_id":{"format":"uuid","type":"string"},"evidence_ref":{},"explained":{},"jurisdiction":{},"other_named_party_id":{"format":"uuid","type":"string"},"slip_type":{},"supersedes_slip_id":{"format":"uuid","type":"string"},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.slips"],"name":"pwa.record_tax_slip","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_tax_slip","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_ai_setup(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_ai_setup","description":"command set_ai_setup","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"ai_setup":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_ai_setup","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_ai_setup","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_my_ai(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_my_ai","description":"command set_my_ai","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"ai_host":{},"ai_note":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_my_ai","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_my_ai","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_opening(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_opening","description":"command set_opening","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"amount":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"anchor_date":{"format":"date","type":"string"},"certainty":{},"reason":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_opening","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_opening","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_members(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_members","description":"query members","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.members","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/members","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_my_ai(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_my_ai","description":"query my_ai","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.my_ai","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/my_ai","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_person_view(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_person_view","description":"query person_view","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"party_id":{},"reporting_currency":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.person_view","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/person_view","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_transfer_sides(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_transfer_sides","description":"query transfer_sides","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.transfer_sides","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/transfer_sides","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
