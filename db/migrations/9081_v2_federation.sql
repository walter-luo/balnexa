-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9081_v2_federation.sql -- BR V2.1 WP10 (BR-INST-2, finding V4-01): an optional, authorized, read-only federated view across
-- Balnexa instances; AT-BR-S15. docs/v2/WP10_Federation_Modules.md.
-- Each instance holds an Ed25519 key pair: the Worker keeps the private key (secret BNX_FED_PRIVATE_KEY, a JWK) and the installer
-- records the public key here (bnx.install_federation_key; no key, no federation). The Owner registers each peer instance (its
-- instance id, project, public key and gateway origin) and grants it account-currencies; both sides must do so. A peer asks
-- with a signed request that the Worker verifies (POST /fed/v1/query) before it calls bnx.fed_query as bnx_fed_reader (NOLOGIN
-- until the installer enables EXT-FED); the answer is signed by the answering Worker and verified by the asking one. A query
-- reads; it never writes a journal, a balance or a source row (the request log is its only write, for replay protection).
-- The federated view (q_federation_view in the app; the Worker answers it through wrk_federation_view with the verified peer
-- answers) shows every figure with its source instance, ledger version, dates and FX; a peer that did not answer, granted
-- nothing or answered for another request makes the view partial and is never inferred. Transfers between instances are legs
-- in Unresolved Funds (either kind) on granted account-currencies: the view proposes pairs (opposite direction, same currency
-- and amount, dates at most 7 days apart) as "probable"; a pair counts as internal (removed from the external flows) only after
-- the Owner of this instance confirms it (Owner decision 2026-12-16). Confirming records the pair here and posts nothing in
-- either ledger; the Unresolved Funds items stay as they are (no journal synchronization, BR-INST-2).
--   NEW    bnx_fed.instance_key_event, bnx_fed.peer, bnx_fed.peer_event, bnx_fed.grant_event, bnx_fed.request_log,
--          bnx_fed.transfer_pair, bnx_fed.transfer_pair_event (all append-only).
--   NEW    bnx.install_federation_key (installer), bnx.fed_peer_key and bnx.fed_query (bnx_fed_reader),
--          bnx.q_federation_view (app; peers not fetched), bnx.wrk_federation_view (Worker; with the verified peer answers),
--          bnx.q_fed_setup, bnx.cmd_fed_register_peer, bnx.cmd_fed_end_peer, bnx.cmd_fed_grant, bnx.cmd_fed_confirm_pair,
--          bnx.cmd_fed_withdraw_pair (Owner, app only), helpers bnx.federation_*.
-- Expand-only.
set role bnx_definer;

