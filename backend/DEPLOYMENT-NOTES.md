# Deployment notes — the things that are not in the application

These are properties of how the backend is **deployed**, not of what it
does. None of them can be fixed in the code, and none of them is a
documented API of the service, so they are recorded here rather than
fixed.

## Status

- **Open:** all three.
- **Last reviewed:** 2026-11-25.

---

## 1. The Twitch client secret is in the deployment spec in the clear

The deployment sets the Twitch client secret and the Django signing key
as plain environment variables. Anything that can read the deployment
can read them:

```bash
kubectl -n twoku-webapp get deploy twoku-webapp -o yaml
kubectl -n twoku-webapp describe deploy twoku-webapp
```

The secret is the Twitch application's own, so it is not a credential
this service invented — but it is the credential that lets anyone mint an
app token and use the application's identity, and it should not be
readable by anything that is not the deployment controller.

**What it would take.** A `Secret` holding the two values, referenced from
the deployment with `secretKeyRef`. The deployment controller resolves
the reference, and the values stop appearing in the deployment spec.

**The other half of it is rotation.** A secret that has been readable in
a deployment spec should be treated as exposed, and rotated once it is
moved. Both the Twitch secret and the Django signing key would need
new values; the Django one invalidates sessions when it changes.

## 2. The database is on the container's own filesystem

The backend keeps its state in SQLite, and the file lives inside the
container. The deployment does not mount a volume for it, so the data
goes when the pod is replaced.

What that costs in practice: the device codes are the state that
matters. A login that is in flight when the pod is replaced loses its
code, and the device's poll for the token comes back "Device not found"
and the app waits forever for a token that is never going to arrive.

`docker-compose.yml` already mounts a volume and points
`DJANGO_DATABASE_PATH` at it, so the compose deployment is fine. The
Kubernetes deployment is the one that is not.

**What it would take.** A `PersistentVolumeClaim` mounted at the path
`DJANGO_DATABASE_PATH` points at, and `DJANGO_DATABASE_PATH` set to a
path inside it. The entrypoint runs `migrate` at startup, so the schema
follows.

## 3. The application token and the refresh token used to be logged in full

This one is fixed in the code, and is recorded here because the
**deployment** has to keep the switch off.

The backend used to write the access token, the refresh token and the
signed playback URLs into its log, in full. Anyone with read access to
the container logs had a working token.

They are redacted now, and `LOG_SENSITIVE_DATA` turns the raw values
back on for debugging:

| | |
|---|---|
| the setting | `LOG_SENSITIVE_DATA`, off unless it is asked for |
| what it controls | the access token, the refresh token, the device code, and the query string of the playback URL |
| where it lives | `backend/twitchauth/settings.py` |

**The deployment must not set it.** It is off by default and nothing
turns it on, but it is the one switch that undoes the redaction, so it
is worth knowing that it exists.

---

## Why these are not fixed here

They are all deployment decisions — a secret reference, a volume, an
environment variable — and they are made outside this repository. The
compose deployment already does the first two the right way.

The one that is worth acting on first is the secret: it is the only one
that is readable by anything with cluster access, and rotating it is
cheap while the service is small.

## Cheat sheet

| | |
|---|---|
| the namespace | `twoku-webapp` |
| the deployment | `twoku-webapp` |
| the settings | `DJANGO_BASE_URL`, `DJANGO_SECRET_KEY`, `TWITCH_CLIENT_ID`, `TWITCH_CLIENT_SECRET`, `DJANGO_LOG_LEVEL`, `LOG_SENSITIVE_DATA` |
| the compose deployment | `backend/docker-compose.yml` — mounts the volume and sets `DJANGO_DATABASE_PATH` |
| reading the deployment | `kubectl -n twoku-webapp get deploy twoku-webapp -o yaml` |
