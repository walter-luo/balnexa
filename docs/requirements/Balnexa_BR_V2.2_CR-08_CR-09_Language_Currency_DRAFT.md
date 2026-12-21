# Balnexa — Change requests CR-08 (display language) and CR-09 (primary currency): impact and questions

`DRAFT — AI-generated` (Claude, 2026-12-21). Proposal only. It changes neither BR V2.1, the code nor any instance until
the Owner confirms it. If confirmed, it becomes BR V2.2 (BR V2.1 stays the baseline until then).

| Field | Value |
|---|---|
| Baseline | BR V2.1 (`docs/requirements/Balnexa_Business_Requirements_V2.0_DRAFT.md`, Owner confirmation 2026-12-16) on `main` 0b46644; released code V2.0-R02 (tag on ad168ce) |
| Source | Owner messages in the project thread "Check PWA single-language display", 2026-12-21 (quoted in §1) |
| Release | Next release after V2.0-R02 (Owner, 2026-12-21 00:15Z: fix in the next release, not in R02). V2.0-R02 and its go-live are not affected |
| Privacy | Generic. No household data |

---

## 1. Owner words (verbatim)

- 2026-12-21 00:12Z: "Balnexa PWA同时显示二种文字？不是二选一吗？"
- 2026-12-21 00:15Z: "A，也包括网页版都应该是二选一，而不是二种语言同时出现。" (A = fix in the next release.)
- 2026-12-21 00:32Z: "在setting选主货币，支持多种货币。内部全部使用英文，PWA和网页显示支持选文字，包括英，法，中，印度，不是每个界面选，在setting统一选，等同选版本。"

## 2. Current state (evidence)

| Topic | Today (V1.0-R24 and V2.0-R02 behave the same) | Evidence |
|---|---|---|
| Languages | Two: English and Simplified Chinese. BR-GEN-2 "Bilingual interface and reports"; Owner default 2026-12-11 "简体中文 / English 可切换" | BR-GEN-2; `Owner_Decision_Questionnaire_V2.0_2026-12-11.md` |
| Where the language is chosen | A language button in the header of every screen, and a radio in Settings. Kept per device (browser storage); first visit follows the browser language | `apps/pwa/public/app/js/i18n.js`, `main.js` (header `#lang`, Settings) |
| Mixed languages on screen | Header name "账知家 Balnexa" always both; category picker "English / 中文"; in Chinese, about 400 field names, status codes and the task descriptions of the generic screens stay English; error messages name the field by its English key | Probe test AT-UI-03 (draft) on PG16, 2026-12-21: findings on 404 screen-and-language combinations |
| Mixed labels required by the BR | OR-U-08 / Amendment 02 §7: "支付宝 - Alipay", legal names in both languages in institution details | Owner sources |
| Internal language | English: keys, fields, files, skills, logs, database | BR-GEN-2 second sentence |
| Primary currency | Exists as the household **reporting currency** in the versioned financial policy (`bnx.financial_policy.reporting_currency`, default CAD). Owner-only command `declare_financial_policy` (menu task "Financial policy", generic form). Reports convert totals into it; native currency is kept on every movement | BR-ACC-7; migration 9006; F1/F4/F5 `reporting_currency` |
| Multi-currency | Already supported: each account has one or more account-currencies; FX conversions use the statement's settlement rate; valuations use Bank of Canada reference rates | BR-ACC-7; migration 9012 `fx_quote` |
| FX source | Bank of Canada daily rates (all quoted against CAD) | Questionnaire default; BR-ACC-7 |

## 3. Proposed change requests

### CR-08 Display language: one language, chosen once in Settings

1. The PWA and every web page of Balnexa (sign-in, consent, error pages, AI-host cards, report snapshots opened in the
   browser) show **exactly one** display language. No screen shows two languages side by side, including the app name
   (账知家 in Chinese, Balnexa in the other languages).
2. Supported display languages: **English, French, Simplified Chinese, and one Indian language** (see Q1).
3. The language is chosen **once, in Settings**, like choosing an edition. The per-screen header button is removed. The
   choice is stored on the server for the instance (not per device), so every device and every page uses it, including
   the sign-in page before sign-in.
4. Everything internal stays English (unchanged): keys, field names, codes, files, skills, logs, database, Google Doc
   instance documents, AI tool descriptions.
5. Language changes display only: never an identity, a balance, a calculation or a stored record (unchanged rule).
6. Data keeps its own language: a description, payee or account name as typed or as printed on a statement is shown
   as stored. Catalog-backed names (categories, institutions, report titles, statuses) are shown in the chosen language,
   falling back to English when a translation is missing.
7. OR-U-08 / Amendment 02 §7 mixed labels ("支付宝 - Alipay", legal names in both languages) are replaced by "the name
   in the chosen language" (see Q5).

### CR-09 Primary currency chosen in Settings

1. Settings shows **Primary currency** (主货币) with a currency picker. It is the existing household reporting currency
   (BR-ACC-7), now on the Settings screen instead of only the generic "Financial policy" form. Owner only.
2. Changing it creates a new financial-policy version (audited); it never converts or rewrites a stored amount. Reports
   and Home totals use the new primary currency from then on; each report names the currency and FX basis it used.
3. Multi-currency stays as today: native currency on every movement; any number of account-currencies; settlement
   rates authoritative for actual conversions; reference rates for valuation, with a missing rate shown as missing.
4. Defaults that follow the primary currency: new categories and Quick Entry currency default (see Q7).

## 4. Proposed BR text changes (V2.1 → V2.2)