-- ================================================================================================================ tables
create table bnx_fed.instance_key_event(seq int primary key, event text not null check (event in ('activated','retired')),
  public_key text not null check (public_key ~ '^[A-Za-z0-9_-]{43}$'), key_sha256 text not null check (key_sha256 ~ '^[0-9a-f]{64}$'),
  recorded_at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx_fed.instance_key_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('instance_key_event','E');

create table bnx_fed.peer(id uuid primary key default gen_random_uuid(), instance_uid uuid not null unique,
  created_by uuid not null references bnx.member, created_at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx_fed.peer for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('peer','E');

create table bnx_fed.peer_event(peer_id uuid not null references bnx_fed.peer, seq int not null,
  event text not null check (event in ('registered','updated','ended')),
  project_id text not null check (length(btrim(project_id)) between 1 and 80), label text not null check (length(btrim(label)) between 1 and 80),
  public_key text not null check (public_key ~ '^[A-Za-z0-9_-]{43}$'), key_sha256 text not null check (key_sha256 ~ '^[0-9a-f]{64}$'),
  gateway_origin text not null check (gateway_origin ~ '^https://[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?(:[0-9]{1,5})?$'),
  by_member uuid not null references bnx.member, recorded_at timestamptz not null default now(), primary key (peer_id, seq));
create trigger t_append_only before update or delete on bnx_fed.peer_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('peer_event','E');

create table bnx_fed.grant_event(peer_id uuid not null references bnx_fed.peer, account_currency_id uuid not null references bnx.account_currency,
  seq int not null, event text not null check (event in ('granted','revoked')), by_member uuid not null references bnx.member,
  recorded_at timestamptz not null default now(), primary key (peer_id, account_currency_id, seq));
create trigger t_append_only before update or delete on bnx_fed.grant_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('grant_event','E');

create table bnx_fed.request_log(peer_id uuid not null references bnx_fed.peer, nonce text not null check (nonce ~ '^[A-Za-z0-9_-]{16,64}$'),
  requested_at timestamptz not null, received_at timestamptz not null default now(), as_of date not null, date_from date not null,
  ledger_version bigint not null, primary key (peer_id, nonce));
create trigger t_append_only before update or delete on bnx_fed.request_log for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('request_log','E');

create table bnx_fed.transfer_pair(id uuid primary key default gen_random_uuid(), peer_id uuid not null references bnx_fed.peer,
  local_item_id uuid not null references bnx.clearing_item, peer_item_id uuid not null, currency char(3) not null references bnx.currency,
  amount numeric(20,4) not null check (amount > 0), local_date date not null, peer_date date not null,
  local_direction text not null check (local_direction in ('out','in')), created_by uuid not null references bnx.member,
  created_at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx_fed.transfer_pair for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('transfer_pair','E');

create table bnx_fed.transfer_pair_event(pair_id uuid not null references bnx_fed.transfer_pair, seq int not null,
  event text not null check (event in ('confirmed','withdrawn')), by_member uuid not null references bnx.member,
  recorded_at timestamptz not null default now(), primary key (pair_id, seq));
create trigger t_append_only before update or delete on bnx_fed.transfer_pair_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('transfer_pair_event','E');

-- ================================================================================================================ helpers
-- an Ed25519 public key as 43 base64url characters (32 bytes, no padding); null when it is not one
create function bnx.federation_key_bytes(p text) returns bytea
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
declare b bytea;
begin
  if p is null or p !~ '^[A-Za-z0-9_-]{43}$' then return null; end if;
  b := decode(translate(p, '-_', '+/') || '=', 'base64');
  return case when length(b) = 32 then b end;
exception when others then return null;
end $$;

-- this instance's active key (none: federation is off)
create function bnx.federation_own_key() returns table(public_key text, key_sha256 text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select e.public_key, e.key_sha256 from bnx_fed.instance_key_event e
   where e.seq = (select max(x.seq) from bnx_fed.instance_key_event x) and e.event = 'activated'
$$;

-- every registered peer as its latest event says (state active or ended)
create function bnx.federation_peers()
returns table(peer_id uuid, instance_uid uuid, state text, project_id text, label text, public_key text, key_sha256 text,
              gateway_origin text, recorded_at timestamptz)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select p.id, p.instance_uid, case when e.event = 'ended' then 'ended' else 'active' end, e.project_id, e.label, e.public_key,
         e.key_sha256, e.gateway_origin, e.recorded_at
    from bnx_fed.peer p
    join bnx_fed.peer_event e on e.peer_id = p.id and e.seq = (select max(x.seq) from bnx_fed.peer_event x where x.peer_id = p.id)
$$;

-- the account-currencies a peer is granted now (before the module flags; bnx.fed_query also applies pol_enabled_acs)
create function bnx.federation_granted(p_peer uuid) returns setof uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select g.account_currency_id from bnx_fed.grant_event g
   where g.peer_id = p_peer and g.event = 'granted'
     and g.seq = (select max(x.seq) from bnx_fed.grant_event x where x.peer_id = g.peer_id and x.account_currency_id = g.account_currency_id)
$$;

-- every recorded transfer pair with its state (confirmed or withdrawn)
create function bnx.federation_pairs()
returns table(pair_id uuid, peer_id uuid, local_item_id uuid, peer_item_id uuid, currency char(3), amount numeric, local_date date,
              peer_date date, local_direction text, state text, recorded_at timestamptz)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select t.id, t.peer_id, t.local_item_id, t.peer_item_id, t.currency, t.amount, t.local_date, t.peer_date, t.local_direction,
         e.event, e.recorded_at
    from bnx_fed.transfer_pair t
    join bnx_fed.transfer_pair_event e on e.pair_id = t.id and e.seq = (select max(x.seq) from bnx_fed.transfer_pair_event x where x.pair_id = t.id)
$$;

-- The figures of a set of account-currencies at ledger version p_v for the window [p_from, p_as_of]: per account-currency the
-- opening (balance on the day before p_from) and closing balance with the FX rate to p_rc on p_as_of (rate, quality, date);
-- per currency the gross external inflow and outflow (net movement of each journal on the set; opening balances and a
-- correction pair both inside the window are left out); and the Unresolved Funds items opened on the set in the window (legs).
create function bnx.federation_figures(p_acs uuid[], p_from date, p_as_of date, p_rc text, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare accts jsonb; flows jsonb; legs jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
           'account_currency_id', x.id, 'account_label', x.label, 'account_kind', x.kind, 'institution', x.inst, 'currency', x.currency,
           'status', x.st, 'opening', bnx.rpt_m(x.oa, x.currency), 'closing', bnx.rpt_m(x.ca, x.currency),
           'fx', jsonb_build_object('rate', x.fx->>'rate', 'quality', x.fx->>'quality', 'rate_date', coalesce(x.fx->>'rate_date', x.fx->>'date')),
           'opening_rc', bnx.rpt_m(x.oa * (x.fx->>'rate')::numeric, p_rc), 'closing_rc', bnx.rpt_m(x.ca * (x.fx->>'rate')::numeric, p_rc))
           order by x.currency, x.label, x.id), '[]')
    into accts
    from (select ac.id, ac.currency, acc.label, acc.kind, bnx.rpt_inst_label(acc.institution_id, 'en') inst, f.fx,
                 case when c.status = 'ok' and o.status = 'ok' then 'ok' when c.status = 'ok' then 'OPENED_IN_PERIOD' else c.status end st,
                 case when c.status = 'ok' and o.status = 'ok' then o.amount end oa,
                 case when c.status = 'ok' then c.amount end ca
            from bnx.account_currency ac
            join bnx.account acc on acc.id = ac.account_id
            cross join lateral bnx.balance_at(ac.id, p_from - 1, p_v) o
            cross join lateral bnx.balance_at(ac.id, p_as_of, p_v) c
            cross join lateral (select bnx.fx_rate_at(ac.currency, p_rc, p_as_of, p_v) fx) f
           where ac.id = any(p_acs)) x;
  with la as (select ac.ledger_account_id, ac.currency from bnx.account_currency ac where ac.id = any(p_acs)),
       w as (select je.id, je.economic_type::text et
               from (select distinct vv.journal_id from bnx.visible_at(p_v) vv) vv
               join bnx.journal_entry je on je.id = vv.journal_id
              where je.economic_type::text <> 'opening_balance'
                and bnx.effective_posting_date(je.id, p_v) between p_from and p_as_of),
       cp as (select c.original_journal_id o, c.reversal_journal_id r from bnx.journal_correction c
               where c.recorded_version <= p_v and c.original_journal_id in (select id from w) and c.reversal_journal_id in (select id from w)),
       j as (select jl.journal_id, jl.currency, sum(jl.amount) net
               from w join bnx.journal_line jl on jl.journal_id = w.id
               join la on la.ledger_account_id = jl.ledger_account_id and la.currency = jl.currency
              where w.id not in (select o from cp) and w.id not in (select r from cp)
              group by jl.journal_id, jl.currency)
  select coalesce(jsonb_agg(jsonb_build_object('currency', f.currency, 'inflow', bnx.rpt_m(f.i, f.currency), 'outflow', bnx.rpt_m(f.o, f.currency))
           order by f.currency), '[]')
    into flows
    from (select j.currency, coalesce(sum(j.net) filter (where j.net > 0), 0) i, coalesce(-sum(j.net) filter (where j.net < 0), 0) o
            from j group by j.currency) f;
  select coalesce(jsonb_agg(jsonb_build_object('item_id', l.id, 'account_currency_id', l.account_currency_id, 'currency', l.currency,
           'kind', l.kind, 'amount', bnx.rpt_m(abs(l.amount), l.currency), 'direction', case when l.amount < 0 then 'out' else 'in' end,
           'date', l.d) order by l.d, l.id), '[]')
    into legs
    from (select c.id, c.account_currency_id, c.currency, c.kind, c.amount, bnx.effective_posting_date(c.opened_journal, p_v) d
            from bnx.clearing_item c
           where c.account_currency_id = any(p_acs) and bnx.journal_counts_at(c.opened_journal, p_v)) l
   where l.d between p_from and p_as_of;
  return jsonb_build_object('accounts', accts, 'flows', flows, 'legs', legs);
end $$;

-- ================================================================================================================ installer
-- The installer records this instance's federation public key (the Worker holds the private key); null retires the key and
-- turns federation off. Not callable at run time (install_*: no runtime EXECUTE).
create function bnx.install_federation_key(p_public_key text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare k bytea := bnx.federation_key_bytes(p_public_key); h text; cur record; s int;
begin
  if p_public_key is not null and k is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'public_key'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.fed.key'));
  select * into cur from bnx.federation_own_key();
  h := case when k is not null then encode(sha256(k), 'hex') end;
  if cur.key_sha256 is not distinct from h then return jsonb_build_object('key_sha256', h, 'changed', false); end if;
  s := coalesce((select max(seq) from bnx_fed.instance_key_event), 0);
  if cur.key_sha256 is not null then
    s := s + 1;
    insert into bnx_fed.instance_key_event(seq, event, public_key, key_sha256) values (s, 'retired', cur.public_key, cur.key_sha256);
  end if;
  if h is not null then
    insert into bnx_fed.instance_key_event(seq, event, public_key, key_sha256) values (s + 1, 'activated', p_public_key, h);
  end if;
  return jsonb_build_object('key_sha256', h, 'changed', true);
end $$;

-- ================================================================================================================ gateway path
-- The registered key of an active peer, for the Worker to verify a request signature (null: unknown, ended, or federation off).
create function bnx.fed_peer_key(p_instance_uid text) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare u uuid; p record;
begin
  if not exists (select 1 from bnx.federation_own_key()) then return null; end if;
  begin u := p_instance_uid::uuid; exception when others then return null; end;
  select * into p from bnx.federation_peers() x where x.instance_uid = u and x.state = 'active';
  if p.peer_id is null then return null; end if;
  return jsonb_build_object('peer_id', p.peer_id, 'public_key', p.public_key, 'key_sha256', p.key_sha256);
end $$;

-- A peer's query, after the Worker verified its signature with the key bnx.fed_peer_key returned (p_key_sha256: the digest of
-- the key that verified it). Request: {v: 1, from, to, as_of, date_from, reporting_currency, nonce, ts}. The answer holds only
-- the account-currencies granted to that peer and enabled by the module flags, at the current ledger version.
create function bnx.fed_query(req jsonb, p_key_sha256 text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare own record; me record; p record; d date; d0 date; rc text; ts timestamptz; n text; v bigint; acs uuid[]; withheld int;
begin
  select * into own from bnx.federation_own_key();
  if own.key_sha256 is null then perform bnx.fail('FED_DISABLED', 'P0404'); end if;
  if req is null or jsonb_typeof(req) <> 'object' or req->>'v' is distinct from '1' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'v'); end if;
  select * into me from bnx.instance_identity;
  begin
    select * into p from bnx.federation_peers() x where x.instance_uid = (req->>'from')::uuid and x.state = 'active';
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'from'); end;
  if p.peer_id is null then perform bnx.fail('FED_PEER_UNKNOWN', 'P0403'); end if;
  if p_key_sha256 is distinct from p.key_sha256 then perform bnx.fail('FED_KEY_MISMATCH', 'P0403'); end if;
  if req->>'to' is distinct from me.instance_uid::text then perform bnx.fail('FED_INSTANCE_MISMATCH', 'P0403'); end if;
  begin
    d := (req->>'as_of')::date; d0 := (req->>'date_from')::date; rc := req->>'reporting_currency'; ts := (req->>'ts')::timestamptz;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  n := req->>'nonce';
  if d is null or d0 is null or d0 > d or d - d0 > 3700 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date range'); end if;
  if rc is null or not exists (select 1 from bnx.currency c where c.code = rc) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  if n is null or n !~ '^[A-Za-z0-9_-]{16,64}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'nonce'); end if;
  if ts is null or abs(extract(epoch from now() - ts)) > 300 then perform bnx.fail('FED_STALE', 'P0409'); end if;
  select version into v from bnx.ledger_state;
  insert into bnx_fed.request_log(peer_id, nonce, requested_at, as_of, date_from, ledger_version) values (p.peer_id, n, ts, d, d0, v)
    on conflict do nothing;
  if not found then perform bnx.fail('FED_REPLAY', 'P0409'); end if;
  acs := array(select g from bnx.federation_granted(p.peer_id) g where g in (select bnx.pol_enabled_acs()) order by g);
  withheld := (select count(*) from bnx.federation_granted(p.peer_id) g where g not in (select bnx.pol_enabled_acs()));
  return jsonb_build_object('v', 1, 'instance_uid', me.instance_uid, 'project_id', me.project_id, 'to', p.instance_uid,
           'request_nonce', n, 'ledger_version', v, 'as_of', d, 'date_from', d0, 'reporting_currency', rc, 'generated_at', now(),
           'withheld_account_currencies', withheld,
           'confirmed_pairs', (select coalesce(jsonb_agg(jsonb_build_object('pair_id', x.pair_id, 'local_item_id', x.local_item_id,
                                 'peer_item_id', x.peer_item_id, 'currency', x.currency, 'amount', bnx.rpt_m(x.amount, x.currency))
                                 order by x.pair_id), '[]')
                                 from bnx.federation_pairs() x where x.peer_id = p.peer_id and x.state = 'confirmed'))
         || bnx.federation_figures(acs, d0, d, rc, v);
end $$;

-- ================================================================================================================ federated view
-- The view itself (shared by the app query and the Worker path). p_peers: null (not fetched) or the Worker's verified answers,
-- [{instance_uid, status: ok | UNREACHABLE | BAD_SIGNATURE | REFUSED | DISABLED, error?, response?}].
create function bnx.federation_view(a bnx.actor, p_d date, p_d0 date, p_rc text, p_v bigint, p_peers jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare me record; own jsonb; insts jsonb; p record; e jsonb; r jsonb; st text; err text; warn text[] := '{}'; pl jsonb := '{}';
        peer_rows jsonb := '[]'; pairs jsonb := '[]'; used_own text[] := '{}'; used_peer text[] := '{}'; x record; lo jsonb; lp jsonb;
        pst text; pc boolean; c record; tot jsonb; rtot jsonb; partial boolean := false; unm jsonb;
begin
  select * into me from bnx.instance_identity;
  own := bnx.federation_figures(array(select bnx.actor_visible_acs(a)), p_d0, p_d, p_rc, p_v);
  insts := jsonb_build_array(jsonb_build_object('role', 'self', 'instance_uid', me.instance_uid, 'project_id', me.project_id,
             'label', 'this instance', 'status', 'ok', 'ledger_version', p_v, 'as_of', p_d, 'date_from', p_d0, 'generated_at', now()) || own);
  for p in select * from bnx.federation_peers() where state = 'active' order by label, instance_uid loop
    e := (select pe.y from jsonb_array_elements(case when jsonb_typeof(p_peers) = 'array' then p_peers else '[]' end) pe(y)
           where pe.y->>'instance_uid' = p.instance_uid::text limit 1);
    r := null; err := null;
    if p_peers is null then st := 'NOT_FETCHED';
    elsif e is null then st := 'NO_RESPONSE';
    elsif e->>'status' is distinct from 'ok' then
      st := case when e->>'status' in ('UNREACHABLE', 'BAD_SIGNATURE', 'REFUSED', 'DISABLED') then e->>'status' else 'NO_RESPONSE' end;
      err := case when e->>'error' ~ '^[A-Z][A-Z_]{1,40}$' then e->>'error' end;
    else
      r := e->'response'; st := 'ok';
      if jsonb_typeof(r) <> 'object' or r->>'instance_uid' is distinct from p.instance_uid::text or r->>'to' is distinct from me.instance_uid::text
         or r->>'as_of' is distinct from p_d::text or r->>'date_from' is distinct from p_d0::text or r->>'reporting_currency' is distinct from p_rc
         or jsonb_typeof(r->'accounts') <> 'array' or jsonb_typeof(r->'flows') <> 'array' or jsonb_typeof(r->'legs') <> 'array'
         or coalesce(jsonb_typeof(r->'confirmed_pairs'), 'array') <> 'array' then
        st := 'MISMATCH';
      else
        begin                                                  -- every figure must read as a number, every id as a UUID
          perform sum(coalesce((y->>'opening')::numeric, 0) + coalesce((y->>'closing')::numeric, 0) + coalesce((y->>'opening_rc')::numeric, 0)
                      + coalesce((y->>'closing_rc')::numeric, 0) + coalesce((y->'fx'->>'rate')::numeric, 0)) + count((y->>'account_currency_id')::uuid)
            from jsonb_array_elements(r->'accounts') y;
          perform sum((y->>'inflow')::numeric + (y->>'outflow')::numeric) from jsonb_array_elements(r->'flows') y;
          perform sum((y->>'amount')::numeric) + count((y->>'item_id')::uuid) + count((y->>'date')::date)
            from jsonb_array_elements(r->'legs') y;
          perform count((y->>'local_item_id')::uuid) + count((y->>'peer_item_id')::uuid) from jsonb_array_elements(coalesce(r->'confirmed_pairs', '[]')) y;
          if exists (select 1 from jsonb_array_elements(r->'legs') y where y->>'direction' not in ('in', 'out') or y->>'direction' is null) then
            st := 'MISMATCH'; end if;
        exception when others then st := 'MISMATCH'; end;
        if st = 'ok' and jsonb_array_length(r->'accounts') = 0 then st := 'NO_GRANT'; end if;
      end if;
    end if;
    if st <> 'ok' then partial := true; warn := array_append(warn, 'PEER_' || st); end if;
    insts := insts || jsonb_build_array(jsonb_build_object('role', 'peer', 'peer_id', p.peer_id, 'instance_uid', p.instance_uid,
               'project_id', p.project_id, 'label', p.label, 'status', st, 'error', err)
               || case when st in ('ok', 'NO_GRANT') then jsonb_build_object('ledger_version', r->'ledger_version', 'as_of', r->'as_of',
                    'date_from', r->'date_from', 'generated_at', r->'generated_at', 'withheld_account_currencies', r->'withheld_account_currencies',
                    'accounts', r->'accounts', 'flows', r->'flows', 'legs', r->'legs') else '{}'::jsonb end);
    if st = 'ok' then
      peer_rows := peer_rows || jsonb_build_array(jsonb_build_object('peer_id', p.peer_id, 'instance_uid', p.instance_uid, 'legs', r->'legs',
                     'confirmed_pairs', coalesce(r->'confirmed_pairs', '[]')));
    end if;
    pl := pl || jsonb_build_object(p.peer_id::text, st);
  end loop;

  -- confirmed pairs of this instance: internal only when both legs are in this view and agree
  for x in select f.* from bnx.federation_pairs() f join bnx.federation_peers() q on q.peer_id = f.peer_id and q.state = 'active'
            where f.state = 'confirmed' order by f.local_date, f.pair_id loop
    lo := (select l from jsonb_array_elements(own->'legs') l where l->>'item_id' = x.local_item_id::text);
    lp := (select l from jsonb_array_elements(peer_rows) pr, jsonb_array_elements(pr->'legs') l
            where pr->>'peer_id' = x.peer_id::text and l->>'item_id' = x.peer_item_id::text limit 1);
    pc := exists (select 1 from jsonb_array_elements(peer_rows) pr, jsonb_array_elements(pr->'confirmed_pairs') cp
                   where pr->>'peer_id' = x.peer_id::text and cp->>'local_item_id' = x.peer_item_id::text and cp->>'peer_item_id' = x.local_item_id::text);
    if lo is null and lp is null then continue; end if;
    pst := case when pl->>x.peer_id::text is distinct from 'ok' then 'PEER_NOT_AVAILABLE'
                when lo is null then 'LOCAL_LEG_MISSING'
                when lp is null then 'PEER_LEG_MISSING'
                when lp->>'direction' = lo->>'direction' or lp->>'currency' is distinct from lo->>'currency'
                     or (lp->>'amount')::numeric <> (lo->>'amount')::numeric then 'PEER_LEG_MISMATCH'
                else 'confirmed' end;
    if pst <> 'confirmed' then partial := true; warn := array_append(warn, 'PAIR_' || pst); end if;
    if lo is not null then used_own := array_append(used_own, x.local_item_id::text); end if;
    if lp is not null then used_peer := array_append(used_peer, x.peer_id || ':' || x.peer_item_id); end if;
    pairs := pairs || jsonb_build_array(jsonb_build_object('pair_id', x.pair_id, 'state', pst, 'peer_id', x.peer_id,
               'local_item_id', x.local_item_id, 'peer_item_id', x.peer_item_id, 'currency', x.currency, 'amount', bnx.rpt_m(x.amount, x.currency),
               'local_direction', x.local_direction, 'local_date', x.local_date, 'peer_date', x.peer_date, 'peer_confirmed', pc));
  end loop;

  -- probable pairs: an unpaired leg of this instance and an unpaired peer leg, opposite directions, same currency and amount,
  -- dates at most 7 days apart; the closest dates first. They change no total until the Owner confirms them.
  for c in
    select o.l ol, pr->>'peer_id' peer_id, pl2 l2, abs((pl2->>'date')::date - (o.l->>'date')::date) gap
      from jsonb_array_elements(own->'legs') o(l)
      cross join jsonb_array_elements(peer_rows) pr
      cross join jsonb_array_elements(pr->'legs') pl2
     where not (o.l->>'item_id') = any(used_own) and not ((pr->>'peer_id') || ':' || (pl2->>'item_id')) = any(used_peer)
       and pl2->>'direction' <> o.l->>'direction' and pl2->>'currency' = o.l->>'currency'
       and (pl2->>'amount')::numeric = (o.l->>'amount')::numeric
       and abs((pl2->>'date')::date - (o.l->>'date')::date) <= 7
     order by 4, o.l->>'date', o.l->>'item_id', pl2->>'item_id'
  loop
    if (c.ol->>'item_id') = any(used_own) or (c.peer_id || ':' || (c.l2->>'item_id')) = any(used_peer) then continue; end if;
    used_own := array_append(used_own, c.ol->>'item_id'); used_peer := array_append(used_peer, c.peer_id || ':' || (c.l2->>'item_id'));
    pairs := pairs || jsonb_build_array(jsonb_build_object('pair_id', null, 'state', 'probable', 'peer_id', c.peer_id::uuid,
               'local_item_id', c.ol->>'item_id', 'peer_item_id', c.l2->>'item_id', 'currency', c.ol->>'currency', 'amount', c.ol->>'amount',
               'local_direction', c.ol->>'direction', 'local_date', c.ol->>'date', 'peer_date', c.l2->>'date',
               'peer_confirmed', exists (select 1 from jsonb_array_elements(peer_rows) pr, jsonb_array_elements(pr->'confirmed_pairs') cp
                                          where pr->>'peer_id' = c.peer_id and cp->>'local_item_id' = c.l2->>'item_id'
                                            and cp->>'peer_item_id' = c.ol->>'item_id')));
  end loop;

  -- legs in no pair: the other side is unknown to this view (not recorded, not granted, or not a transfer between instances)
  select coalesce(jsonb_agg(u.x order by u.x->>'date', u.x->>'item_id'), '[]') into unm
    from (select jsonb_build_object('instance_uid', me.instance_uid, 'peer_id', null) || l x
            from jsonb_array_elements(own->'legs') l where not (l->>'item_id') = any(used_own)
          union all
          select jsonb_build_object('instance_uid', (select q.instance_uid from bnx.federation_peers() q where q.peer_id = (pr->>'peer_id')::uuid),
                                    'peer_id', pr->'peer_id') || l
            from jsonb_array_elements(peer_rows) pr, jsonb_array_elements(pr->'legs') l
           where not ((pr->>'peer_id') || ':' || (l->>'item_id')) = any(used_peer)) u;
  if jsonb_array_length(unm) > 0 then partial := true; warn := array_append(warn, 'UNMATCHED_LEGS'); end if;

  -- totals over this instance and every peer that answered: balances, gross external flows, internal transfers (confirmed pairs)
  with acc as (select y from jsonb_array_elements(insts) i, jsonb_array_elements(coalesce(i->'accounts', '[]')) y where i->>'status' = 'ok'),
       flo as (select y from jsonb_array_elements(insts) i, jsonb_array_elements(coalesce(i->'flows', '[]')) y where i->>'status' = 'ok'),
       inn as (select y->>'currency' cur, sum((y->>'amount')::numeric) m from jsonb_array_elements(pairs) y where y->>'state' = 'confirmed' group by 1),
       cur as (select y->>'currency' cur from acc union select y->>'currency' from flo),
       t as (select cur.cur,
                    (select sum((y->>'opening')::numeric) from acc where y->>'currency' = cur.cur) op,
                    (select sum((y->>'closing')::numeric) from acc where y->>'currency' = cur.cur) cl,
                    (select bool_and(y->>'status' = 'ok') from acc where y->>'currency' = cur.cur) comp,
                    coalesce((select sum((y->>'inflow')::numeric) from flo where y->>'currency' = cur.cur), 0) fi,
                    coalesce((select sum((y->>'outflow')::numeric) from flo where y->>'currency' = cur.cur), 0) fo,
                    coalesce((select m from inn where inn.cur = cur.cur), 0) im
               from cur)
  select coalesce(jsonb_agg(jsonb_build_object('currency', t.cur, 'opening', bnx.rpt_m(t.op, t.cur), 'closing', bnx.rpt_m(t.cl, t.cur),
           'complete', coalesce(t.comp, true), 'external_inflow', bnx.rpt_m(t.fi - t.im, t.cur), 'external_outflow', bnx.rpt_m(t.fo - t.im, t.cur),
           'internal_transfers', bnx.rpt_m(t.im, t.cur)) order by t.cur), '[]')
    into tot from t;
  with acc as (select y from jsonb_array_elements(insts) i, jsonb_array_elements(coalesce(i->'accounts', '[]')) y where i->>'status' = 'ok')
  select jsonb_build_object('currency', p_rc, 'opening', bnx.rpt_m(sum((y->>'opening_rc')::numeric), p_rc),
           'closing', bnx.rpt_m(sum((y->>'closing_rc')::numeric), p_rc),
           'complete', coalesce(bool_and(y->>'closing_rc' is not null and y->>'opening_rc' is not null), true))
    into rtot from acc;
  if not (rtot->>'complete')::boolean then warn := array_append(warn, 'FX_OR_BALANCE_INCOMPLETE'); partial := true; end if;
  return jsonb_build_object('view', 'federated', 'instance_uid', me.instance_uid, 'ledger_version', p_v, 'as_of', p_d, 'date_from', p_d0,
           'reporting_currency', p_rc, 'generated_at', now(), 'fetched', p_peers is not null, 'partial', partial,
           'warnings', to_jsonb(array(select distinct w from unnest(warn) w order by w)),
           'instances', insts, 'pairs', pairs, 'unmatched_legs', unm, 'totals', jsonb_build_object('by_currency', tot, 'reporting', rtot),
           'evidence_refs', '[]'::jsonb);
end $$;

-- the app path: this instance only, peers not fetched (the Worker answers this query through bnx.wrk_federation_view)
create function bnx.q_federation_view(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; d0 date; rc text;
begin
  perform bnx.require(a, 3);
  v := bnx.rpt_version(q);
  begin
    d := coalesce((q->>'as_of')::date, current_date); d0 := coalesce((q->>'date_from')::date, date_trunc('year', d)::date);
    rc := coalesce(q->>'reporting_currency', (bnx.financial_policy_current()).reporting_currency, 'CAD');
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  if d0 > d or d - d0 > 3700 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date range'); end if;
  if not exists (select 1 from bnx.currency c where c.code = rc) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  return bnx.federation_view(a, d, d0, rc, v, null);
end $$;

-- the Worker path: the same view with the peer answers whose signatures the Worker verified
create function bnx.wrk_federation_view(cred jsonb, q jsonb, peers jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; d0 date; rc text;
begin
  perform bnx.require(a, 3);
  if peers is null or jsonb_typeof(peers) <> 'array' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'peers'); end if;
  v := bnx.rpt_version(q);
  begin
    d := coalesce((q->>'as_of')::date, current_date); d0 := coalesce((q->>'date_from')::date, date_trunc('year', d)::date);
    rc := coalesce(q->>'reporting_currency', (bnx.financial_policy_current()).reporting_currency, 'CAD');
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  if d0 > d or d - d0 > 3700 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date range'); end if;
  if not exists (select 1 from bnx.currency c where c.code = rc) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  return bnx.federation_view(a, d, d0, rc, v, peers);
end $$;

-- ================================================================================================================ Owner setup
-- What the Worker needs to ask the peers and the Owner needs to set federation up: this instance's identity and key, the date
-- and reporting currency a view defaults to, the peers with their grants, the confirmed and withdrawn pairs, and the
-- account-currencies that can be granted.
create function bnx.q_fed_setup(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); me record; k record;
begin
  perform bnx.require(a, 3);
  select * into me from bnx.instance_identity;
  select * into k from bnx.federation_own_key();
  return jsonb_build_object(
    'instance_uid', me.instance_uid, 'project_id', me.project_id, 'origin', me.origin, 'enabled', k.key_sha256 is not null,
    'public_key', k.public_key, 'key_sha256', k.key_sha256, 'today', current_date,
    'reporting_currency', coalesce((bnx.financial_policy_current()).reporting_currency, 'CAD'),
    'peers', (select coalesce(jsonb_agg(jsonb_build_object('peer_id', p.peer_id, 'instance_uid', p.instance_uid, 'state', p.state,
                'project_id', p.project_id, 'label', p.label, 'public_key', p.public_key, 'key_sha256', p.key_sha256,
                'gateway_origin', p.gateway_origin, 'since', p.recorded_at,
                'granted', (select coalesce(jsonb_agg(g order by g), '[]') from bnx.federation_granted(p.peer_id) g))
                order by p.state, p.label, p.instance_uid), '[]') from bnx.federation_peers() p),
    'pairs', (select coalesce(jsonb_agg(jsonb_build_object('pair_id', x.pair_id, 'peer_id', x.peer_id, 'state', x.state,
                'local_item_id', x.local_item_id, 'peer_item_id', x.peer_item_id, 'currency', x.currency, 'amount', bnx.rpt_m(x.amount, x.currency),
                'local_direction', x.local_direction, 'local_date', x.local_date, 'peer_date', x.peer_date, 'since', x.recorded_at)
                order by x.local_date, x.pair_id), '[]') from bnx.federation_pairs() x),
    'grantable', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', ac.id, 'account_label', acc.label, 'currency', ac.currency)
                order by acc.label, ac.currency, ac.id), '[]')
                from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id where ac.id in (select bnx.actor_visible_acs(a))));
