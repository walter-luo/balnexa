# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""REPORT_RENDER: a snapshot's projection rows rendered as one self-contained HTML document (UA V1.2 §5.8.2).

The renderer receives the rows exactly as the database digested them (``rows_text`` of the 9018 work order) and refuses to
render unless their SHA-256 equals the snapshot's ``projection_sha256``: an artifact always shows the figures its snapshot
attests. The output is a pure function of the work order (no clock, no host, no random value), so a re-render produces the
same bytes and the same content-addressed object name.

Language (9091; Owner decision 2026-12-21): the order names the snapshot's language ("en" or "zh"; an order without one, from
a database before 9091, is "en"). The document's fixed text is in that language only; the data (account labels, currency
codes, amounts, dates, identifiers and digests) is shown as stored. An unknown language is refused, never guessed.
"""
import hashlib
import html
import json
from decimal import Decimal

RENDERER_VERSION = "bnx-render-1.1"

# the document's fixed text per language; every language has the same keys (AT-RND-02)
TEXT = {
    "en": {"html_lang": "en", "title": "Balances {as_of}", "h1": "Balances as of {as_of}", "account": "Account",
           "currency": "Currency", "balance": "Balance", "status": "Status", "total": "Total", "snapshot": "Snapshot",
           "ledger_version": "ledger version", "definition": "definition", "projection": "projection SHA-256",
           "statuses": {"ok": "ok", "NO_OPENING": "NO_OPENING", "BEFORE_OPENING": "BEFORE_OPENING"}},
    "zh": {"html_lang": "zh-Hans", "title": "余额 {as_of}", "h1": "截至 {as_of} 的余额", "account": "账户",
           "currency": "币种", "balance": "余额", "status": "状态", "total": "合计", "snapshot": "快照",
           "ledger_version": "账本版本", "definition": "定义", "projection": "投影 SHA-256",
           "statuses": {"ok": "正常", "NO_OPENING": "无期初余额", "BEFORE_OPENING": "早于期初"}},
}


class RenderError(Exception):
    pass


def _rows(order):
    rt = order.get("rows_text")
    if not isinstance(rt, str) or hashlib.sha256(rt.encode()).hexdigest() != order.get("projection_sha256"):
        raise RenderError("PROJECTION_DIGEST")
    rows = json.loads(rt)
    if not isinstance(rows, list):
        raise RenderError("ROWS")
    return rows


def render(order):
    """-> (bytes, facts) where facts = coverage and warnings for the staged result"""
    if order.get("kind") != "REPORT_RENDER" or order.get("report_code") != "R-BAL":
        raise RenderError("REPORT_NOT_SUPPORTED")
    lang = order.get("language") or "en"
    if lang not in TEXT:
        raise RenderError("LANGUAGE")
    T = TEXT[lang]
    rows = _rows(order)
    labels = {a["account_currency_id"]: a for a in order.get("accounts", [])}
    e = html.escape
    totals, statuses = {}, {}
    body = []
    for r in rows:
        acid = r["account_currency_id"]
        st = r.get("status") or ""
        statuses[st] = statuses.get(st, 0) + 1
        amt = r.get("amount")
        if st == "ok" and amt is not None:
            totals[r["currency"]] = totals.get(r["currency"], Decimal(0)) + Decimal(amt)
        body.append(f"<tr><td>{e(labels.get(acid, {}).get('label', ''))}</td><td>{e(r['currency'])}</td>"
                    f"<td class=n>{e('' if amt is None else str(amt))}</td><td>{e(T['statuses'].get(st, st))}</td></tr>")
    tot = "".join(f"<tr class=t><td>{e(T['total'])}</td><td>{e(c)}</td><td class=n>{e(str(v))}</td><td></td></tr>"
                  for c, v in sorted(totals.items()))
    asof = e(order["as_of"])
    doc = (f"<!doctype html><html lang={T['html_lang']}><head><meta charset=utf-8><title>{e(T['title']).format(as_of=asof)}</title>"
           "<style>body{font:14px system-ui,sans-serif;margin:24px;color:#111}table{border-collapse:collapse}"
           "td,th{border-bottom:1px solid #ddd;padding:4px 10px;text-align:left}.n{text-align:right;font-variant-numeric:tabular-nums}"
           ".t td{font-weight:600}footer{margin-top:16px;color:#555;font-size:12px}</style></head><body>"
           f"<h1>{e(T['h1']).format(as_of=asof)}</h1>"
           f"<table><thead><tr><th>{e(T['account'])}</th><th>{e(T['currency'])}</th><th class=n>{e(T['balance'])}</th>"
           f"<th>{e(T['status'])}</th></tr></thead><tbody>"
           + "".join(body) + tot + "</tbody></table>"
           f"<footer>{e(T['snapshot'])} {e(order['snapshot_id'])} &middot; {e(T['ledger_version'])} {e(str(order['ledger_version']))} &middot; "
           f"{e(T['definition'])} {e(order['definition_version'])} &middot; {e(T['projection'])} {e(order['projection_sha256'])} &middot; "
           f"{e(RENDERER_VERSION)}</footer></body></html>\n")
    warnings = sorted(f"STATUS_{s}" for s in statuses if s != "ok")
    coverage = {"rows": len(rows), "statuses": dict(sorted(statuses.items()))}
    return doc.encode(), {"coverage": coverage, "warnings": warnings}
