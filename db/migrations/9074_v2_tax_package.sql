-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9074_v2_tax_package.sql -- BR V2.1 WP6: BR-TAX-4 filing on arrival (CR-06), BR-TAX-8 tax package (CR-06, D9), RP-17
-- (package part); AT-BR-S36. docs/v2/WP6_Tax_Income_Slips.md.
-- Filing on arrival. A tax document is filed to the recorded person whose name, or one of whose recorded aliases, is
-- printed on it, compared without case, accents, punctuation or extra spaces; a joint slip naming two people is filed to
-- each. A printed name that matches nobody or more than one person, or a document without a tax year, is held for review
-- with its reason, never guessed (Owner decision, 2026-12-16 14:24Z; the package index is CSV, Owner decision 14:23Z).
--   NEW    bnx.name_key(text): the comparison form of a printed name.
--   NEW    bnx.party_alias (append-only) and cmd_record_party_alias (tier 3, app only): a person's other printed names.
--   NEW    bnx.tax_names_resolve(names): the persons a document's printed names resolve to, or why they do not.
--   MODIFY bnx.tax_document (9073): issuer_name (as printed, when the issuer is not a registry institution), printed_names,
--          hold_reason, recorded_via ('app' or 'executor'); recorded_by only for app filings.
--   NEW    bnx.tax_file(...): validation, resolution and the filings, shared by the app and the Executor.
--   MODIFY cmd_file_tax_document (9073 body moved into bnx.tax_file): accepts printed_names instead of taxpayer_party_id.
--   MODIFY q_tax_documents (9073): hold_reason, issuer_name, printed_names, recorded_via in the full view.
--   MODIFY bnx.wrk_doc_validated (9011 body; changes marked "9074"): the DOC_PROCESS verdict of a TAX-module document may carry
--          the Executor's extraction ("tax": tax year, printed names, issuer, amount); the document is then filed on arrival.
--          A re-scan files nothing again.
-- Tax package. One taxpayer, one tax year, one jurisdiction: an index of exactly that taxpayer-year's filed documents
-- (document type, issuer, tax year, revision, amount where extracted, original file name, SHA-256 of the original), the
-- list of expected but missing slips, and the files to copy. Creating a package is not filing, posts nothing and sends
-- nothing. The copy into a restricted Drive folder is an Executor step (a follow-up job kind, provider step NOT_TESTED);
-- the Owner shares the folder.
--   NEW    bnx.tax_slip_class(class): the information-slip classes (T-series, RL-series, NR4, RC62); receipts, returns and
--          assessments are not slips.
--   NEW    bnx.csv_field(text): one RFC 4180 field.
--   NEW    bnx.tax_package (append-only): index and missing list as CSV text with their SHA-256, the files, a digest.
--   NEW    cmd_create_tax_package (tier 3, app only): unchanged inputs give the same package (reused, never a second one).
--   NEW    q_tax_package (the app only, full view only): one package. No AI connection reads a package: it lists every
--          document of a taxpayer-year (least privilege, as 9073).
set role bnx_definer;

