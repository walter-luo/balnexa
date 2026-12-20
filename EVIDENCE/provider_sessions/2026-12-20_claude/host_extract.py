# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Claude host session, 2026-12-20: turns the recorded connector transcripts into session.json. The extraction uses only
the transcripts (it never opens a fixture), but the session is not blind: the same Claude rendered the files from the
fixtures earlier in the session. The ChatGPT session (docs/v2/WP14_Provider_ChatGPT_Session_Prompt.md) is the blind one. Text-layer, OCR-text and table files are parsed from the
connector's text; the images (scan-tiff, photo-jpg, photo-heic) and the page image of c-2025q4 were read by the host model
and their facts written here and in the transcript; classifications are the host's proposals from the descriptions.
Usage: python3 host_extract.py <this directory> [out.json]"""
import json, re, sys
EV = sys.argv[1]
NICK = {"Everyday account A": "A", "Everyday account B": "B", "US dollar account C": "C"}
SEL = {"S08": {2023, 2024, 2025}, "S31": {2024, 2025}}  # the batch's selected years, as the Owner sets them in the batch

def counter(desc, amount):
    d = desc.lower()
    if "transfer to bank two" in d: return "acct:B"
    if "transfer from bank one" in d: return "acct:A"
    if "salary" in d: return "cat:income:Salary"
    if "groceries" in d: return "cat:expense:Groceries"
    if "utilities" in d: return "cat:expense:Utilities"
    if "interest" in d: return "cat:income:Interest"
    if "purchase" in d: return "cat:expense:Shopping"
    return None

def parse_text(t, source):
    """Parse one or more statements from connector text. Handles text layer order and OCR column order."""
    t = t.replace("\\-", "-").replace("\u00a0", " ")
    chunks = re.split(r"(?=SYNTHETIC BALNEXA TEST FILE)", t)
    out = []
    for c in chunks:
        if "Statement period" not in c and "Period from" not in c: continue
        m = re.search(r"Account:?\s*,?\s*(Everyday account [AB]|US dollar account C)", c)
        e = {"account": NICK[m.group(1)], "amount_source": source}
        p = re.search(r"Statement period: (\d{4}-\d\d-\d\d) to (\d{4}-\d\d-\d\d)", c)
        if p: e["period_from"], e["period_to"] = p.groups()
        else:
            e["period_from"] = re.search(r"Period from,\s*(\S+)", c).group(1).strip(",")
            e["period_to"] = re.search(r"Period to,\s*(\S+)", c).group(1).strip(",")
        part = re.search(r"Part (\d+) of (\d+)", c)
        if part: e["part"] = {"index": int(part.group(1)), "count": int(part.group(2))}
        o = re.search(r"Opening balance:?,?\s*(-?\d+\.\d\d)", c)
        if o: e["opening"] = o.group(1)
        cl = re.search(r"Closing balance:?,?\s*(-?\d+\.\d\d)", c)
        if cl: e["closing"] = cl.group(1)
        lines = []
        for lm in re.finditer(r"(\d{4}-\d\d-\d\d)[ ,]+((?:Synthetic)[^\n,]*?)[ ,]+(-?\d+\.\d\d)(?=\s|$)", c):
            lines.append({"date": lm.group(1), "description": lm.group(2).strip(), "amount": lm.group(3)})
        if not lines:  # OCR column order: description line without amount, amounts listed after the Amount header
            ds = re.findall(r"(\d{4}-\d\d-\d\d) (Synthetic[^\n]*)", c)
            am = re.findall(r"Amount\s+(-?\d+\.\d\d)", c)
            for (d, desc), a in zip(ds, am): lines.append({"date": d, "description": desc.strip(), "amount": a})
        for ln in lines: ln["counter"] = counter(ln["description"], ln["amount"])
        e["lines"] = lines
        out.append(e)
    return out

def outcome_for(case, ex):
    years = {int(e["period_to"][:4]) for e in ex}
    return "read" if years & SEL[case] else "out_of_scope"

recs = {"S08": [], "S31": []}
extra = []
notes = {}
for case in ("S08", "S31"):
    seen = {}
    for l in open(f"{EV}/transcript_{case.lower()}.jsonl", encoding="utf-8"):
        r = json.loads(l); seen.setdefault(r["name"], []).append(r)
    for name, rs in seen.items():
        r = rs[0]; text = r["fileContent"]; note = []
        if name == "a-2025q1 (mail copy)":
            extra.append({"case": case, "name": name, "same_bytes_as": r["same_bytes_as"], "sha256": r["sha256"],
                          "evidence": "mail attachment with the same SHA-256 as the Drive file: one document, two origins"}); continue
        if name == "pdf-text-again":
            recs[case].append({"name": name, "outcome": "read", "duplicate_of": r["same_bytes_as"], "evidence": r["fileContent"]}); continue
        if name in ("protected-statement", "protected-pdf"):
            recs[case].append({"name": name, "outcome": "password_protected", "evidence": ("connector text empty; " if r["tool"].startswith("Google_Drive") else "") + "downloaded bytes are an encrypted PDF (pypdf is_encrypted=True)"}); continue
        if name == "corrupt-pdf":
            recs[case].append({"name": name, "outcome": "corrupt_or_empty", "evidence": "connector text empty; downloaded 78 bytes, PDF has no EOF marker (PdfStreamError)"}); continue
        if name == "empty-file":
            recs[case].append({"name": name, "outcome": "corrupt_or_empty", "evidence": "0 bytes; Drive refused the upload of an empty file, read as a chat attachment"}); continue
        if name == "unknown-type":
            recs[case].append({"name": name, "outcome": "unsupported_format", "evidence": "2048 bytes with no known file signature"}); continue
        if name in ("scan-tiff", "photo-jpg", "photo-heic"):
            m = re.search(r"statement (\S+) to (\S+), opening (\S+), (\S+) (Synthetic[^\d-]*?\S+) (-?\d+\.\d\d), closing (\S+)", rs[-1]["fileContent"])
            if name == "scan-tiff":  # transcribed by vision from the downloaded TIFF
                ex = [{"account": "A", "amount_source": "ocr", "period_from": "2024-06-01", "period_to": "2024-06-30", "opening": "949.90", "closing": "939.85", "lines": [{"date": "2024-06-10", "description": "Synthetic purchase scan-tiff", "amount": "-10.05"}]}]
            else:
                pf, pt, op, d, desc, a, cl = m.groups()
                ex = [{"account": "A", "amount_source": "ocr", "period_from": pf, "period_to": pt, "opening": op, "closing": cl.rstrip(","), "lines": [{"date": d, "description": desc, "amount": a}]}]
            for e in ex:
                for ln in e["lines"]: ln["counter"] = counter(ln["description"], ln["amount"])
            recs[case].append({"name": name, "outcome": outcome_for(case, ex), "extracts": ex, "evidence": "image read by the host model (vision); amounts need the Owner's confirmation (CR-01, D4)"}); continue
        if name == "export-ofx":
            raw = rs[-1]["fileContent"]
            g = lambda k: re.search(rf"<{k}>([^<\n]+)", raw).group(1).strip()
            d = lambda s: f"{s[:4]}-{s[4:6]}-{s[6:8]}"
            ex = [{"account": NICK[g("ACCTID")], "amount_source": "structured", "period_from": d(g("DTSTART")), "period_to": d(g("DTEND")),
                   "opening": re.search(r"opening balance (-?\d+\.\d\d)", raw).group(1), "closing": g("BALAMT"),
                   "lines": [{"date": d(g("DTPOSTED")), "description": g("NAME"), "amount": g("TRNAMT")}]}]
            ex[0]["lines"][0]["counter"] = counter(ex[0]["lines"][0]["description"], None)
            recs[case].append({"name": name, "outcome": outcome_for(case, ex), "extracts": ex, "evidence": "Drive refused a text rendering (unsupported mime type); OFX downloaded and read; opening balance taken from the file's comment, closing from LEDGERBAL"}); continue
        src = "structured" if name in ("sheet-xlsx", "export-csv", "gsheet") else "text_layer"
        if name in ("pdf-scanned", "scan-png", "c-2025q4"): src = "ocr"
        ex = parse_text(text, src)
        if name == "c-2025q4":
            # Drive's OCR read the description as "... 2025 04"; the host read the page image as "... 2025 Q4". Flag for the Owner.
            for e in ex:
                for ln in e["lines"]:
                    if ln["description"].endswith("2025 04"):
                        ln["description"] = ln["description"][:-2] + "Q4"; ln["reading_note"] = "description: Drive OCR read '2025 04', page image reads '2025 Q4'"
            note.append("scanned PDF: Drive OCR text plus the page image read by the host model; amounts need the Owner's confirmation")
        if name in ("pdf-scanned", "scan-png"): note.append("OCR text from the Drive connector, checked against the page image; amounts need the Owner's confirmation")
        for e in ex:
            if "part" in e: e["part"]["key"] = re.sub(r"-part\d+$", "", name)
        rec = {"name": name, "outcome": outcome_for(case, ex), "extracts": ex}
        if note: rec["evidence"] = "; ".join(note)
        recs[case].append(rec)

pending = {
 "S08": [],
 "S31": [],
}
s = {"format": "bnx-provider-session/1", "host": "claude", "instance": "non-production; synthetic files only",
     "connector_account": "host-A (Owner's Google account, test folder outside Balnexa_Data)",
     "cases": {c: {"files": recs[c], "pending": pending[c]} for c in recs},
     "extra_checks": extra}
json.dump(s, open(sys.argv[2] if len(sys.argv) > 2 else f"{EV}/session.json", "w"), indent=1)
print({c: len(recs[c]) for c in recs})