end $$;

-- The Owner registers a peer instance, or updates its key, project, label or gateway (event registered or updated); a peer
-- that was ended is registered again (its earlier grants stay revoked).
create function bnx.cmd_fed_register_peer(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; role text; me record; u uuid; k bytea; h text; o text; pid uuid; cur record;
        ev text; lbl text := btrim(cmd->>'label'); prj text := btrim(cmd->>'project_id');
begin
  role := bnx.require(a, 3);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'fed_register_peer', cmd); if rc is not null then return rc; end if;
  begin u := (cmd->>'instance_uid')::uuid; exception when others then u := null; end;
  if u is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'instance_uid'); end if;
  select * into me from bnx.instance_identity;
  if u = me.instance_uid then perform bnx.fail('FED_SELF', 'P0422', 'instance_uid'); end if;
  k := bnx.federation_key_bytes(cmd->>'public_key');
  if k is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'public_key'); end if;
  h := encode(sha256(k), 'hex');
  o := lower(rtrim(cmd->>'gateway_origin', '/'));
  if o is null or o !~ '^https://[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?(:[0-9]{1,5})?$' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'gateway_origin'); end if;
  if coalesce(length(prj), 0) not between 1 and 80 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'project_id'); end if;
  if coalesce(length(lbl), 0) not between 1 and 80 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'label'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.fed'));
  select * into cur from bnx.federation_peers() x where x.instance_uid = u;
  if cur.peer_id is null then
    insert into bnx_fed.peer(instance_uid, created_by) values (u, a.member_id) returning id into pid;
    ev := 'registered';
  else
    pid := cur.peer_id; ev := case when cur.state = 'ended' then 'registered' else 'updated' end;
  end if;
  insert into bnx_fed.peer_event(peer_id, seq, event, project_id, label, public_key, key_sha256, gateway_origin, by_member)
  values (pid, coalesce((select max(seq) from bnx_fed.peer_event where peer_id = pid), 0) + 1, ev, prj, lbl, cmd->>'public_key', h, o, a.member_id);
  perform bnx.audit(a, 'fed_register_peer', jsonb_build_object('peer_id', pid, 'instance_uid', u, 'event', ev, 'key_sha256', h),
                    cmd - 'public_key', null);
  return bnx.idem_end(a, 'fed_register_peer', cmd, jsonb_build_object('peer_id', pid, 'instance_uid', u, 'event', ev, 'key_sha256', h,
                      'gateway_origin', o));