-- ===================================================================================================== filing on arrival
-- a printed name in comparison form: compatibility decomposition, accents dropped, ASCII letters in lower case, every run of
-- ASCII punctuation or space one space; other scripts compared as written (deterministic in every collation)
create function bnx.name_key(p text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select nullif(btrim(regexp_replace(lower(regexp_replace(normalize(p, NFKD), '[̀-ͯ]', '', 'g') collate "C"),
                                     '[\x01-\x2f\x3a-\x40\x5b-\x60\x7b-\x7f]+', ' ', 'g')), '')
$$;

create table bnx.party_alias(
  id uuid primary key, party_id uuid not null references bnx.party,
  alias text not null check (length(alias) between 1 and 200), alias_key text not null,
  event text not null check (event in ('set','ended')),
  recorded_by uuid not null references bnx.member, recorded_version bigint not null, recorded_at timestamptz not null default now());
create index party_alias_key on bnx.party_alias(alias_key);
create trigger t_append_only before update or delete on bnx.party_alias for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('party_alias','E');

-- the Owner records another name a person's documents are printed with (an initial, a maiden name, a romanization)
create function bnx.cmd_record_party_alias(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _k text; _ev text := coalesce(cmd->>'event', 'set'); v bigint;
        nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'record_party_alias', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'party_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'party_id'); end;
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

-- the persons a document's printed names resolve to: every name must match exactly one person (by name or a current alias)
create function bnx.tax_names_resolve(p_names text[], out parties uuid[], out reason text)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare n text; _key text; hit uuid[];
begin
  parties := '{}';
  foreach n in array p_names loop
    _key := bnx.name_key(n);
    hit := array(select distinct c.id from (
                   select p.id, bnx.name_key(p.display_name) k from bnx.party p where p.kind = 'person'
                   union all select p.id, bnx.name_key(x) from bnx.party p, unnest(p.aliases) x where p.kind = 'person'
                   union all select l.party_id, l.alias_key from bnx.party_alias l
                    where not exists (select 1 from bnx.party_alias m where m.party_id = l.party_id and m.alias_key = l.alias_key
                                         and m.recorded_version > l.recorded_version)
                      and l.event = 'set') c
                  where _key is not null and c.k = _key order by 1);
    if cardinality(hit) = 0 then reason := 'TAXPAYER_UNKNOWN'; parties := '{}'; return; end if;
    if cardinality(hit) > 1 and reason is null then reason := 'TAXPAYER_AMBIGUOUS'; end if;
    parties := array(select distinct x from unnest(parties || hit) x order by 1);
  end loop;
  if reason is not null then parties := '{}'; end if;
end $$;

alter table bnx.tax_document alter column recorded_by drop not null,
  add column issuer_name text check (issuer_name is null or length(issuer_name) between 1 and 200),
  add column printed_names text[] check (printed_names is null or cardinality(printed_names) between 1 and 10),
  add column hold_reason text check (hold_reason in ('TAXPAYER_UNKNOWN','TAXPAYER_AMBIGUOUS','TAX_YEAR_UNKNOWN')),
  add column recorded_via text not null default 'app' check (recorded_via in ('app','executor')),
  add constraint tax_document_recorder check ((recorded_via = 'app') = (recorded_by is not null));

-- one filing step, from the app (the Owner) or the Executor (on arrival): validates, resolves printed names and writes one
-- filing per person, or one held filing with its reason. p_dry validates only.
create function bnx.tax_file(p_disc uuid, p_evidence jsonb, p_class text, p_party uuid, p_names text[], p_year int, p_juris text,
                             p_issued date, p_inst uuid, p_issuer_name text, p_acc uuid, p_amount text, p_currency text,
                             p_rev uuid, p_sup uuid, p_member uuid, p_via text, p_dry boolean) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare _rev bnx.tax_document; _sup bnx.tax_document; _mu int; _amt numeric; _who uuid[]; _reason text; v bigint; nid uuid; x uuid;
        out jsonb := '[]';
begin
  select * into _rev from bnx.tax_document where id = p_rev;
  select * into _sup from bnx.tax_document where id = p_sup;
  if p_amount is not null then
    select minor_units into _mu from bnx.currency where code = p_currency;
    _amt := bnx.fin_dec(p_amount, coalesce(_mu, 0), 16);
  end if;
  if coalesce(p_class, '') !~ '^[A-Z0-9_]{1,40}$'
     or (p_disc is null and jsonb_typeof(p_evidence) is distinct from 'object')
     or (p_evidence is not null and jsonb_typeof(p_evidence) <> 'object')
     or (p_disc is not null and not exists (select 1 from bnx_doc.document_discovery where id = p_disc))
     or (p_party is not null and not exists (select 1 from bnx.party where id = p_party))
     or (p_names is not null and (p_party is not null or p_rev is not null or cardinality(p_names) not between 1 and 10
                                  or exists (select 1 from unnest(p_names) n where n is null or length(n) not between 1 and 200)))
     or (p_year is not null and (p_year < 1990 or p_year > 2100))
     or coalesce(p_juris, 'CA') !~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$'
     or (p_inst is not null and not exists (select 1 from bnx.institution where id = p_inst))
     or (p_issuer_name is not null and length(p_issuer_name) not between 1 and 200)
     or (p_acc is not null and not exists (select 1 from bnx.account where id = p_acc))
     or (p_amount is not null and (_mu is null or _amt is null)) or (p_currency is not null and p_amount is null)
     or (p_rev is not null and (_rev.id is null or p_party is null or p_year is null or _rev.taxpayer_party_id <> p_party or _rev.tax_year <> p_year))
     or (p_sup is not null and (_sup.id is null or exists (select 1 from bnx.tax_document s where s.supersedes_id = _sup.id))) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'doc_class, evidence, taxpayer or printed_names, tax_year, jurisdiction, issuer, amount, revision_of or supersedes_id');
  end if;
  if p_dry then return null; end if;
  if p_names is not null then
    select r.parties, r.reason into _who, _reason from bnx.tax_names_resolve(p_names) r;
  else
    _who := case when p_party is null then '{}'::uuid[] else array[p_party] end;
    if p_party is null then _reason := 'TAXPAYER_UNKNOWN'; end if;
  end if;
  if _reason is null and p_year is null then _reason := 'TAX_YEAR_UNKNOWN'; end if;
  v := bnx.next_version();
  -- filed: one filing per person; held: one filing, with the person only when the tax year alone is unknown for one person
  foreach x in array case when _reason is null then _who
                          else array[case when _reason = 'TAX_YEAR_UNKNOWN' and cardinality(_who) = 1 then _who[1] end] end loop
    nid := gen_random_uuid();
    insert into bnx.tax_document(id, discovery_id, evidence_ref, doc_class, taxpayer_party_id, tax_year, jurisdiction, issued_on,
                                 issuer_institution_id, issuer_name, account_id, amount, currency, revision_of, supersedes_id,
                                 printed_names, hold_reason, recorded_by, recorded_via, recorded_version)
    values (nid, p_disc, p_evidence, p_class, x, case when _reason is null or _reason = 'TAX_YEAR_UNKNOWN' then p_year end,
            coalesce(p_juris, 'CA'), p_issued, p_inst, p_issuer_name, p_acc, _amt, case when _amt is not null then p_currency end,
            _rev.id, _sup.id, p_names, _reason, case when p_via = 'app' then p_member end, p_via, v);
    out := out || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('tax_document_id', nid, 'taxpayer_party_id', x,
             'state', case when _reason is null then 'FILED' else 'HELD_FOR_REVIEW' end)));
  end loop;
  return jsonb_strip_nulls(jsonb_build_object('filings', out, 'state', case when _reason is null then 'FILED' else 'HELD_FOR_REVIEW' end,
                                              'hold_reason', _reason, 'ledger_version', v));
