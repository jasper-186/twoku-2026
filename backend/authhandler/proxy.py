"""Serve Twitch broadcasts that are stored as fragmented MP4.

The Roku's HLS player will not start a fragmented-MP4 stream, and Twitch
stores some broadcasts in that format and others as MPEG-TS - the choice is
per broadcast, and every rendition of a fragmented-MP4 broadcast is
fragmented MP4. There is no parameter that asks for the other container.

So the segments are remuxed to MPEG-TS as they are requested. That keeps
the device on a format it plays, without holding a whole broadcast on disk
or in memory: a ten second segment takes about a tenth of a second to
remux.

The segments are plain CDN files, so nothing here needs the viewer's
credentials.
"""

import logging
import re
import subprocess
import time
import uuid
from collections import OrderedDict
from urllib.parse import urljoin

import requests
from django.conf import settings
from django.utils import timezone

from .models import VODProxySession

logger = logging.getLogger(__name__)

# A remuxed segment is around ten megabytes, so a small window covers the
# player looking ahead without holding much on disk.
CACHE_SEGMENTS = 24

# How long a live playlist is trusted before it is read again. A live
# playlist is a sliding window, so it has to keep up with the broadcast,
# but the player asks for it several times a second.
LIVE_PLAYLIST_TTL = 1.0

# How many segments are remembered by name. A live playlist lists about a
# dozen, and the player reaches back a few segments behind the window, so
# this is a comfortable margin. It is a bound because a live stream runs
# for hours and every segment it passes through would otherwise be kept
# for the life of the session.
KNOWN_SEGMENTS = 200

# How many remuxers are kept per worker. A session lasts two hours and
# the remuxer holds a live playlist, so they cannot be kept forever.
REMUXERS = 64

# Only the Twitch CDN is fetched through this path.
ALLOWED_HOSTS = (
    'usher.ttvnw.net',
    'vod-secure.twitch.tv',
    'playlist.ttvnw.net',
)

FETCH_TIMEOUT = 30

# How long a proxy session stays usable.
SESSION_TTL_MINUTES = 120

# The remuxer is cached per worker. The session row is what makes the
# proxy visible to all of them; this is only a cache.
#
# It is bounded, because a live session is created every time somebody
# opens a live stream, and each one holds a playlist and a segment cache.
_REMUXERS = OrderedDict()


def is_allowed_source(url):
    """True for a URL this proxy is willing to fetch."""
    if not url or not url.startswith('https://'):
        return False
    host = url.split('://', 1)[1].split('/', 1)[0].split(':')[0].lower()
    if host in ALLOWED_HOSTS:
        return True
    # The CDN hosts are numbered per cluster, so match the suffix.
    return host.endswith('.cloudfront.net') or host.endswith('.ttvnw.net')


def is_fragmented_mp4(playlist_url):
    """True when the playlist is fragmented MP4 rather than MPEG-TS."""
    if not playlist_url or not is_allowed_source(playlist_url):
        return False
    try:
        response = requests.get(playlist_url, timeout=FETCH_TIMEOUT)
        response.raise_for_status()
    except Exception as e:
        logger.warning(f"Could not read the playlist {playlist_url}: {str(e)}")
        return False
    return '#EXT-X-MAP' in response.text


def quality_height(name):
    """The height out of a quality name: 1080p60 -> 1080."""
    digits = ''
    for char in name:
        if not char.isdigit():
            break
        digits += char
    return int(digits) if digits else 0


def match_quality(streams, resolution):
    """The stream key that matches a requested quality.

    Twitch names its renditions by their real frame rate - 480p30, 360p30 -
    while the app asks for 480p and 360p, so the closest match by height
    is used.
    """
    if resolution in streams:
        return resolution
    wanted = quality_height(resolution)
    candidates = [
        name for name in streams
        if name not in ('best', 'worst', 'audio_only')
        and 'portrait' not in name
        and quality_height(name) == wanted
    ]
    if candidates:
        for name in candidates:
            if name.startswith(resolution):
                return name
        return sorted(candidates)[0]
    return 'best' if 'best' in streams else None


def normalize_quality(stream_data, resolution):
    """Make sure the requested quality is in the list the app looks in.

    The app asks for a quality by its own name - 480p, 360p - and Twitch
    calls the same rendition 480p30, 360p30. The app's name is added as an
    alias so the lookup always finds something.
    """
    streams = stream_data.get('streams', {})
    if not streams:
        return None
    name = match_quality(streams, resolution)
    if name is None:
        return None
    if name != resolution:
        streams[resolution] = streams[name]
    return name


