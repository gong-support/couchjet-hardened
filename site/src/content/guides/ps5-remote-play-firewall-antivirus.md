---
order: 10
title: "PS5 Remote Play blocked by a firewall or antivirus"
h1: "PS5 Remote Play blocked by a firewall or antivirus"
description: "Remote Play won't connect on your Mac or PC? Sony lists antivirus and firewall as a cause: allow the app, open UDP port 8572, check NAT Type. Steps in order."
published: 2026-11-30
modified: 2026-11-30
draft: false
---

If Remote Play will not connect and the network is fine, a firewall or antivirus may be blocking the app. Sony's fix: turn off your antivirus's firewall, or add the Remote Play app to its exceptions. If that is not it, try opening UDP port 8572 on your router, and check that your NAT Type is not 3.

*Written by the Couchjet team. The steps are Sony's. We have not tested which firewalls or antivirus products block Couchjet.*

## Steps, in order

1. **Confirm it's not the basics.** Same PlayStation account on the console and the device, console on or in rest mode, at least 5 Mbps up and down ([Sony](https://www.playstation.com/en-us/support/games/ps4-remote-play-connection-troubleshooting/)). See the [lag checklist](/guides/ps5-remote-play-lag-checklist) and [waking a PS5](/guides/ps5-remote-play-wake-from-rest-mode).
2. **Allow the app.** Add the Remote Play app to your firewall's exceptions. Sony also says you can try turning off the firewall in your antivirus software; turn it back on afterwards.
3. **Open UDP port 8572.** Sony says Remote Play uses it to reach your console or mobile device and suggests opening it on your router. Your router's manual or your internet provider can show how.
4. **Check NAT Type.** Sony says that on NAT Type 3 you may not be able to use Remote Play. In the mobile app, Settings has a NAT Type entry. Your provider or router maker can help change it.
5. **Update and retry.** Sign out and back in, restart the app, then reinstall it if it still fails. Sony also suggests the latest graphics driver on Windows.

## If it fails only right after a session

That is a different problem: the console is still releasing the last session. See [console busy](/guides/ps5-remote-play-console-busy).

## What we have not tested

We have not checked which antivirus or firewall products block Couchjet on Mac, and we have not reproduced a port 8572 or NAT Type 3 failure. Couchjet runs a connection check before each session and says in plain words what to fix, but we have not tied that to a specific firewall.

## Related

- [PS5 Remote Play on Mac](/guides/ps5-remote-play-on-mac)
- [Console busy: wait 15 seconds](/guides/ps5-remote-play-console-busy)

## Sources

- Sony, [How to troubleshoot Remote Play connection issues](https://www.playstation.com/en-us/support/games/ps4-remote-play-connection-troubleshooting/)
