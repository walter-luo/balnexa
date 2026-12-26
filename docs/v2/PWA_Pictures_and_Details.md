<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# PWA pictures, icons and fuller screens

Owner requests of 2026-12-23 to 2026-12-25: pictures as background, a picture in front of every button, as much information as
possible on every screen, no floating when the page is scrolled, and four styles. Two problems found in use are corrected in the same
change: transfers shown as 0.00, and reports that could not be read on a phone. The layout, the menu and the screens are described in
PWA_Layout_2026-12.md. No migration.

## Styles

| Style | `data-style` | Look |
|---|---|---|
| Classical gallery (default) | `gallery` | dark green and gold with a classical painting for each place |
| Temple blue | `temple` | deep blue with historic pictures of Salt Lake City, a pioneer camp and the Sermon on the Mount |
| Engraving brown | `print` | brown and gold with one line engraving |
| Autumn town | `town` | green and orange with drawn pictures of a small town in autumn |

A style changes only the appearance: `html[data-style]` selects the block of tokens and pictures in `app.css`. It is chosen in Settings
or, on a wide screen, in the header. The choice is kept on the device (`localStorage` key `bnx.style`, field rule `ui.style`). A value that is
not one of the four, such as `classic` or `forest` of an earlier version, means the default.

## Pictures

The picture fills the right part of the band behind the title and fades into the ground on the side of the text. `body[data-place]`, set
from the main menu, chooses it. All files are served by Balnexa itself, are smaller than 130 kB and belong to the offline shell.

### Classical gallery

All eight are works in the public domain. Source and licence were read from each source's own record on 2026-12-23. The SHA-1 is that of
the original file at Wikimedia Commons; the images of The Metropolitan Museum of Art (Open Access, CC0) come from
`https://storage.googleapis.com/gcs-public-data--met/<object id>/0.jpg`. They are cropped, darkened and compressed.

| Place | File | Work | Source |
|---|---|---|---|
| Home | home.webp | Carl Heinrich Bloch, Christ the Consolator | Commons, `File:Christ The Consolator.jpg`, 94ea59b0f13041b61f324647cf7cbe34abf85e9b |
| Accounts | accounts.webp | Heinrich Hofmann, Christ and the Rich Young Ruler, 1889 | Commons, `File:Hoffman-ChristAndTheRichYoungRuler.jpg`, 2df5fecbc7ec67ab40b54716b2868162ae353bbc |
| Add | add.webp | Carl Heinrich Bloch, Suffer the Children | Commons, `File:Carl Heinrich Bloch - Suffer the Children.jpg`, 7d24f662c14edb0b5a11f261bd1981f4448f4d0c |
| Activity | activity.webp | Carl Heinrich Bloch, Woman at the Well | Commons, `File:Carl Heinrich Bloch - Woman at the Well.jpg`, c98272fc736a62af6abddc948664d428e5531d0e |
| Review, Unresolved Funds, waiting entries | review.webp | Carl Heinrich Bloch, The Doubting Thomas | Commons, `File:'The Doubting Thomas' by Carl Heinrich Bloch, Ugerløse Kirke.jpg`, dbd03f910c01f09d92398b84039a416a48763dc0 |
| Reports | reports.webp | Velázquez, The Supper at Emmaus, 1622–23 | The Met, object 437871 |
| More and tasks | menu.webp | Carl Heinrich Bloch, The Sermon on the Mount, 1877 | Commons, `File:Bloch-SermonOnTheMount.jpg`, b4c59d84ba5d1867b38a931acc42b1652639aa61 |
| Settings | settings.webp | Rembrandt (style of), Christ with a Staff | The Met, object 437407 |

### Temple blue

Public domain. Licence, author and SHA-1 were read from the Wikimedia Commons API on 2026-12-25. Cropped and tinted by `tools/pwa/temple_pictures.py`.

