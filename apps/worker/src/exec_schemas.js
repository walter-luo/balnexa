// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Completion payload schemas per (job kind, staging kind) (UA V1.2 §9.2: "a staging payload (JSON Schema per job kind;
// size-capped); the Gateway validates"). CORE-8: the kinds whose promoters exist in 9016/9018. Shapes only: the promoters
// (wrk_render_done, wrk_backup_recorded, wrk_evidence_state, wrk_restore_drill_recorded) stay the validators of record and
// re-check every value against the database. A pair not listed here is passed to the database unchanged (document and mail
// kinds keep their 9010/9011 contracts).
const HEX = { type: 'string', pattern: '^[0-9a-f]{64}$' };
const TS = { type: 'string', format: 'date-time' };
const UUIDS = { type: 'string', format: 'uuid' };
const KIB = { type: 'integer', minimum: 0 };
const OBJ = { type: 'object' };
const USAGE = OBJ;

export const EXEC_SCHEMAS = {
  'REPORT_RENDER/render_done': {
    type: 'object', additionalProperties: false,
    required: ['snapshot_id', 'artifact_sha256', 'rendered_at', 'renderer_version', 'projection_sha256', 'source_revision', 'ownership_revision', 'size_kib'],
    properties: {
      snapshot_id: UUIDS, artifact_sha256: HEX, rendered_at: TS, renderer_version: { type: 'string', pattern: '^[A-Za-z0-9._-]{1,40}$' },
      projection_sha256: HEX, source_revision: { type: 'integer', minimum: 0 }, ownership_revision: { type: 'integer', minimum: 0 },
      size_kib: KIB, coverage: OBJ, warnings: { type: 'array', maxItems: 50, items: { type: 'string', maxLength: 80 } }, usage: USAGE,
    },
  },
  'BACKUP/backup_recorded': {
    type: 'object', additionalProperties: false,
    required: ['run_id', 'started_at', 'ended_at', 'outcome'],
    properties: {
      run_id: UUIDS, started_at: TS, ended_at: TS, local_date: { type: 'string', format: 'date' },
      // WP11 (9084): tier LATEST (no retain_until; the 9083 database still sends the tier model within the release range);
      // a Drive generation is the file id; the Drive-reported SHA-256, the access check, the manifest summary and the attempt
      tier: { enum: ['DAILY', 'WEEKLY', 'MONTHLY', 'LATEST'] }, retain_until: TS, destination: { enum: ['OFF_PROVIDER'] },
      outcome: { enum: ['VERIFIED', 'FAILED'] }, failure_reason: { type: 'string', maxLength: 200 },
      object: { type: 'object', additionalProperties: false,
        properties: { generation: { type: 'string', pattern: '^[A-Za-z0-9_-]{1,64}$' }, remote_sha256: HEX } },
      sizes: { type: 'object', additionalProperties: false, properties: { compressed_kib: KIB, wire_kib: KIB } },
      dump_sha256: HEX, plaintext_sha256: HEX, header_sha256: HEX, tools: OBJ, verify: OBJ, recipients: OBJ, header: OBJ, usage: USAGE,
      attempt: { type: 'integer', minimum: 1, maximum: 12 },
      access: { type: 'object', additionalProperties: false, required: ['ok', 'owner_only', 'link_sharing'],
        properties: { ok: { type: 'boolean' }, owner_only: { type: 'boolean' }, link_sharing: { type: 'boolean' }, permissions: KIB } },
      manifest: { type: 'object', additionalProperties: false, required: ['format', 'counts', 'keys'],
        properties: { format: { enum: ['bnx-backup-manifest/1'] }, counts: OBJ,
          keys: { type: 'array', maxItems: 20, items: { type: 'string', pattern: '^[a-z0-9][a-z0-9._-]{2,63}$' } } } },
      manifest_sha256: HEX,
    },
  },
  // WP11 (9084): maintenance result (superseded objects to the Drive trash; Neon application copies); wrk_backup_maint_state
  'BACKUP_MAINT/backup_recorded': {
    type: 'object', additionalProperties: false, required: ['started_at', 'ended_at'],
    properties: {
      started_at: TS, ended_at: TS, usage: USAGE,
      trash: { type: 'array', maxItems: 50, items: { type: 'object', additionalProperties: false, required: ['run_id', 'result'],
        properties: { run_id: UUIDS, result: { enum: ['TRASHED', 'TRASH_FAILED'] }, reason: { type: 'string', maxLength: 120 } } } },
      neon: { type: 'array', maxItems: 20, items: { type: 'object', additionalProperties: false, required: ['op', 'snapshot_ref'],
        properties: { op: { enum: ['CREATED', 'DELETED', 'CREATE_FAILED', 'DELETE_FAILED'] },
          snapshot_ref: { type: 'string', pattern: '^[A-Za-z0-9._-]{1,80}$' }, run_id: UUIDS, reason: { type: 'string', maxLength: 120 } } } },
    },
  },
  // 9095: the copy on the second Drive; copy is null when only superseded copies were due; wrk_backup_copy_state
  'BACKUP_COPY/backup_recorded': {
    type: 'object', additionalProperties: false, required: ['started_at', 'ended_at', 'trash', 'copy'],
    properties: {
      started_at: TS, ended_at: TS,
      trash: { type: 'array', maxItems: 50, items: { type: 'object', additionalProperties: false, required: ['run_id', 'result'],
        properties: { run_id: UUIDS, result: { enum: ['TRASHED', 'TRASH_FAILED'] }, reason: { type: 'string', maxLength: 120 } } } },
      copy: { type: ['object', 'null'], additionalProperties: false, required: ['run_id', 'result'],
        properties: { run_id: UUIDS, result: { enum: ['COPIED', 'COPY_PENDING', 'COPY_FAILED'] }, reason: { type: 'string', maxLength: 120 },
          object: { type: 'object', additionalProperties: false, required: ['generation', 'remote_sha256'],
            properties: { generation: { type: 'string', pattern: '^[A-Za-z0-9_-]{1,200}$' }, remote_sha256: HEX } },
          access: { type: 'object', additionalProperties: false, required: ['ok', 'owner_only', 'link_sharing'],
            properties: { ok: { type: 'boolean' }, owner_only: { type: 'boolean' }, link_sharing: { type: 'boolean' }, permissions: KIB } },
          redownload_sha256_equal: { type: 'boolean' },
          originals: { type: 'object', additionalProperties: false, required: ['listed', 'present', 'copied', 'missing'],
            properties: { listed: KIB, present: KIB, copied: KIB, missing: KIB } } } },
    },
  },
  // 9085: the Drive copy of one logo (BR-PWA-7); the promoter binds it only when Drive's SHA-256 equals the logo's own
  'LOGO_ARCHIVE/backup_recorded': {
    type: 'object', additionalProperties: false, required: ['logo_id', 'result', 'started_at', 'ended_at'],
    properties: {
      logo_id: UUIDS, result: { enum: ['COPIED', 'COPY_FAILED'] }, started_at: TS, ended_at: TS, usage: USAGE,
      drive_file_id: { type: 'string', pattern: '^[A-Za-z0-9_-]{1,200}$' }, drive_sha256: { type: 'string', pattern: '^[0-9a-f]{64}$' },
      reason: { type: 'string', maxLength: 120 },
    },
  },
  // 9087: the operating log's job lines appended to their month Docs (BR-BKP-4, BR-AI-7); wrk_oplog_appended binds each once
  'OPLOG_APPEND/backup_recorded': {
    type: 'object', additionalProperties: false, required: ['started_at', 'ended_at', 'lines'],
    properties: {
      started_at: TS, ended_at: TS, usage: USAGE,
      lines: { type: 'array', minItems: 1, maxItems: 50, items: { type: 'object', additionalProperties: false, required: ['line_id', 'result'],
        properties: { line_id: UUIDS, result: { enum: ['APPENDED', 'PRESENT', 'FAILED'] },
          doc_file_id: { type: 'string', pattern: '^[A-Za-z0-9_-]{1,200}$' }, revision_id: { type: 'string', pattern: '^[A-Za-z0-9_-]{1,200}$' },
          doc_created: { type: 'boolean' }, reason: { type: 'string', maxLength: 120 } } } },
    },
  },
  'EVIDENCE_VERIFY/backup_recorded': {
    type: 'object', additionalProperties: false, required: ['items'],
    properties: {
      items: { type: 'array', minItems: 1, maxItems: 500, items: { type: 'object', additionalProperties: false,
        required: ['evidence_object_id', 'copy', 'observed_sha256'],
        properties: { evidence_object_id: UUIDS, copy: { enum: ['R2', 'DRIVE'] }, observed_sha256: HEX } } },
      started_at: TS, ended_at: TS, usage: USAGE,
    },
  },
  'RESTORE_DRILL/restore_drill_recorded': {
    type: 'object', additionalProperties: false,
    required: ['drill_id', 'backup_run_id', 'decrypt_key_id', 'started_at', 'ended_at', 'outcome', 'cleanup_verified'],
    properties: {
      drill_id: UUIDS, backup_run_id: UUIDS, kind: { enum: ['DRILL', 'RESTORE_SAME_IDENTITY', 'RESTORE_AS_NEW'] },
      target: { enum: ['ISOLATED_DRILL', 'NEW_PROJECT', 'PRODUCTION'] }, decrypt_key_id: { type: 'string', minLength: 1, maxLength: 80 },
      started_at: TS, ended_at: TS, outcome: { enum: ['PASS', 'FAIL'] }, restored_header: OBJ, cleanup_verified: { type: 'boolean' },
      tools: OBJ, failure_reason: { type: 'string', maxLength: 200 }, authorization_id: UUIDS, usage: USAGE,
    },
  },
};

export const schemaFor = (jobKind, stgKind) => EXEC_SCHEMAS[`${jobKind}/${stgKind}`] || null;