def segment_name(url_or_name):
    """The name a segment is served under.

    A live segment is a full CDN URL, so the name has to be something that
    is safe in a URL path and stable for the same segment. The last path
    segment carries a content hash, so it is the same for the same segment
    every time the playlist is read.
    """
    name = url_or_name.split('?', 1)[0].rstrip('/').rsplit('/', 1)[-1]
    if name.endswith('.mp4'):
        name = name[:-4]
    return name + '.ts'


class SegmentRemuxer:
    """Remuxes the segments of one fragmented-MP4 rendition into MPEG-TS.

    A broadcast is a fixed playlist, but a live stream is a sliding window:
    the playlist the CDN serves moves on as the broadcast goes. So the
    source playlist is re-read when it is asked for, and the segments it
    lists are remembered by name.
    """

    def __init__(self, source_playlist_url, live=False):
        self.source_url = source_playlist_url
        self.live = live
        self.base_url = source_playlist_url.rsplit('/', 1)[0] + '/'
        self.segments = []
        self.segment_urls = {}
        self.known_segments = OrderedDict()
        self.cache = OrderedDict()
        self.init_url = None
        self.read_at = 0
        self.playlist = self._read_playlist()
        self.read_at = time.monotonic()

    def _read_playlist(self):
        response = requests.get(self.source_url, timeout=FETCH_TIMEOUT)
        response.raise_for_status()
        text = response.text

        segments = []
        segment_urls = {}
        duration = None
        init_url = None
        for line in text.splitlines():
            line = line.strip()
            if not line:
                continue
            if line.startswith('#EXTINF:'):
                duration = line.split(':', 1)[1].split(',')[0]
            elif line.startswith('#EXT-X-MAP:'):
                # The init segment. A live stream points at it with a URL
                # of its own; a broadcast names it relative to the playlist.
                match = re.search(r'URI="([^"]+)"', line)
                if match:
                    init_url = self._absolute(match.group(1))
            elif not line.startswith('#'):
                segments.append((duration, line))
                segment_urls[segment_name(line)] = self._absolute(line)

        self.segments = segments
        self.segment_urls = segment_urls
        # A live playlist is a sliding window, so a segment that was in it
        # a moment ago is not in it now. The URL of every segment that has
        # been seen is kept, because the player asks for one that has just
        # rolled out of the window as it reaches for the one before it.
        #
        # A broadcast has thousands of segments and the player seeks back
        # into them, so a broadcast keeps them all - the bound only
        # applies to a live stream, where the window moves on.
        for name, url in segment_urls.items():
            self.known_segments[name] = url
            if self.live:
                # Oldest first, so the segment that has been out of the
                # window the longest is the one that goes.
                self.known_segments.move_to_end(name)
        if self.live:
            while len(self.known_segments) > KNOWN_SEGMENTS:
                self.known_segments.popitem(last=False)
        self.init_url = init_url
        return text

    def _absolute(self, url):
        """A segment URL, resolved against the playlist it was listed in."""
        if url.startswith('http://') or url.startswith('https://'):
            return url
        return urljoin(self.base_url, url)

    def _refresh_if_live(self):
        """Re-read a live playlist so the window keeps up with the broadcast.

        A live playlist is only valid for the moment it was read - the
        segments it names roll out of the window as the broadcast goes on.
        It is re-read when it has gone stale, but not more than once a
        second, because the player asks for it repeatedly.
        """
        if not self.live:
            return
        now = time.monotonic()
        if now - self.read_at < LIVE_PLAYLIST_TTL:
            return
        try:
            self.playlist = self._read_playlist()
            self.read_at = now
        except Exception as e:
            logger.warning(f"Could not refresh the live playlist {self.source_url}: {str(e)}")

    def ts_playlist(self):
        """The source playlist as MPEG-TS.

        The fragmented-MP4 init segment is dropped - MPEG-TS carries what
        the player needs in the segment itself - and the segment names
        become .ts.
        """
        self._refresh_if_live()
        out = [
            '#EXTM3U',
            '#EXT-X-VERSION:3',
        ]
        for line in self.playlist.splitlines():
            line = line.strip()
            if not line:
                continue
            if line.startswith('#EXT-X-MAP'):
                continue
            if line.startswith('#EXT-X-VERSION'):
                continue
            if line.startswith('#EXT-X-TWITCH-PREFETCH'):
                # A hint at segments that are not in the window yet. They
                # point straight at Twitch's CDN, and they are fragmented
                # MP4, which is the container the player will not take.
                continue
            if line == '#EXTM3U':
                continue
            if line.startswith('#'):
                out.append(line)
                continue
            out.append(segment_name(line))
        return '\n'.join(out) + '\n'

    def segment(self, name):
        """One segment, remuxed to MPEG-TS."""
        if name in self.cache:
            self.cache.move_to_end(name)
            return self.cache[name]

        media_url = self.known_segments.get(name)
        if media_url is None:
            # A segment that has not been seen yet. Read the playlist again
            # in case it has just come into the window.
            self._read_playlist()
            media_url = self.known_segments.get(name)
        if media_url is None:
            raise RuntimeError('Unknown segment: ' + name)

        init_url = self.init_url or (self.base_url + 'init-0.mp4')
        init = requests.get(init_url, timeout=FETCH_TIMEOUT).content
        media = requests.get(media_url, timeout=FETCH_TIMEOUT).content

        result = subprocess.run(
            [
                'ffmpeg', '-hide_banner', '-loglevel', 'error',
                '-i', 'pipe:0', '-c', 'copy', '-f', 'mpegts', 'pipe:1',
            ],
            input=init + media,
            capture_output=True,
        )
        if result.returncode != 0:
            raise RuntimeError(
                'Remux failed: ' + result.stderr.decode('utf-8', 'replace')
            )

        data = result.stdout
        self.cache[name] = data
        while len(self.cache) > CACHE_SEGMENTS:
            self.cache.popitem(last=False)
        return data


