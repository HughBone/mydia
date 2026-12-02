# Indexers

## category_mapping.ex is Torznab protocol, not a media vertical

`lib/mydia/indexers/category_mapping.ex` has around 14 references to music, books
and adult, and reads like part of those verticals. It is not. It maps
Torznab/Newznab protocol categories, an external standard that still defines
Audio (3000), XXX (6000) and Books (7000) regardless of what Mydia stores.

Its `@audio_*`, `@xxx_*` and `@books_*` module attributes feed three things that
parse and render what third-party indexers publish: `category_name/1` (IDs to
display names like `"XXX/DVD"`), `category_id_for_name/1` (Cardigann category
names to IDs), and the full category list near the end of the module. Deleting
those constants breaks indexer capability parsing for every user.

Only the clauses whose argument is a Mydia library type are dead when the
verticals go: `categories_for_type(:music | :books | :adult)` and
`parent_category(:music | :books | :adult)`.

`type_for_category/1` is the interesting one. It feeds auto-detection in
`search_live/index.ex:386`, which treats `:other` as "no type detected, show the
manual library picker". Letting 3000, 6000 and 7000 fall through to `:other`
routes those results to the picker instead of auto-filing them. Nothing leaks and
nothing is hidden; the operator just picks a library. Its tests should be changed
to assert `:other` rather than deleted.

## Req carries a manual Cookie header across redirects

Req forwards a manually supplied `Cookie` header along a redirect, including to a
different host. It special-cases only the `authorization` header, which is
dropped on untrusted cross-host redirects and tunable via
`:redirect_trusted_hosts`. Headers you set yourself, `Cookie` included, are
carried to the redirect target unchanged, so the search engine disables
redirects whenever a session cookie is attached.

Verified empirically on 2026-08-29 with two Bypass servers on different ports:
server A returned a 302 to server B, and B received `session=secret` verbatim. Req
has no cookie jar and no origin model, so do not assume it scopes cookies.

Any code attaching a session cookie as a raw header and letting Req follow
redirects hands that credential to whatever host the `Location` names. When the
redirect source is remote content such as a tracker, a mirror or a scraped site,
that is attacker-triggerable rather than accidental.

When attaching credentials as a raw header, either set `redirect: false` and
handle hops yourself with a per-hop origin check, or accept that the credential
goes wherever the response points.

## Ranking has one path

Every ranking decision ends in `QualityProfile.score_media_file/2`, and every
input to it is built by `Mydia.Quality.Attrs`: `from_quality/3` for a release,
`from_media_file/2` for a file on disk. Search ranking (`SearchScorer`), upgrade
decisions (`Upgrades.Comparator`) and profile codec preferences all read that
vocabulary. A release or codec spelling that scores wrong is fixed there, once.

Search adds exactly one rule on top, in `SearchScorer.release_attrs/2`: a
release with no resolution token is judged as 360p. Upgrades leave it unknown
instead, because a file's missing resolution means "not analyzed yet".

The manual search dialog gets a row's score, breakdown, detected values and
violations from one `ReleaseRanker.explain/2` call, the same pipeline automatic
search ranks with. Do not score a row a second way for display.

## Tracker terms

`SearchResult.terms` is a `Mydia.Indexers.Structs.TrackerTerms`: `private?`,
`minimum_ratio`, `minimum_seed_time` (seconds) and the download and upload
volume factors. Every field may be nil, meaning unknown, never "no
requirement". Terms belong to the tracker named in `SearchResult.indexer`, not
to the Mydia indexer config, since one Prowlarr or Jackett connection fronts
many trackers.

What each adapter can know:

| Adapter | Volume factors | Ratio and seed time | Private |
| --- | --- | --- | --- |
| Jackett | `torznab:attr` | `minimumratio`, `minimumseedtime` attrs | unknown |
| Newznab | `newznab:attr`, same names | same | unknown |
| Prowlarr | from `indexerFlags` | unknown | `GET /api/v1/indexer` `privacy` |