end $$;

create or replace function bnx.cmd_file_tax_document(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; r jsonb; _disc uuid; _p uuid; _y int; _iss date; _inst uuid; _acc uuid;
        _rev uuid; _sup uuid; _names text[];
begin
  perform bnx.require(a, 3);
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
  r := bnx.tax_file(_disc, cmd->'evidence_ref', cmd->>'doc_class', _p, _names, _y, cmd->>'jurisdiction', _iss, _inst, cmd->>'issuer_name',
                    _acc, cmd->>'amount', cmd->>'currency', _rev, _sup, a.member_id, 'app', false);
  perform bnx.audit(a, 'file_tax_document', jsonb_build_object('filings', jsonb_array_length(r->'filings'), 'doc_class', cmd->>'doc_class',
                                                               'state', r->>'state'), cmd, (r->>'ledger_version')::bigint);
  return bnx.idem_end(a, 'file_tax_document', cmd, r || jsonb_build_object('tax_document_id', r->'filings'->0->'tax_document_id'));
end $$;

-- the Executor's extraction carried by a DOC_PROCESS verdict: only these keys, each of its type
create function bnx.tax_extract_args(p jsonb, out ok boolean, out y int, out iss date, out names text[])
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
begin
  ok := false;
  if jsonb_typeof(p) <> 'object' or exists (select 1 from jsonb_object_keys(p) k
       where k not in ('tax_year','printed_names','jurisdiction','issued_on','issuer_name','amount','currency')) then return; end if;
  if (p ? 'printed_names' and jsonb_typeof(p->'printed_names') <> 'array')
     or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(p->'printed_names') = 'array' then p->'printed_names' else '[]' end) e
                 where jsonb_typeof(e) <> 'string')
     or exists (select 1 from jsonb_each(p) e where e.key <> 'printed_names' and e.key <> 'tax_year' and jsonb_typeof(e.value) not in ('string','null'))
     or (p ? 'tax_year' and jsonb_typeof(p->'tax_year') not in ('number','null')) then return; end if;
  begin y := (p->>'tax_year')::int; iss := (p->>'issued_on')::date;
  exception when others then return; end;
  -- an extraction without a printed name resolves to nobody: held, never guessed
  names := nullif(coalesce(array(select e from jsonb_array_elements_text(p->'printed_names') e), '{}'), '{}');
  ok := true;
