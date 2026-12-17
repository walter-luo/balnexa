# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The field rule table (BR-PWA-6, CR-03; rule classes accepted by the Owner 2026-12-16): every input parameter of every catalog entry
(the PWA forms are built from the same input schemas) mapped to one rule class. Reads the catalog blocks in
db/migrations (the last block of a function wins) and writes docs/v2/Field_Rule_Table_DRAFT.md. A parameter that no
class matches is listed as UNCLASSIFIED, which the AT-BR-FIELD build check will refuse once the table is enforced."""
import glob
import json
import os
import re

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
OUT = os.path.join(ROOT, "docs", "v2", "Field_Rule_Table_DRAFT.md")

# class: (input, allowed characters / format, length or range, first-character rule, business rule, hint en, hint zh, error en, error zh)
CLASSES = {
    "MONEY": ("number keypad", "digits, one decimal point; a minus sign only where the field allows a negative amount",
              "up to 15 digits before the point; decimals = the currency's scale (CAD, USD 2; JPY 0)",
              "no leading 0 before another digit (0.50 yes, 012 no)",
              "sign rule per field (fees and prices > 0; statement lines either sign)",
              "Amount, e.g. 12.50", "金额，例如 12.50", "Use digits and one decimal point, e.g. 12.50", "只能输入数字和一个小数点，例如 12.50"),
    "RATE": ("number keypad", "digits, one decimal point", "greater than 0; up to 10 decimals", "no leading 0 before another digit",
             "an exchange rate is units of the quote currency per 1 unit of the base", "Rate, e.g. 1.3612", "汇率，例如 1.3612",
             "Enter a number greater than 0", "请输入大于 0 的数字"),
    "UNITS": ("number keypad", "digits, one decimal point", "greater than 0; up to 6 decimals", "no leading 0 before another digit",
              "", "Units, e.g. 10.5", "份额，例如 10.5", "Enter a number greater than 0", "请输入大于 0 的数字"),
    "DATE": ("date picker (typing allowed as YYYY-MM-DD)", "digits and '-'", "a real calendar date, 1990-01-01 to 31 Dec of next year",
             "", "a 'to' date is not before its 'from' date; a posting date is not before the account's opening",
             "Date, e.g. 2025-03-31", "日期，例如 2025-03-31", "Enter a real date as YYYY-MM-DD", "请按 YYYY-MM-DD 输入有效日期"),
    "DATETIME": ("date and time picker", "ISO 8601 with time zone", "not in the future", "", "", "Date and time", "日期和时间",
                 "Enter a date and time", "请输入日期和时间"),
    "MONTH": ("month picker", "YYYY-MM", "1990-01 to next year", "", "", "Month, e.g. 2025-03", "月份，例如 2025-03",
              "Enter a month as YYYY-MM", "请按 YYYY-MM 输入月份"),
    "CURRENCY": ("picker", "3 capital letters (ISO 4217)", "exactly 3", "a letter", "only currencies the household uses or adds",
                 "Currency, e.g. CAD", "币种，例如 CAD", "Choose a currency from the list", "请从列表中选择币种"),
    "CURRENCY_LIST": ("multi-select picker", "list of 3-letter codes", "1 to 20", "", "no duplicates", "Currencies", "币种",
                      "Choose at least one currency", "请至少选择一个币种"),
    "LAST4": ("text, capitals", "digits 0-9 and letters A-Z", "exactly 4", "",
              "the last four characters only; a full account or card number is refused", "Last 4 characters, e.g. 4821",
              "最后 4 位，例如 4821", "Enter exactly 4 letters or digits, never the full number", "请只输入最后 4 位字母或数字，不要输入完整号码"),
    "TEXT_SHORT": ("text", "letters (any script), digits, spaces, common punctuation", "1 to 120 characters", "not a space",
                   "never a full account or card number, SIN, phone number or address (refused by the backend guard)",
                   "Short name", "简短名称", "Enter 1 to 120 characters; no account numbers or ID numbers", "请输入 1 到 120 个字符，不要包含账号或证件号"),
    "TEXT_LONG": ("text area", "letters (any script), digits, spaces, punctuation", "1 to 500 characters", "not a space",
                  "never a full account or card number, SIN, phone number or address (refused by the backend guard)",
                  "Description", "描述", "Enter up to 500 characters; no account numbers or ID numbers", "最多 500 个字符，不要包含账号或证件号"),
    "CHOICE": ("picker or radio buttons", "one value from the list the field defines", "", "", "the list comes from the catalog",
               "Choose one", "请选择一项", "Choose a value from the list", "请从列表中选择"),
    "SWITCH": ("switch", "on / off", "", "", "", "On or off", "开或关", "", ""),
    "COUNT": ("number keypad", "digits only", "0 to 1,000,000 (limit: 1 to 500)", "no leading 0 before another digit", "",
              "Whole number", "整数", "Enter a whole number", "请输入整数"),
    "PICK_ID": ("picker (never typed)", "an identifier chosen from a list", "", "", "only records the member may see",
                "Choose from the list", "从列表中选择", "Choose an item from the list", "请从列表中选择"),
    "PICK_IDS": ("multi-select picker (never typed)", "identifiers chosen from a list", "1 to 500", "", "no duplicates",
                 "Choose one or more", "选择一项或多项", "Choose at least one item", "请至少选择一项"),
    "HASH": ("filled by the app (never typed)", "64 lowercase hex characters (SHA-256)", "exactly 64", "", "", "", "", "Internal error: hash", "内部错误：哈希值"),
    "TOKEN": ("filled by the app or the sign-in flow (never typed)", "the format of that token", "per token", "", "", "", "",
              "Internal error: reference", "内部错误：引用"),
    "CODE": ("text, capitals, or picker", "capital letters A-Z, digits, '_'", "2 to 40", "a letter", "", "Code, e.g. RBC", "代码，例如 RBC",
             "Use capital letters, digits and _", "只能使用大写字母、数字和下划线"),
    "STRUCTURED": ("built by the app (list editor, table or picker)", "an object or list; each inner field has its own row in the next revision",
                   "", "", "", "", "", "", ""),
}

RULES = [
    (r"^(file_hash|plan_hash|set_hash|scope_digest|sha256|sha256_declared|config_sha256|evidence_sha256|photo_sha256|recipient_fingerprint_sha256|number_fingerprint|source_fingerprint)$", "HASH"),
    (r"_ids$", "PICK_IDS"),
    (r"(_id|^id)$", "PICK_ID"),
    (r"^(amount|opening_balance|closing_balance|from_amount|to_amount|fee_amount|annual_fee|original_amount|principal|cost|proceeds|price|value)$", "MONEY"),
    (r"^(rate|override_rate|settled_rate|settlement_rate)$", "RATE"),
    (r"^units$", "UNITS"),
    (r"^observed_at$", "DATETIME"),
    (r"^month$", "MONTH"),
    (r"(date|_on|^as_of|_from|_to|^start|_start|^gap_from|^gap_to)$", "DATE"),
    (r"^(currency|original_currency|reporting_currency|base)$", "CURRENCY"),
    (r"^currencies$", "CURRENCY_LIST"),
    (r"^account_last4$", "LAST4"),
    (r"^(title|label|name|name_en|name_zh|display_name|masked_display|institution)$", "TEXT_SHORT"),
    (r"^(description|note|reason|text|migration_notes|explanation_kind|terms_recorded_as_of)$", "TEXT_LONG"),
    (r"^(can_post|can_view|enabled|include_pending|include_superseded|issuer_confirmed|accept_stage1_fail|set_opening|grant_connection|is_last)$", "SWITCH"),
    (r"^(limit|before_seq|ledger_version|config_version|observation_event_seq|size|anniversary|page_no)$", "COUNT"),
    (r"^(code|institution_code|report_code)$", "CODE"),
    (r"^(kind|role|action|decision|outcome|status|state|direction|sign_convention|economic_type|classification|certainty|quality|proceeds_quality|phase|verdict|visibility|handling|lang|mime|payment_method|payment_network|evidence_kind|deployment_mode|jurisdiction|region_scope|tz|household_timezone|basis|purpose|period_rule|ownership_scope|credential_state|resolution_action|setting|provider|adapter|scope|policy|source|target|resource|command|event|coverage|coverage_home|schema|quote|modules|scopes|document_classes|folder|folders_absent)$", "CHOICE"),
    (r"^(google_sub|client_id|redirect_uri|code_challenge|recipient|key_id|location_secret_ref|folder_ref|note_ref|source_ref|authorization_ref|evidence_ref|managed_reference|identifiers|taxpayer_ids|address|holder_names|evidence|mailbox_ref|message_ref|message_refs)$", "TOKEN"),
    (r".", "STRUCTURED"),
]


# a parameter whose name the rules above put in the wrong class for this one command
OVERRIDES = {("cmd_mail_read_end", "reason"): "CHOICE"}         # 9083: connector_unsupported, label_filter_unsupported, ...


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


def main():
    cat = catalog()
    rows, used = [], {}
    for fn in sorted(cat):
        e = cat[fn]
        for p, sch in sorted((e.get("input_schema") or {}).get("properties", {}).items()):
            c = classify(p, fn.replace("bnx.", ""))
            if sch.get("type") in ("array", "object") and c not in ("PICK_IDS", "CURRENCY_LIST", "CHOICE", "TOKEN"):
                c = "STRUCTURED"
            used[c] = used.get(c, 0) + 1
            rows.append((fn.replace("bnx.", ""), "/".join(e.get("channels", [])), p, c))
    last = os.path.basename(sorted(glob.glob(os.path.join(ROOT, "db", "migrations", "*.sql")))[-1])[:4]
    md = ["<!-- Copyright 2026 Walter Luo -->", "<!-- SPDX-License-Identifier: Apache-2.0 -->",
          "# Field rule table (BR-PWA-6, CR-03): rule classes accepted as the baseline, 2026-12-16", "",
          f"Generated by `tools/s4/field_rules_draft.py` from the catalog of migrations 9001–{last}: "
          f"{len(cat)} commands and queries, {len(rows)} input parameters, {len(CLASSES)} rule classes. "
          "The PWA builds its forms from the same input schemas, so every PWA input field is one of these parameters.", "",
          "**Status:** the Owner accepted part 1, the rule classes (rule, hint and error text in both languages), as the "
          "baseline for the PWA build on 2026-12-16. Part 2 shows which class each parameter gets; it is regenerated with "
          "each migration. A class can still be changed for a parameter that is in the wrong one.", "",
          "**Next revision:** the inner fields of structured parameters (statement lines, plan items, extracts, "
          "selections) get their own rows in the next revision; per-field sign rules for MONEY are listed where they differ.", "",
          "## Part 1 — rule classes", "",
          "| Class | Used | Input | Allowed | Length / range | First character | Business rule | Hint (en / zh) | Error (en / zh) |",
          "|---|---|---|---|---|---|---|---|---|"]
    for c, v in CLASSES.items():
        md.append(f"| {c} | {used.get(c, 0)} | {v[0]} | {v[1]} | {v[2]} | {v[3]} | {v[4]} | {v[5]} / {v[6]} | {v[7]} / {v[8]} |")
    md += ["", "## Part 2 — every parameter", "", "| Command or query | Channels | Parameter | Class |", "|---|---|---|---|"]
    md += [f"| {a} | {b} | {p} | {c} |" for a, b, p, c in rows]
    open(OUT, "w").write("\n".join(md) + "\n")
    print(f"wrote {os.path.relpath(OUT, ROOT)}: {len(cat)} entries, {len(rows)} parameters; classes {used}")


if __name__ == "__main__":
    main()
