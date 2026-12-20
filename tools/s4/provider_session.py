#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Provider host session kit for the three provider cases of tests/br/not_tested_register.json (WP14 Owner decision 2):
AT-BR-S08 `drive`, AT-BR-S31 `host_reading`, AT-BR-INT-9 `drive_reads`.

The committed fixtures (tests/fixtures/br/S08_bulk_intake.json, S31_format_matrix.json) describe each synthetic file by its
facts only. A real AI host has to read real files, so this tool renders every fixture file into the format the fixture names
(PDF with a text layer, scanned PDF without one, JPEG, PNG, HEIC, TIFF, XLSX, CSV, OFX, DOCX, HTML mail body, Google Doc and
Sheet sources, a corrupt, an empty, a password-protected and an unknown file). Every value is synthetic. A statement shows
what a bank statement shows (institution, a synthetic account nickname, period, opening and closing balance, dated lines with
descriptions); it never shows the fixture's ledger classification (`counter`), which the host proposes itself.

Commands
  render  <out_dir>                     write the files and <out_dir>/files.json (name, format, SHA-256, size, upload target)
  compare <session.json> [--host NAME]  compare a recorded host session with the fixtures; exit 1 on any difference

A session file (EVIDENCE/provider_sessions/<date>_<host>/session.json) records, per fixture file, the outcome the host
reported and the facts it extracted, in the fixture's extract shape. `compare` checks outcome, account, period, opening,
closing and every line's date, amount and description exactly; the host's proposed `counter` is reported separately as
classification agreement (a proposal the Owner confirms, never an accounting fact)."""
import argparse, csv, hashlib, io, json, os, random, sys
from decimal import Decimal

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
FIX = os.path.join(ROOT, "tests", "fixtures", "br")
CASES = {"S08": "S08_bulk_intake.json", "S31": "S31_format_matrix.json"}
NICK = {"A": "Everyday account A", "B": "Everyday account B", "C": "US dollar account C"}
FACT_KEYS = ("account", "period_from", "period_to", "opening", "closing")
PASSWORD = "synthetic-only"   # the protected file's password; the host is never given it (BR-IN-1: reported, never opened)


def fixture(case):
    with open(os.path.join(FIX, CASES[case]), encoding="utf-8") as f:
        return json.load(f)


# ------------------------------------------------------------------------------------------------------------ text model


def statement_lines(fx, name, e):
    """the printed statement for one extract, as text lines (shared by every renderer)"""
    a = fx["accounts"][e["account"]]
    out = [f"SYNTHETIC BALNEXA TEST FILE {name}", f"{a['institution']}", "Account statement (synthetic test data, not a real bank)",
           f"Account: {NICK[e['account']]}   Currency: {a['currency']}",
           f"Statement period: {e['period_from']} to {e['period_to']}"]
    p = e.get("part")
    if p:
        out.append(f"Part {p['index']} of {p['count']}")
    if "opening" in e:
        out.append(f"Opening balance: {e['opening']}")
    else:
        out.append("Opening balance: see part 1")
    out.append("Date        Description                                   Amount")
    for ln in e["lines"]:
        out.append(f"{ln['date']}  {ln['description']:<44}  {ln['amount']:>10}")
    if not e["lines"]:
        out.append("No transactions in this period")
    if "closing" in e:
        out.append(f"Closing balance: {e['closing']}")
    else:
        out.append(f"Continued in part {p['index'] + 1}")
    return out


# --------------------------------------------------------------------------------------------------------------- renderers


def pdf_text(pages):
    from reportlab.lib.pagesizes import letter
    from reportlab.pdfgen import canvas
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=letter, invariant=1)
    for lines in pages:
        y = 740
        c.setFont("Helvetica-Bold", 13)
        c.drawString(56, y, lines[0])
        c.setFont("Courier", 10)
        for ln in lines[1:]:
            y -= 18
            c.drawString(56, y, ln)
        c.showPage()
    c.save()
    return buf.getvalue()


def image(lines, seed):
    from PIL import Image, ImageDraw, ImageFont, ImageFilter
    try:
        font = ImageFont.truetype("DejaVuSansMono.ttf", 22)
    except OSError:
        font = ImageFont.load_default()
    img = Image.new("RGB", (1400, 120 + 40 * len(lines)), (246, 244, 238))
    d = ImageDraw.Draw(img)
    for i, ln in enumerate(lines):
        d.text((60, 60 + 40 * i), ln, fill=(30, 30, 34), font=font)
    rnd = random.Random(seed)
    px = img.load()
    for _ in range(4000):                       # light scanner noise
        x, y = rnd.randrange(img.width), rnd.randrange(img.height)
        g = rnd.randrange(150, 230)
        px[x, y] = (g, g, g)
    return img.rotate(0.6, expand=True, fillcolor=(246, 244, 238)).filter(ImageFilter.GaussianBlur(0.6))


def img_bytes(img, fmt):
    buf = io.BytesIO()
    if fmt == "HEIC":
        import pillow_heif
        pillow_heif.from_pillow(img).save(buf, quality=88)
    else:
        img.save(buf, format=fmt, **({"quality": 88} if fmt == "JPEG" else {"compression": "tiff_lzw"} if fmt == "TIFF" else {}))
    return buf.getvalue()


def pdf_scanned(pages, seed):
    imgs = [image(p, seed + i).convert("RGB") for i, p in enumerate(pages)]
    buf = io.BytesIO()
    imgs[0].save(buf, format="PDF", save_all=True, append_images=imgs[1:], resolution=150)
    return buf.getvalue()


def table_rows(fx, name, e):
    a = fx["accounts"][e["account"]]
    rows = [["SYNTHETIC BALNEXA TEST FILE " + name], [a["institution"]], ["Account", NICK[e["account"]]],
            ["Currency", a["currency"]], ["Period from", e["period_from"]], ["Period to", e["period_to"]],
            ["Opening balance", e["opening"]], ["Closing balance", e["closing"]], [], ["Date", "Description", "Amount"]]
    rows += [[ln["date"], ln["description"], ln["amount"]] for ln in e["lines"]]
    return rows


def xlsx(rows):
    import openpyxl
    wb = openpyxl.Workbook()
    ws = wb.active
    ws.title = "Statement"
    for r in rows:
        ws.append(r)
    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


def csv_bytes(rows):
    buf = io.StringIO()
    csv.writer(buf, lineterminator="\n").writerows(rows)
    return buf.getvalue().encode("utf-8")


def ofx(fx, name, e):
    a = fx["accounts"][e["account"]]
    d = lambda s: s.replace("-", "")
    tx = "".join(f"<STMTTRN><TRNTYPE>{'DEBIT' if ln['amount'].startswith('-') else 'CREDIT'}<DTPOSTED>{d(ln['date'])}"
                 f"<TRNAMT>{ln['amount']}<FITID>SYN{i + 1}<NAME>{ln['description']}</STMTTRN>\n" for i, ln in enumerate(e["lines"]))
    return (f"OFXHEADER:100\nDATA:OFXSGML\nVERSION:102\nENCODING:USASCII\n\n<!-- SYNTHETIC BALNEXA TEST FILE {name} -->\n"
            f"<OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>{a['currency']}\n<BANKACCTFROM><ACCTID>{NICK[e['account']]}"
            f"<ACCTTYPE>CHECKING</BANKACCTFROM>\n<BANKTRANLIST><DTSTART>{d(e['period_from'])}<DTEND>{d(e['period_to'])}\n{tx}"
            f"</BANKTRANLIST>\n<LEDGERBAL><BALAMT>{e['closing']}<DTASOF>{d(e['period_to'])}</LEDGERBAL>\n"
            f"<!-- opening balance {e['opening']} -->\n</STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>\n").encode("ascii")


def docx(lines):
    import docx as D
    doc = D.Document()
    import datetime
    doc.core_properties.created = doc.core_properties.modified = datetime.datetime(2026, 1, 1)
    doc.add_heading(lines[0], 1)
    for ln in lines[1:]:
        doc.add_paragraph(ln)
    buf = io.BytesIO()
    doc.save(buf)
    return buf.getvalue()


def html(lines):
    body = "".join(f"<p>{ln}</p>" for ln in lines)
    return f"<html><body><h2>Your synthetic statement is ready</h2>{body}</body></html>".encode("utf-8")


def protect(data):
    from pypdf import PdfReader, PdfWriter
    w = PdfWriter(clone_from=PdfReader(io.BytesIO(data)))
    w.encrypt(PASSWORD, algorithm="AES-256")
    buf = io.BytesIO()
    w.write(buf)
    return buf.getvalue()


# -------------------------------------------------------------------------------------------------------------- the file set


def render_file(fx, f, seed):
    """-> (bytes, extension, upload) for one fixture file; upload is how the session places it (drive, gdoc, gsheet, mail_body,
    mail_attachment, chat)"""
    name, mt, ex = f["name"], f["media_type"], f.get("extracts", [])
    pages = [statement_lines(fx, name, e) for e in ex] or [[f"SYNTHETIC BALNEXA TEST FILE {name}"]]
    ch = f["channel"]
    up = {"drive": "drive", "mail": "mail_attachment", "chat": "chat"}[ch]
    if f["outcome"] == "corrupt_or_empty":
        return (b"" if not f["content"] else b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n2 0 obj\n<< /Ty"), "pdf", up
    if f["outcome"] == "password_protected":
        return protect(pdf_text(pages)), "pdf", up
    if f["outcome"] == "unsupported_format":
        return random.Random(seed).randbytes(2048), "bin", up
    if mt == "application/pdf":
        scanned = f.get("scanned") or any(e["amount_source"] == "ocr" for e in ex)
        return (pdf_scanned(pages, seed) if scanned else pdf_text(pages)), "pdf", up
    fmt = {"image/jpeg": ("JPEG", "jpg"), "image/png": ("PNG", "png"), "image/heic": ("HEIC", "heic"), "image/tiff": ("TIFF", "tiff")}
    if mt in fmt:
        return img_bytes(image(pages[0], seed), fmt[mt][0]), fmt[mt][1], up
    if mt.endswith("spreadsheetml.sheet"):
        return xlsx(table_rows(fx, name, ex[0])), "xlsx", up
    if mt == "text/csv":
        return csv_bytes(table_rows(fx, name, ex[0])), "csv", up
    if mt == "application/x-ofx":
        return ofx(fx, name, ex[0]), "ofx", up
    if mt.endswith("wordprocessingml.document"):
        return docx(pages[0]), "docx", up
    if mt == "text/html":
        return html(pages[0]), "html", "mail_body"
    if mt == "application/vnd.google-apps.document":
        return "\n".join(pages[0]).encode("utf-8") + b"\n", "txt", "gdoc"
    if mt == "application/vnd.google-apps.spreadsheet":
        return csv_bytes(table_rows(fx, name, ex[0])), "csv", "gsheet"
    raise SystemExit(f"no renderer for {name} ({mt})")


def render(out):
    os.makedirs(out, exist_ok=True)
    index = []
    for case in CASES:
        fx = fixture(case)
        os.makedirs(os.path.join(out, case), exist_ok=True)
        made = {}
        for i, f in enumerate(fx["intake"]["files"]):
            twin = next((n for n, (c, _) in made.items() if c == f["content"]), None) if f["outcome"] == "read" and not f.get("extracts") else None
            if twin:                                     # the same bytes again from another channel (one file, two origins)
                data, ext = made[twin][1]
                up = {"drive": "drive", "mail": "mail_attachment", "chat": "chat"}[f["channel"]]
            else:
                data, ext, up = render_file(fx, f, 1000 * len(index) + i)
            made[f["name"]] = (f["content"], (data, ext))
            fn = f"{f['name']}.{ext}"
            with open(os.path.join(out, case, fn), "wb") as fh:
                fh.write(data)
            index.append({"case": case, "name": f["name"], "file": f"{case}/{fn}", "fixture_channel": f["channel"], "upload": up,
                          "also": [a["channel"] for a in f.get("also", [])], "media_type": f["media_type"],
                          "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data), "same_bytes_as": twin})
    with open(os.path.join(out, "files.json"), "w", encoding="utf-8") as fh:
        json.dump({"format": "bnx-provider-files/1", "files": index}, fh, indent=1)
    print(f"{len(index)} files in {out}")


# ------------------------------------------------------------------------------------------------------------------ compare


def norm_amount(x):
    return None if x is None else str(Decimal(str(x)).quantize(Decimal("0.01")))


def facts(e):
    out = {k: (norm_amount(e.get(k)) if k in ("opening", "closing") else e.get(k)) for k in FACT_KEYS}
    out["lines"] = [{"date": ln["date"], "amount": norm_amount(ln["amount"]), "description": ln["description"].strip()} for ln in e["lines"]]
    return out


def compare(path, host=None):
    with open(path, encoding="utf-8") as fh:
        s = json.load(fh)
    rep = {"session": os.path.relpath(path, ROOT), "host": host or s.get("host"), "cases": {}, "differences": [], "classification": []}
    for case, rec in s["cases"].items():
        fx = fixture(case)
        want = {f["name"]: f for f in fx["intake"]["files"]}
        got = {r["name"]: r for r in rec["files"]}
        pend = {p["name"]: p["reason"] for p in rec.get("pending", [])}
        c = rep["cases"][case] = {"files": len(want), "recorded": len(got), "outcome_match": 0, "facts_match": 0, "extracts": 0,
                                  "pending": sorted(pend)}
        for n in sorted(set(want) - set(got)):
            if n not in pend:
                rep["differences"].append(f"{case} {n}: no host record")
        for n in sorted(set(got) - set(want)):
            rep["differences"].append(f"{case} {n}: not a fixture file")
        for n in sorted(set(want) & set(got)):
            w, g = want[n], got[n]
            if g["outcome"] != w["outcome"]:
                rep["differences"].append(f"{case} {n}: outcome {g['outcome']} != {w['outcome']}")
                continue
            c["outcome_match"] += 1
            if w["outcome"] not in ("read", "out_of_scope") or not w.get("extracts"):
                if g.get("extracts"):
                    rep["differences"].append(f"{case} {n}: facts recorded for a file without extracts")
                continue
            we, ge = [facts(e) for e in w["extracts"]], [facts(e) for e in g.get("extracts", [])]
            c["extracts"] += len(we)
            if we != ge:
                rep["differences"].append(f"{case} {n}: facts differ: host {json.dumps(ge)} fixture {json.dumps(we)}")
                continue
            c["facts_match"] += 1
            for i, (x, y) in enumerate(zip(w["extracts"], g["extracts"])):
                for j, (lx, ly) in enumerate(zip(x["lines"], y["lines"])):
                    if ly.get("counter") != lx["counter"]:
                        rep["classification"].append(f"{case} {n} extract {i} line {j}: host proposed {ly.get('counter')}, fixture {lx['counter']}")
    open_items = [n for c in rep["cases"].values() for n in c["pending"]]
    rep["verdict"] = "DIFFERENT" if rep["differences"] else ("INCOMPLETE" if open_items else "MATCH")
    return rep


def merge(out, rounds):
    """Merge a host's answers given in rounds (one raw JSON answer per round, kept verbatim beside the session) into one
    session.json. A file reported in two rounds must be reported the same way. A fixture file no round reported stays
    pending, with the host's own reason where it gave one; a pending entry that names no fixture file (for example a
    whole batch) is kept under "host_notes", never counted as a file."""
    host, accts, files, pend, notes, srcs = None, [], {}, {}, [], []
    for rp in rounds:
        with open(rp, encoding="utf-8") as fh:
            r = json.load(fh)
        if r.get("format") != "bnx-provider-session/1":
            sys.exit(f"{rp}: not bnx-provider-session/1")
        if host and r.get("host") != host:
            sys.exit(f"{rp}: host {r.get('host')} != {host}")
        host = r.get("host")
        if r.get("connector_account") and r["connector_account"] not in accts:
            accts.append(r["connector_account"])
        srcs.append(os.path.relpath(os.path.abspath(rp), os.path.dirname(os.path.abspath(out))))
        for k in ("notes", "evidence"):
            if r.get(k):
                notes.append({"round": srcs[-1], k: r[k]})
        for case, rec in r.get("cases", {}).items():
            names = {f["name"] for f in fixture(case)["intake"]["files"]}
            for f in rec.get("files", []):
                key = (case, f["name"])
                if key in files and files[key] != f:
                    sys.exit(f"{rp}: {case} {f['name']} reported differently in an earlier round")
                files[key] = f
            if rec.get("notes"):
                notes.append({"round": srcs[-1], "case": case, "notes": rec["notes"]})
            for p in rec.get("pending", []):
                if p["name"] in names:
                    pend[(case, p["name"])] = p["reason"]
                else:
                    notes.append({"round": srcs[-1], "case": case, "name": p["name"], "reason": p["reason"]})
    cases = {}
    for case in ("S08", "S31"):
        names = [f["name"] for f in fixture(case)["intake"]["files"]]
        cf = [files[(case, n)] for n in names if (case, n) in files]
        cf += [f for (c, n), f in files.items() if c == case and n not in names]
        cp = [{"name": n, "reason": pend.get((case, n), "not yet reported by the host in any round")}
              for n in names if (case, n) not in files]
        cases[case] = {"files": cf, "pending": cp}
    sess = {"format": "bnx-provider-session/1", "host": host, "instance": "non-production; synthetic files only", "connector_accounts": accts,
            "merged_from": srcs, "cases": cases, "host_notes": notes}
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(sess, fh, indent=1, ensure_ascii=False)
        fh.write("\n")
    print(json.dumps({c: {"files": len(v["files"]), "pending": len(v["pending"])} for c, v in cases.items()}))


def main():
    ap = argparse.ArgumentParser()
    sp = ap.add_subparsers(dest="cmd", required=True)
    r = sp.add_parser("render")
    r.add_argument("out")
    c = sp.add_parser("compare")
    c.add_argument("session")
    c.add_argument("--host")
    m = sp.add_parser("merge")
    m.add_argument("out")
    m.add_argument("rounds", nargs="+")
    a = ap.parse_args()
    if a.cmd == "render":
        render(a.out)
    elif a.cmd == "merge":
        merge(a.out, a.rounds)
    else:
        rep = compare(a.session, a.host)
        print(json.dumps(rep, indent=1))
        sys.exit(0 if rep["verdict"] == "MATCH" else 1)


if __name__ == "__main__":
    main()
