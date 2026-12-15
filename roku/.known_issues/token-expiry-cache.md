# Token expiry cache — what the Global node will and will not do

## Status

- **Deferred:** 2026-11-14
- **State:** **done and checked on device** 2026-12-15. The optimisation is
  in the tree and working: a browse of the stream list no longer spends
  two round trips to `id.twitch.tv` before the Helix request goes out.
- **Trigger:** every browse of the stream list used to spend **two round
  trips to `id.twitch.tv` before the Helix request went out** — one to
  validate the user token and one to validate the app token. The list
  therefore appeared two round trips late. This was visible in the console
  log as a `Validating token:` line every time the stream list was loaded.

The device the measurements below were taken on:

| | |
|---|---|
| Model | Streaming Stick 4K (3820R2) |
| OS | 16.0.4 |
| Address | **recheck**; DHCP may have moved it |
| Dev password | **HTTP Digest** auth — plain `-u` does not work |

---

## What the optimisation is

Twitch already says how long a token is good for. `GET
https://id.twitch.tv/oauth2/validate` answers with an `expires_in`, and
`POST /refresh` does too. So there is no need to ask "is this token still
good?" before every request — ask once, remember the answer, and only ask
again when the answer is about to expire.

Measured on device, from the validate responses in the console log:

| Token | `expires_in` | Where it comes from |
|---|---|---|
| app token | ~5,000,000 s (about two months) | `GET /apptoken`, fetched fresh at **every** app start by `GetToken` |
| user token | ~15,000 s (about four hours) | the device-code login, then `POST /refresh` |

The app token is the expensive one to keep checking: it is good for two
months and is refetched at every start, so validating it before every
browse is pure waste.

What the cache saves:

| | before | after |
|---|---|---|
| first browse of a session | 2 requests | 1 (the user token) |
| every later browse | 2 requests | 0 |
| first browse after a restart | 2 requests | 0 |
| browse latency | +2 round trips | +0 round trips |

**Measured on device, 2026-12-15**: 18 browse-list loads, 18 stream items
rendered, **0 token validations**, 0 runtime errors, 0 debugger breaks.

The user token's expiry lives in the registry as
`LoggedInUserData.UserTokenExpiresAt`, next to the token itself, so it
survives a restart and the first browse of a session costs nothing either.

The app token's expiry does **not** need to persist — the app token is
refetched at every start, so its expiry is only useful within a session.

---

## How it is built

- `validateToken` returns the parsed response instead of `true`, so the
  caller can read `expires_in`.
- The expiry is remembered in `m.global` (as a string) and, for the user
  token, in the registry as `LoggedInUserData.UserTokenExpiresAt`.
- `refreshToken()` trusts the remembered expiry. `refreshToken(true)`
  does not — a caller that has just been given a **401** must not trust
  it, because the token could have been revoked while the expiry still
  said it was good.
- The app token's expiry comes from the `/apptoken` response, so it is
  never validated at all.
- The expiry is read back out of the registry **inside**
  `refreshUserToken`, not in `MainScene.init`. The tasks start before
  `MainScene.init` runs, so by the time it got there the token might
  already have been replaced by a refresh — and then the expiry that goes
  with it would be missed.

---

## The four traps in it

This is what it took to get the optimisation onto the device. Each one
stopped the app, or made the cache quietly wrong.

### 1. `roTimespan` is not a clock

`roTimespan` counts from its **Mark point**, which is set to the current
time when the object is created. So `TotalSeconds()` on a fresh one is the
time since it was made, not the time of day — it answers **0**, not the
epoch time.

```brightscript
now = CreateObject("roTimeSpan")
? now.TotalSeconds()          ' 0 - not the time of day
```

`roDateTime` is the clock:

```brightscript
? CreateObject("roDateTime").AsSeconds()   ' 1797337615 - the epoch time
```

(The repo already knew this — `common/Format.brs` uses `roDateTime` for
`secondsSinceISO8601`.)

Note that the method is `TotalSeconds()`, **not** `GetTotalSeconds()` —
the latter does not exist, and calling it stops the script with "Member
function not found in BrightScript Component or interface".

### 2. `Str()` turns a big number into scientific notation

```brightscript
? Str(1797337615)      ' 1.797338e+09 - not a number any more
? StrI(1797337615)     ' 1797337615
```

