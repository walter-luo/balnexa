# PWA: one display language at a time

Status: Implemented, Builder-tested (PR #98). Not independently verified, not deployed.

## Requirement

- Owner decision 2026-12-21 00:15Z: every web surface shows exactly one language. The language is the one chosen with the
  existing 中文 / English control. This overrides mixed labels such as "支付宝 - Alipay" (OR-U-08).
- Owner 2026-12-21 00:42Z: keep the existing two-button language choice. The broader settings change (CR-08/CR-09) was cancelled.
- Owner 2026-12-21 05:01Z: the Gateway's sign-in error pages and new report snapshots also follow the chosen language.
  Archived snapshots are not changed.

## Design

### What is screen text and what is data

- Screen text comes only from the catalog of the chosen language (`apps/pwa/public/app/i18n/en.json` and `zh-Hans.json`).
  Both catalogs have the same key set; AT-UI-01 checks this.
- A value counts as a system code because of where it comes from, never because of how it looks:
  - a table column or detail key that matches `CODE_COLS` in `render.js`;
  - a list whose key matches `CODE_LISTS`;
  - an enum in a task's input schema.
- System codes are shown in the chosen language (`value.*`). Field names use `field.*`, or `word.*` translated word by word.
- Everything else is data: names, notes, payees, descriptions, amounts and identifiers. Data is shown exactly as stored and
  marked `class="data"`. A note written in both languages stays as typed in both views.
- A person's text that happens to equal a code (for example a name "active") stays as typed.
- Fixed explanation strings that reports return in `basis`, `fx_basis`, `fx_policy` and `excludes` are system text.
  They are translated by their exact text (`value.<text>`).

### A missing translation

- The other language is never used as a fallback. When the Chinese catalog lacks an entry, the screen shows a Chinese marker:
  - 未翻译的值 (untranslated value);
  - 未翻译的字段 (untranslated field);
  - 此任务暂无中文说明 (no Chinese description for this task).
- The raw code or name is kept beside the marker as data (`.unknown` holding `code.data`), and the console warns once.
- AT-UI-03 fails on any marker, so a missing entry is caught by the tests and never reaches a release.
- A generated placeholder description ("command x", "query x") only repeats the task name, so it is shown in neither language.

### Validation messages

- `i18n.fieldPath()` and `fieldName()` resolve a Gateway field path such as `$.items[3].transaction_date` to its last part.
  Both the generic error text and the screen's own message use this one resolver.

### Shell updates (service worker)

- The cache name is `bnx-shell-<release>-<digest>`. The digest is the first 12 hex characters of a SHA-256 over the shell
  files. `tools/s4/release_manifest.py` rule R5 sets the name with `--write` and checks it with `--check`. A changed shell
  file always installs into a new, complete cache.
- Install fetches every shell file from the network. If any file fails, the new cache is deleted and the old worker keeps
  serving.
- The fetch handler never writes the shell cache. When offline, every file comes from the one complete cache.
- When a new worker takes over an open page, the page shows a notice in the chosen language with a reload button. Old and
  new files are therefore never combined in one page.
- Each language has its own manifest (`manifest.webmanifest` and `manifest.zh-Hans.webmanifest`). Both are in the shell.

### Gateway sign-in error pages

- The app stores the choice in a cookie, `bnx_lang=en|zh`, which holds no identity.
- `oauth.js` `pageLang()` uses that cookie first, then `Accept-Language`, then English. Each page is in one language only.

## Tests

| Test | What it checks |
|---|---|
| AT-UI-03 | Visits every route and every menu task in both languages, including populated query results, an error path, the signed-out screen, text, `aria-label`, `placeholder`, `title`, `alt` and the document title. It also seeds an account name in Chinese and a note in both languages and asserts they are preserved exactly. |
| AT-UI-03b | Mutation cases: a Chinese catalog with entries removed must show the marker and the raw code. Injected text of the other language must be caught, and data must not be. It also checks provenance (a name equal to a code), nested results and the field-path resolver. |
| AT-UI-04 | Catalog coverage: every PWA task has a Chinese name and description, every input field a label, and every enum value a name. |
| AT-UI-05 | The language of the sign-in error page, from the cookie, from `Accept-Language`, and by default. |
| AT-UI-06 | Shell upgrade into a new cache with the localized reload notice, an interrupted install that leaves the old cache whole, offline reopen, and both manifests. |

## Open

- **New report snapshots in the chosen language:** NOT_IMPLEMENTED in this PR.
  - The snapshot work order (`REPORT_RENDER`) has no language yet, and the executor renders English only.
  - Adding the language needs a forward migration. That migration would collide with PR #99 (9090), so it follows as its
    own change after PR #99 is merged.
  - Archived snapshots stay unchanged.
- **Release signature:** `release/manifest.json.sig` was removed because PWA files are release source. The Owner signs the
  next release.
- **Installed apps:** on a real device, an installed app's name follows its manifest only after the operating system
  refreshes it. This depends on the device and is NOT_TESTED.
