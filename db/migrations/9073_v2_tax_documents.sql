-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9073_v2_tax_documents.sql -- BR V2.1 WP6: BR-TAX-2, BR-TAX-4 (index part), CR-06 filing; AT-BR-S10 (and AT-BR-S36 filing).
-- docs/v2/WP6_Tax_Income_Slips.md. The Tax Knowledge index: every tax document (slip, receipt, return, assessment,
-- reassessment, correspondence) filed to a taxpayer, tax year and jurisdiction, or held for review when either is unknown.
--   NEW    bnx.tax_document (append-only): one filing of one document (the original stays in the 9011 pipeline,
--          discovery_id, or is cited by evidence_ref); document class as in 9011; issuer institution; amount where
--          extracted; a reassessment is a new revision of the assessment (revision_of), both kept; a later filing of the
--          same document replaces an earlier one (supersedes_id), e.g. a held document once its taxpayer is known.
--   NEW    cmd_file_tax_document (tier 3, app only).
--   NEW    q_tax_documents (finance.read, fin.tax.documents): current filings with state FILED or HELD_FOR_REVIEW,
--          revision number of an assessment chain, the original's SHA-256 and name from the pipeline.
-- Owner decision applied (standing rule 2026-12-16, recorded in the WP6 doc): least privilege for partial views. A
-- connection that does not see every account sees only filed documents tied to an account it sees in full (a slip or an
-- account's tax summary); returns, assessments, receipts and held documents are for the full view (the Owner) only.
set role bnx_definer;

create table bnx.tax_document(
  id uuid primary key, discovery_id uuid references bnx_doc.document_discovery,
  evidence_ref jsonb check (evidence_ref is null or jsonb_typeof(evidence_ref) = 'object'),
  doc_class text not null check (doc_class ~ '^[A-Z0-9_]{1,40}$'),
  taxpayer_party_id uuid references bnx.party, tax_year int check (tax_year between 1990 and 2100),
  jurisdiction text not null default 'CA' check (jurisdiction ~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$'),
  issued_on date, issuer_institution_id uuid references bnx.institution, account_id uuid references bnx.account,
  amount numeric(20,4) check (amount >= 0), currency char(3) references bnx.currency,
  revision_of uuid references bnx.tax_document, supersedes_id uuid references bnx.tax_document,
  recorded_by uuid not null references bnx.member, recorded_version bigint not null, recorded_at timestamptz not null default now(),
  check (discovery_id is not null or evidence_ref is not null), check ((amount is null) = (currency is null)),
  check (revision_of is null or (taxpayer_party_id is not null and tax_year is not null)));
create index tax_document_ty on bnx.tax_document(taxpayer_party_id, tax_year);
create trigger t_append_only before update or delete on bnx.tax_document for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('tax_document','E');
insert into bnx.flag_enforcement_point values ('tax_document','account_id','INSERT','9073','bnx');
create trigger t_scope_flag_tax_document before insert on bnx.tax_document for each row execute function bnx.trg_scope_flag('account_id');

-- the current filing of a document at version V (not replaced by a later filing)
create function bnx.tax_documents_at(p_v bigint) returns setof bnx.tax_document
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select d.* from bnx.tax_document d where d.recorded_version <= p_v
     and not exists (select 1 from bnx.tax_document s where s.supersedes_id = d.id and s.recorded_version <= p_v)
$$;

create function bnx.cmd_file_tax_document(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _disc uuid; _p uuid; _y int; _iss date; _inst uuid; _acc uuid; _rev bnx.tax_document;
        _sup bnx.tax_document; _amt numeric; _mu int; v bigint; nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'file_tax_document', cmd); if rc is not null then return rc; end if;
  begin _disc := (cmd->>'discovery_id')::uuid; _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int;
        _iss := (cmd->>'issued_on')::date; _inst := (cmd->>'issuer_institution_id')::uuid; _acc := (cmd->>'account_id')::uuid;
        select * into _rev from bnx.tax_document where id = (cmd->>'revision_of')::uuid;
        select * into _sup from bnx.tax_document where id = (cmd->>'supersedes_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ids, tax_year or issued_on'); end;
  if cmd ? 'amount' then
    select minor_units into _mu from bnx.currency where code = cmd->>'currency';
    _amt := bnx.fin_dec(cmd->>'amount', coalesce(_mu, 0), 16);
  end if;
  if coalesce(cmd->>'doc_class', '') !~ '^[A-Z0-9_]{1,40}$'
     or (_disc is null and jsonb_typeof(cmd->'evidence_ref') is distinct from 'object')
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object')
     or (_disc is not null and not exists (select 1 from bnx_doc.document_discovery where id = _disc))
     or (_p is not null and not exists (select 1 from bnx.party where id = _p))
     or (_y is not null and (_y < 1990 or _y > 2100))
     or coalesce(cmd->>'jurisdiction', 'CA') !~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$'
     or (_inst is not null and not exists (select 1 from bnx.institution where id = _inst))
     or (_acc is not null and not exists (select 1 from bnx.account where id = _acc))
     or (cmd ? 'amount' and (_mu is null or _amt is null)) or (cmd ? 'currency' and not cmd ? 'amount')
     or (cmd ? 'revision_of' and (_rev.id is null or _p is null or _y is null or _rev.taxpayer_party_id <> _p or _rev.tax_year <> _y))
     or (cmd ? 'supersedes_id' and (_sup.id is null or exists (select 1 from bnx.tax_document s where s.supersedes_id = _sup.id))) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'doc_class, evidence, taxpayer, tax_year, jurisdiction, issuer, amount, revision_of or supersedes_id');
  end if;
  v := bnx.next_version();
  insert into bnx.tax_document(id, discovery_id, evidence_ref, doc_class, taxpayer_party_id, tax_year, jurisdiction, issued_on,
                               issuer_institution_id, account_id, amount, currency, revision_of, supersedes_id, recorded_by, recorded_version)
  values (nid, _disc, cmd->'evidence_ref', cmd->>'doc_class', _p, _y, coalesce(cmd->>'jurisdiction', 'CA'), _iss, _inst, _acc, _amt,
          case when _amt is not null then cmd->>'currency' end, _rev.id, _sup.id, a.member_id, v);
  perform bnx.audit(a, 'file_tax_document', jsonb_build_object('tax_document_id', nid, 'doc_class', cmd->>'doc_class',
                                                               'state', case when _p is null or _y is null then 'HELD_FOR_REVIEW' else 'FILED' end), cmd, v);
  return bnx.idem_end(a, 'file_tax_document', cmd, jsonb_build_object('tax_document_id', nid, 'ledger_version', v,
                      'state', case when _p is null or _y is null then 'HELD_FOR_REVIEW' else 'FILED' end));
end $$;

-- 1 for an original filing, 2 for its first revision (a reassessment), and so on
create function bnx.tax_document_revision(p_id uuid) returns int
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with recursive c(id, n) as (select p_id, 1 union all
                              select t.revision_of, c.n + 1 from c join bnx.tax_document t on t.id = c.id where t.revision_of is not null)
  select max(n) from c
$$;

create function bnx.q_tax_documents(cred jsonb, q jsonb) returns jsonb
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
           'original_sha256', encode(r.sha256, 'hex'), 'original_name', case when not coalesce(r.name_withheld, false) then r.original_name end,
           'evidence_ref', r.evidence_ref))
           order by r.taxpayer_party_id nulls first, r.tax_year nulls first, r.doc_class, r.issued_on, r.recorded_version, r.id), '[]')
    into _docs from r;
  if exists (select 1 from jsonb_array_elements(_docs) e where e->>'state' = 'HELD_FOR_REVIEW') then
    warn := array_append(warn, 'HELD_FOR_REVIEW'::text); end if;
  return bnx.rpt_envelope(a, v, current_date, null, warn) || jsonb_build_object('report', 'BR-TAX-4/index', 'documents', _docs,
           'evidence_refs', '[]'::jsonb);
end $$;

insert into bnx.function_scope values
 ('cmd_file_tax_document', null, false, false, false, 'app only (tier 3)'),
 ('q_tax_documents', 'finance.read', false, false, true, 'fin.tax.documents');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_file_tax_document(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_file_tax_document","description":"command file_tax_document","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"amount":{},"currency":{},"discovery_id":{"format":"uuid","type":"string"},"doc_class":{},"evidence_ref":{},"issued_on":{"format":"date","type":"string"},"issuer_institution_id":{"format":"uuid","type":"string"},"jurisdiction":{},"revision_of":{"format":"uuid","type":"string"},"supersedes_id":{"format":"uuid","type":"string"},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.file_tax_document","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/file_tax_document","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_tax_documents(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_tax_documents","description":"query tax_documents","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.tax.documents","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/tax_documents","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
