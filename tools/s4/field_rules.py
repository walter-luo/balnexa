# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The field rule table (BR-PWA-6, CR-03; rule classes accepted by the Owner 2026-12-16; enforced from WP12).

One table covers every input parameter of every catalog entry (the PWA builds its task forms from the same input schemas)
and every PWA field that is not a catalog parameter (UI_FIELDS: the table filter, the text size, the logo file ...). Each
parameter gets one rule class; a class says what may be typed, its length or range, its first-character rule, its
business rule, and its hint and error text in English and Chinese.

Outputs (all generated; never edit them by hand):
  apps/worker/src/field_rules.js           the table as data, read by the Gateway (REST and MCP) through field_check.js
  apps/pwa/public/app/js/field_rules.js    the same bytes, read by the PWA as each field is typed
  docs/v2/Field_Rule_Table.md              the table for the Owner's review

The checking code is apps/worker/src/field_check.js; the PWA carries the same bytes at apps/pwa/public/app/js/field_check.js.

usage:  field_rules.py --write   regenerate the three outputs
        field_rules.py --check   exit 1 when an output is stale, the two copies of a file differ, a catalog parameter or a
                                 PWA field (data-field="ui.*" in the PWA sources) has no rule, or an override names a
                                 parameter that no longer exists  (AT-BR-FIELD coverage; run in CI with the other --check tools)
