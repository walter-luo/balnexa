<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# PWA style — Owner decision D8 (BR-PWA-1, CR-03)

On 2026-12-16 11:25 UTC the Owner chose style **B, "Forest atelier"**, from three samples (A Nocturne, B Forest atelier,
C Charcoal modern) shown as phone mock-ups on a Claude design canvas. The PWA rebuild (WP12) uses these tokens, and the
automated screenshot, contrast and touch-target tests check against them. Logo: header only (D8, BR-PWA-7).

| Token | Value | Use |
|---|---|---|
| `--bg` | `#14201a` | page ground (forest) |
| `--card` | `#1c2c24` | cards, forms |
| `--line` | `#30463a` | borders, dividers |
| `--fg` | `#efe9dd` | text (parchment) |
| `--muted` | `#b2bdb2` | secondary text |
| `--accent` | `#c9b37e` | primary action, brand (soft gilt) |
| `--accent-fg` | `#14201a` | text on the accent |
| `--ok` | `#a7d39a` | positive change, success |
| `--err` | `#efa08f` | field errors, refusals |
| `--radius` | `6px` | controls and cards |
| Display type | DM Serif Display 400, fallback Noto Sans SC, serif | titles, net worth figure |
| Body type | Source Sans 3 400/600, fallback Noto Sans SC, sans-serif | everything else; tabular figures for amounts |

Base size 16 px, adjustable to 200 % with no clipped control; touch targets at least 44 px; text contrast at least
4.5:1 on `--bg` and `--card`. Fonts are self-hosted in the PWA (no request to a font CDN at run time).

On 2026-12-25 the Owner replaced the single style by four: classical gallery (default), temple blue, engraving brown and autumn town. Each has its own
tokens in `app.css`; the table above is the record of Style B, whose type, base size, touch targets, contrast rule and logo rule stay in force for all
four. PWA_Layout_2026-12.md describes the layout, PWA_Pictures_and_Details.md the pictures and their sources. Text over a picture meets the same
contrast, measured on the rendered page (AT-BR-PIC).
