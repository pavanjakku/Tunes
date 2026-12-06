# Tunes

Music services from the web in one Mac app: **YouTube Music, Spotify, SoundCloud, Apple Music, Deezer, TIDAL and Amazon Music**, picked from the menu at the top right (or **Service** menu, ⌘1–⌘7). Each one is the service's real website in its own window, running on Safari's engine, so it sounds the same as in Safari and you sign in with your own accounts. [Island](../Island/README.md) shows what's playing in Tunes like Spotify: artwork, progress ring, live bars, play/pause, skip and seeking.

## How it works

- **Every service is read the same way:** through the standard media controls a website gives the Mac (the same information Control Center's Now Playing uses): title, artist, artwork, position, and the site's own play, pause, next, previous and seek actions. So a redesign of a service's page doesn't break it.
- **Ads:** known ad and tracking servers are blocked for every service. On YouTube Music the ads are also taken out of the player's instructions before the page reads them. If YouTube changes how it delivers ads, some may come back until this is updated. Spotify's and other services' own audio ads come from the same servers as the music and can't be blocked this way.
- **Copy protection:** Tunes has Apple's FairPlay, like Safari, so every service that plays in Safari plays here (checked 2026-12-06: FairPlay available on every service's page).
- **Closing the window keeps the music playing.** Click Tunes in the Dock to bring it back; ⌘Q quits.
- **Sign-in windows** (Google, Apple, Facebook…) open as small windows of their own and close themselves when done.
- **Other apps** (Island, Shortcuts, AppleScript) can read and control it like Spotify: `tell application "Tunes" to name of current track`, `player state`, `player position`, `service`, `playpause`, `next track`, `previous track`.

## Install

Needs macOS 26 or later and Apple's Command Line Tools (`xcode-select --install`).

```bash
./build.sh
```

It installs **Tunes** in `~/Applications` (it shows in Launchpad and Spotlight). The first time Island reads it, macOS asks **"Island wants to control Tunes"**: click Allow.

## Remove

Quit Tunes, then delete `~/Applications/Tunes.app`. Its sign-ins and website data are in `~/Library/WebKit/local.tunes`, `~/Library/Caches/local.tunes` and `~/Library/HTTPStorages/local.tunes.binarycookies`.

## Limitations

- Each service's own rules apply: free Spotify and free tiers elsewhere may limit skips or play ads.
- One service plays at a time (switching services stops the music, as closing a browser tab would).
- Downloads for offline listening aren't possible (they're app-only features of each service).