"""
import argparse
import glob
import json
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
DOC = os.path.join(ROOT, "docs", "v2", "Field_Rule_Table.md")
JS_OUT = [os.path.join(ROOT, "apps", "worker", "src", "field_rules.js"),
          os.path.join(ROOT, "apps", "pwa", "public", "app", "js", "field_rules.js")]
CHECK_JS = [os.path.join(ROOT, "apps", "worker", "src", "field_check.js"),
            os.path.join(ROOT, "apps", "pwa", "public", "app", "js", "field_check.js")]
PWA_JS = os.path.join(ROOT, "apps", "pwa", "public", "app", "js")


def C(input_, allowed, length, first, business, hint_en, hint_zh, err_en, err_zh, **spec):
    """one rule class: the documented columns and the machine rule (spec) the Gateway and the PWA apply"""
    return {"doc": [input_, allowed, length, first, business], "hint": {"en": hint_en, "zh": hint_zh},
            "err": {"en": err_en, "zh": err_zh}, **spec}


# kind: decimal | int | date | datetime | month | re | text | choice | bool | id | list | token | any | file
CLASSES = {
    "MONEY": C("number keypad", "digits, one decimal point; a minus sign only where the field allows a negative amount",
               "up to 15 digits before the point; decimals = the currency's scale (CAD, USD 2; JPY 0)",
               "no leading 0 before another digit (0.50 yes, 012 no)",
               "the database checks the currency's scale and the sign rule of each command",
               "Amount, e.g. 12.50", "金额，例如 12.50", "Use digits and one decimal point, e.g. 12.50",
               "只能输入数字和一个小数点，例如 12.50", kind="decimal", signed=True, int=15, dec=12),
    "RATE": C("number keypad", "digits, one decimal point", "greater than 0; up to 12 decimals",
              "no leading 0 before another digit",
              "an exchange rate is units of the quote currency per 1 unit of the base", "Rate, e.g. 1.3612", "汇率，例如 1.3612",
              "Enter a number greater than 0, e.g. 1.3612", "请输入大于 0 的数字，例如 1.3612",
              kind="decimal", signed=False, int=15, dec=12, positive=True),
    "UNITS": C("number keypad", "digits, one decimal point", "greater than 0; up to 12 decimals",
               "no leading 0 before another digit", "", "Units, e.g. 10.5", "份额，例如 10.5",
               "Enter a number greater than 0, e.g. 10.5", "请输入大于 0 的数字，例如 10.5",
               kind="decimal", signed=False, int=15, dec=12, positive=True),
    "DATE": C("date picker (typing allowed as YYYY-MM-DD)", "digits and '-'", "a real calendar date, 1990-01-01 to 2099-12-31",
              "", "a 'to' date is not before its 'from' date (checked by the database)",
              "Date, e.g. 2025-03-31", "日期，例如 2025-03-31", "Enter a real date as YYYY-MM-DD", "请按 YYYY-MM-DD 输入有效日期",
              kind="date", min="1990-01-01", max="2099-12-31"),
    "DATETIME": C("date and time picker", "ISO 8601 date and time with a time zone", "1990 to 2099", "", "",
                  "Date and time, e.g. 2025-03-31T14:05:00-04:00", "日期和时间，例如 2025-03-31T14:05:00-04:00",
                  "Enter a date and time with its time zone", "请输入带时区的日期和时间", kind="datetime"),
    "MONTH": C("month picker", "YYYY-MM", "1990-01 to 2099-12", "", "", "Month, e.g. 2025-03", "月份，例如 2025-03",
               "Enter a month as YYYY-MM", "请按 YYYY-MM 输入月份", kind="month"),
    "CURRENCY": C("picker", "3 capital letters (ISO 4217)", "exactly 3", "a letter", "only currencies the household uses or adds",
                  "Currency, e.g. CAD", "币种，例如 CAD", "Enter 3 capital letters, e.g. CAD", "请输入 3 个大写字母，例如 CAD",
                  kind="re", re="^[A-Z]{3}$", pre="^[A-Z]{0,3}$", upper=True),
    "CURRENCY_LIST": C("multi-select picker", "list of 3-letter codes", "1 to 20", "", "no duplicates", "Currencies", "币种",
                       "Choose at least one currency, each once", "请至少选择一个币种，且不重复",
                       kind="list", of="CURRENCY", min=1, max=20),
    "LAST4": C("text, capitals", "digits 0-9 and letters A-Z", "exactly 4", "",
               "the last four characters only; a full account or card number is refused", "Last 4 characters, e.g. 4821",
               "最后 4 位，例如 4821", "Enter exactly 4 letters or digits, never the full number", "请只输入最后 4 位字母或数字，不要输入完整号码",
               kind="re", re="^[0-9A-Z]{4}$", pre="^[0-9A-Z]{0,4}$", upper=True),
    "ACCOUNT_NUMBER": C("filled by the AI from the statement (never typed)", "digits 0-9, capital letters, single spaces or hyphens between them",
                        "5 to 34 digits and letters", "a digit or letter",
                        "the one field for a full number (BR-ACC-13): bank, investment and loan accounts only; a SIN, a card number or a number whose last 4 are not the account's is refused by the database",
                        "Full account number, as printed on the statement", "完整账号，按对账单所印", "Give the number as printed: digits, capital letters, single spaces or hyphens",
                        "请按对账单所印填写：数字、大写字母，中间可有单个空格或连字符",
                        kind="re", re="^[0-9A-Z]([ -]?[0-9A-Z]){4,33}$", pre="^([0-9A-Z]([ -]?[0-9A-Z]){0,33}[ -]?)?$", upper=True),
    "TEXT_SHORT": C("text", "letters (any script), digits, spaces, punctuation; no control characters", "1 to 120 characters",
                    "not a space",
                    "never a full account or card number, SIN or phone number: a run of 9 or more digits is refused",
                    "Short name", "简短名称", "Enter 1 to 120 characters; no account numbers or ID numbers",
                    "请输入 1 到 120 个字符，不要包含账号或证件号", kind="text", max=120),
    "TEXT_LONG": C("text area", "letters (any script), digits, spaces, line breaks, punctuation", "1 to 500 characters",
                   "not a space",
                   "never a full account or card number, SIN or phone number: a run of 9 or more digits is refused",
                   "Description", "描述", "Enter up to 500 characters; no account numbers or ID numbers",
                   "最多 500 个字符，不要包含账号或证件号", kind="text", max=500, lines=True),
    "PASTE": C("text area (paste)", "the text Balnexa or the AI produced, as pasted", "1 to 100,000 characters", "",
               "only the hand-off text this field asks for; checked by the database when imported",
               "Paste the whole text", "粘贴完整文本", "Paste the text (at most 100,000 characters)", "请粘贴文本（最多 100,000 个字符）",
               kind="text", max=100000, lines=True, digits=True, lead=True),
    "CHOICE": C("picker or radio buttons", "one value from the list the field defines", "1 to 80 characters", "a letter or digit",
                "the list comes from the catalog or the database", "Choose one", "请选择一项", "Choose a value from the list",
                "请从列表中选择", kind="choice"),
    "SWITCH": C("switch", "on / off", "", "", "", "On or off", "开或关", "Choose on or off", "请选择开或关", kind="bool"),
    "COUNT": C("number keypad", "digits only", "0 to 18 digits", "no leading 0 before another digit", "",
               "Whole number", "整数", "Enter a whole number", "请输入整数", kind="int", min=0, max=999999999999999999),
    "PERCENT": C("number keypad", "digits, one decimal point", "0 to 100; up to 2 decimals", "no leading 0 before another digit", "",
                 "Percent, e.g. 5", "百分比，例如 5", "Enter a number from 0 to 100", "请输入 0 到 100 的数字",
                 kind="decimal", signed=False, int=3, dec=2, max=100),
    "YEAR": C("number keypad or picker", "4 digits", "1990 to 2099", "1 or 2", "a tax or calendar year", "Year, e.g. 2025",
              "年份，例如 2025", "Enter a year from 1990 to 2099", "请输入 1990 到 2099 之间的年份", kind="int", min=1990, max=2099),
    "ANNUAL_PERCENT": C("number keypad", "digits, one decimal point", "0 to 99; up to 6 decimals", "no leading 0 before another digit",
                        "a yearly interest rate in percent; the app sends it as a fraction (5.25 is 0.0525)", "Yearly rate in %, e.g. 5.25", "年利率（%），例如 5.25",
                        "Enter a number from 0 to 99, e.g. 5.25", "请输入 0 到 99 的数字，例如 5.25", kind="decimal", signed=False, int=2, dec=6, max=99),
    "LIMIT": C("number keypad", "digits only", "1 to 500", "no leading 0", "the most rows a list returns",
               "Rows, 1 to 500", "行数，1 到 500", "Enter a whole number from 1 to 500", "请输入 1 到 500 的整数",
               kind="int", min=1, max=500),
    "PICK_ID": C("picker (never typed)", "an identifier chosen from a list", "1 to 128 characters", "", "only records the member may see",
                 "Choose from the list", "从列表中选择", "Choose an item from the list", "请从列表中选择", kind="id"),
    "PICK_IDS": C("multi-select picker (never typed)", "identifiers chosen from a list", "0 to 500", "", "no duplicates",
                  "Choose one or more", "选择一项或多项", "Choose items from the list, each once", "请从列表中选择，且不重复",
                  kind="list", of="PICK_ID", min=0, max=500),
    "HASH": C("filled by the app (never typed)", "64 lowercase hex characters (SHA-256)", "exactly 64", "", "",
              "Filled in by the app", "由应用自动填写", "Internal error: hash", "内部错误：哈希值", kind="re", re="^[0-9a-f]{64}$", pre="^[0-9a-f]{0,64}$"),
    "TOKEN": C("filled by the app or the sign-in flow (never typed)", "the format of that token", "up to 8,192 characters", "", "",
               "Filled in by the app or the sign-in", "由应用或登录流程填写", "Internal error: reference", "内部错误：引用", kind="token", max=8192),
    "CODE": C("text, capitals, or picker", "capital letters A-Z, digits, '_'", "2 to 40", "a letter", "", "Code, e.g. RBC",
              "代码，例如 RBC", "Use capital letters, digits and _, starting with a letter", "只能使用大写字母、数字和下划线，且以字母开头",
              kind="re", re="^[A-Z][A-Z0-9_]{1,39}$", pre="^([A-Z][A-Z0-9_]{0,39})?$", upper=True),
    "RELEASE": C("text", "V, digits, '.', '-R' and two digits", "6 to 20", "V", "a Balnexa release, e.g. V2.0-R02",
                 "Release, e.g. V2.0-R02", "版本，例如 V2.0-R02", "Enter a release like V2.0-R02", "请输入版本，例如 V2.0-R02",
                 kind="re", re="^V[0-9]{1,3}\\.[0-9]{1,3}-R[0-9]{2}$", pre="^(V([0-9]{1,3}(\\.([0-9]{1,3}(-(R[0-9]{0,2})?)?)?)?)?)?$", upper=True),
    "HANDOFF_CODE": C("text, capitals", "capital letters A-Z and digits", "2 to 10", "", "the code both people agreed on",
                      "Code, e.g. K7Q2", "代码，例如 K7Q2", "Use 2 to 10 capital letters or digits", "请输入 2 到 10 个大写字母或数字",
                      kind="re", re="^[A-Z0-9]{2,10}$", pre="^[A-Z0-9]{0,10}$", upper=True),
    "JURISDICTION": C("text, capitals", "2 capital letters (ISO 3166)", "exactly 2", "", "", "Country, e.g. CA", "国家，例如 CA",
                      "Enter 2 capital letters, e.g. CA", "请输入 2 个大写字母，例如 CA",
                      kind="re", re="^[A-Z]{2}$", pre="^[A-Z]{0,2}$", upper=True),
    "GMAIL": C("text (e-mail keyboard)", "an e-mail address: letters, digits, . _ % + - before the @, a domain name after it",
               "6 to 254 characters", "a letter or digit",
               "the address of the Google account the person signs in with; kept lower case, used once to recognise the first sign-in",
               "Gmail address, e.g. name@gmail.com", "Gmail 邮箱，例如 name@gmail.com",
               "Enter a complete e-mail address, e.g. name@gmail.com", "请输入完整的邮箱地址，例如 name@gmail.com",
               kind="re", re="^(?=.{6,254}$)[A-Za-z0-9][A-Za-z0-9._%+-]{0,63}@(?:[A-Za-z0-9-]+\\.)+[A-Za-z]{2,24}$",
               pre="^([A-Za-z0-9][A-Za-z0-9._%+-]{0,63}(@[A-Za-z0-9.-]{0,189})?)?$"),
    "FILE": C("file picker", "a file of an accepted type", "the size limit of the screen", "",
              "type checked by content on the server", "Choose a file", "选择文件", "Choose a file of an accepted type",
              "请选择可接受类型的文件", kind="file"),
    "STRUCTURED": C("built by the app (list editor, table or picker)",
                    "an object or list; each inner field gets its own row in the next revision", "", "", "",
                    "Built by the app", "由应用生成", "Enter a valid list or object", "请输入有效的列表或对象", kind="any"),
}

RULES = [
    (r"^(file_hash|plan_hash|set_hash|scope_digest|sha256|sha256_declared|config_sha256|evidence_sha256|photo_sha256|recipient_fingerprint_sha256|number_fingerprint|export_sha256|log_export_sha256)$", "HASH"),
    (r"_ids$", "PICK_IDS"),
    (r"(_id|^id)$", "PICK_ID"),
    (r"^(amount|opening_balance|closing_balance|from_amount|to_amount|fee_amount|annual_fee|original_amount|principal|cost|proceeds|price|value|expected_amount)$", "MONEY"),
    (r"^(payment|tax_per_payment|interest|tax|extra_each|extra_yearly|lump_sum|balance|land_cost|sale_price)$", "MONEY"),   # 9130, 9131
    (r"^(revision_of|merge_into)$", "PICK_ID"),
    (r"^(rate|override_rate|settled_rate|settlement_rate)$", "RATE"),
    (r"^units$", "UNITS"),
    (r"^(tax_year|detail_year)$", "YEAR"),
    (r"^(renewal|comparison)_rate$", "RATE"),                 # 9130: a fraction below 1, checked by the database
    (r"^(observed_at|terms_recorded_as_of)$", "DATETIME"),
    (r"^(month|log_month)$", "MONTH"),
    (r"(date|_on|^as_of|_from|_to|^start|_start|^gap_from|^gap_to|^term_end|^anniversary|^first_due|^next_due)$", "DATE"),
    (r"^(currency|original_currency|reporting_currency|base|quote|pool_currency)$", "CURRENCY"),
    (r"^currencies$", "CURRENCY_LIST"),
    (r"^account_last4$", "LAST4"),
    (r"^account_number$", "ACCOUNT_NUMBER"),                   # 9150: cmd_submit_account_number only
    (r"^(title|label|name|name_en|name_zh|display_name|masked_display|institution|payee|issuer_name|alias|ai_note|city|region)$", "TEXT_SHORT"),
    (r"^gmail$", "GMAIL"),                                     # 9112: the Google account of a family member
    (r"^(description|note|reason|text|migration_notes)$", "TEXT_LONG"),
    (r"^(can_post|can_view|enabled|include_pending|include_superseded|issuer_confirmed|accept_stage1_fail|set_opening|grant_connection|is_last|cost_unknown|grant|recompute|activate|withdraw|new_person|family_transfer|principal_only)$", "SWITCH"),
    (r"^country$", "JURISDICTION"),                           # 9131
    (r"^(first|second)_share$", "PERCENT"),                    # 9094: the shares of a tax-slip split
    (r"^limit$", "LIMIT"),
    (r"^(before_seq|ledger_version|config_version|observation_event_seq|size|page_no|definition_version|interval_days|amortization_months|anchor_day|base_version)$", "COUNT"),
    (r"^(code|institution_code)$", "CODE"),
    (r"^content_base64$", "FILE"),                            # WP12 (9085): logo image bytes; type and size checked by content
    (r"^(method|compounding|frequency|payment_on_rate_change|building)$", "CHOICE"),   # 9130, 9131
    (r"^(kind|role|action|decision|outcome|status|state|direction|sign_convention|economic_type|classification|certainty|quality|proceeds_quality|phase|verdict|visibility|handling|lang|mime|payment_method|payment_network|evidence_kind|deployment_mode|jurisdiction|region_scope|tz|household_timezone|basis|purpose|period_rule|ownership_scope|credential_state|resolution_action|setting|provider|adapter|scope|policy|source|target|resource|command|event|coverage|coverage_home|schema|modules|scopes|document_classes|folder|folders_absent|report_code|explanation_kind|doc_class|slip_type|tax_tag|tax_character|regime|neon_mode|mode|date_basis|compare|cadence|economic_types|income_component|rule|account_type|ai_host|ai_setup)$", "CHOICE"),
    (r"^(google_sub|client_id|redirect_uri|code_challenge|recipient|key_id|location_secret_ref|folder_ref|note_ref|source_ref|authorization_ref|evidence_ref|managed_reference|identifiers|taxpayer_ids|address|holder_names|evidence|mailbox_ref|message_ref|message_refs|source_fingerprint|instance_uid|gateway_origin|peer_project|public_key|printed_names)$", "TOKEN"),
    (r".", "STRUCTURED"),
]

# a parameter whose name the rules above put in the wrong class for this one entry (WP12 review of the 2026-12-16 draft)
OVERRIDES = {
    ("cmd_mail_read_end", "reason"): "CHOICE",               # 9083: connector_unsupported, label_filter_unsupported, ...
    ("q_cost_status", "month"): "DATE",                       # format date: the first day of the month
    ("cmd_handoff_import", "text"): "PASTE",                  # the whole hand-off text, longer than 500 characters
    ("q_institutions_search", "text"): "TEXT_SHORT",          # search text
    ("q_report", "text"): "TEXT_SHORT",                       # search text
    ("cmd_set_household_setting", "value"): "STRUCTURED",     # a setting's value, of the setting's own type
    ("cmd_verify_institution", "code"): "CODE",
    ("cmd_record_observation", "revision_of"): "COUNT",       # an observation's event sequence number, not a record id
    ("cmd_onboarding_create_job", "scope"): "STRUCTURED",     # an object (start_policy, ...) read with cmd->'scope'
    ("cmd_onboarding_history", "coverage"): "STRUCTURED",     # an object read with cmd->'coverage'
    ("cmd_declare_financial_policy", "policy"): "STRUCTURED", # an object read with cmd->'policy'
    ("cmd_decide_runtime_instructions", "version"): "COUNT",  # 9087: a runtime-instructions version number
    ("cmd_rollback_runtime_instructions", "to_version"): "COUNT",
    ("cmd_record_runtime_instructions", "change_class"): "CHOICE",   # 9087: ROUTINE or OWNER_APPROVAL
    ("cmd_record_runtime_instructions", "issue_ref"): "TEXT_SHORT",  # 9087: "#12" or "ABC-12"; the database checks the form
    ("cmd_record_runtime_instructions", "tests"): "TEXT_LONG",       # 9087: the tests that cover the change, as text
    ("q_citation_check", "claim_kind"): "CHOICE",             # 9087: figure or tax
    ("cmd_create_report_snapshot", "language"): "CHOICE",   # 9091: en or zh (the snapshot's document language)
    ("q_oplog_entry_check", "entry"): "PASTE",                # 9087: a whole end-of-session entry, up to 20,000 characters
    ("cmd_record_owner_authorization", "reference"): "TEXT_SHORT",  # 9088: where the Owner gave it, up to 120 characters
    ("cmd_record_owner_authorization", "release"): "RELEASE",       # 9089: the release a PRODUCTION_DEPLOY is for
}

# PWA fields that are not a catalog parameter; the PWA marks each with data-field="ui.<name>"
UI_FIELDS = {
    "ui.filter": ("TEXT_SHORT", "filter box above a table"),
    "ui.text_size": ("CHOICE", "Settings: text size, 100 % to 200 %"),
    "ui.lang": ("CHOICE", "Settings: language"),
    "ui.style": ("CHOICE", "Settings: the style of the app"),
    "ui.period_month": ("CHOICE", "the month of the chosen year, or the whole year"),
    "ui.taxpayer": ("PICK_ID", "Tax: whose slips and income are shown"),
    "ui.ai": ("CHOICE", "Settings: the AI host the hand-over button opens"),
    "ui.ai_text": ("TEXT_LONG", "the prepared request the user copies to the AI host's website"),
    "ui.account": ("PICK_ID", "an account picker that opens a screen (batch confirmation, review lines)"),
    "ui.select": ("PICK_IDS", "check boxes that select rows for a batch"),
    "ui.ack": ("SWITCH", "a confirmation check box"),
    "ui.entry_type": ("CHOICE", "Quick entry: expense, income or transfer"),
    "ui.raw_json": ("STRUCTURED", "a task form's optional raw input (details on demand)"),
    "ui.upload_file": ("FILE", "Upload: the document file"),
    "ui.logo_file": ("FILE", "Settings: a logo image (PNG, JPEG or WebP, at most 1 MB)"),
    "ui.term": ("MONEY", "Review: an amount term of a recurring series"),
    "ui.term_pct": ("PERCENT", "Review: the tolerance term of a recurring series"),
    "ui.term_days": ("COUNT", "Review: the grace and lead days of a recurring series"),
    "ui.last4": ("LAST4", "Setup: the last 4 characters of the account number"),
    "ui.onb_start": ("CHOICE", "Onboarding: where a new job starts"),
    "ui.category_name": ("TEXT_SHORT", "Setup: a category name"),
    "ui.currency_other": ("CURRENCY", "Setup: another currency"),
    "ui.institution_search": ("TEXT_SHORT", "Setup: institution search text"),
    "ui.evidence_url": ("TOKEN", "Setup: the public page that shows an institution exists"),
    "ui.jurisdiction": ("JURISDICTION", "Setup: the institution's country"),
    "ui.handoff_code": ("HANDOFF_CODE", "Hand-off: the agreed code"),
    "ui.handoff_recipient": ("TEXT_SHORT", "Hand-off: the recipient's name"),
    "ui.annual_rate": ("ANNUAL_PERCENT", "Loans: a yearly interest rate in percent"),
    "ui.rate_from": ("DATE", "Loans: the day a rate starts"),
    "ui.years": ("COUNT", "Loans: repayment time in years"),
    "ui.use": ("CHOICE", "Property: how it is used"),
    "ui.use_from": ("DATE", "Property: the day a use starts"),
    "ui.edit_amount": ("MONEY", "Transaction → Edit: the amount"),
    "ui.edit_description": ("TEXT_LONG", "Transaction → Edit: the description"),
}


def classify(p, fn=None):
    if (fn, p) in OVERRIDES:
        return OVERRIDES[(fn, p)]
    for rx, c in RULES:
        if re.search(rx, p):
            return c


def catalog():
    cat = {}
    for f in sorted(glob.glob(os.path.join(ROOT, "db", "migrations", "*.sql"))):
        src = open(f).read()
        for m in re.finditer(r"comment on function (bnx\.\w+)\([^)]*\) is \$c\$(\{.*?\})\$c\$;", src, re.S):
            cat[m.group(1)] = json.loads(m.group(2))
        for m in re.finditer(r"^-- retired: (bnx\.\w+)\(", src, re.M):     # 9083: a later block names a dropped function
            cat.pop(m.group(1), None)
    return cat


def build():
    cat = catalog()
    fields, rows, used = {}, [], {}
    for fn in sorted(cat):
        e = cat[fn]
        short = fn.replace("bnx.", "")
        for p, sch in sorted((e.get("input_schema") or {}).get("properties", {}).items()):
            c = classify(p, short)
            if sch.get("type") in ("array", "object") and c not in ("PICK_IDS", "CURRENCY_LIST", "CHOICE", "TOKEN"):
                c = "STRUCTURED"
            used[c] = used.get(c, 0) + 1
            fields[f"{short}.{p}"] = c
            rows.append((short, "/".join(e.get("channels", [])), p, c))
    for k, (c, _) in UI_FIELDS.items():
        fields[k] = c
        used[c] = used.get(c, 0) + 1
    return cat, fields, rows, used


def js_text(fields):
    classes = {k: {kk: vv for kk, vv in v.items() if kk != "doc"} for k, v in CLASSES.items()}
    return ("// Copyright 2026 Walter Luo\n// SPDX-License-Identifier: Apache-2.0\n"
            "// GENERATED by tools/s4/field_rules.py from the catalog; do not edit. The field rule table (BR-PWA-6): the Gateway\n"
            "// (apps/worker/src/field_rules.js) and the PWA (apps/pwa/public/app/js/field_rules.js) carry the same bytes.\n"
            f"export const CLASSES = {json.dumps(classes, ensure_ascii=False, indent=0, sort_keys=True)};\n"
            f"export const FIELDS = {json.dumps(fields, ensure_ascii=False, indent=0, sort_keys=True)};\n")


def doc_text(cat, rows, used):
    last = os.path.basename(sorted(glob.glob(os.path.join(ROOT, "db", "migrations", "*.sql")))[-1])[:4]
    md = ["<!-- Copyright 2026 Walter Luo -->", "<!-- SPDX-License-Identifier: Apache-2.0 -->",
          "# Field rule table (BR-PWA-6, CR-03)", "",
          f"Generated by `tools/s4/field_rules.py` from the catalog of migrations 9001–{last}: "
          f"{len(cat)} commands and queries, {len(rows)} input parameters, {len(UI_FIELDS)} PWA-only fields, "
          f"{len(CLASSES)} rule classes. Do not edit by hand.", "",
          "**Status:** the Owner accepted the rule classes as the PWA baseline on 2026-12-16 (draft of 9083). WP12 enforces the "
          "table: the PWA blocks a forbidden value as it is typed, and the Gateway refuses it on REST and MCP before the database "
          "call (422 `VALIDATION_FAILED` with `field` and `rule`). WP12 corrected the class of a few parameters "
          "(`OVERRIDES` in the tool, listed in docs/v2/WP12_PWA.md) and added the classes PASTE, PERCENT, YEAR, "
          "LIMIT, HANDOFF_CODE, JURISDICTION and FILE. `field_rules.py --check` fails the build when a parameter or a PWA field has no rule.", "",
          "**Next revision:** the inner fields of structured parameters (statement lines, plan items, extracts, selections) get "
          "their own rows; per-field sign rules for MONEY where they differ.", "",
          "## Part 1 — rule classes", "",
          "| Class | Used | Input | Allowed | Length / range | First character | Business rule | Hint (en / zh) | Error (en / zh) |",
          "|---|---|---|---|---|---|---|---|---|"]
    for c, v in CLASSES.items():
        d = v["doc"]
        md.append(f"| {c} | {used.get(c, 0)} | {d[0]} | {d[1]} | {d[2]} | {d[3]} | {d[4]} | "
                  f"{v['hint']['en']} / {v['hint']['zh']} | {v['err']['en']} / {v['err']['zh']} |")
    md += ["", "## Part 2 — PWA-only fields", "", "| Field | Class | Where |", "|---|---|---|"]
    md += [f"| {k} | {c} | {w} |" for k, (c, w) in UI_FIELDS.items()]
    md += ["", "## Part 3 — every catalog parameter", "", "| Command or query | Channels | Parameter | Class |", "|---|---|---|---|"]
    md += [f"| {a} | {b} | {p} | {c} |" for a, b, p, c in rows]
    return "\n".join(md) + "\n"


def check(cat, fields, js, doc):
    errs = []
    for path in JS_OUT:
        if not os.path.exists(path) or open(path, encoding="utf-8").read() != js:
            errs.append(f"{os.path.relpath(path, ROOT)} is stale: run tools/s4/field_rules.py --write")
    if not os.path.exists(DOC) or open(DOC, encoding="utf-8").read() != doc:
        errs.append(f"{os.path.relpath(DOC, ROOT)} is stale: run tools/s4/field_rules.py --write")
    a, b = (open(p, "rb").read() if os.path.exists(p) else b"" for p in CHECK_JS)
    if a != b or not a:
        errs.append("apps/worker/src/field_check.js and apps/pwa/public/app/js/field_check.js differ (copy the Worker file)")
    for k, c in fields.items():
        if c not in CLASSES:
            errs.append(f"{k}: no rule (class {c})")
    for (fn, p) in OVERRIDES:
        if f"{fn}.{p}" not in fields:
            errs.append(f"override {fn}.{p} names no catalog parameter")
    used = set()
    for f in glob.glob(os.path.join(PWA_JS, "*.js")):
        if os.path.basename(f) in ("field_rules.js", "field_check.js"):
            continue
        used |= set(re.findall(r"""['"]((?:ui|cmd_[a-z0-9_]+|q_[a-z0-9_]+)\.[a-z0-9_]+)['"]""", open(f, encoding="utf-8").read()))
    for k in sorted(used - set(fields)):
        errs.append(f"PWA field {k} has no rule (a catalog parameter, or add it to UI_FIELDS)")
    return errs


def main():
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--write", action="store_true")
    g.add_argument("--check", action="store_true")
    a = ap.parse_args()
    cat, fields, rows, used = build()
    js, doc = js_text(fields), doc_text(cat, rows, used)
    if a.write:
        for path in JS_OUT:
            open(path, "w", encoding="utf-8").write(js)
        open(DOC, "w", encoding="utf-8").write(doc)
        print(f"wrote field rules: {len(cat)} entries, {len(rows)} parameters, {len(UI_FIELDS)} PWA fields; classes {used}")
    errs = check(cat, fields, js, doc)
    for e in errs:
        print("FIELD-RULES:", e)
    if a.check:
        print(f"field rules: {len(fields)} fields, {len(errs)} problem(s)")
    sys.exit(1 if errs else 0)


if __name__ == "__main__":
    main()
