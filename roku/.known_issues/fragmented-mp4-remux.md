# Fragmented-MP4 broadcasts and live streams — the remux proxy

## Status

- **Fixed:** 2026-11-13 — the backend serves broadcasts that Twitch
  stores as fragmented MP4 by remuxing the segments to MPEG-TS.
- **Verified on device:** 2026-12-13 — a fragmented-MP4 broadcast was
  played through the proxy on a Streaming Stick 4K. The device was handed
  the proxied playlist, the playback beacon fired, and the segments
  fetched from the proxy probe as MPEG-TS, 1920x1080 h264 with aac.
- **Fixed:** 2026-12-16 — **live streams** that Twitch stores as
  fragmented MP4 are remuxed too. They were not before, and the player
  refused to start them.
- **Verified against the deployed backend:** 2026-12-18 — the live remux
  was exercised against the running deployment from the outside. A live
  channel stored as fragmented MP4 comes back with a `/vodproxy/` master;
  the proxied playlist lists `.ts` segments with no `EXT-X-MAP` and no
  `.mp4`; the segments probe as MPEG-TS, 1280x720 h264 with aac. The
  sliding window moves and the segments that roll out of it are still
  served. A live channel stored as MPEG-TS still goes straight to
  Twitch's CDN.
- **Fixed:** 2026-12-18 — **the remux keeps the source's timestamps.**
  Every segment used to be remuxed onto its own zero, so the clock jumped
  backwards at every segment boundary. That is what stalled the live
  playback. The remux now carries the source's timestamps, which is the
  shape Twitch's own MPEG-TS has.
- **Fixed:** 2026-12-18 — **a segment is found by its name, not by a
  cache.** The backend runs four workers, each with its own cache, so a
  worker that had not served the playlist did not know the segment names.
  A segment that has rolled out of the live window is now fetched from the
  CDN by name, and one the source does not have is a `404` and not a `500`.
- **Verified on device:** 2026-12-18 — **the offline-channel message.**
  A channel that is offline is answered by the backend with a `404` and an
  `error`, and the app now says so on the channel page instead of leaving
  a black screen behind. The console shows the path end to end:

  ```
  GetLiveStream > getStreamLink > error: channel is offline
  ChannelPage > stream error > This channel is offline
  ```
- **Verified on device:** 2026-12-18 — **the live remux, with the fixes in
  place.** The deployment does not have them yet, so the device was pointed
  at a local copy of the backend running the new code. A live channel
  stored as fragmented MP4 played: the beacon fired, the player stayed in
  `state="play"` with `error="false"`, the position and the media
  sequence both moved on for as long as it was watched, and the console
  had no playback error in it. The device pulled the proxied playlist and
  the remuxed segments from the local backend the whole time.
- **Verified on device:** 2026-12-19 — **the live remux, through the
  deployment.** The deployment runs the fixes now — it was tagged, released
  and the pod restarted, see `backend/DEPLOYMENT-NOTES.md` — and a live
  channel stored as fragmented MP4 played on a Streaming Stick 4K *through
  the deployment* rather than against a local copy of the backend. The app
  was handed the `/vodproxy/` playlist URL, the playback beacon fired, the
  player stayed in `state="play"` with `error="false"` while the position
  moved on, and the console had no playback error in it. The segments the
  device pulled from the proxy carried the source's timestamps and ran on
  from one to the next.

---

## Why it was needed

The Roku's HLS player will not start a fragmented-MP4 stream. Twitch
stores some broadcasts that way and others as MPEG-TS, and the choice is
per broadcast — the same channel can have both.

It is not a codec problem, which is what made it hard to see:

