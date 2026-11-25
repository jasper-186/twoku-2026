# Chat panel and layouts — what was found, and what still needs checking

## Status

- **Fixed:** 2026-11-25 — the recents rail no longer shows through the chat
  panel, and the messages button cycles three visibly different layouts.
- **Verified on device:** the layout change and the rail fix, on a
  Streaming Stick 4K with a live stream running.
- **Still open:** the three layout modes have only been confirmed by eye,
  not by a log line. See "What would settle it" at the end.

---

## Three separate faults, stacked

Each one hid the next, so they had to be cleared in order.

### 1. The chat panel slid down the screen as messages arrived

`Chat.brs` kept the running total of the message heights in `m.translation`.
That is not a local — `m` is the Chat **node**, and `translation` is an
inherited `Group` field. So the scroll counter was the panel's own position,
and every message that arrived moved the whole panel, and its background
with it.

The recents rail lives at `x 1208`, which is *inside* the chat column
(`x 1030–1280`), but it belongs to the home scene, which is drawn
underneath the chat in `MainScene.xml`'s child order. The chat is what is
supposed to cover it, and once the background slid away the rail was
visible through the gap.

The counter is `m.messageOffset` now.

### 2. The panel had no opaque background

`Chat.xml` stacked four rectangles. Three were byte-identical copies of the
same opaque colour, and the fourth — `chatPanel`, the node the messages are
actually children of — was fully transparent with an opacity of 0.85.

The element carrying the messages was the one with no background. There is
one opaque `chatPanel` now.

### 3. The messages button did nothing visible

The button cycles `streamLayoutMode` through 0, 1 and 2. Two of the three
had been made to depend on the chat option, and the option was off unless
it was turned on — so all three modes rendered as a full screen video with
no chat, and pressing the button changed nothing you could see.

The three layouts are distinct again:

| mode | chat | video |
|---|---|---|
| 0 | in the right hand column | 1030 wide |
| 1 | on top of the stream | full screen |
| 2 | none | full screen |

---

## The chat option was unreadable

Two things had to be true for the option to mean anything, and neither was.

**It was written in a form the reader could not match.**
`Options.brs` writes the Boolean with `ToStr()`, which gives `"True"` and
`"False"` — a capital T. `MainScene.brs` compared it against `"true"`. The
comparison never matched, so the option was permanently `false` whatever
the Options screen said.

**A missing key meant "off".** The option has never been written unless
somebody opened the Options screen and changed something. A key that is
not there at all means the chat has never been turned off, so it is on.

Both are fixed: the comparison is case insensitive, and no key means on.

The option now picks the layout the app starts in — mode 0 with the chat
on, mode 2 with it off — and the button still cycles through all three, so
it always has something to show.

---

## Two ordering traps, both of which crashed the app

Worth writing down, because both look harmless and neither is.

**A node has to exist before an observer that uses it can fire.**
`MainScene.init` registers the `streamLayoutMode` observer on the video
player, but it looks up the chat node much later. Setting the mode during
init fired the observer, which laid the chat out, which touched a node that
was not there yet:

```
Invalid value for left-side of expression. (runtime error &he4)
   in pkg:/components/MainScene.brs(458)
Backtrace:
#1  Function ontogglestreamlayout() As Void
#0  Function init() As Dynamic
```

The mode is set after the chat node is in hand now, and the handler
returns early if there is no chat node.

**Assigning a field the value it already has does not fire its
observer.** `CustomVideo` sets the layout mode to 0 during its own init,
which is before `MainScene.init` registers the observer. So setting the
mode to 0 during `MainScene.init` was a no-op — the layout was never
applied at all, and the chat stayed hidden. The handler is now called
directly as well, so the layout does not depend on the observer firing.

**This is what a crash on launch looks like.** The app stops in the
BrightScript debugger and waits for a keypress. It reads like a hang, and
the console shows a `Brightscript Debugger>` prompt. A key on the remote
dismisses it, but the app is still broken underneath.

---

## What has been verified, and how

The layout change and the rail fix were checked on a Streaming Stick 4K
with a live stream running: the messages button was pressed and the three
states looked different, and the rail no longer showed through the chat.

The backend remux that makes this possible for fragmented-MP4 broadcasts
was checked from the outside — the proxied playlist lists 1983 `.ts`
segments with no `.mp4` references and no `EXT-X-MAP`, and a segment
probes as MPEG-TS, 1920x1080 h264 with aac.

## What would settle it

The app does not print the layout mode when it changes, so the capture
can show that the button was **pressed** but not that the layouts
**differ**. That was checked by eye.

To put it in the log instead, `onToggleStreamLayout` could print the
mode, the chat visibility and the video size every time it runs:

```brightscript
? "MainScene >> layout > mode " + m.videoPlayer.streamLayoutMode.ToStr() _
  + " chat " + m.chat.visible.ToStr() _
  + " video " + m.videoPlayer.width.ToStr() + "x" + m.videoPlayer.height.ToStr()
```

That would make the three states checkable in the console capture, and
would have shown the "identical to the value it already has" problem
without a screen to look at.

---

## Cheat sheet

| | |
|---|---|
| Console | `telnet <device-ip> 8085` — one connection at a time |
| The messages button | the control bar, then the messages button, then OK |
| The layout mode | `streamLayoutMode`, 0 = chat on the right, 1 = chat on top, 2 = no chat |
| Building the package | `cd roku && ./package.sh` |
| The compile check | `npx --yes -p brighterscript@latest bsc --root-dir roku --create-package false --copy-to-staging false --diagnostic-level error` |
| Installing it | `curl --digest -u rokudev:<password> -F mysubmit=Install -F archive=@roku/twoku.zip http://<device-ip>/plugin_install` |

The Roku debugging documentation is at
<https://developer.roku.com/dev/docs/debugging>.
