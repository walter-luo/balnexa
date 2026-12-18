#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Write tests/fixtures/br/MANIFEST.sha256 (one '<sha256>  <file>' line per synthetic fixture, sorted). Run after a
deliberate fixture change; run_br_acceptance.py refuses a run whose fixtures differ from the committed manifest."""
import hashlib, os
D = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "fixtures", "br")
with open(os.path.join(D, "MANIFEST.sha256"), "w") as m:
    for f in sorted(os.listdir(D)):
        if f != "MANIFEST.sha256":
            m.write(f"{hashlib.sha256(open(os.path.join(D, f), 'rb').read()).hexdigest()}  {f}\n")
