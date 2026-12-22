// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Where a tool's reply holds a record id under a key the SIN detector does not know as an id key (SIN-UUID-01, R03-09).
// A record id is a random UUID, so its digits can look like a SIN. The reply guard (sin_detector.js scanResponse) sets such a run
// aside only at the places listed here, and only when the whole value has the declared form. The database writes these values from
// its own uuid columns; no text a person, a document or an AI host wrote stands there. Everything else, a note or a description
// that names a record id included, is scanned as text. A place that is missing here fails closed: about 1 in 500 random ids is then
// refused, as in V2.0-R02.
//   tool (catalog name) -> { place: form }. Place: the path in the reply, '[]' for every list entry, plain key names only.
//   Form: anchored; only the capture groups hold record ids (and the SHA-256 of an artifact), a hit anywhere else in the value is kept.
// docs/v2/SIN_Guard_Record_Ids.md. UT-SIN-RESP-01/02 (tests/blackbox/unit.test.mjs).
const U = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}';
const DAY = '\\d{4}-\\d\\d-\\d\\d';
const form = (...alternatives) => new RegExp(`^(?:${alternatives.join('|')})$`, 'ds');
const ID = form(`(${U})`);

// the row keys of the report catalog (bnx.rpt_b01 .. rpt_b20, rpt_tagged_spending)
const CODE = '[A-Za-z0-9_.-]{1,40}', PERIOD = '(?:all|\\d{4}(?:-\\d\\d)?)', CUR = '[A-Z]{3}';
const ROW_KEY = form(
  `(${U})\\|(${U})`,                                                                   // RP-10: account and instrument
  `${PERIOD}\\|${CUR}\\|(${U})`,                                                       // RP-07: category
  `${PERIOD}\\|${CUR}\\|(${U})\\|.*\\|(\\{${U}(?:,${U})*\\})`,                         // RP-06: category, source text (scanned), holders
  `${PERIOD}\\|${CUR}\\|(${U})\\|.*`,
  `income\\|(${U})\\|${CODE}`, `slip\\|${CODE}\\|(${U})\\|${CODE}`,                    // RP-16
  `(?:document|conversion|correction|lineage|snapshot)\\|(${U})`, `review\\|${CODE}\\|(${U})`,   // RP-13, RP-17, RP-18
  `tagged\\|${CODE}\\|(${U})\\|${CUR}\\|${CODE}`,                                      // RP-17: category
  `upcoming\\|(${U})\\|${DAY}`,                                                        // RP-20
);
const under = (at, places) => Object.fromEntries(Object.entries(places).map(([p, f]) => [p.replace('$', at), f]));
const REPORT = {
  '$.rows[].key': ROW_KEY,
  '$.rows[].drill.journals[]': ID, '$.rows[].drill.acs[]': ID, '$.rows[].drill.items[]': ID, '$.rows[].drill.statements[]': ID,
  '$.rows[].drill.documents[]': ID, '$.rows[].drills.income.journals[]': ID, '$.rows[].drills.expense.journals[]': ID,
  '$.rows[].overlaps[][]': ID, '$.rows[].duplicate_of': ID, '$.rows[].revision_of': ID, '$.rows[].correction_of': ID,
  '$.quality[].ref': ID,
};
const STATEMENT_KEY = form(`(${U}):${DAY}:${DAY}`);
const BATCH = Object.fromEntries(['$.statements[]', '$.exceptions[]', '$.gaps[]'].flatMap((x) => [
  [`${x}.statement_key`, STATEMENT_KEY], [`${x}.checks.continuity.previous.statement_key`, STATEMENT_KEY], [`${x}.gap.previous.statement_key`, STATEMENT_KEY]]));
const FACTS = '[^|]*';
const JOB_LINE = form(                                                                 // bnx.oplog_add: a line the database wrote about a job
  `${DAY} \\d\\d:\\d\\d [A-Za-z_/+-]+ \\| RESTORE_DRILL \\| [A-Z_]+ \\| backup (${U})(?:; ${FACTS})? \\| ref RESTORE_DRILL:(${U})`,
  `${DAY} \\d\\d:\\d\\d [A-Za-z_/+-]+ \\| [A-Z_]+ \\| [A-Z_]+ \\| ${FACTS} \\| ref [A-Z_]+:(${U})`);

const ARTIFACT = form(`r2:bnx-artifacts/rpt/(${U})/([0-9a-f]{64})\\.html`);                    // bnx.artifact_object_name: snapshot, content SHA-256

const EXCEPTIONS = { '$.exceptions[].evidence.items[].statement_opening': ID };

export const RECORD_REFS = Object.freeze({
  'fin.draft.get_for_confirmation': { '$.created_by': ID, '$.superseded_by': ID },
  'fin.reports.f2': { '$.rows[].correction_of': ID, '$.evidence_refs[]': ID },
  'fin.reports.f4': { '$.accounts[].movements[].correction_of': ID },
  'fin.reports.r30': { '$.items[].ref': ID },
  'fin.reports.r31': { '$.evidence_refs[]': ID },
  'fin.reports.catalog': REPORT,
  'fin.reports.create_snapshot': under('$.result', REPORT),
  'fin.reports.replay_snapshot': under('$.result', REPORT),
  'fin.reports.drill': { '$.drill.journals[]': ID, '$.drill.acs[]': ID, '$.drill.items[]': ID, '$.drill.statements[]': ID, '$.drill.documents[]': ID },
  'fin.reports.tax_income': { '$.slips[].duplicate_of': ID },
  'fin.reports.f7': EXCEPTIONS,
  'fin.reconciliation.exceptions': EXCEPTIONS,
  'fin.matching.transfers': { '$.rows[].decisions[].candidates[]': ID },
  'fin.tax.documents': { '$.documents[].revision_of': ID },
  'fin.account.proposals': { '$.proposals[].match_trace.signals[]': ID, '$.proposals[].match_trace.merged_by_member': ID },
  'fin.receipts': { '$.receipts[].journal_category': ID },
  'reports.snapshot.artifact': { '$.artifact_ref': ARTIFACT },
  'fin.intake.plan': { ...BATCH, '$.files[].duplicate_of_batch': ID },
  'fin.intake.batch': { ...BATCH, '$.files[].duplicate_of_batch': ID },
  'fin.mail.record_message': { '$.recorded_in_read': ID },
  'sys.session.end': { '$.session.unfinished_seen_by': ID },
  'sys.session.list': { '$.sessions[].unfinished_seen_by': ID },
  'sys.oplog.lines': { '$.lines[].line': JOB_LINE },
});