Prowlarr's `/api/v1/search` JSON carries no factors or minimums
(`ReleaseResource.cs`), only flags it derives from the factors:
`freeleech` is a download factor of 0, `halfleech` 0.5, `neutralleech` 0 both
ways, `doubleupload` an upload factor of 2. The adapter maps them back, and
still reads `minimumRatio`, `downloadVolumeFactor` and the rest first in case a
Prowlarr version adds them. Privacy comes from the indexer list, cached per
connection by `Adapter.ProwlarrPrivacy` (an hour, five minutes after a
failure). Reads are single-flight per connection, an expired map is served
while one background read replaces it, and a cold search waits at most three
seconds before carrying on without privacy, so the lookup never eats the
search task's deadline. Test config turns that lookup off (`:prowlarr_privacy_lookup`) so a
Bypass search stub does not also need an indexer-list stub.

Overrides are `tracker_rules` (YAML, `TRACKER_RULE_<N>_*`, and
`tracker_rule_configs` rows). A row shadows the runtime rule for the same
tracker field by field: a field the row leaves empty keeps the YAML or env
value, so a row cannot clear a runtime value, only replace it.
`TrackerRules.effective/3` applies them field by field: the rule's
value, then what the tracker reported for that release, then nil. A rule's
`seed_time` is in minutes. Volume factors are never overridden.

At grab, `Queue.build_download_metadata/1` freezes the effective terms into
`Download.metadata["tracker_terms"]` (`TrackerTerms.to_map/1`; read back with
`from_map/1`), so a later override never changes the rules of a torrent
already seeding. A download with no known terms has no key.

`TrackerSightings` keeps one row per tracker seen in search results, written
once a minute by its recorder, for the admin list. An override is stale when
its tracker was neither seen nor grabbed in 30 days and it is not a row
created within that window.

### Freeleech

`freeleech_preference` is `"ignore"` (the default, and what a missing key
means) or `"prefer"`. With `"prefer"`, `SearchScorer.score_freeleech/2` adds
`(1 - download_volume_factor) * 10` to the combined score beside the
availability score and title bonus: full freeleech adds 10, half leech 5, an
unknown factor nothing. Being inside the sum, it takes the zero-seeder
multiplier like everything else (7 for a freeleech release with no seeders),
and the breakdown shows that scaled value. The upload factor is shown in manual
search, not scored. The bonus never enters `score_quality/3` or
`QualityProfile.score_media_file/2`, so it cannot move grab delay's
`upgrade_until_score` check, create a file violation or trigger an upgrade.

On score alone a full-freeleech release can outrank a slightly better one: a
second-preference 720p trails a 1080p by less than 10. What keeps resolution
first in automatic search is the `:preferred_qualities` sort key
`RankingOptions` builds from the profile, which sits outside the score.

## Rate limits and cooldown

Every search of one indexer goes through a gate (`Indexers.SearchGate`, run
from `Indexers.search/3`), keyed by the indexer's id, never its display name.
In order:

1. Cooldown: if the indexer answered HTTP 429 recently and its cooldown has
   not ended, the search returns at once and sends nothing.
2. Per-minute slot: `RateLimiter.take_search_slot/2` against the indexer's
   `rate_limit` (searches per minute; blank means none). The slot counts
   whether or not the search then works.
3. Daily cap: the tracker rule's `query_limit` (`TrackerLimits.guard_query/2`).
   It comes last, so a search refused by a cooldown or the per-minute limit
   takes no daily slot.
4. The adapter's search.
5. A success clears the cooldown and resets the ladder. A 429 from the
   adapter starts or extends one.

Only searches are gated. Grabs are not
held back by a cooldown, and a 429 on either is not recorded as one.

The cooldown follows a ladder: 1m, 5m, 15m, 30m, 1h, 3h, 6h, then 6h for
every further 429. The wait is the current step or the response's
`Retry-After`, whichever is longer, with `Retry-After` capped at 24 hours. A
`Retry-After: 0`, a date in the past or an unparsable value leaves the step
alone. A 429 that arrives while a cooldown is running does not step the
ladder; the cooldown just keeps the later end.

Every `:rate_limited` error carries `details.source`:

| source | meaning |
|---|---|
| `:tracker` | the indexer answered HTTP 429 (`details.until` is when Mydia tries again) |
| `:cooldown` | Mydia is holding off after an earlier 429 (`details.until`) |
| `:local_limit` | Mydia's own per-minute limit for the indexer, not the tracker's |
| `:daily_cap` | the tracker rule's daily `query_limit` (`TrackerLimits`, below) |

Prowlarr (`type: :prowlarr`) is never gated or cooled down: it runs its own
backoff for the trackers behind it (see "Prowlarr pauses indexers").

Manual search goes through the same gate. A cooled-down indexer shows "Cooling
down after HTTP 429 until HH:MM" (UTC) as its status and is not contacted; a
manual search never overrides a cooldown, because a request during a
tracker's block only extends it. `search_all/2` reports `indexers_searched`
and an `error_type` on each `indexer_errors` entry, and
`Indexers.deferred_by_rate_limits?/1` tells a search that found nothing
because every indexer was rate-limited from one that genuinely found nothing.

The caps health monitor (`Indexers.Health`, every 3 minutes for each indexer
config) skips an indexer that is cooling down and keeps its last status; an
uncached check of one returns `:unknown` without a request and counts no
failure. A forced check (the indexer's Test button) still probes.

State lives in ETS in `RateLimiter` and nothing is persisted: a restart
forgets every cooldown and the ladder starts over.

To show how hard Mydia hits each tracker, every search and health probe
records `http_requests` on its `indexer_search_events` row: the HTTP requests
that call sent toward the tracker: the Newznab or Jackett call.
A redirect Req follows is a request of its own: those paths pass their options
through `Network.count_dispatches/1`, whose request step Req runs again for
each hop, so a 302 and its target count 2. A request the egress gate refused or a parity replay answered never left Mydia
and is not counted; Prowlarr's own requests go to Prowlarr, not the tracker,
and are not either. Counting is per process (`SearchStats.Network`): a login
runs in the searching process, and the Prowlarr engine hands its guest's count
back through `Engine.call/3`. A search the gate refused is not a request:
it records outcome `skipped_cooldown`, `skipped_local_limit` or
`skipped_daily_cap` (not `rate_limited`, which is the tracker's 429), no
`http_requests`, and stays out of attempts and success rate. A search killed
at the deadline (`outcome: :deadline`) dies with its count and records no
`http_requests`, so the slowest searches are under-counted. The admin
Indexers page shows the window's requests, searches and health probes alike,
with the busiest minute ("peak N/min"), the tracker's 429s and the skips
(searches only), and a "Cooling down until" badge, in the viewer's time
display, on an indexer that is cooling down.

## Tracker limits

`tracker_rules` also carry `grab_limit` and `query_limit`, each per rolling 24
hours and optional. `TrackerLimits` applies them:

- Searches: each indexer's search runs through `TrackerLimits.guard_query/2`,
  last in the search gate ("Rate limits and cooldown"). A rule applies to the Mydia indexer whose name
  matches its tracker (a Jackett or Torznab feed for one tracker). A Prowlarr or aggregate Jackett connection sends one
  search to trackers Mydia cannot see, so a per-tracker `query_limit` cannot
  cap it: use Prowlarr's own limits, or one Jackett connection per tracker,
  named after it.
  Every search that goes out counts, whatever it returns; one refused by a
  cooldown or the per-minute limit sent nothing and does not. At the cap the
  indexer is skipped with a
  `:rate_limited` error, which manual search shows as the indexer's status.
  Counts live in `RateLimiter`'s rolling windows, in ETS, and reset on
  restart. `reserve_window/3` inserts the slot before counting and backs out
  over the limit, so concurrent searches cannot all take the last slot.
- Grabs: counted from `downloads` rows whose `indexer` is the tracker and that
  were inserted in the last 24 hours, failed grabs included and deleted rows
  not. `background_search_opts/0` sets `skip_capped_trackers: true`, so
  automatic searches drop a capped tracker's results before ranking. Manual
  search keeps them, notes the reason on the row
  (`MydiaWeb.MediaLive.Show.TrackerLimitNote`) and still allows the grab.

## Download URLs carry credentials

A release's `download_url` (and often its `guid`) can carry the searching
account's passkey (`passkey=`, `torrent_pass=`, `apikey=`). Keep it on the
server:

- Search rows send `MydiaWeb.Live.SearchResultRef.ref/1`, and the LiveView
  resolves the result it already holds. Never put the URL in a `phx-value-*`.
- Anything rendered or logged goes through
  `Mydia.Downloads.Client.Helpers.redact_url/1`. It redacts credential query
  parameters (Gazelle's `authkey`, `torrent_pass`), userinfo, and path parts
  that look like keys (UNIT3D's `/torrent/download/<id>.<rsskey>`): 24+
  characters of `[A-Za-z0-9_-]` with letters, digits and a 16-character run
  without separators. Its result is for display and logs only, never a URL
  to fetch.
- Events carry the download id (`Downloads.Grabber` broadcasts
  `%{download_id: id}`), never the URL.

`test/mydia/no_raw_download_url_test.exs` fails on a `Logger` call that
mentions any name ending in `url` or `urls` outside `redact_url/1`, a
host-only helper or a `.host` access (files logging only credential-free URLs
are allowlisted with a reason each), and on HEEx that renders `download_url`
outside `redact_url(`. It reads source, so a URL bound to another name slips
past it.

## Limits vs preferences

There is no minimum score before an automatic grab. A release that is only
scored down is still grabbed whenever it tops a list of bad releases, which is
how a 1080p profile took a 360p XviD and an episode profile with a size floor
took episodes far below it. So every quality-profile setting falls in one of
two classes, and the class decides where it is enforced.

**Limits.** A setting that constrains the resulting file and is phrased as a
limit (min, max, require, exclude). Automatic and upgrade search never grab a
release that breaks one (`Mydia.Indexers.ProfileLimits.reject/2`), and a file
on disk that breaks one is a violation in
`Mydia.Settings.QualityProfile.score_media_file/2`, so it scores 0 and is
eligible for upgrade. Manual search passes `apply_profile_limits: false`, lists
the release below every compliant one, and shows the reason.

**Preferences.** Everything else. They only change ranking.

| Setting | Class |
|---|---|
| `excluded_sources` | limit |
| `min_resolution`, `max_resolution` | limit |
| `require_hdr` | limit |
| `movie_min_size_mb`, `movie_max_size_mb`, `episode_min_size_mb`, `episode_max_size_mb` | limit (a season pack is judged per episode; an unknown size passes) |
| `preferred_*`, `hdr_formats` | preference |
| `min_ratio`, minimum seeders | preference: they describe whether a download will finish, not the file, and `StallDetector` handles dead torrents |
| audio language | preference (outermost sort key) |
| `freeleech_preference` | preference: a property of the release, like seeders, so it only adds a bonus to the combined score |

Blocked tags, rejecting custom formats and identity mismatches are also hard
removals, but they are not profile settings.

A new `quality_standards` key must be classified in `ProfileLimits`.
`test/mydia/indexers/profile_limits_test.exs` fails until it is, and checks
every limit in all three places (automatic removal, manual listing, file
violation). Changing a limit to a preference means changing that test, not
just the ranker.

## Grab delay

`grab_delay_hours` on a quality profile is neither a limit nor a preference: it
decides when an automatic search grabs, not what. `Mydia.Indexers.GrabDelay`
runs on the ranked list wherever an automatic search picks a release (movie
searches, episode searches and season-pack searches, including their upgrade
modes) and answers grab now or wait until a time.

The clock is the oldest `published_at` among the releases left after limits,
blacklist, identity and the upgrade candidate filter. A newer upload never
resets it, and a backlog item grabs at once because its releases are old.
A release without a date counts as old. A release dated in the future (indexer
clock skew) cannot stretch the wait: it is capped at the delay from now.

A best release that already scores at or above `upgrade_until_score` grabs at
once. That comparison uses the file-scale score from
`SearchScorer.score_quality/3`, the scale the upgrade cutoff is defined on, not
the ranker's total, which adds seeders and title match.

A wait records no backoff. `Mydia.Jobs.SearchDeferral` logs `search.deferred`
and schedules a re-check for that episode, season or movie (or the same
upgrade) a minute after the delay ends, since upgrades otherwise only run
nightly. The event is recorded once per wait: the re-check is unique while it
is scheduled, and a repeat insert emits nothing.

While the re-check is pending, the cron searches skip that item (and, for a
season re-check, every episode of that season), since searching cannot grab
anything before then. The re-check carries a `recheck` marker, and if the item
was unmonitored in the meantime it does nothing. Searches a person starts
carry `bypass_delay` and never wait; that includes search on add, request
approvals. Cron, failed-download
replacement searches and the re-check itself never set it. Manual search
ignores the delay entirely.

## Prowlarr pauses indexers; Mydia only reports it

Prowlarr puts a failing indexer on an escalating backoff (1m, 5m, 15m, 30m,
1h, 3h, 6h, 12h, 24h) and drops it from every search until `disabledTill`,
even when the search names it in `indexerIds`. Prowlarr never retests a
paused indexer on its own. Mydia caches nothing here: every search is a live
`GET /api/v1/search`, so a "missing" indexer is Prowlarr's backoff, not stale
Mydia state.

Mydia reads `GET /api/v1/indexerstatus` to show what is paused
(`Adapter.Prowlarr.list_paused_indexers/1`): in Prowlarr health details on the
admin Indexers page, and on the Prowlarr row of manual search
(`search_all/2` with `report_paused: true`). A user may click Retest, which
calls Prowlarr's per-indexer `POST /api/v1/indexer/test?forceTest=true`, one
indexer at a time. Never call that from a background job or `testall`: a
failed test escalates the backoff, and the backoff exists to protect trackers.

## Search metrics

Every indexer call settles into one `[:mydia, :indexers, :search, :stop]`
event (`Mydia.Indexers.SearchStats.Telemetry`): searches from `search_all/2`,
including tasks the deadline killed (`outcome: :deadline`). `SearchStats.Recorder` buffers them into
`indexer_search_events`; rows are pruned after 14 days. The admin Indexers
page reads `SearchStats.summary/2`, and `/metrics` (when
`MYDIA_METRICS_ENABLED=true`) exports `mydia_indexer_search_total` and
`mydia_indexer_search_duration_milliseconds`.

## Per-library indexers

`LibraryPath.indexer_selection` limits searches for a library's media to some
indexers: `%{indexer_config_id => prowlarr_indexer_ids}`. An empty list means
the whole config; an empty map (the default) means every enabled indexer.
Because one Prowlarr config fronts many trackers, the Prowlarr ids are what let
a library use some trackers and not others. They are intersected with the
config's own `indexer_ids` scope, and a config left with none is skipped.

Keys are indexer config ids; it is set in the admin UI.

Env/YAML libraries name their indexers instead: `LIBRARY_PATH_<N>_INDEXERS`
(comma-separated, YAML `indexer_names:`), resolved by
`Mydia.Indexers.IndexerNames`. A name is a Mydia indexer (searched whole), an
indexer behind Prowlarr (`/api/v1/indexer` name or id, searched via
`indexerIds`), or an indexer behind Jackett (`t=indexers` title or id, searched
through its own `/api/v2.0/indexers/{id}/results/torznab` feed instead of
`all`). Names match case-insensitively; an aggregator with no matching indexer
is skipped. Env/YAML libraries are synced to rows at boot, and config owns
their names.

`Indexers.SearchScope` resolves it. The movie and TV search jobs pass the media
item to `Indexers.background_search_opts/1`, and the media page's manual search
uses `SearchScope.library_opts/1`; the global search page has no library and
searches everything.

A media item with no `library_path_id` (left to import-time resolution) is
scoped by the library `Library.TargetResolver` picks for it, the same one its
download would import into. Scoping by the explicit id alone searched every
indexer for such items, which is how a TV library limited to general trackers
still showed Nyaa results.

A manual search (`interactive: true`) splits each Jackett connection into the
indexers it covers (`Indexers.FeedFanout`): one progress row per tracker,
whose releases show as it answers, instead of one "Jackett" row that waits for
the slowest tracker behind `all`. The connection is still one task through the
gate (one rate-limit slot, one stats row). Row ids are
`<config id>::feed::<jackett id>`, and retrying one searches that feed alone.
Background searches keep `all`.