end $$;

-- 9011 body; changes marked "9074"
create or replace function bnx.wrk_doc_validated(p_staging uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; pl jsonb; did uuid; st text; sha bytea; res text; nxt text; d record; nm text; qh boolean; ih boolean;
        why text; tx record; tf jsonb;                                                                                      -- 9074
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select * into s from bnx_intake.staging_payload where id = p_staging for update;
  if not found or s.stg_kind <> 'doc_validated' then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if s.state in ('PROMOTED','REJECTED') then return s.result; end if;
  pl := s.payload;
  if not bnx.doc_payload_keys_ok(pl, array['discovery_id','sha256','sin_detector_version','scan_result','rule_codes','locators','doc_class',
                                         'class_uncertain','sin_bearing','tax']) then                                  -- 9074
    return bnx.doc_reject(p_staging, 'UNKNOWN_FIELD'); end if;
  if coalesce(pl->>'sha256', '') !~ '^[0-9a-f]{64}$' or not bnx.doc_locators_ok(coalesce(pl->'locators', '[]'))
     or jsonb_typeof(coalesce(pl->'rule_codes', '[]')) <> 'array'
     or exists (select 1 from jsonb_array_elements_text(coalesce(pl->'rule_codes', '[]')) r where r !~ '^R_[A-Z0-9_]{1,30}$') then
    return bnx.doc_reject(p_staging, 'VALIDATION_FAILED'); end if;
  if pl->>'sin_detector_version' is distinct from bnx.sin_detector_spec()->>'version' then
    return bnx.doc_reject(p_staging, 'DETECTOR_VERSION_STALE'); end if;
  begin did := (pl->>'discovery_id')::uuid; exception when others then return bnx.doc_reject(p_staging, 'VALIDATION_FAILED'); end;
  select * into d from bnx_doc.document_discovery where id = did for update;
  if not found then return bnx.doc_reject(p_staging, 'DISCOVERY_UNKNOWN'); end if;
  -- 9074: the Executor's tax extraction of a TAX-module document, checked before anything is stored
  if pl ? 'tax' then
    select * into tx from bnx.tax_extract_args(pl->'tax');
    if d.module <> 'TAX' or not tx.ok or nullif(pl->>'doc_class', '') is null then return bnx.doc_reject(p_staging, 'VALIDATION_FAILED'); end if;
    begin
      perform bnx.tax_file(did, null, pl->>'doc_class', null, tx.names, tx.y, pl->'tax'->>'jurisdiction', tx.iss, null,
                           pl->'tax'->>'issuer_name', null, pl->'tax'->>'amount', pl->'tax'->>'currency', null, null, null, 'executor', true);
    exception when sqlstate 'P0422' then return bnx.doc_reject(p_staging, 'VALIDATION_FAILED'); end;
  end if;
  st := bnx.doc_state(did);
  if st in ('QUARANTINED','INVALIDATED') then return bnx.doc_reject(p_staging, 'TERMINAL_STATE'); end if;
  if st = 'SCANNING' then return bnx.doc_reject(p_staging, 'SCAN_IN_PROGRESS'); end if;
  sha := decode(pl->>'sha256', 'hex'); res := pl->>'scan_result';
  -- 9011 review R-07 (A1-OD-2, §5.3 "terminal for that SHA-256"): bytes once quarantined stay quarantined under every later
  -- discovery and every detector version; bytes left SCAN_INCOMPLETE under the current detector are not admitted on a
  -- different verdict for the same bytes and version (the database, not the Executor build, holds this memory)
  qh := exists (select 1 from bnx_doc.document_scan x where x.sha256 = sha and x.scan_result = 'SIN_CANDIDATE');
  ih := exists (select 1 from bnx_doc.document_scan x where x.sha256 = sha and x.scan_result = 'SCAN_INCOMPLETE'
                   and x.sin_detector_version = pl->>'sin_detector_version');
  -- the SCANNING transition is checked against the previous scan before the new verdict is stored; both or neither
  begin
    perform bnx.doc_event(did, 'SCANNING', null, p_staging);
    insert into bnx_doc.document_scan(discovery_id, sha256, sin_detector_version, scan_result, rule_codes, locators, doc_class,
                                      class_uncertain, sin_bearing, staging_id)
    values (did, sha, pl->>'sin_detector_version', res, array(select jsonb_array_elements_text(coalesce(pl->'rule_codes', '[]'))),
            coalesce(pl->'locators', '[]'), nullif(pl->>'doc_class', ''), coalesce((pl->>'class_uncertain')::boolean, true),
            coalesce((pl->>'sin_bearing')::boolean, false), p_staging);
  exception
    when sqlstate 'P0409' then return bnx.doc_reject(p_staging, 'RESCAN_NOT_ALLOWED');
    when check_violation or not_null_violation or invalid_text_representation then return bnx.doc_reject(p_staging, 'VALIDATION_FAILED');
  end;
  -- notification metadata keys are fixed (9010); a file name is included only when it contains no digit at all (DOC-SIN-08)
  nm := case when d.original_name is null or d.original_name ~ '[0-9]' then null else left(d.original_name, 80) end;
  why := res;
  if res <> 'SIN_CANDIDATE' and qh then why := 'QUARANTINED_HASH'; res := 'SIN_CANDIDATE';
  elsif res = 'PASSED' and ih then why := 'INCOMPLETE_HASH'; res := 'SCAN_INCOMPLETE';
  end if;
  if res = 'SIN_CANDIDATE' then
    nxt := 'QUARANTINED';
    perform bnx.notify('EXCEPTION', 'SIN_QUARANTINE:' || encode(sha, 'hex'), true,
                       jsonb_strip_nulls(jsonb_build_object('kind', 'SIN_CANDIDATE_QUARANTINED', 'source_id', d.module, 'record_key', did, 'masked_subject', nm,
                                          'caveat', 'replace the Inbox file with a newly redacted copy')));
  elsif res = 'SCAN_INCOMPLETE' then
    nxt := 'SCAN_INCOMPLETE';
    perform bnx.notify('EXCEPTION', 'SCAN_INCOMPLETE:' || encode(sha, 'hex') || ':' || (pl->>'sin_detector_version'), true,
                       jsonb_strip_nulls(jsonb_build_object('kind', 'SCAN_INCOMPLETE', 'source_id', d.module, 'record_key', did, 'masked_subject', nm)));
  elsif not bnx.doc_needs_declaration(did) then
    nxt := 'ADMISSIBLE';
  elsif exists (select 1 from bnx_doc.document_declaration x where x.discovery_id = did and x.sha256 = sha) then
    nxt := 'ADMISSIBLE';
  else
    nxt := 'PENDING_DECLARATION';
    perform bnx.notify('EXCEPTION', 'DECLARE:' || did || ':' || encode(sha, 'hex'), true,
                       jsonb_strip_nulls(jsonb_build_object('kind', 'REDACTION_DECLARATION_PENDING', 'source_id', d.module, 'record_key', did, 'masked_subject', nm)));
  end if;
  perform bnx.doc_event(did, nxt, why, p_staging);
  -- 9074: filed on arrival (BR-TAX-4, CR-06), whatever the scan verdict (D9 keeps originals as issued); a re-scan of a
  -- document already filed files nothing again
  if pl ? 'tax' then
    if exists (select 1 from bnx.tax_documents_at((select version from bnx.ledger_state)) t where t.discovery_id = did) then
      tf := jsonb_build_object('state', 'ALREADY_FILED');
    else
      tf := bnx.tax_file(did, null, pl->>'doc_class', null, tx.names, tx.y, pl->'tax'->>'jurisdiction', tx.iss, null,
                         pl->'tax'->>'issuer_name', null, pl->'tax'->>'amount', pl->'tax'->>'currency', null, null, null, 'executor', false);
    end if;
  end if;
  return bnx.doc_done(p_staging, jsonb_strip_nulls(jsonb_build_object('status', 'PROMOTED', 'discovery_id', did, 'state', nxt,
                      'reason', case when why in ('QUARANTINED_HASH', 'INCOMPLETE_HASH') then why end, 'tax_filing', tf)));  -- 9074
end $$;

-- 9073 body; changes marked "9074" (the full view also shows how a document was filed or why it is held)
create or replace function bnx.q_tax_documents(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _p uuid; _y int; vis uuid[]; _partial boolean; warn text[] := '{}'; _docs jsonb;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin _p := (q->>'taxpayer_party_id')::uuid; _y := (q->>'tax_year')::int;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id or tax_year'); end;
  vis := array(select bnx.actor_visible_acs(a));
  _partial := exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
                       where acc.state = 'active' and not ac.id = any(vis));
  if _partial then warn := array_append(warn, 'PARTIAL_SCOPE'::text); end if;
  with d as (select x.* from bnx.tax_documents_at(v) x
              where (_p is null or x.taxpayer_party_id = _p) and (_y is null or x.tax_year = _y)
                -- a partial view: only filed documents tied to an account whose every account-currency it sees
                and (not _partial or (x.taxpayer_party_id is not null and x.tax_year is not null and x.account_id is not null
                      and not exists (select 1 from bnx.account_currency ac where ac.account_id = x.account_id and not ac.id = any(vis))))),
       r as (select d.*, bnx.tax_document_revision(d.id) revision, s.sha256, dc.original_name, dc.name_withheld
               from d left join bnx_doc.document_discovery dc on dc.id = d.discovery_id
               left join lateral (select * from bnx.doc_latest_scan(d.discovery_id)) s on d.discovery_id is not null)
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('tax_document_id', r.id, 'doc_class', r.doc_class,
           'state', case when r.taxpayer_party_id is null or r.tax_year is null then 'HELD_FOR_REVIEW' else 'FILED' end,
           'taxpayer_party_id', r.taxpayer_party_id, 'tax_year', r.tax_year, 'jurisdiction', r.jurisdiction, 'issued_on', r.issued_on,
           'issuer_institution_id', r.issuer_institution_id, 'account_id', r.account_id, 'amount', bnx.fin_money(r.amount, 4), 'currency', r.currency,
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

-- ========================================================================================================= tax package
-- information slips: issued by a payer for a tax year and expected again while the source continues
create function bnx.tax_slip_class(p_class text) returns boolean
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select coalesce(p_class = any(array['T3','T4','T4A','T4A_P','T4A_OAS','T4E','T4RSP','T4RIF','T4FHSA','T5','T5007','T5008','T5013',
                                      'NR4','RC62']) or p_class ~ '^RL[0-9]{1,2}$', false)
$$;

create function bnx.csv_field(p text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case when p is null then '' when p ~ '[",\r\n]' then '"' || replace(p, '"', '""') || '"' else p end
$$;

create table bnx.tax_package(
  id uuid primary key, taxpayer_party_id uuid not null references bnx.party,
  tax_year int not null check (tax_year between 1990 and 2100),
  jurisdiction text not null check (jurisdiction ~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$'),
  index_csv text not null, index_sha256 bytea not null check (octet_length(index_sha256) = 32),
  missing_csv text not null, missing_sha256 bytea not null check (octet_length(missing_sha256) = 32),
  files jsonb not null check (jsonb_typeof(files) = 'array'),
  package_sha256 bytea not null check (octet_length(package_sha256) = 32),
  recorded_by uuid not null references bnx.member, recorded_version bigint not null, recorded_at timestamptz not null default now());
create index tax_package_ty on bnx.tax_package(taxpayer_party_id, tax_year, jurisdiction, recorded_version);
create trigger t_append_only before update or delete on bnx.tax_package for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('tax_package','E');

-- the package content of one taxpayer-year at version V: index rows, missing rows, copy plan (deterministic order)
create function bnx.tax_package_content(p_party uuid, p_year int, p_juris text, p_v bigint, p_ledger_missing jsonb)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare _rows jsonb; _miss jsonb; _idx text; _mcsv text; _none jsonb;
begin
  -- the taxpayer-year's current filings whose original is in the document pipeline (scanned: its SHA-256 is known)
  with d as (select t.*, dc.source_kind, dc.source_file_id, dc.head_revision_id, dc.mail_message_id, dc.mime_part,
                    case when dc.name_withheld then null else dc.original_name end oname, s.sha256,
                    coalesce(i.name_en, i.name_zh, t.issuer_name) issuer, bnx.tax_document_revision(t.id) revision,
                    (select c.minor_units from bnx.currency c where c.code = t.currency) mu
               from bnx.tax_documents_at(p_v) t
               left join bnx_doc.document_discovery dc on dc.id = t.discovery_id
               left join lateral (select * from bnx.doc_latest_scan(t.discovery_id)) s on t.discovery_id is not null
               left join bnx.institution i on i.id = t.issuer_institution_id
              where t.taxpayer_party_id = p_party and t.tax_year = p_year and t.jurisdiction = p_juris)
  select coalesce(jsonb_agg(jsonb_build_object('tax_document_id', d.id, 'doc_class', d.doc_class, 'issuer', d.issuer, 'revision', d.revision,
                    'amount', case when d.amount is not null then to_char(d.amount, 'FM999999999999990' || case when d.mu > 0 then '.' || repeat('0', d.mu) else '' end) end,
                    'currency', d.currency, 'original_name', d.oname, 'sha256', encode(d.sha256, 'hex'),
                    'discovery_id', d.discovery_id, 'source_kind', d.source_kind, 'source_file_id', d.source_file_id,
                    'head_revision_id', d.head_revision_id, 'mail_message_id', d.mail_message_id, 'mime_part', d.mime_part)
                  order by d.doc_class collate "C", d.issuer collate "C" nulls first, d.revision, d.oname collate "C" nulls first, d.sha256) filter (where d.sha256 is not null), '[]'),
         coalesce(jsonb_agg(d.id order by d.id) filter (where d.sha256 is null), '[]')
    into _rows, _none from d;
  -- expected but missing: (a) a slip class received from an issuer (for an account) in the previous year and not this year
  -- (an issuer is its registry institution, else its printed name in comparison form)
  with ty as (select t.doc_class, t.tax_year, t.account_id, coalesce(i.name_en, i.name_zh, t.issuer_name) issuer,
                     coalesce(t.issuer_institution_id::text, bnx.name_key(t.issuer_name)) ik
                from bnx.tax_documents_at(p_v) t left join bnx.institution i on i.id = t.issuer_institution_id
               where t.taxpayer_party_id = p_party and t.tax_year in (p_year - 1, p_year) and t.jurisdiction = p_juris),
       prev as (select distinct doc_class, ik, account_id, min(issuer collate "C") over (partition by doc_class, ik, account_id) issuer
                  from ty where tax_year = p_year - 1 and bnx.tax_slip_class(doc_class)),
       cur as (select distinct doc_class, ik, account_id from ty where tax_year = p_year),
       a as (select 'PREVIOUS_YEAR_SLIP' basis, p.doc_class, p.issuer, acc.label account
               from prev p left join bnx.account acc on acc.id = p.account_id
              where not exists (select 1 from cur c where c.doc_class = p.doc_class and c.ik is not distinct from p.ik
                                   and c.account_id is not distinct from p.account_id)),
       -- (b) taxable ledger income on an account with no slip of the year (RP-16 MISSING_EVIDENCE), unless a slip document
       --     of this taxpayer-year is filed for that account
       b as (select 'LEDGER_INCOME' basis, null::text doc_class, coalesce(i.name_en, i.name_zh) issuer, acc.label account
               from jsonb_array_elements(coalesce(p_ledger_missing, '[]')) m
               join bnx.account acc on acc.id = (m->>'account_id')::uuid left join bnx.institution i on i.id = acc.institution_id
              where not exists (select 1 from cur c where c.account_id = acc.id and bnx.tax_slip_class(c.doc_class))),
       u as (select * from a union all select * from b)
  select coalesce(jsonb_agg(jsonb_build_object('basis', u.basis, 'doc_class', u.doc_class, 'issuer', u.issuer, 'account', u.account)
                  order by u.basis collate "C", u.doc_class collate "C" nulls first, u.issuer collate "C" nulls first,
                           u.account collate "C" nulls first), '[]')
    into _miss from u;
  _idx := 'document_type,issuer,tax_year,revision,amount,currency,original_name,sha256' || E'\r\n' ||
          coalesce((select string_agg(concat_ws(',', bnx.csv_field(r->>'doc_class'), bnx.csv_field(r->>'issuer'), p_year::text, r->>'revision',
                                                bnx.csv_field(r->>'amount'), bnx.csv_field(r->>'currency'), bnx.csv_field(r->>'original_name'),
                                                r->>'sha256') || E'\r\n', '' order by n)
                      from jsonb_array_elements(_rows) with ordinality x(r, n)), '');
  _mcsv := 'basis,document_type,issuer,account,tax_year' || E'\r\n' ||
           coalesce((select string_agg(concat_ws(',', r->>'basis', bnx.csv_field(r->>'doc_class'), bnx.csv_field(r->>'issuer'),
                                                 bnx.csv_field(r->>'account'), p_year::text) || E'\r\n', '' order by n)
                       from jsonb_array_elements(_miss) with ordinality x(r, n)), '');
  return jsonb_build_object('rows', _rows, 'missing', _miss, 'index_csv', _idx, 'missing_csv', _mcsv, 'without_original', _none);
end $$;

create function bnx.cmd_create_tax_package(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _y int; _j text := coalesce(cmd->>'jurisdiction', 'CA'); v bigint;
        c jsonb; _lm jsonb; _ih bytea; _mh bytea; _ph bytea; _files jsonb; prev bnx.tax_package; nid uuid := gen_random_uuid(); out jsonb;
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'create_tax_package', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id or tax_year'); end;
  if _p is null or not exists (select 1 from bnx.party where id = _p) or _y is null or _y < 1990 or _y > 2100
     or _j !~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id, tax_year or jurisdiction'); end if;
  select version into v from bnx.ledger_state;
  -- RP-16's expected-but-missing slips of this taxpayer-year (CA only: RP-16 is the Canadian calendar-year report)
  if _j = 'CA' then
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

create function bnx.q_tax_package(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; k bnx.tax_package; vis uuid[];
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  vis := array(select bnx.actor_visible_acs(a));
  -- a package holds every document of a taxpayer-year: the full view (the Owner) only
  if exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
              where acc.state = 'active' and not ac.id = any(vis)) then
    perform bnx.fail('FORBIDDEN_SCOPE', 'P0403', 'a tax package needs the full view'); end if;
  begin select * into k from bnx.tax_package where id = (q->>'package_id')::uuid and recorded_version <= v;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'package_id'); end;
  if k.id is null then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  return bnx.rpt_envelope(a, v, current_date, null, '{}') || jsonb_build_object('report', 'BR-TAX-8/package', 'package_id', k.id,
           'taxpayer_party_id', k.taxpayer_party_id, 'tax_year', k.tax_year, 'jurisdiction', k.jurisdiction,
           'index_csv', k.index_csv, 'index_sha256', encode(k.index_sha256, 'hex'), 'missing_csv', k.missing_csv,
           'missing_sha256', encode(k.missing_sha256, 'hex'), 'package_sha256', encode(k.package_sha256, 'hex'), 'files', k.files,
           'evidence_refs', '[]'::jsonb);
end $$;

insert into bnx.function_scope values
 ('cmd_record_party_alias', null, false, false, false, 'app only (tier 3)'),
 ('cmd_create_tax_package', null, false, false, false, 'app only (tier 3)');
-- q_tax_package has no function_scope row: the app only (no AI connection can be consented to it)

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_create_tax_package(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_create_tax_package","description":"command create_tax_package","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"jurisdiction":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.create_tax_package","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/create_tax_package","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_file_tax_document(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_file_tax_document","description":"command file_tax_document","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"amount":{},"currency":{},"discovery_id":{"format":"uuid","type":"string"},"doc_class":{},"evidence_ref":{},"issued_on":{"format":"date","type":"string"},"issuer_institution_id":{"format":"uuid","type":"string"},"issuer_name":{},"jurisdiction":{},"printed_names":{"type":"array"},"revision_of":{"format":"uuid","type":"string"},"supersedes_id":{"format":"uuid","type":"string"},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.file_tax_document","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/file_tax_document","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_party_alias(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_party_alias","description":"command record_party_alias","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"alias":{},"event":{},"party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_party_alias","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_party_alias","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_tax_package(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_tax_package","description":"query tax_package","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"package_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.tax_package","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/tax_package","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
