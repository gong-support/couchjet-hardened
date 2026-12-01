---
order: 4
title: "PS5 Remote Play says the console is busy? Wait 15 seconds"
h1: "PS5 Remote Play says the console is busy? Wait 15 seconds"
description: "Remote Play on PS5 fails right after you disconnect? We measured how long the console stays busy: 10 to 14 seconds. Here is the fix and how to avoid it."
published: 2026-11-30
modified: 2026-11-30
draft: false
# Open items before this can ship: DRAFT, needs author, a re-measurement on a second console, human read
---

If a Remote Play session just ended and the next one fails to connect, the PS5 is still releasing the previous one. In our tests it refused new connections for 10 to 14 seconds after a client disconnected. Wait 15 seconds and try again.

*Written by the Couchjet team. Couchjet is a free Remote Play client for Mac, iPad and Android, so we have a stake in this topic. The measurement below is ours, from one console.*

## What we measured

On 28 November 2026 we disconnected a client from a PS5 Pro, then tried to connect again at short intervals. The console answered with HTTP 403 for 10 to 14 seconds each time, then accepted the new session. The 403 is the console saying it already has a client.

| Time since disconnect | Result |
|---|---|
| under 10 s | refused (403, busy) |
| 10 to 14 s | refused on some runs, accepted on others |
| 15 s or more | accepted |

Limits: one console, one firmware version, wired and Wi-Fi runs not separated, and we don't know whether Sony documents this window. Treat 15 seconds as a measured rule of thumb, not a specification. If you see a longer delay, we want to hear about it.

## Why it happens

A PS5 serves one Remote Play client at a time. When you close the app, the console doesn't free the slot until it has tidied up the old session. A new client that arrives in that gap gets turned away.

## The fix

1. Close the Remote Play app and let go of the controller.
2. Count to 15.
3. Open the app and connect again.

If it still fails after a minute, the cause is something else. Check three things:

- **Another device is connected.** A second Remote Play client, a PS Portal or the PlayStation app can hold the slot. Disconnect it first.
- **The console is not reachable.** Sony's guide asks for at least 5 Mbps up and down, and recommends 15 Mbps for a better experience ([Sony: Remote Play on PC and Mac](https://www.playstation.com/en-us/support/games/playstation-remote-play-on-pc-and-mac/)).
- **Rest mode is not set up.** To start Remote Play on a sleeping PS5, turn on Settings > System > Power Saving > Features Available in Rest Mode, then enable Stay Connected to the Internet and Enable Turning on PS5 from Network ([Sony: Remote Play on mobile](https://www.playstation.com/en-gb/support/games/playstation-remote-play-on-mobile-devices/)).

## How Couchjet handles it

Couchjet retries a busy console for 14 seconds before it shows an error, so a quick reconnect usually just works. It also runs a connection check before each session and says in plain words what to fix, such as "connected by Wi-Fi, try a cable". The Mac app is the most tested; iPad and Android are in preview.

## Related

- [Wake a PS5 from rest mode](/guides/ps5-remote-play-wake-from-rest-mode)
- [Remote Play lag checklist](/guides/ps5-remote-play-lag-checklist)
- [PS5 Remote Play on Mac](/guides/ps5-remote-play-on-mac)

## Sources

- Sony, [How to use PlayStation Remote Play on PC and Mac](https://www.playstation.com/en-us/support/games/playstation-remote-play-on-pc-and-mac/)
- Sony, [How to use PS Remote Play on mobile devices](https://www.playstation.com/en-gb/support/games/playstation-remote-play-on-mobile-devices/)
- Couchjet team measurement, 2026-11-28, PS5 Pro
