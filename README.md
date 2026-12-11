# Tunes

**YouTube Music** from the web and the **Spotify desktop app** in one Mac app, free and without ads, picked in the sidebar (or the **Service** menu, ⌘1–⌘2; ⌃⌘S hides the sidebar). The song playing shows at the foot of the sidebar, with play/pause and next, and under the service's name in the title bar. YouTube Music is its real website, running on Safari's engine, so it sounds the same as in Safari and you sign in with your own account. Spotify is the real Spotify app in /Applications, patched with [SpotX](https://github.com/SpotX-Official/SpotX-Bash) to take its ads out. [Island](../Island/README.md) shows what's playing in Tunes like Spotify: artwork, progress ring, live bars, play/pause, skip and seeking.

## How it works

- **Spotify is the desktop app:** picking Spotify opens /Applications/Spotify.app, and Tunes shows whether it is patched with SpotX. **Patch with SpotX…** (also in the **Spotify** menu) runs SpotX in Terminal:
  ```bash
  bash <(curl -sSL https://raw.githubusercontent.com/SpotX-Official/SpotX-Bash/main/spotx.sh)
  ```
  SpotX quits Spotify while it patches. Patch again after every Spotify update, before opening the updated app. If Terminal says "Operation not permitted", turn on Terminal in System Settings › Privacy & Security › App Management, reopen Terminal and patch again (the link under the buttons opens that page). The script is downloaded fresh from SpotX's GitHub each time. Spotify's song shows at the foot of the sidebar with play/pause and next (macOS asks once: **"Tunes wants to control Spotify"**: click Allow). Island reads the Spotify app directly, so Tunes doesn't report Spotify's song as its own. Switching to YouTube Music pauses Spotify.

- **Every service is read the same way:** through the standard media controls a website gives the Mac (the same information Control Center's Now Playing uses): title, artist, artwork, position, and the site's own play, pause, next, previous and seek actions. So a redesign of a service's page doesn't break it.
- **Only these two:** they're the services that play free, whose ads Tunes can take out (YouTube Music) or mute and speed through (Spotify). Apple Music and TIDAL need a subscription, and the free SoundCloud, Deezer and Amazon Music play audio ads that can't be blocked, so they aren't offered.
- **Ads:** known ad and tracking servers are blocked for every service. On YouTube Music the ads are also taken out of the player's instructions before the page reads them. YouTube Music doesn't stop to ask "Continue watching?" after a long time without a click either (it's answered Yes if it asks anyway). If YouTube changes how it delivers ads, some may come back until this is updated. Spotify's own audio ads come from the same servers as the music and can't be blocked this way, so an ad that gets through is muted and sped up, and the sound comes back with the music.
- **Best sound on YouTube Music:** each song comes in a few versions; free accounts get Opus at about 140 kbps (the best, and what Tunes plays) and AAC at about 130 kbps, plus low ones of 50–70 kbps that YouTube drops to when the connection seems slow. Tunes leaves the low ones out, like Premium's "Always high", so a song plays at its best version or waits to load it. (Premium's 256 kbps and lossless aren't offered to free accounts, and Spotify's web player has no lossless at all.)
- **Pause stays paused:** Spotify ignores its own pause button during an ad break and plays the music after it by itself. When Tunes or Island pauses, Tunes keeps the page paused until you press play again (in Tunes, Island, with a media key, or in the page itself).
- **Copy protection:** Tunes has Apple's FairPlay, like Safari, so both services play here as they do in Safari.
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

- Each service's own rules apply: free Spotify limits skips.
- One service plays at a time (switching services stops the music, as closing a browser tab would).
- Downloads for offline listening aren't possible (they're app-only features of each service).