end $$;

-- The Owner ends a peer: it can no longer ask, it is no longer asked, and its grants are revoked.
create function bnx.cmd_fed_end_peer(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; role text; cur record; g uuid; n int := 0;
begin
  role := bnx.require(a, 3);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'fed_end_peer', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.fed'));
  begin select * into cur from bnx.federation_peers() x where x.peer_id = (cmd->>'peer_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'peer_id'); end;
  if cur.peer_id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if cur.state = 'ended' then perform bnx.fail('FED_PEER_STATE', 'P0409', 'ended'); end if;
  insert into bnx_fed.peer_event(peer_id, seq, event, project_id, label, public_key, key_sha256, gateway_origin, by_member)
  values (cur.peer_id, (select max(seq) from bnx_fed.peer_event where peer_id = cur.peer_id) + 1, 'ended', cur.project_id, cur.label,
          cur.public_key, cur.key_sha256, cur.gateway_origin, a.member_id);
  for g in select x from bnx.federation_granted(cur.peer_id) x loop
    insert into bnx_fed.grant_event(peer_id, account_currency_id, seq, event, by_member)
    values (cur.peer_id, g, (select max(seq) from bnx_fed.grant_event where peer_id = cur.peer_id and account_currency_id = g) + 1, 'revoked', a.member_id);
    n := n + 1;
  end loop;
  perform bnx.audit(a, 'fed_end_peer', jsonb_build_object('peer_id', cur.peer_id, 'revoked_grants', n), cmd, null);
  return bnx.idem_end(a, 'fed_end_peer', cmd, jsonb_build_object('peer_id', cur.peer_id, 'state', 'ended', 'revoked_grants', n));
end $$;

-- The Owner grants (grant true, the default) or revokes (grant false) account-currencies to an active peer.
create function bnx.cmd_fed_grant(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; role text; cur record; ids uuid[]; gr boolean; g uuid; s int; changed int := 0;
begin
  role := bnx.require(a, 3);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'fed_grant', cmd); if rc is not null then return rc; end if;
  begin
    select * into cur from bnx.federation_peers() x where x.peer_id = (cmd->>'peer_id')::uuid;
    ids := array(select distinct x::uuid from jsonb_array_elements_text(cmd->'account_currency_ids') x);
    gr := coalesce((cmd->>'grant')::boolean, true);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'peer_id, account_currency_ids or grant'); end;
  if cur.peer_id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if cur.state <> 'active' then perform bnx.fail('FED_PEER_STATE', 'P0409', cur.state); end if;
  if coalesce(cardinality(ids), 0) = 0 or cardinality(ids) > 200 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_ids'); end if;
  if exists (select 1 from unnest(ids) x where x not in (select bnx.actor_visible_acs(a))) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.fed'));
  foreach g in array ids loop
    if (g in (select bnx.federation_granted(cur.peer_id))) = gr then continue; end if;
    s := coalesce((select max(seq) from bnx_fed.grant_event where peer_id = cur.peer_id and account_currency_id = g), 0) + 1;
    insert into bnx_fed.grant_event(peer_id, account_currency_id, seq, event, by_member)
    values (cur.peer_id, g, s, case when gr then 'granted' else 'revoked' end, a.member_id);
    changed := changed + 1;
  end loop;
  perform bnx.audit(a, 'fed_grant', jsonb_build_object('peer_id', cur.peer_id, 'grant', gr, 'changed', changed), cmd, null);
  return bnx.idem_end(a, 'fed_grant', cmd, jsonb_build_object('peer_id', cur.peer_id, 'changed', changed,
                      'granted', (select coalesce(jsonb_agg(x order by x), '[]') from bnx.federation_granted(cur.peer_id) x)));
end $$;

-- The Owner confirms that a leg of this instance (an Unresolved Funds item) and a peer's leg are one transfer between the two
-- instances. Nothing posts in either ledger; the federated view then counts the pair as internal while both legs agree.
create function bnx.cmd_fed_confirm_pair(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; role text; cur record; c record; pi uuid; amt numeric; cu text; pd date; ld date;
        id_ uuid;
begin
  role := bnx.require(a, 3);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'fed_confirm_pair', cmd); if rc is not null then return rc; end if;
  begin
    select * into cur from bnx.federation_peers() x where x.peer_id = (cmd->>'peer_id')::uuid;
    select * into c from bnx.clearing_item x where x.id = (cmd->>'local_item_id')::uuid;
    pi := (cmd->>'peer_item_id')::uuid; pd := (cmd->>'peer_date')::date; cu := cmd->>'currency';
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'peer_id, local_item_id, peer_item_id or peer_date'); end;
  amt := bnx.dec(cmd, 'amount');
  if cur.peer_id is null or c.id is null or not c.account_currency_id in (select bnx.actor_visible_acs(a)) then
    perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if cur.state <> 'active' then perform bnx.fail('FED_PEER_STATE', 'P0409', cur.state); end if;
  if pi is null or pd is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'peer_item_id or peer_date'); end if;
  if cu is distinct from c.currency::text then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'currency'); end if;
  if amt is null or amt <> abs(c.amount) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amount'); end if;
  if not bnx.journal_counts_at(c.opened_journal, 9223372036854775807) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  ld := bnx.effective_posting_date(c.opened_journal, 9223372036854775807);
  perform pg_advisory_xact_lock(hashtext('bnx.fed'));
  if exists (select 1 from bnx.federation_pairs() x where x.state = 'confirmed'
              and (x.local_item_id = c.id or (x.peer_id = cur.peer_id and x.peer_item_id = pi))) then
    perform bnx.fail('PAIR_EXISTS', 'P0409'); end if;
  insert into bnx_fed.transfer_pair(peer_id, local_item_id, peer_item_id, currency, amount, local_date, peer_date, local_direction, created_by)
  values (cur.peer_id, c.id, pi, c.currency, abs(c.amount), ld, pd, case when c.amount < 0 then 'out' else 'in' end, a.member_id)
  returning id into id_;
  insert into bnx_fed.transfer_pair_event(pair_id, seq, event, by_member) values (id_, 1, 'confirmed', a.member_id);
  perform bnx.audit(a, 'fed_confirm_pair', jsonb_build_object('pair_id', id_, 'peer_id', cur.peer_id, 'local_item_id', c.id,
                    'peer_item_id', pi), cmd, null);
  return bnx.idem_end(a, 'fed_confirm_pair', cmd, jsonb_build_object('pair_id', id_, 'state', 'confirmed', 'local_date', ld,
                      'local_direction', case when c.amount < 0 then 'out' else 'in' end));
