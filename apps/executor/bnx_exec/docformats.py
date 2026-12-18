# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The format of each instance document class (WP13; BR V2.1 BR-GEN-8, CR-04, Owner decision D7).

Instance documents that change in operation are Google Docs (the operating log, the runtime-instructions file, Tax Knowledge
versions and AI reports written for reading); the operational index stays a Google Sheet; the AI-ENTRY instance file, which
changes only at installation or upgrade, stays Markdown; originals, saved report archives, tax packages and backup artifacts
are immutable files. The version identity of a Google file is its Drive revision id plus the SHA-256 of its defined export
(plain text for a Doc, CSV for a Sheet: drive.GOOGLE_EXPORTS, the same export the backup keeps); Markdown and immutable files
keep their byte SHA-256.

``check(kind, meta)`` names the required and the actual format of one Drive file (its metadata as Drive files.get returns
it) and whether they agree. The repository's own Markdown (skills, requirements, conventions, the runtime-instructions master)
is checked by its byte SHA-256 in skills/INDEX.csv and the release manifest, not here.
"""
GOOGLE = "application/vnd.google-apps."
GOOGLE_DOC_MIME = GOOGLE + "document"
GOOGLE_SHEET_MIME = GOOGLE + "spreadsheet"
MARKDOWN_MIMES = ("text/markdown", "text/x-markdown")

FORMATS = {
    "operating_log": "GOOGLE_DOC",          # BR-AI-7, D6
    "runtime_instructions": "GOOGLE_DOC",   # BR-AI-2, D7
    "tax_knowledge": "GOOGLE_DOC",          # BR-TAX-4
    "ai_report": "GOOGLE_DOC",              # AI reports written for reading
    "index": "GOOGLE_SHEET",                # the operational index
    "instance": "MARKDOWN",                 # the AI-ENTRY instance file
    "original": "IMMUTABLE",                # BR-IN-8
    "report_archive": "IMMUTABLE",          # BR-RPT-4
    "tax_package": "IMMUTABLE",             # BR-TAX-8
    "backup": "IMMUTABLE",                  # BR-BKP-3
}

IDENTITY = {
    "GOOGLE_DOC": "Drive revision id + SHA-256 of the text/plain export",
    "GOOGLE_SHEET": "Drive revision id + SHA-256 of the text/csv export",
    "MARKDOWN": "byte SHA-256",
    "IMMUTABLE": "byte SHA-256",
}


def format_of(meta):
    """GOOGLE_DOC, GOOGLE_SHEET, GOOGLE_OTHER, MARKDOWN or IMMUTABLE (any other stored file) for Drive file metadata"""
    mime = meta.get("mimeType") or ""
    if mime == GOOGLE_DOC_MIME:
        return "GOOGLE_DOC"
    if mime == GOOGLE_SHEET_MIME:
        return "GOOGLE_SHEET"
    if mime.startswith(GOOGLE):
        return "GOOGLE_OTHER"
    if mime in MARKDOWN_MIMES or (meta.get("name") or "").lower().endswith(".md"):
        return "MARKDOWN"
    return "IMMUTABLE"


def check(kind, meta):
    """[required, actual, ok] for one file of an instance document class; an unknown class is refused"""
    if kind not in FORMATS:
        raise ValueError("unknown document class: " + str(kind))
    req, act = FORMATS[kind], format_of(meta)
    return [req, act, req == act]