| Clause | Change |
|---|---|
| BR-GEN-2 | "Bilingual interface and reports (English, 简体中文)" → "Display languages English, Français, 简体中文 and <Q1>; exactly one language on every screen and web page, chosen once in Settings for the instance; internal names, skills, files, fields and documents in English." Acceptance: "every screen in every language shows that language only; switching changes no figure" |
| BR-ACC-7 | "Reporting currency CAD by default and selectable" → "Primary (reporting) currency CAD by default, chosen by the Owner in Settings; a change is a new policy version and converts no stored amount" |
| BR-PWA-2 | "concise bilingual labels" → "concise labels in the chosen language" |
| BR-PWA-4 | Settings adds: display language, primary currency. Header loses the language button |
| BR-PWA-6 | "hint text and error text in both languages" → "in every supported display language" |
| BR-0.5 | Add French and <Q1> to the international edition's interface languages |
| OR-U-08 / A02 §7 | Superseded by CR-08 item 7 (names in the chosen language only) |
| AT-BR-UI, AT-BR-S19, AT-BR-FIELD | "both languages" → "every supported language" |
| New AT-BR-LANG | For every screen, menu task, query result and web page in each language: no text of another language outside data; the language set in Settings applies on every device and on the sign-in page |
| New AT-BR-CUR | Change the primary currency: new policy version, no stored amount changed, reports use and name the new currency, a missing rate shows as missing |

## 5. Impact

| Area | Work |
|---|---|
| PWA (`apps/pwa`) | Language from the server setting; header button removed; Settings: language and primary currency pickers; one-language rendering (pairs, statuses, enum values, booleans, field labels, task descriptions, error field names, app name, manifest). Started on branch `v2/cr08-language-currency` (the "one language at a time" part the Owner approved on 2026-12-21) |
| Catalogs | `i18n/fr.json` and `i18n/<Q1>.json` (about 770 existing keys plus about 900 new keys: field labels, words, status values, task descriptions); the same new keys in Chinese and English |
| Field rules | `field_rules.js` / `field_check.js` hints and errors for every class in French and <Q1>; table regenerated (`tools/s4/field_rules.py`) |
| Database (forward migration) | Instance setting `display_language` (Owner command, audited; readable before sign-in through `/app/config.json`); French and <Q1> names for report titles (`report_label`) and default categories (9045); institution display names fall back to English; `cmd_declare_financial_policy` reused for the primary currency (no schema change expected) |
| Worker | Sign-in, OAuth and error pages and the AI-host card in the instance language; `config.json` adds `lang` |
| Executor | Report snapshot HTML in the instance language (today English) |
| Fonts | French is covered by the bundled Latin fonts. Chinese and Devanagari use the device's system fonts (no new download); option: self-host Noto Sans Devanagari (OFL, about 100 KB) |
| Tests | AT-UI-03 (draft, one language) extended to four languages; AT-BR-LANG, AT-BR-CUR new; AT-BR-UI layout at 360/390 px and 200 % text in four languages (French and Hindi strings are longer) |
| Docs | BR V2.2 text, crosswalk, implementation note `docs/v2/CR08_CR09_Language_Currency.md`, Field Rule Table |
| Cost | No new product or paid service |
| Risk | Translation quality: French and <Q1> texts are produced by Claude; the independent review (ChatGPT) can check them, but neither is a native speaker's review (see Q6). Longer strings may wrap on small phones (covered by AT-BR-UI) |
| Size (estimate) | About 3 to 5 working sessions of Claude time, plus one full regression on three servers |

## 6. Questions for the Owner (each with a recommendation)

| # | Question | Recommendation |
|---|---|---|
| Q1 | Which Indian language: Hindi (हिन्दी), or another (Tamil, Bengali, Punjabi, Gujarati…)? | Hindi |
| Q2 | French: Canadian French (fr-CA) or France French? | Canadian French (Canadian banks, CRA terms) |
| Q3 | "等同选版本": is the language one setting for the whole instance (all devices, also the sign-in page), set by the Owner in Settings? | Yes, one instance setting, Owner only |
| Q4 | Amounts and dates: keep today's neutral format (2026-12-21, 1234.56) in every language, or local formats (fr: 1 234,56; hi: Indian grouping 1,23,456.00)? | Keep the neutral format: figures stay identical to the server and to statements (TR-04); only words change |
| Q5 | OR-U-08 asked for "支付宝 - Alipay" and legal names in both languages. With one language only, show just the chosen language's name (English when none)? | Yes |
| Q6 | Translations by Claude, checked by ChatGPT, are acceptable for French and Hindi? (No native-speaker review is planned.) | Yes for now; fix wording on report |
| Q7 | "支持多种货币": is there anything beyond today's multi-currency accounts? Should new categories and Quick Entry default to the primary currency? Any currency (ISO 4217) or a fixed list (CAD, USD, CNY, HKD, EUR, INR…)? | Nothing more is needed; defaults follow the primary currency; any ISO 4217 code, with the common ones first |
| Q8 | A primary currency other than CAD: valuation rates still come from Bank of Canada (cross rates through CAD). Acceptable? | Yes (no new data source or cost) |
| Q9 | Release: CR-08 and CR-09 go into the next release together with the clean-start lock fix (GOLIVE-R02-01)? | Yes |

## 7. Plan after confirmation

1. BR V2.2 text (§4) on the same branch; Owner confirms the text.
2. Forward migration (instance language setting, labels), upgrade and clean-install tests.
3. PWA, Worker, Executor changes; catalogs in four languages; field rules.
4. AT-BR-LANG, AT-BR-CUR, extended AT-BR-UI/S19/FIELD; regression on PG16 C, PG17 C, PG17 ICU.
5. Implementation note; ChatGPT review at the release milestone; Owner merge decision.