def build_master(variant_line, media_playlist_url):
    """A one-variant master playlist pointing at the proxied playlist.

    The variant line is copied from the source master so the bandwidth,
    codecs and resolution stay exact.
    """
    return '\n'.join([
        '#EXTM3U',
        variant_line,
        media_playlist_url,
        '',
    ])


def find_variant_line(source_master_url, media_playlist_url):
    """The #EXT-X-STREAM-INF line in the source master for this rendition."""
    fallback = '#EXT-X-STREAM-INF:BANDWIDTH=8000000,CODECS="avc1.4D402A,mp4a.40.2",RESOLUTION=1920x1080'
    if not source_master_url or not is_allowed_source(source_master_url):
        return fallback
    try:
        response = requests.get(source_master_url, timeout=FETCH_TIMEOUT)
        response.raise_for_status()
    except Exception as e:
        logger.warning(f"Could not read the master {source_master_url}: {str(e)}")
        return fallback

    lines = response.text.splitlines()
    for index, line in enumerate(lines):
        if not line.startswith('#EXT-X-STREAM-INF'):
            continue
        if index + 1 < len(lines) and lines[index + 1].strip() == media_playlist_url.strip():
            return line.strip()
    return fallback


def remuxer_for(token, source_url, live=False):
    """The remuxer for a session, cached per worker."""
    remuxer = _REMUXERS.get(token)
    if remuxer is None or remuxer.source_url != source_url:
        remuxer = SegmentRemuxer(source_url, live=live)
        _REMUXERS[token] = remuxer
        while len(_REMUXERS) > REMUXERS:
            _REMUXERS.pop(next(iter(_REMUXERS)))
    return remuxer


def get_session(token):
    """The session for a token, or None if it is unknown or too old."""
    try:
        session = VODProxySession.objects.get(token=token)
    except VODProxySession.DoesNotExist:
        return None
    if session.created_at < timezone.now() - timezone.timedelta(minutes=SESSION_TTL_MINUTES):
        return None
    return session


def prune_sessions():
    """Drop the sessions nobody is using any more."""
    VODProxySession.objects.filter(
        created_at__lt=timezone.now() - timezone.timedelta(minutes=SESSION_TTL_MINUTES)
    ).delete()


def proxy_if_fragmented(stream_data, quality, base_url, live=False):
    """Point a fragmented-MP4 rendition at the remuxing proxy.

    The device is handed the proxied media playlist rather than a master
    playlist: it takes one URL and plays it, where a master playlist would
    have to be resolved first.

    Returns the session token when the rendition was replaced.
    """
    streams = stream_data.get('streams', {})
    entry = streams.get(quality)
    if not entry:
        return None
    media_url = entry.get('url')
    if not media_url or not is_fragmented_mp4(media_url):
        return None

    token = uuid.uuid4().hex
    session = VODProxySession.objects.create(
        token=token, source_url=media_url, live=live
    )
    playlist_url = '%s/vodproxy/%s/index.m3u8' % (base_url.rstrip('/'), session.token)
    entry['master'] = playlist_url
    logger.info(f"Remuxing fragmented-MP4 rendition {quality} for {session.token}")
    return session.token
