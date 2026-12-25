<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# PWA pictures, icons and fuller screens

Owner requests of 2026-12-23 and 2026-12-24: pictures as background, a picture in front of every button, as much information as
possible on every screen, no floating when the page is scrolled, and a switch between styles. Two problems found in use are corrected
in the same change: transfers shown as 0.00, and reports that could not be read on a phone. No migration: every figure comes from
queries that exist at schema 9094. Style B (PWA_Style_D8.md) keeps its tokens, type and logo rule.

## Styles and the switch

Settings shows four places for a style (Owner 2026-12-24). Two can be chosen now, two are visible, marked "Comes with the next major
version", and disabled.

| Style | Look |
|---|---|
| `classic` (default) | a painting at the top of every place, a rose window drawn as a network of light, a temple line, gold edges |
| `forest` | the plain dark green ground without a picture |

A style changes only the appearance: `html[data-style]` selects the block of rules in `app.css`. The choice is kept on the device
(`localStorage` key `bnx.style`, field rule `ui.style`); an unknown stored value means the default. To add a style: its name in
`STYLES` in `js/main.js`, its rules in `app.css`, its texts in both catalogs, the field rule.

## Pictures

Each place has one painting behind its title. It is feathered into the page ground and cards stay solid. `PLACE` in `js/main.js` maps a
route to its place; `body[data-place]` in `app.css` chooses the picture. The files are self-hosted WebP crops, 1200 x 1200, under 130 kB
each, and part of the offline shell.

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

`rose.svg`, `temple.svg`, `icon.svg` and `apple-touch-icon.png` are drawn for Balnexa. The temple is a generic outline, not a building
or a mark of any church.

## Scrolling

The app added to the iPhone Home Screen showed a floating feeling: the window bounced and fixed layers moved apart. Now the window
never scrolls. Only `#page` does, without a bounce; header, picture and text move together, and the navigation stands still below.
Nothing is `fixed` or `sticky`, and a new screen starts at its top.

## Icons

`js/icons.js` holds the icons, drawn for Balnexa: a 24 x 24 line drawing with a soft fill. An icon always stands beside a written
label and is hidden from assistive technology. A task takes the icon of its subject (`taskIcon`), a transaction that of its economic
type (`typeIcon`), an account that of its kind.

## What each screen shows now

| Screen | Added |
|---|---|
| Home | assets, liabilities and number of accounts; type, institution and last four of each account; spending by category this month (RP-07); the five latest transactions |
| Accounts | cards by type with institution, last four, type, currency, state, balance, number of transactions in the last 90 days and the latest one; the table with CSV export stays below |
| Account (new, `#/account/<account currency id>`) | the same, with holders, opening date, money in and out in the last 90 days, statements, latest statement balance, missing statements, and transactions |
| Activity | transactions by day with type, category, accounts and signed amounts; a transfer between own accounts with its amount; the table with CSV export stays below |
| Reports | every report of the catalog as names and figures (next section) |
| Review, More, Settings | an icon for every link |

Rules kept: balances and report totals are the server's strings. Money in and out is an exact decimal sum of the amounts the server
returned; the opening balance is not counted. The transaction query returns the oldest 500 rows of a period at most, so the screens read
90 days, then 30, then 7, until the period is whole, and name the days they show; with 500 or more in a week they show no such figure. Statement coverage, balances seen and ownership are read one after another, and only when one
account is opened, because parallel calls have caused 503 answers in production (UPG-R03-02).

## Transfers in Activity

A day total added both sides of a transfer and showed 0.00. The day now shows the amount moved with the transfer sign, `⇄ CAD 600.00`,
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
number is to be stored and shown after one more step. The rule wording waits for the Owner's confirmation, and no database part
exists. This change has no button for it.

## Tests

AT-BR-PIC (tests/pwa): a different same-origin picture for each place, file size, contrast of the text measured on the rendered
pictures, exactly one icon beside every title, bottom link and list link, the scroll layout, the style switch (four places, two to
choose, kept after a reload, no picture in the plain style, an unknown value), the account card and account screen, exact decimal sums.
Negative cases: a later style cannot be chosen, no full number button, nothing shown of an account the reader may not see.

AT-BR-READ (tests/pwa): transfers in the calendar and the list; every report at 360 px in both languages without an identifier, a word
of the other language or a horizontal overflow; the figures equal those of the server; the transactions behind a figure; the table and
the CSV file. Negative cases: a reversed range is not sent, an unknown report opens nothing, a late answer is dropped.

AT-BR-UI and AT-UI-03 also cover the new screens.
