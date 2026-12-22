# Report snapshots in the chosen language (9091)

Status: Implemented, Builder-tested. Not independently verified, not deployed.

## Requirement

- Owner decision 2026-12-21 05:01Z (follow-up of PR #98, "one display language at a time"): new report snapshots follow
  the language chosen with the 中文 / English control. Archived snapshots are not changed.
- The rule of PR #98 applies to the snapshot document too: one language only. Fixed text is in the chosen language; data
  (account labels, currency codes, amounts, dates, identifiers, digests) is shown exactly as stored.

## Design

### Database (9091_v2_snapshot_language.sql)

- `bnx.report_snapshot.render_language`: `en` or `zh`, not null, default `en`.
  - For R-BAL the language is presentation only. It is not part of `filters_digest`, `content_sha256` or
    `projection_sha256`: two snapshots that differ only in language hold the same figures and the same digests.
  - A catalog report (RP) stores its whole result, localized texts included. Its digests cover that result as it is read, so
    a changed word is detected like a changed figure. The two languages therefore have different digests; their figures are
    the same (see "One language for a catalog report").
  - Every snapshot saved before 9091 reads `en`, the language its artifacts were rendered in. A re-render of an archived
    snapshot therefore stays English. No stored row or artifact is changed.
- `bnx.cmd_create_report_snapshot` (base 9090) takes an optional `language`.
  - Absent or null means `en`, so the MCP tool and every caller written before this release keep their behaviour.
  - Any other value than `en` or `zh` is refused with `VALIDATION_FAILED` (`language`) and no row is written.
  - The language is stored for R-BAL and for RP report snapshots, and returned in the result.
  - The codes `en` and `zh` are the PWA's own language codes (`bnx.lang`, cookie `bnx_lang`).
- One language for a catalog report (review finding R03-10). The result of an RP report has its own language, `params.lang`
  (`en` or `zh-Hans`), which could contradict `language`. Now one language governs the snapshot, the result and the digests:

  | `language` | `params.lang` | Snapshot | Result |
  |---|---|---|---|
  | absent | absent | en | en |
  | en / zh | absent | as `language` | the same language |
  | absent | en / zh-Hans | as `params.lang` | the same language |
  | both, the same language | | that language | that language |
  | both, different languages | | refused `VALIDATION_FAILED` (`language`), no row | |
  | any | any other value | refused `VALIDATION_FAILED` (`lang`), no row | |

  The saved parameters keep one form (Chinese: `lang` = `zh-Hans`; English: no `lang`), so the same report in the same
  language has the same `filters_digest` and `result_sha256` however the language was named. Replay and recompute use the
  saved parameters, so they give the saved language. Saved snapshots are not changed.
- `bnx.exec_work_order` (base 9087): the `REPORT_RENDER` order carries `language`.
- Catalog delta: the input schema of `cmd_create_report_snapshot` lists `language`. Field rule: CHOICE. PWA catalog:
  `field.language` (Language / 语言), so the generic task form labels it in the chosen language.
- Expand-only. The Worker of this release accepts schema 9090 to 9091 (`apps/worker/src/release.js`).

### Executor (apps/executor/bnx_exec/render.py, bnx-render-1.1)

- One table of fixed text per language (`TEXT`); both languages have the same keys.
- The Chinese document: `lang="zh-Hans"`, title 余额, heading 截至 <date> 的余额, columns 账户 / 币种 / 余额 / 状态, 合计,
  balance status in Chinese (正常, 无期初余额, 早于期初, the PWA catalog's words), footer 快照 / 账本版本 / 定义 / 投影 SHA-256.
- An order without `language` (a database before 9091) renders English. An unknown language is refused (`LANGUAGE`),
  never guessed.
- The output is still a pure function of the work order, so a re-render gives the same bytes.
- `RENDERER_VERSION` is now `bnx-render-1.1`. The English document is unchanged except this version in its footer.
- Only R-BAL has a rendered document. An RP report snapshot stores its language for the day it gets one.

### PWA

- Reports screen: the snapshot command sends `language: i18n.current()`.
- The snapshot list and the opened artifact are not changed.
- `field.excludes` (Excludes / 不包括) was missing from both catalogs: AT-UI-03 found it on the Chinese RP-13 result when the
  result carries an `excludes` list. Added here.

## Tests

| Test | What it checks |
|---|---|
| AT-RND-02 (tests/py/run_s4_core15.py) | Language stored (zh, en, absent = en, RP-01 too); `fr`, `zh-Hans`, `EN` and an empty value refused with no row; the order carries the language; the Chinese document has no English fixed text and the English one no Chinese, with the same figures and projection digest; the renderer refuses an unknown language and treats an order without one as English; the job loop renders, stores and the promoter records the Chinese artifact; a snapshot saved on a database at 9090 reads `en` after the upgrade to 9091 and renders in English. Catalog reports RP-01 and RP-04: seven ways to name the language give two digests, one per language, with equal figures; all fourteen snapshots replay and recompute; five contradictions or unknown values are refused with no row. |
| AT-RND-01 | Unchanged: deterministic re-render, digest check and promoter rejections, now with bnx-render-1.1. |
| AT-NOAI-06 (tests/pwa) | The English Reports screen sends `language: "en"`. |
| AT-UI-07 (tests/pwa) | The Reports screen sends the chosen language (zh, then en) and the Gateway returns it. |

## Open

- Migration numbers 9092 (clean-start lock) and 9093 (BR-TAX-5) are developed in parallel on the same base. Whichever
  merges later regenerates `release/manifest.json` and sets the Worker schema range and the S13 fixture's `schema_head` to
  the newest migration.
- The release signature: `release/manifest.json` changes with this migration, so the Owner signs the next release.