`StrI` is the one to use. `Str` would have written `1.797341e+09` into
the registry, and `Val` would have read it back as a Float.

### 3. `Val()` is a Float, and cannot hold an epoch time exactly

`Val("1797337615")` comes back as `1.79734e+09` — a Float, which is out
by a second or two at that magnitude. `StrToI` gives the whole number
back:

```brightscript
? StrToI("1797337615")   ' 1797337615 - exact
```

`StrI` puts a space in front of a positive number (`" 1797337615"`), so
the string is trimmed before it is stored and before it is read back.
`Trim` is a **String method** — `"...".Trim()` — not a global function.

### 4. The Global node creates fields but does not replace them

This is the trap the whole thing was rolled back over. `m.global` is the
**Global node** (`ifGlobal`), not an `roSGNode`:

| Method | On the Global node? | Note |
|---|---|---|
| `hasField(name)` | **yes** | returns `false` for a field that is not there — confirmed on device: `? m.global.hasField("probeField")` answered `false` |
| `addFields({key: value})` | **yes** | the existing code already uses it (`m.global.addFields({userToken: userToken})`) |
| `getField(name)` | yes | the existing code reads `m.global.userToken` before `MainScene.init` has created it, and gets `invalid` without complaint |
| `setField(name, value)` | **yes** | the existing code already uses it (`m.global.setField("userToken", access_token)`) |
| `addField(name, type, notify)` | **NO** | this is an `roSGNode` method. Calling it on the Global node is what produced the error above. |

**Probed on device**, the two rules that matter:

- `addFields` **creates** a field that is not there, with the type taken
  from the value — and **does not replace** one that already is. The value
  stayed the old one after a second `addFields` on the same key.
- `setField` **replaces** a field that is there, and **only warns** about
  one that is not: the write is dropped and the script carries on.

So the two are used together — **create with `addFields`, then always
`setField`**:

```brightscript
sub setUserTokenExpiry(value as String)
    if m.global.hasField("userTokenExpiresAt")
        m.global.setField("userTokenExpiresAt", value)
    else
        m.global.addFields({ "userTokenExpiresAt": value })
    end if
end sub
```

Every operation in that is one the device has now confirmed. The field
names are spelled out rather than passed in, because the associative
array that `addFields` takes needs a literal key — a computed key works
too, but a literal is easier to read.

### And the trap underneath it: the tasks start first

`MainScene.xml` has `HomeScene`, `CategoryScene` and the rest as
**children**, so their `init()` runs **before** `MainScene.init`.
`HomeScene.init` starts `GetStreams`, whose task calls `refreshToken()` —
so the token code runs before `MainScene.init` has created anything on the
global node.

That is why "create the fields in `MainScene.init`" is not good enough:
by the time `MainScene.init` runs, a task may already have tried to write
to them. The fields have to be created **on demand**, at the point of use.

The same applies to `m.global.userToken` itself, which the task thread
writes: it is created on demand by `setGlobalUserToken`, or the write is
dropped and `waitForUserToken()` spins forever.


### The refresh flag was not being set

This one was live in the app, and it is the same mistake in a different
place.

`refreshUserToken` takes a global flag so that only one refresh runs at
a time — a refresh **rotates** the refresh token, so a second one spends
a token the first one has already replaced. But the flag was written with
`setField`, and the field did not exist, so the write was dropped:

```
Warning occurred while setting a field of an RoSGNode
-- Tried to set nonexistent field "tokenRefreshInProgress" of a "Node" node
   at line 206 of file pkg:/components/common/TwitchAuth.brs
```

It is a warning, not an error, so the app carried on — the flag was
simply never set. Two tasks that found the token expired at the same
time could therefore both refresh it.

The fix is the same shape as the helpers above: create the field with
`hasField` and `addFields` before setting it. The setter that does that
is written out per field, because the associative array `addFields` takes
needs a literal key.

**A Boolean is the one type that can be left alone.** A field that holds
`false` is not the same as a field that is not there, and the wait has
to tell those apart — so the flag cannot be an expiry, which is a number
and would read as `invalid` when it is unknown.

**Fixed and checked on device** 2026-12-13: the warning is gone, and a
cold start does one refresh rather than two.

---

## Two things to be careful about