end $$;

-- The Owner withdraws a confirmed pair; the legs count as external again.
create function bnx.cmd_fed_withdraw_pair(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; role text; x record;
begin
  role := bnx.require(a, 3);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'fed_withdraw_pair', cmd); if rc is not null then return rc; end if;
  begin select * into x from bnx.federation_pairs() f where f.pair_id = (cmd->>'pair_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'pair_id'); end;
  if x.pair_id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.fed'));
  if x.state <> 'confirmed' then perform bnx.fail('PAIR_STATE', 'P0409', x.state); end if;
  insert into bnx_fed.transfer_pair_event(pair_id, seq, event, by_member)
  values (x.pair_id, (select max(seq) from bnx_fed.transfer_pair_event where pair_id = x.pair_id) + 1, 'withdrawn', a.member_id);
  perform bnx.audit(a, 'fed_withdraw_pair', jsonb_build_object('pair_id', x.pair_id), cmd, null);
  return bnx.idem_end(a, 'fed_withdraw_pair', cmd, jsonb_build_object('pair_id', x.pair_id, 'state', 'withdrawn'));
end $$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_fed_confirm_pair(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_fed_confirm_pair","description":"The Owner confirms that an Unresolved Funds leg here and a peer's leg are one transfer between the instances; the federated view then counts it as internal. Nothing posts in either ledger","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"amount":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"currency":{},"local_item_id":{"format":"uuid","type":"string"},"peer_date":{"format":"date","type":"string"},"peer_id":{"format":"uuid","type":"string"},"peer_item_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.fed_confirm_pair","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/fed_confirm_pair","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_fed_end_peer(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_fed_end_peer","description":"The Owner ends a peer instance: it can no longer ask or be asked, and its grants are revoked","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"peer_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.fed_end_peer","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/fed_end_peer","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_fed_grant(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_fed_grant","description":"The Owner grants (or with grant false revokes) account-currencies to a peer instance for the read-only federated view","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_ids":{"type":"array"},"grant":{"enum":[true,false,"true","false"],"type":["boolean","string"]},"peer_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.fed_grant","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/fed_grant","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_fed_register_peer(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_fed_register_peer","description":"The Owner registers a peer Balnexa instance (instance id, project, label, public key, https gateway origin) or updates it; nothing is shared until account-currencies are granted","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"gateway_origin":{},"instance_uid":{"format":"uuid","type":"string"},"label":{},"project_id":{},"public_key":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.fed_register_peer","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/fed_register_peer","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_fed_withdraw_pair(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_fed_withdraw_pair","description":"The Owner withdraws a confirmed transfer pair; its legs count as external again","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"pair_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.fed_withdraw_pair","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/fed_withdraw_pair","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_fed_setup(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_fed_setup","description":"Federation setup: this instance's identity and public key, the registered peers with their grants, the confirmed and withdrawn transfer pairs, and the account-currencies that can be granted","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":true,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.fed_setup","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/fed_setup","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_federation_view(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_federation_view","description":"Federated view (BR-INST-2): this instance and every peer that answered, each figure with its source instance, ledger version, dates and FX; transfer pairs between instances (probable, or confirmed by the Owner and then internal); partial when a peer did not answer or granted nothing","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":true,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"date_from":{"format":"date","type":"string"},"reporting_currency":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.federation_view","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/federation_view","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
