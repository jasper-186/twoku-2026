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
- **Not yet verified on device:** 2026-12-16 — the live remux has been
  checked from the outside (the proxied playlist lists `.ts` segments
  with no `EXT-X-MAP`, and the segments probe as MPEG-TS), but it has
  not yet been played on a device. The recipe below is how to do that.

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
- The segment URL of every segment that has been seen is kept by name.
  The player reaches back a segment or two behind the window, and the
  segment it wants has already rolled out of it.
- The source playlist is re-read when it is asked for, at most once a
  second. The segment URLs are stable for a given media-sequence
  number, so a cached segment is still the same segment.

`#EXT-X-TWITCH-PREFETCH` lines are dropped: they point at segments that
are not in the window yet, and straight at Twitch's CDN in fragmented
MP4, which is the container the player will not take.

The `live` flag on the session is what tells the proxy which of the two
it is dealing with. It is on the `VODProxySession` row, so any worker
can serve the segments.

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

**This has not yet been played on a device** — that is the outstanding
item at the top of this file.

---

## Cheat sheet

| | |
|---|---|
| the module | `backend/authhandler/proxy.py` |
| the routes | `GET /vodproxy/<token>/index.m3u8`, `GET /vodproxy/<token>/<segment>.ts` |
| the sessions | the `VODProxySession` table, the `live` flag tells the two apart |
| the detection | the media playlist has an `EXT-X-MAP` |
| the backend log | `Remuxing fragmented-MP4 rendition <quality> for <token>` |
| the device log | the `VODStartInitiate` beacon |

The Roku debugging documentation is at
<https://developer.roku.com/dev/docs/debugging>.