**The value has to be a real one.** `addFields` takes the type from the
value, so an expiry cannot be added as `invalid`. Storing the expiry as a
**string** sidesteps the question entirely: a string is a string, and the
number it holds is read back with `StrToI()` when it is needed.

**A `setField` that is not there is fatal, but a `setField` on a field
that holds `invalid` is not necessarily.** Keep the fields holding real
values — `""` for "no expiry known", not `invalid`.

---

## What was checked on device

Every one of these was run against the device, with a diagnostic build
that printed the answers and was then thrown away.

**The clock** — `roTimespan.TotalSeconds()` answers `0` on a fresh
object; `roDateTime.AsSeconds()` answers the epoch time, and matches the
host's clock to the second.

**The number-to-string conversions** — `Str(1797337615)` is
`1.797338e+09`, `StrI(1797337615)` is `1797337615`, `Val()` gives back a
Float, and `StrToI()` gives back the exact Integer.

**The cache itself**, branch by branch:

| check | result |
|---|---|
| an expiry an hour ago | not fresh |
| an expiry an hour ahead | fresh |
| an expiry 30 seconds ahead (inside the 60s margin) | not fresh |
| `""`, `invalid`, garbage, whitespace | not fresh |
| `expiryFromNow` with `invalid`, `0` or a negative number | `""` |
| the expiry written to the registry and read back | still fresh |

**The Global node** — `addFields` creates a field and does not replace
one; `setField` replaces one and only warns about one that is not there.

**The whole thing, end to end** — 18 browse-list loads and 18 stream
items rendered, with **0 token validations**, 0 runtime errors and 0
debugger breaks.

**The 401 path** — with a dead token in the registry and an expiry that
had *not* passed, the browse came back 401 and the app validated for
real rather than trusting the cache:

```
Refreshing user token...
User token is still fresh, skipping refresh     <- the cache is trusted
401 - GetStreams
Refreshing user token...                        <- force = true
Validating user token...
Validating token: <dead-token>                  <- a real validation
Token is invalid
Setting user token: <new-token>                 <- refreshed and stored
```

---

## Recipe: checking it again after a change

1. Compile-check it. The compiler will not catch the field problem — it
   cannot check what a dynamic object supports — so this only rules out the
   ordinary mistakes:

   ```bash
   npx --yes -p brighterscript@latest bsc --root-dir roku \
       --create-package false --copy-to-staging false --diagnostic-level error
   ```

2. Sideload it, then **read the console log before touching the remote**.
   The failure mode is a debugger break, and the log says which statement
   broke:

   ```bash
   telnet <device-ip> 8085
   ```

   What a working build prints on the second and later browses:

   ```
   Refreshing user token...
   User token is still fresh, skipping refresh
   Refreshing app token...
   App token is still fresh, skipping refresh
   ```

   What a broken one prints:

   ```
   Member function not found in BrightScript Component or interface. (runtime error &hf4)
   ```

   If the app stops in the debugger, **press a key on the remote** to
   dismiss the prompt — the app does not carry on by itself.

3. Check that the requests actually went away. In the console log, count
   the `Validating token:` lines against the number of stream-list loads:

   ```
   grep -c "Validating token:"     # should not grow with the number of browses
   grep -c "BROWSELIST"             # the number of stream-list loads
   ```

   Before the cache these two counts move together.

4. Drive the app. The ECP **keypress endpoint wants a POST** — a `GET`
   answers 404 and the keys never arrive:

   ```bash
   curl -X POST "http://<device-ip>:8060/keypress/Down"
   ```

   The log answers with `HOMESCENE > key down true` and `BROWSELIST`.

5. Regression. The browse list, the Following list, a live stream, a VOD
   and the chat all have to keep working, and a cold start with an expired
   token still has to refresh exactly once.


---

## Cheat sheet

| | |
|---|---|
| Console | `telnet <device-ip> 8085` — one connection at a time, and the password prompt does not always appear |
| Reading the log from a script | Connect, then read; the console replays its buffer on connect |
| The app | `dev` channel, id `dev`, `pkg: dev 0.9.0 <digest>` in the source digest line |
| Breaking in the debugger | The console prints the statement, the local variables and the backtrace — the **line number and the statement** are what matter |
| Testing a global-node method | At the debugger prompt: `? m.global.hasField("someField")` answers `true` or `false` |

The Roku debugging documentation is at
<https://developer.roku.com/dev/docs/debugging>.
