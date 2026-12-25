# Parliament watch HTTP API - contract between the service and ParTake

Draft, 11 Oct 2026, part of [PLAN.md](PLAN.md). The service (`watch/`,
127.0.0.1:8798) and the app are built against this file; change it here
first, then in both.

## Conventions

- Clients reach the API at `/watch/api/...` on the ParTake web origin
  (`partake_server.py` proxies it to the service's `/api/...`).
  Android uses the configured server address, default
  `http://noam-desktop:8797` (the owner's PC on Tailscale; until 6 December
  2026 the Deck).
- JSON, UTF-8, `Cache-Control: no-store`. Timestamps are ISO 8601 UTC ending
  in `Z`. Dates (`YYYY-MM-DD`) are Ottawa calendar dates.
- Errors: HTTP 4xx/5xx with `{"error": "<message>"}`. Unknown id: 404.
  Bad parameter: 400. Stale `version` on write: 409.
- Writes (`PUT`, `POST`, `DELETE`) need `Authorization: Bearer <token>`; the
  token is generated on the server at first start (`token` in its data
  folder) and typed into the app once. Reads need no token (the API is only
  reachable over the home network and Tailscale).
- Ids are strings. MP ids are ourcommons `PersonId` (`"123447"`). Bill ids are
  `"45-1/C-37"`. Division ids are `"45-1/178"`. ParlVU event ids are the
  ParlVU numeric id as a string (`"45735"`).
- Lists are newest first unless stated. Paging: `limit` (default 50, max
  200) and `before` (an opaque `cursor` from the previous page); the
  response carries `next` (cursor or `null`).

## GET /api/health

```json
{"ok": true, "version": "0.1.0", "now": "2026-10-19T14:02:00Z",
 "sitting_today": true,
 "recorders": [{"event": "45901", "title": "House of Commons, sitting 150", "since": "2026-10-19T14:00:05Z", "lines": 812}],
 "embed": {"model": "paraphrase-multilingual", "loaded": true},
 "backfill": {"done": 182340, "total": 450112},
 "sources": {"votes": {"at": "2026-10-19T14:01:00Z", "ok": true, "error": null}}}
```

`sources` has one entry per poller: `members`, `ministries`, `votes`,
`bills`, `hansard`, `evidence`, `parlvu`.

## Follows

A follow:

```json
{"id": "f_7k2m", "kind": "topic", "label": "Housing affordability",
 "created_at": "2026-10-12T15:00:00Z",
 "topic": {"phrases": {"en": "housing affordability", "fr": "abordabilité du logement"},
           "keywords": ["CMHC"], "threshold": 0.55},
 "bill": null, "mp": null, "votes": null, "committee": null}
```

Exactly one of the kind objects is non-null, matching `kind`:

| kind | object |
|---|---|
| `topic` | `{"phrases": {"en": str, "fr": str}, "keywords": [str], "threshold": float}` - `fr` may be `""`; the service then fills it from the `en` phrase's nearest bilingual match **verify** or leaves English only |
| `bill` | `{"id": "45-1/C-37", "number": "C-37", "title": str}` |
| `mp` | `{"person_id": "123447", "name": "Billy Morin", "party": "Conservative", "riding": "Edmonton Northwest"}` (`party` is the member XML `CaucusShortName`) |
| `votes` | `{"filter": "all" \| "party_split"}` |
| `committee` | `{"code": "ETHI"}` (existing ParTake follow key) |
| `house` | `{}` (local key `HOC`) |
| `pm-qp` | `{}` (local key `PM-QP`) |

### GET /api/follows

```json
{"version": 12, "follows": [ <follow>, ... ]}
```

Ordered by `created_at` ascending.

### PUT /api/follows

Body `{"version": 12, "follows": [ <follow without id/created_at for new ones>, ... ]}`
replaces the whole list. 409 with the current list if `version` is stale; the
app then shows the server list and re-applies its one change. Returns the new
`{"version": 13, "follows": [...]}`. Removing a follow keeps its past matches
in the database but hides them from the feed.

### POST /api/follows/import

First-connection migration. Body `{"keys": ["ETHI", "PM-QP", "HOC"]}` (the
app's existing local follow keys, verbatim: a committee code, `HOC` for the
chamber, `PM-QP`). Adds the ones not present; returns the list
like GET. Idempotent.

### Follow rules (both sides rely on these)

- Follow ids match `^f_[a-z2-7]{6}$` and are made by the service.
- `version` starts at 0 on an empty database and goes up by exactly 1 on
  every PUT or import that changes the list; an import that adds nothing
  leaves it alone.
- Every follow in a response carries all five kind keys (`topic`, `bill`,
  `mp`, `votes`, `committee`); `house` and `pm-qp` have all five `null`. In a
  request a missing kind key means `null`.
- Import labels: `HOC` -> kind `house`, label `House of Commons (chamber)`;
  `PM-QP` -> kind `pm-qp`, label `Prime Minister at Question Period`; any
  other key -> kind `committee`, label = the code. At most one `house` and one
  `pm-qp` follow, and one `committee` follow per code.
- Missing or wrong token on a write: 401 `{"error": "unauthorized"}`, nothing
  changes.

## Lookups for the follow editor

- `GET /api/members?q=morin` -> `[{"person_id", "name", "party", "riding", "province", "role"}]`
  (`role` is the ministry title or `null`; max 20, best match first).
- `GET /api/bills?q=c-37` -> `[{"id", "number", "title", "stage", "stage_at"}]` (max 20).
- `POST /api/topics/preview` body `{"en": "...", "fr": "..."}` -> the 10 best
  matching paragraphs from history with scores, so the owner can pick a
  threshold before saving. Write-token not required (read-only).

## GET /api/feed

Query: `follow=<id>` (optional, repeatable), `kind=speech|division|bill_stage`
(optional), `limit`, `before`.

```json
{"items": [{
   "id": "m_91af", "kind": "speech", "at": "2026-10-19T14:31:12Z",
   "follows": [{"id": "f_7k2m", "score": 0.71}],
   "source": "captions", "superseded": false,
   "title": "Government Orders - Bill C-12",
   "text": "…the paragraph that matched…",
   "lang": "en",
   "speaker": {"person_id": "123447", "name": "Billy Morin", "party": "Conservative",
               "confidence": 0.8, "from": "caption_call"},
   "video": {"event": "45901", "at": "2026-10-19T14:31:12.400Z", "offset_s": 1872.4},
   "links": {"hansard": null, "legisinfo": null, "division": null},
   "division": null, "bill_stage": null}],
 "next": "c_…"}
```

- `source` is `captions` (same day) or `hansard` / `evidence` (after the
  morning fix-up). When Hansard replaces a caption item, the caption item
  disappears from the feed and the Hansard item carries the same `follows`;
  clients that cached the old id get 404 for it and should drop it.
- `speaker` is `null` when unknown. `from` is `caption_call` (Speaker or
  Chair named the member), `hansard`, or `ballot`.
- `video` is `null` when no ParlVU recording is known; otherwise the app opens
  its player at `offset_s`.
- For `kind: "division"`: `division` is
  `{"id": "45-1/178", "number": 178, "bill": "45-1/C-37" | null,
    "description": str, "result": "agreed" | "negatived" | "tie",
    "yeas": int, "nays": int, "paired": int,
    "parties": [{"party": "Conservative", "yea": int, "nay": int, "split": bool}],
    "mps": [{"person_id": str, "vote": "yea" | "nay" | "paired"}]}`
  where `mps` lists only followed MPs.
- For `kind: "bill_stage"`: `bill_stage` is
  `{"bill": "45-1/C-37", "number": "C-37", "stage": str, "chamber": "house" | "senate", "at": str}`.

### Feed details (fixed 11 Oct 2026 for Phase 1)

- `source` is `captions`, `hansard` or `evidence` for speeches, `votes` for
  divisions, `legisinfo` for bill stages.
- `result` is `agreed`, `negatived` or `tie` (ourcommons `DecisionResultName`
  `Agreed To` / `Negatived` / `Tie`); clients show any other value as is.
- `speaker` for a transcript paragraph: `person_id` is `null` for a speaker
  who is not an MP (a committee witness); `name` is then the printed name
  without its parenthesised role. `party` is `null` when `person_id` is.
  `from` may also be `evidence`.
- Item ids: speech `m_s_<paragraph id>` (paragraph ids are `h<ParaText id>`
  for Hansard, `e<ParaText id>` for committee evidence), division
  `m_d_<division id with / replaced by ->`, bill stage `m_b_<stage row id>`.
- `title` / `text`: speech - Hansard `<OrderOfBusinessTitle> - <SubjectOfBusinessTitle>`
  (or just the first when there is no subject), evidence `<ACRONYM>, meeting <n>`;
  `text` is the paragraph in the language it was spoken (`lang`). Division -
  `Vote <n>: Agreed to|Negatived|Tie`, `text` = description. Bill stage -
  `<number>: <stage> (House of Commons|Senate)`, `text` = bill title.
- `links.hansard`: `https://www.ourcommons.ca/DocumentViewer/en/<session>/house/sitting-<n>/hansard#Para<ParaText id>`
  or `.../<session>/<ACRONYM>/meeting-<n>/evidence#Para<ParaText id>`.
  `links.legisinfo`: `https://www.parl.ca/legisinfo/en/bill/<session>/<number lower-case>`
  for a division or stage tied to a bill. `links.division`:
  `https://www.ourcommons.ca/Members/en/votes/<parl>/<session no>/<n>`.
- `follows` lists the active follows that matched the item, in follows-list
  order; `score` is rounded to 3 decimals (1.0 for non-topic matches).
  `parties` is sorted by party name, `mps` by `person_id`.
- What matches in Phase 1: `topic` - paragraphs by cosine >= threshold
  (either phrase) or a keyword (whole word, case-insensitive); `bill` -
  paragraphs naming the number, divisions on the bill, its stages; `mp` - the
  first paragraph of each of the MP's interventions, divisions they voted
  in; `votes` - every division (`all`) or those with a split party
  (`party_split`). `committee`, `house` and `pm-qp` follows add nothing to
  the feed yet.
- Paging: `limit` outside 1-200, an unknown `kind` or a bad cursor is 400.
  `video` is `null` and `superseded` is `false` until Phase 2.

## Phase 2 details (fixed 11 Oct 2026)

Storage the service modules share (`watch/store.py` `SCHEMA`):

- `events`: one row per ParlVU House sitting (`HoC Sitting No. <n>`, `kind`
  `house`, `document` `hansard/45-1/<n>`) or committee meeting
  (`<ACRONYM> Meeting No. <n>`, `kind` `committee`, `committee` the acronym,
  `document` `evidence/45-1/<ACRONYM>/<n>`). Other ParlVU titles
  (`Question Period for HoC Sitting No. 145`, `TRAN Meeting No. 30-16`) are
  not stored. `status` is ParlVU `EntityStatus` (-1 adjourned, 0 not started,
  1 live, 2 suspended); `has_archive` is `HasArchiveStream`. Times are UTC
  `Z` strings; ParlVU's naive times are Ottawa local. `recording_start` is the
  event page's `STARTTIME`, `preroll_s` the chosen stream's `PreRoll`,
  `stream_url` the English SD video stream (`Lang` `en`, `Tag` ending ` SD`,
  not audio-only). `captions` is `none`, `live` (the recorder wrote lines) or
  `archive` (the event page's `ccItems` were loaded).
- `captions`: one committed caption line per row: `event`, `lang` (`en`),
  `source` (`archive` or `live`), `seq` (0-based per event, lang and source),
  `begin` / `end` (UTC with milliseconds, `2026-10-09T14:00:40.190Z`), `text`
  (stripped; empty lines are not stored). Archive lines are the `ccItems`
  entries in order.
- Caption paragraphs live in `paragraphs` with `source` `captions`,
  `document` `captions/<event>`, `id` `c<event>_<position>`, `intervention`
  `c<event>_<speech>` (a speech is the text between two `>>` markers),
  `lang` `en`, `text_fr` `""`, `event_id`, `offset_s`, `person_id` and
  `confidence` from the speaker guess (`speaker` the guessed member's name or
  the presiding officer's label, else null). `title` is
  `House of Commons, sitting <n>` or `<ACRONYM>, meeting <n>`.
- `paragraphs.superseded_by` is the Hansard or evidence document id that
  replaced a caption paragraph (morning fix-up), else null.
- `offset_s` (any paragraph) is the media position in the event's recording:
  seconds from `recording_start - preroll_s` to the moment the paragraph
  starts.

Feed changes:

- `video` is `{"event": str, "at": str, "offset_s": float}` when the
  paragraph has an `event_id` and `offset_s` and the event is known: `at` is
  the wall-clock moment (UTC, milliseconds) = `recording_start - preroll_s +
  offset_s`. The app seeks with its existing `EventDetail.offsetOf(at,
  stream)`; `offset_s` is informational. Otherwise `video` is null.
- Caption items: `source` `captions`, id `m_s_c<event>_<position>`,
  `links.hansard` null, `speaker` `{"person_id", "name", "party",
  "confidence": <guess>, "from": "caption_call"}` or null when there is no
  guess.
- Superseded caption paragraphs are left out of the feed. Feed items always
  carry `superseded: false`; a digest keeps items as they were rendered when
  it was built.
- Digests: `id` is `d_<date>_<kind>` where `date` is the Ottawa date of the
  sitting day the digest covers; `items` counts distinct items; a section's
  items are oldest first. `replaces` is set only on a morning digest whose
  evening digest exists.
- `/api/live` `business` is always null in Phase 2 (ParlVU has no agenda).
  `speaker` is the guess on the event's newest caption paragraph.

## Digests

### GET /api/digests

`[{"id": "d_2026-10-19_evening", "date": "2026-10-19", "kind": "evening" | "morning",
   "created_at": str, "replaces": null | "d_…", "items": int}]` newest first, `limit`.

### GET /api/digests/{id}

```json
{"id": "d_2026-10-19_morning", "date": "2026-10-19", "kind": "morning",
 "replaces": "d_2026-10-19_evening",
 "sections": [{"follow": {"id": "f_7k2m", "label": "Housing affordability"},
               "items": [ <feed item>, ... ]}]}
```

Sections follow the order of the follows list; follows with nothing new are
left out.

## Alerts

### GET /api/alerts?since=<timestamp>

The app's catch-up and history view; push carries the same objects.

```json
[{"id": "a_33c1", "at": "2026-10-19T15:02:40Z",
  "kind": "bill_vote" | "mp_speaking",
  "follow": "f_bill_c37",
  "title": "Vote called on Bill C-37",
  "body": "Third reading. Members are being called in.",
  "video": {"event": "45901", "offset_s": 4410.0, "live": true},
  "division": null}]
```

Oldest first. `bill_vote` may be sent twice for one vote: once when called
(`division: null`) and once with the recorded result (`division` as in the
feed).

`since` is optional (default: the last 7 days) and exclusive; at most 200
items. `video.offset_s` counts from the start of the ParlVU recording, as in
the feed.

How each alert is made (Phase 3):

- `bill_vote`, called: English House captions saying "call in the members",
  announcing the ten-minute electronic voting period or that electronic voting
  has started, saying the House will wait for that period to end, or showing
  "[Calling of Recorded Vote]" (case and bracket spacing ignored; phrases may
  span caption lines). A bill must be named in the current question or motion
  within five minutes before the trigger. Unrelated debate, adjournment,
  time allocation, closure, and questions saying "stands deferred" do not alert.
  Same-bill triggers within 15 minutes of the first trigger make one alert per
  (follow, event, vote), including across polls; separately named bills in
  stacked deferred votes each alert once.
- `bill_vote`, result: a new row in `divisions` whose `bill` is a followed
  bill. Dedupe per (follow, division).
- `mp_speaking`: the presiding officer's call naming the member (the
  `watch/speaker.py` `CallIndex`: riding, portfolio, committee surname),
  once the next speech has begun (`>>` after the call). Only calls with
  confidence >= 0.75 alert, at most once per speech. ParlVU's own speaker
  list (`GetNewData`) is not used: it was empty on every stream checked
  (research Q1-Q2); re-check on the first live sitting (19 Oct).
- Only live captions (`source='live'`) newer than 10 minutes alert, so a
  restart or archive import never sends old news.

### POST /api/push/register

Body `{"channel": "fcm", "token": str, "device": str}` (Firebase Cloud
Messaging, owner 11 Oct). Bearer token required. Re-registering a device
replaces its token. Returns `{"ok": true}`.

### DELETE /api/push/register?device=<device>

Bearer token required. Returns `{"ok": true}` (also when unknown).

### Push messages

Data-only FCM messages (no `notification` block, so Android never shows
them on its own with a sound). Data values are strings:

```json
{"type": "alert", "alert": "<the alert object as JSON>", "quiet": "1"}
```

Android priority `high`, `ttl` 600 s (a stale speaking alert is useless).
No key file (`$DATA/fcm-service-account.json`) means push is off: alerts
are still stored and `GET /api/alerts` serves them.

### Quiet hours (no sound at night, ever)

22:00 to 08:00 Ottawa time. The Deck sets `quiet: "1"` for any alert sent
in that window; the app also checks its own clock and shows the alert
silently (no sound, no vibration, low-importance channel) if EITHER says
quiet. This applies to every notification the app posts, including the
older "proceeding is live" alerts.

## GET /api/live

What the recorders hear right now (for the Watch tab's live strip):

```json
[{"event": "45901", "title": "House of Commons, sitting 150", "kind": "house" | "committee",
  "speaker": <speaker or null>, "last_line_at": str,
  "business": "Government Orders - Bill C-12" | null}]
```
