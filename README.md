# Twoku

An unofficial Twitch client for Roku, and the backend it talks to.

Twoku is a native Roku application written in BrightScript on the SceneGraph
framework. It browses live channels and categories, searches, shows followed
streamers, plays live streams and VODs, and renders Twitch chat.

| Directory | What it is | Stack |
|---|---|---|
| [`roku/`](roku/) | The Roku application. The deliverable — this is what ships to the device. | BrightScript / SceneGraph |
| [`backend/`](backend/) | The companion service. Holds the Twitch client secret, brokers OAuth, and resolves playback URLs. | Django / gunicorn |

The two halves are one product, so they live in one repository.

## Installing the app

This build is **not published as a Roku channel**, so there is no channel-store
listing and no access code — it can only be installed by sideloading the
release zip onto a Roku in developer mode. See
[`roku/README.md`](roku/README.md#how-to-install) for the steps.

## How the halves talk

The Roku app never receives the Twitch client secret. Everything that needs
it goes through the backend, which is deployed at `https://twoku-web.clstr.dev/`.

| Endpoint | Method | Purpose |
|---|---|---|
| `/apptoken` | GET | App client id + bearer token. Avoids shipping the client secret on the device. |
| `/register` | GET | Begins the device-code login. Returns a short user code as plain text. |
| `/unregister` | POST | Polls the device-code grant for tokens. *(The name is historical — it is the token-exchange step.)* |
| `/refresh` | POST | Exchanges a refresh token for a new access token. |
| `/getlivestream` | POST | `{twitch_channel, access_token, resolution}` → playback URL for a live stream. `404` when the channel is offline. |
| `/getvod` | POST | `{video_id, access_token, resolution}` → playback URL for a VOD. `404` when the broadcast is gone. |
| `/vodproxy/<token>/index.m3u8` | GET | The MPEG-TS playlist for a broadcast or live stream that Twitch stores as fragmented MP4, which the Roku player will not start. |
| `/vodproxy/<token>/<segment>.ts` | GET | One segment of that playlist, remuxed to MPEG-TS. |

The backend resolves playback URLs by shelling out to `streamlink`, so the
device receives a master playlist URL and nothing more — unless the stream
is fragmented MP4, which the Roku player refuses to start. Those are
remuxed to MPEG-TS and served from `/vodproxy/` instead.

Everything else — Helix browsing, search, followed channels, chat badges —
is fetched **directly from Twitch by the Roku app**, using the token it holds.

## Working on the Roku app

There is no build system, no test framework and no linter. The repository *is*
the deployable artifact. To change the app, sideload it and walk the affected
screen on a device.

```bash
cd roku
./package.sh            # writes roku/twoku.zip
```

Then sideload it — this needs the Roku in
[developer mode](https://blog.roku.com/developer/developer-setup-guide), the
same as installing a release:

```bash
curl --digest -u rokudev:<password> \
     -F mysubmit=Install -F archive=@roku/twoku.zip \
     http://<device-ip>/plugin_install
```

Or use the BrightScript VS Code extension's launch task, which pushes the
current tree straight to the device.

Check that the source still compiles before you sideload — the device only
reports `Install Failure: Compilation Failed.` with no line number:

```bash
npx --yes -p brighterscript@latest bsc \
    --root-dir roku --create-package false --copy-to-staging false \
    --diagnostic-level error
```

**Read [`roku/AGENTS.md`](roku/AGENTS.md) before touching the Roku code.** It is
the canonical architecture reference: scene graph layout, the `Get*` Task-node
contract, the shared helpers under `roku/components/common/`, global and
registry state, and a list of known gaps that are documented but deliberately
unfixed.

## Working on the backend

```bash
cd backend
python -m venv .venv
.venv/bin/pip install -r requirements.txt

export TWITCH_CLIENT_ID=...      # required for the token endpoints
export TWITCH_CLIENT_SECRET=...  # required for the token endpoints

.venv/bin/python manage.py migrate
.venv/bin/python manage.py runserver
```

The service listens on port 8080 in production (`gunicorn`), and
`backend/Dockerfile` builds that image.

## Continuous integration

[`.github/workflows/release.yml`](.github/workflows/release.yml) builds both
halves and publishes them. It runs on a version tag (`v1.2.3` or
`release-1.2.3`) or on manual dispatch.

- **Backend** — the Docker image is built from `backend/Dockerfile` and pushed
  to GitHub Container Registry as `ghcr.io/<owner>/<repo>/backend`, tagged with
  the version, the commit SHA, and `latest` for non-prereleases. The image is
  smoke-tested (Django system check, then the device page is fetched from a
  running container) *before* it is pushed, so a broken image never reaches
  the registry.
- **Frontend** — the Roku app is compile-checked with `bsc`, packaged into
  `twoku-<version>.zip`, and attached to a GitHub Release. The manifest's
  `build_version` is set to the workflow run number, so every release is
  installable over the previous one.

The release only publishes once both jobs succeed, so a download link never
points at a release whose backend image failed to build.

### Setup

- The repository must be on GitHub for the workflow to run.
- After the first image push, make the `backend` package **public** in the
  repository's **Packages** settings — GitHub Container Registry defaults to
  private.
- Set the repository variable `ROKU_BASE_URL` to point the packaged app at
  your backend. When it is unset the app is built against the default
  deployment.

### Releases are unsigned

The published zip is not signed, so installing it requires the Roku to be in
[developer mode](https://blog.roku.com/developer/developer-setup-guide). There
is no signed, channel-store version of this build. See
[`roku/README.md`](roku/README.md#how-to-install) for the install steps.

## Self-hosting

Both halves are configured through the environment, so the same sources serve
any deployment.

**1. The backend.** It is a container image configured entirely through
environment variables.

```bash
cd backend
cp .env.example .env      # then fill it in
docker compose up -d
```

You need `DJANGO_BASE_URL` (the address your backend is reached at),
`TWITCH_CLIENT_ID` and `TWITCH_CLIENT_SECRET` (from a Twitch application you
register at <https://dev.twitch.tv/console/apps>), and `DJANGO_SECRET_KEY`.
See [`backend/README.md`](backend/README.md) for the full list.

**2. The Roku app.** The app reads the backend address from an `env` file at
the root of the package. Edit it, rebuild, and sideload:

```bash
cd roku
cp env.example env
$EDITOR env               # set BASE-URL to your backend's address
./package.sh              # writes roku/twoku.zip
```

Then sideload the zip as described above.

**The two must agree** — `DJANGO_BASE_URL` in the backend and `BASE-URL` in
the Roku app's `env` file have to be the same address.

Note that the URL is baked into the Roku package, so changing it means
rebuilding and re-sideloading the app.

## Known issues

[`roku/.known_issues/`](roku/.known_issues/) holds the defects that are fixed
but **not yet verified on a device**, plus open questions that need a
particular account, device state or moment in time. `roku/AGENTS.md` lists the
defects themselves; that folder is the other half — how to prove a fix works
when the defect cannot be reproduced on demand.

## License

MIT. See [LICENSE](LICENSE).

## Credits

Twoku for Roku began as a community project. See
[`roku/README.md`](roku/README.md) for the original README, the Discord
invite, and the donation link.