| | working broadcast | failing broadcast |
|---|---|---|
| variants in the master | 6 | 11 |
| codecs | all `avc1` | `hev1` (H.265) portrait first, then `avc1` |
| groups | one | landscape **and** portrait (Twitch's multigroup) |
| container | MPEG-TS (`.ts`) | fragmented MP4 (`.mp4`, `EXT-X-MAP`) |

Both were confirmed from the outside, on the same channel, over the same
session — so neither the codec nor the channel was the cause.

**The same is true of live streams.** A live channel is either stored as
MPEG-TS or as fragmented MP4, and the choice is per channel and can
change between broadcasts. Roughly a quarter of the live channels
sampled were fragmented MP4. A live stream in that format did not start
on the device either — it sat in `buffering` and then reported
`playback error: -5 - malformed data`, with no playback beacon.

That was not a device fault: the same channel failed the same way on a
different device with the same Roku OS, and MPEG-TS live channels played
fine on both.

## What the player was handed

Twitch's master playlist for a multigroup broadcast leads with an HEVC
portrait rendition tagged as the source. The Roku picks a variant from
that list, and it did not start.

The same broadcast also has every rendition in fragmented MP4, which the
player will not take either.

Neither is reachable through a parameter:

- `supported_codecs` filters **codecs**, and it removed the HEVC variant.
  It says nothing about the container.
- `multigroup_video=false` removes the portrait group.
- There is no parameter, and no streamlink option, that asks for the
  other container.

So the container has to be changed after the fact.

---

## What the proxy does

`backend/authhandler/proxy.py` remuxes the segments as they are
requested:

1. `getvod` (and, since 2026-12-16, `getlivestream`) resolves the
   broadcast with streamlink, exactly as before.
2. If the rendition it picked is fragmented MP4 — the media playlist has
   an `EXT-X-MAP` — a session is created and the device is handed a
   **media playlist URL** on the backend instead of the master playlist
   Twitch gave us.
3. That playlist is the source playlist with `EXT-X-MAP` dropped and the
   segment names turned into `.ts`.
4. Each segment request fetches the init segment and the segment, pipes
   them through ffmpeg with the codec untouched, and serves MPEG-TS back.
   The timestamps of the source are kept, so the segments of a stream run
   on from one to the next.

A ten second segment takes about a tenth of a second to remux, so
playback starts almost immediately and nothing is held on disk beyond a
small cache of recently used segments.

**A whole broadcast is not remuxed up front.** That would be about
eighteen gigabytes and ten minutes for a five hour broadcast, and the
disk does not have it.

### Live streams and the sliding window

A broadcast is a fixed playlist. A live stream is not: the playlist the
CDN serves is a **sliding window** of about a dozen segments that moves
on as the broadcast goes. Three things follow, and the proxy handles
each of them:

| | broadcast | live stream |
|---|---|---|
| segment names | relative (`0.mp4`) | absolute CDN URLs |
| the init segment | `init-0.mp4` next to the playlist | its own URL in `EXT-X-MAP` |
| the playlist | fixed | re-read, because it moves |

- The init segment is read from the `EXT-X-MAP` URI. The old code
  assumed `init-0.mp4` next to the playlist, which does not exist for a
  live stream — that URL answers `400`.
- A segment is found by its **name**, not by a cache. The player reaches
  back a segment or two behind the window, and the segment it wants has
  already rolled out of it. The name of a segment is the name of the file
  it is on the CDN, so its URL can be put together again from the
  directory the playlist lists its segments in — and the file is still
  there after it has rolled out of the window.
- The source playlist is re-read when it is asked for, at most once a
  second. The segment URLs are stable for a given media-sequence
  number, so a cached segment is still the same segment.

`#EXT-X-TWITCH-PREFETCH` lines are dropped: they point at segments that
are not in the window yet, and straight at Twitch's CDN in fragmented
MP4, which is the container the player will not take.

The `live` flag on the session is what tells the proxy which of the two
it is dealing with. It is on the `VODProxySession` row, so any worker
can serve the segments.

### Why the live stream stalled

The live remux reached the device and the player started — the playback
beacon fired — and then the picture stopped:

```
12-19 02:23:26.448 sdkl [beacon.signal] |VODStartInitiate ----------> TimeBase(6506 ms)
CustomVideo >> playback error: -5 - malformed data
```

Read over ECP while it was happening, the player was in `state="buffer"`
with the position stuck at 11549 ms and the media sequence stuck at
16954, and it gave up with:

```
<error category="mediaerror" cat_code="1" verbose="buffering is stalled"/>
```

Two faults were behind it. Neither of them is the container: the segments
probed as MPEG-TS, 1280x720 h264 with aac.

#### The clock jumped backwards at every segment

ffmpeg rebases the timestamps of every file it is given onto its own
zero, so each segment came out starting at about 1.4 seconds — no matter
where in the broadcast it sat:

| | first segment | second | third |
|---|---|---|---|
| the source, fragmented MP4 | 34304.033 | 34306.033 | 34308.033 |
| the remux, before | 1.400 | 1.400 | 1.400 |
| the remux, now | 34304.033 | 34306.033 | 34308.033 |

A player that walks the segments in order sees the clock jump backwards
every time it crosses a segment boundary. Twitch's own MPEG-TS does not
do this: its live segments carry absolute timestamps that run on from one
to the next, and its MPEG-TS broadcasts start at 64.000 and are at
114.000 ten segments later. The remux is now in that shape.

The fix is three flags: `-copyts` keeps the source's timestamps, and
`-muxdelay 0 -muxpreload 0` set the MPEG-TS muxer's own offset from the
source to zero. At their defaults the two mux options shift every segment
by the same 1.4 seconds, which would have been harmless — but zero is
what Twitch does.

**The same fault was in the broadcast remux**, whose segments 0, 1 and 2
all started at 1.400. It is fixed the same way.

#### The worker could not find the segment

The backend runs four gunicorn workers. Each has its own cache of the
segments it has seen, so a worker that had not served the playlist did
not know the segment names — and a segment that had just rolled out of
the live window was not in the playlist any more either. The request was
answered with a `500`:

```
Remux failed for <name>: Unknown segment: <name>
```

Measured against the deployed backend, eight requests for one segment
answered five `500`s.

A segment is now found by its name: the proxy remembers the directory the
playlist lists its segments in and the query they carry, and a segment
that is not in the playlist any more is fetched from that directory by
name. The CDN still has the file. A segment the source genuinely does
not have is a `404` and not a `500`.

#### How the two were told apart

The backend log has no `Remux failed` line from the time the device was
playing — every segment the device asked for was fetched and remuxed
without a fault. So the stall was not in the fetch. That left the
timeline, and the timestamps are what the source and the remux did not
agree about.

### Why the device is handed the media playlist and not a master

The device takes one URL and plays it. A master playlist would have to be
resolved first, which is where the variant selection — and the HEVC
portrait rendition — came back in. Handing it the media playlist removes
that step entirely.

This was the second attempt. The first put the **body** of a master
playlist into the field the app reads the playback URL from, and the
device rejected it with:

```
-- Type mismatch occurred when setting the "streamurl" field of a
   "GetPreviousLiveStreamVideo" node
```

The app reads that field as a URL, so it has to be a URL.

---

## What is running

| | |
|---|---|
| the module | `backend/authhandler/proxy.py` |
| the sessions | the `VODProxySession` table, migrations `0004` and `0005` |
| the routes | `GET /vodproxy/<token>/index.m3u8` and `GET /vodproxy/<token>/<segment>.ts` |

The sessions live in the database rather than in memory because the
backend runs four workers, and any of them may get the segment request.
They expire after two hours and are pruned on the next request.

## What it costs

- **The backend is in the segment path** for fragmented-MP4 broadcasts
  and for fragmented-MP4 live streams. Every segment the device watches
  is pulled through the server. MPEG-TS broadcasts and MPEG-TS live
  streams are still served straight from Twitch's CDN.
- **The proxy endpoints are public**, like `/getvod` and `/getlivestream`
  already are. A session token is handed out by `/getvod` or
  `/getlivestream`; it is a random 128 bit value, and the server only
  fetches from Twitch's CDN.
- **Disk is bounded** by the segment cache, not by the broadcast length.

---

## Recipe: proving it on a device

The trigger is a broadcast that Twitch stores as fragmented MP4. The same
channel has both kinds, so a broadcast from the same channel that
**fails** is the fixture — compare it with one from the same channel that
plays.

This is what was done on 2026-12-13, and it is what to repeat if the
fault comes back.

### 1. Find a fragmented-MP4 broadcast

Ask the backend for it and look at the playlist it hands back:

```bash
TOKEN=$(curl -s https://twoku-web.clstr.dev/apptoken \
  | python3 -c "import json,sys;print(json.load(sys.stdin)['access_token'])")

curl -s -X POST -H "Content-Type: application/json" \
  -d "{\"video_id\":\"<video-id>\",\"access_token\":\"$TOKEN\",\"resolution\":\"1080p60\"}" \
  https://twoku-web.clstr.dev/getvod \
  | python3 -c "
import json, sys
d = json.load(sys.stdin)['stream_data']['streams']['1080p60']
print('master:', d['master'])
"
```

A broadcast that needs the proxy comes back with a `master` that points
at `/vodproxy/`. One that does not comes back with a `master` on
`usher.ttvnw.net`.

### 2. Check the playlist and a segment from the outside

```bash
MASTER=$(curl -s -X POST -H "Content-Type: application/json" \
  -d "{\"video_id\":\"<video-id>\",\"access_token\":\"$TOKEN\",\"resolution\":\"1080p60\"}" \
  https://twoku-web.clstr.dev/getvod \
  | python3 -c "
import json, sys
print(json.load(sys.stdin)['stream_data']['streams']['1080p60']['master'])
")

curl -s --compressed "$MASTER" -o playlist.m3u8
grep -c '\.ts$' playlist.m3u8      # the segments, MPEG-TS
grep -c '\.mp4$' playlist.m3u8     # should be zero
grep -c 'EXT-X-MAP' playlist.m3u8   # should be zero
```

A segment should probe as MPEG-TS:

```bash
SEG=$(grep '\.ts$' playlist.m3u8 | head -1)
curl -s "https://twoku-web.clstr.dev/vodproxy/<token>/$SEG" -o segment.ts
ffprobe -v error -show_entries stream=codec_name,width,height \
  -of default=noprint_wrappers=1 segment.ts
```

**The timestamps of two segments have to run on from one to the next.**
That is what the player needs, and it is what the remux gets wrong if the
source's timestamps are not kept:

```bash
for SEG in $(grep '\.ts$' playlist.m3u8 | head -2); do
  curl -s "https://twoku-web.clstr.dev/vodproxy/<token>/$SEG" -o segment.ts
  ffprobe -v error -select_streams v:0 -show_entries packet=pts_time \
    -of csv=p=0 segment.ts | head -1
done
```

The second number has to be the larger one. A `1.400000` for every segment
means the timestamps were rebased onto zero, and the clock jumps backwards
at every segment boundary.

### 3. Play it on the device

Open the broadcast in the app. The console log should show the playback
beacon:

```
11-12 21:20:59.270 sdkl [beacon.signal] |VODStartInitiate ----------> TimeBase(...)
11-12 21:20:59.270 sdkl [beacon.signal] |VODStartComplete ----------> Duration(4530 ms)
```

**The beacon is the only reliable answer.** Roku calls every video a VOD,
live streams included, so its absence is the symptom of a video that
never started. There is no "the video failed" line — the player just
sits in `buffering`.

If the beacon does not appear, the remux is not the problem and the
triage in the main runbook applies.

### 4. Check that nothing else broke

- A **MPEG-TS** broadcast from the same channel still plays.
- An **MPEG-TS live stream** still plays, and is still served straight
  from Twitch's CDN — the backend log should show a `usher.ttvnw.net`
  master for it, not a `/vodproxy/` one.

### 5. The live stream case

The same recipe, with the live endpoint. A live channel that is stored as
fragmented MP4 comes back with a `master` that points at `/vodproxy/`,
and one that is MPEG-TS comes back with a `master` on
`usher.ttvnw.net`.

```bash
MASTER=$(curl -s -X POST -H "Content-Type: application/json" \
  -d "{\"twitch_channel\":\"<channel>\",\"access_token\":\"$TOKEN\",\"resolution\":\"720p60\"}" \
  https://twoku-web.clstr.dev/getlivestream \
  | python3 -c "
import json, sys
print(json.load(sys.stdin)['stream_data']['streams']['720p60']['master'])
")

curl -s --compressed "$MASTER" -o playlist.m3u8
grep -c '\.ts$' playlist.m3u8      # the segments, MPEG-TS
grep -c '\.mp4$' playlist.m3u8     # should be zero
grep -c 'EXT-X-MAP' playlist.m3u8   # should be zero
```

**The live playlist is a sliding window, so read it twice.** The
media-sequence number has moved on by the second read, and the segments
that have rolled out of the window are still fetchable — the player
reaches back for them:

```bash
grep 'MEDIA-SEQUENCE' playlist.m3u8
sleep 15
curl -s --compressed "$MASTER" -o playlist2.m3u8
grep 'MEDIA-SEQUENCE' playlist2.m3u8   # a different number
```

The segment from the first read is still served:

```bash
SEG=$(grep '\.ts$' playlist.m3u8 | head -1)
curl -s "https://twoku-web.clstr.dev/vodproxy/<token>/$SEG" -o segment.ts
ffprobe -v error -show_entries stream=codec_name,width,height \
  -of default=noprint_wrappers=1 segment.ts
```

Then play it on the device and look for the beacon, exactly as for a
broadcast.

**Finding a live channel that is fragmented MP4** — roughly a quarter of
the live channels are, but which ones changes with the broadcast, so ask
the backend about the channels that are live now and look at the `master`
it hands back:

```bash
curl -s -H "Client-Id: <client-id>" -H "Authorization: Bearer <token>" \
  "https://api.twitch.tv/helix/streams?first=50" \
  | python3 -c "
import json, sys
for s in json.load(sys.stdin)['data']:
    print(s['user_login'])
"
```

Feed each of those logins to `/getlivestream` and keep the ones whose
`master` points at `/vodproxy/` — those are the ones that exercise the
remux. A channel that is MPEG-TS comes back with a `master` on
`usher.ttvnw.net` and never touches the proxy.

### 6. Telling the two remuxes apart from the outside

The old remux rebases every segment onto its own zero, so every segment
of a stream starts at `1.400`. The new one keeps the source's
timestamps, so they run on from one to the next. Two segments of the
proxied playlist settle it — and it needs no device and no cluster
access:

```bash
MASTER=$(curl -s -X POST -H "Content-Type: application/json" \
  -d "{\"twitch_channel\":\"<channel>\",\"access_token\":\"$TOKEN\",\"resolution\":\"720p60\"}" \
  https://twoku-web.clstr.dev/getlivestream \
  | python3 -c "
import json, sys
print(json.load(sys.stdin)['stream_data']['streams']['720p60']['master'])
")

curl -s --compressed "$MASTER" -o playlist.m3u8
BASE=${MASTER%/index.m3u8}

for SEG in $(grep '\.ts$' playlist.m3u8 | head -2); do
  curl -s "$BASE/$SEG" -o segment.ts
  ffprobe -v error -select_streams v:0 -show_entries packet=pts_time \
    -of csv=p=0 segment.ts | head -1 | tr -d ','
done
```

| the first number | the second | what it is |
|---|---|---|
| `1.400000` | `1.400000` | the old remux — the deployment does not have the fixes |
| a large number | a larger one | the new remux — the deployment has the fixes |

**A channel has to be found that is stored as fragmented MP4** for this
to mean anything. Twitch chooses the container per channel and can change
it between broadcasts, so a channel that is MPEG-TS today may be
fragmented MP4 tomorrow — and a channel that is MPEG-TS is served
straight from Twitch's CDN, with no `/vodproxy/` master and no segments
to compare.

### What was seen

On 2026-12-13, a 7.7 hour broadcast stored as fragmented MP4 was
opened on the device. The console showed the proxied playlist URL and
then the beacon:

```
GetPreviousLiveStreamVideo > Stream Quality Url
https://twoku-web.clstr.dev/vodproxy/<token>/index.m3u8
12-13 21:28:41.937 sdkl [beacon.signal] |VODStartInitiate ----------> TimeBase(357772 ms)
12-13 21:28:41.937 sdkl [beacon.signal] |VODStartComplete ----------> Duration(6955 ms)
```

The proxied playlist listed 2775 `.ts` segments with no `.mp4`
references and no `EXT-X-MAP`. The first segment and the one twelve
hundred segments in were both MPEG-TS, 1920x1080 h264 with aac — so the
whole broadcast is reachable, not just the start of it.

An MPEG-TS broadcast from the same channel played at the same time,
straight from Twitch's CDN.

On 2026-12-16, the live case was found and fixed the same way. A live
channel that Twitch stores as fragmented MP4 did not start on the device:
the console showed `still buffering after 20 seconds` and then
`playback error: -5 - malformed data`, and no playback beacon. The
backend was handing the device the master playlist, and every variant in
it was fragmented MP4. After the change, the same channel came back
with a `/vodproxy/` master, the proxied playlist listed `.ts` segments
with no `EXT-X-MAP` and no `.mp4` references, and the segments probed as
MPEG-TS, 1280x720 h264 with aac.

On 2026-12-18, the live remux was played on the device for the first
time and it stalled: the beacon fired and then the player reported
`playback error: -5 - malformed data`, and over ECP it was in
`state="buffer"` with the position and the media sequence both stuck.
The backend log had no `Remux failed` line from that window, so the
segments were all fetched and remuxed — which left the timestamps, and
the two faults described above. Both are fixed, and the remux now
carries the source's timestamps the way Twitch's own MPEG-TS does.

On 2026-12-18, the live remux was played on the device with both fixes
in place. The deployment does not have them yet, so the device was pointed
at a local copy of the backend running the new code — a small front door
that forwarded the two endpoints that need the Twitch client secret
(`/apptoken`, `/refresh`) to the deployment and served everything else
from the local copy. The live channel stored as fragmented MP4 played:
the beacon fired, the player stayed in `state="play"` with
`error="false"`, the position and the media sequence both moved on for
as long as it was watched, and the console had no playback error in it.

**The deployment had still not played it** — that was the outstanding item
at the top of this file.

On 2026-12-19 the deployment was checked again from the outside and it
still served the old remux: every segment of a live fragmented-MP4
playlist started at `1.400`. The cause was the deployment, not the code —
it runs the image `:latest`, and `:latest` is only written by a release
build, so the fixes are not in it until they are tagged and released.
`backend/DEPLOYMENT-NOTES.md` has the steps.

On 2026-12-19 the deployment was tagged, released and restarted, and the
live remux was then played **through the deployment** on a Streaming Stick
4K. A live channel stored as fragmented MP4 was opened in the app; the
console showed the proxied playlist URL —

```
Stream Quality Url
https://twoku-web.clstr.dev/vodproxy/<token>/index.m3u8
```

— and the playback beacon:

```
12-19 23:21:25.258 sdkl [beacon.signal] |VODStartInitiate ----------> TimeBase(449086 ms)
12-19 23:21:25.258 sdkl [beacon.signal] |VODStartComplete ----------> Duration(3844 ms)
```

The player stayed in `state="play"` with `error="false"` and the position
moved on at the rate of real time for as long as it was watched
(`29616 ms` → `39221 ms` → `49250 ms` → `59333 ms` → `69376 ms` →
`79433 ms`, ten seconds apart), and the console had no playback error in
it. The backend logged the live playlist being re-read and every segment
being served:

```
Proxy playlist for <token> (live): 14 segments
Proxy segment <name> for <token>: 1993552 bytes
```

The segments the device pulled from the proxy carried the source's
timestamps and ran on from one to the next — `15582.044`, `15584.044`,
`15586.044`, `15588.044` for four consecutive segments, two seconds
apart. Before the fix every one of them started at `1.400`.

---

## Cheat sheet

| | |
|---|---|
| the module | `backend/authhandler/proxy.py` |
| the routes | `GET /vodproxy/<token>/index.m3u8`, `GET /vodproxy/<token>/<segment>.ts` |
| the sessions | the `VODProxySession` table, the `live` flag tells the two apart |
| the detection | the media playlist has an `EXT-X-MAP` |
| the old remux | every segment starts at `1.400` |
| the new remux | the segments carry the source's timestamps and run on |
| the backend log | `Remuxing fragmented-MP4 rendition <quality> for <token>` |
| the backend log | `Proxy segment <name> for <token>: <bytes> bytes` |
| the device log | the `VODStartInitiate` beacon |
| getting the fix deployed | tag the commit, push the tag, restart the pod |

The Roku debugging documentation is at
<https://developer.roku.com/dev/docs/debugging>.