| File | Work | Source |
|---|---|---|
| t-temple.webp, t-tabernacle.webp | William Henry Jackson, Temple Square, Salt Lake City, photochrom of 1899, Library of Congress | Commons, `File:Temple Square, Salt Lake City, 1899 retouched.jpg`, 82bd7816e95a93f3ac4dbafc71e296b16bf12b1e |
| t-wagons.webp | C. C. A. Christensen (died 1912), Winter Quarters, Brigham Young University Museum of Art | Commons, `File:Winter Quarters by C.C.A. Christensen.png`, a44b1e21a05d9689b4e34e030791745b4672af9d |
| t-sermon.webp | Carl Heinrich Bloch, The Sermon on the Mount | crop of menu.webp above |

### Engraving brown and autumn town

`engraving.svg`, `w-town.webp`, `w-harvest.webp` and `w-lake.webp` are drawn for Balnexa by `tools/pwa/draw_pictures.py`. The program is their only
source, and it draws the same picture each time. The three coloured drawings are rendered at 1200 x 560 and stored as WebP.

## Install icon

A scale under a roof, drawn for Balnexa: `icon.svg`, `img/icon-192.png`, `img/icon-512.png` and `img/apple-touch-icon.png`. Both manifests carry the
name Balnexa.

## Icons in the page

`js/icons.js` holds the icons, drawn for Balnexa: a 24 x 24 line drawing with a soft fill. An icon always stands beside a written
label and is hidden from assistive technology. A task takes the icon of its subject (`taskIcon`), a transaction that of its economic
type (`typeIcon`), an account that of its kind.

## Transfers in Activity

A day total added both sides of a transfer and showed 0.00. The day now shows the amount moved with the transfer sign, `⇄ 600.00 CAD`,
and a net amount only when something else than a transfer happened that day. Sums are exact decimals, not floating point.

## Reports

`#/report/RP-nn` replaces the generic form for the reports RP-01 to RP-20. `js/reports.js` says for each report which figure of a row is
the main one and which stand below it; it calculates nothing. The screen has:

- the usual periods by one tap (today, end of last month, end of last year; this month, last month, this year, last year) and free dates;
- the totals of the server by currency, and what is missing in words (completeness flags and missing statement periods);
- one entry per row with its name, main figure and other figures; a figure the server does not know reads "not known";
- the transactions behind a figure (`q_report_drill`), read when they are opened, each a link to the transaction;
- the table and the CSV file. Identifiers, hashes and empty columns stay hidden until "All columns"; the CSV file has everything.

Older links to `#/task/bnx.q_report?report_code=...` open the same screen. The older report functions keep their forms, and their results
hide identifiers in the same way. A late answer never replaces the period chosen after it.

## Account number

Screens show the last four characters, which is all Balnexa stores (BR-0.7, BR-ACC-2). On 2026-12-23 the Owner decided that the full
number is to be stored and shown after one more step, and on 2026-12-24 confirmed the wording of the rule. It is not implemented here:
no database part exists, and this change has no button for it.

## Tests

AT-BR-PIC (tests/pwa): the four styles at 390, 1024 and 1360 px: a picture of the style from this origin for each place, its size, the contrast
of the text measured on the rendered page, one icon beside every title and menu entry; the scroll layout; the style switch, kept after a
reload; the account row and account screen; exact decimal sums. Negative cases: an unknown or older style name opens the default, a list cut
at 500 rows shows no figure worked out from it, no full number button, nothing shown of an account the reader may not see.

AT-BR-HOME (tests/pwa): Home drawn part by part. Negative cases: a slow answer does not hold the other parts, a failed part says so and is read
again alone, late answers do not draw over the screen opened after Home.

AT-BR-READ (tests/pwa): transfers in the calendar and the list; every report at 360 px in both languages without an identifier, a word
of the other language or a horizontal overflow; the figures equal those of the server; the transactions behind a figure; the table and
the CSV file. Negative cases: a reversed range is not sent, an unknown report opens nothing, a late answer is dropped.

AT-NOAI-02 checks that an account without an opening balance shows a dash. AT-BR-UI and AT-UI-03 also cover the new screens.
