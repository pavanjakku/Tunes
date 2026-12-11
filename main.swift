// Tunes — YouTube Music and Spotify from the web in one Mac app, free and without ads (the only
// services that play without a subscription and whose ads Tunes can take out or silence), readable and
// controllable by other apps: Island shows its songs like Spotify's. Each service is its own real website in a WebKit view (Safari's engine): nothing of theirs
// is copied or changed, and you sign in with your own accounts.
//
// Every service is read the same way: through the standard media controls a website gives the Mac
// (navigator.mediaSession: title, artist, artwork, position, and its own play/pause/next/previous/seek
// actions) — the same thing that feeds Control Center. So no service's page layout matters.
//
// Other apps talk to it with AppleScript, shaped like Spotify's: `player state`, `current track`
// (name, artist, album, duration, artwork url), `player position`, `sound volume`, `service`,
// and playpause / play / pause / next track / previous track.
//
// Ads: known ad and tracking servers are blocked for every service (WebKit content rules), and on
// YouTube Music the ads are taken out of the player's instructions before it reads them.

import Cocoa
import Combine
import SwiftUI
import WebKit

struct Service {
    let name: String
    let url: URL
    let symbol: String
    /// The sidebar tile's colour (a plain colour of the service's mood, not its logo).
    let tint: Color
    /// Played in its own desktop app instead of a web page (Spotify: the real app, which SpotX can patch).
    var isApp = false
}

let services: [Service] = [
    Service(name: "YouTube Music", url: URL(string: "https://music.youtube.com/")!, symbol: "play.fill",
            tint: Color(red: 0.93, green: 0.18, blue: 0.20)),
    Service(name: "Spotify", url: URL(string: "about:blank")!, symbol: "waveform",
            tint: Color(red: 0.12, green: 0.72, blue: 0.36), isApp: true),
]

// MARK: - Spotify (the desktop app)

/// The real Spotify app in /Applications. Tunes opens it, shows its song in the sidebar, controls it,
/// and patches it with SpotX (ads off) in Terminal. Its song is read from the notice Spotify itself
/// posts on every change, plus AppleScript for the artwork. Tunes doesn't report this song as its own:
/// Island already reads Spotify directly, so it shows once.
final class SpotifyApp: ObservableObject {
    static let shared = SpotifyApp()
    static let path = "/Applications/Spotify.app"
    static let spotxCommand = "bash <(curl -sSL https://raw.githubusercontent.com/SpotX-Official/SpotX-Bash/main/spotx.sh)"

    @Published var installed = false
    @Published var patched = false
    @Published var version = ""
    /// Tunes has Spotify picked: only then does its song go to the sidebar.
    var active = false

    init() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
                                                            object: nil, queue: .main) { [weak self] n in
            self?.changed(n.userInfo ?? [:])
        }
        check()
    }

    /// Installed, which version, and patched by SpotX (it leaves its backup of Spotify's page, xpui.bak).
    func check() {
        let fm = FileManager.default
        installed = fm.fileExists(atPath: Self.path)
        patched = fm.fileExists(atPath: Self.path + "/Contents/Resources/Apps/xpui.bak")
        version = (NSDictionary(contentsOfFile: Self.path + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String) ?? ""
    }

    var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty }

    func open() {
        guard installed else { return }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: Self.path), configuration: NSWorkspace.OpenConfiguration())
    }

    private func changed(_ d: [AnyHashable: Any]) {
        guard active else { return }
        var p = Playback()
        let state = (d["Player State"] as? String ?? "").lowercased()
        p.state = ["playing", "paused"].contains(state) ? state : "stopped"
        p.title = d["Name"] as? String ?? ""
        p.artist = d["Artist"] as? String ?? ""
        p.album = d["Album"] as? String ?? ""
        p.position = (d["Playback Position"] as? NSNumber)?.doubleValue ?? 0
        p.duration = ((d["Duration"] as? NSNumber)?.doubleValue ?? 0) / 1000
        if p.state == "stopped" { p = Playback() }
        // Same song: keep the artwork already found.
        let old = TunesModel.shared.now
        if p.title == old.title && p.artist == old.artist { p.artwork = old.artwork }
        TunesModel.shared.now = p
        if p.artwork.isEmpty && !p.title.isEmpty { fetchArtwork() }
    }

    /// Everything about the song at once (on switching to Spotify), from AppleScript.
    func refresh() {
        guard active, running else { TunesModel.shared.now = Playback(); return }
        let script = """
        tell application "Spotify"
          set s to player state as string
          if s is "stopped" then return {s}
          set t to current track
          return {s, name of t, artist of t, album of t, (player position) as string, ((duration of t) / 1000) as string, artwork url of t}
        end tell
        """
        ask(script) { [weak self] r in
            guard let self, self.active, let r, r.numberOfItems >= 1 else { return }
            var p = Playback()
            let item = { (i: Int) in r.numberOfItems >= i ? (r.atIndex(i)?.stringValue ?? "") : "" }
            let state = item(1)
            guard state == "playing" || state == "paused" else { TunesModel.shared.now = p; return }
            p.state = state
            p.title = item(2); p.artist = item(3); p.album = item(4)
            p.position = Double(item(5).replacingOccurrences(of: ",", with: ".")) ?? 0
            p.duration = Double(item(6).replacingOccurrences(of: ",", with: ".")) ?? 0
            p.artwork = item(7)
            TunesModel.shared.now = p
        }
    }

    private func fetchArtwork() {
        guard running else { return }
        ask("tell application \"Spotify\" to artwork url of current track") { r in
            guard let url = r?.stringValue, !url.isEmpty, SpotifyApp.shared.active else { return }
            TunesModel.shared.now.artwork = url
        }
    }

    /// playpause, play, pause, next, previous: sent to Spotify only if it's open (never starts it).
    func command(_ cmd: String) {
        guard running else { if cmd == "play" || cmd == "playpause" { open() }; return }
        let verb = ["playpause": "playpause", "play": "play", "pause": "pause",
                    "next": "next track", "previous": "previous track"][cmd]
        guard let verb else { return }
        ask("tell application \"Spotify\" to \(verb)") { _ in }
    }

    /// AppleScript off the main thread (macOS asks once: "Tunes wants to control Spotify").
    private func ask(_ source: String, _ done: @escaping (NSAppleEventDescriptor?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            let r = NSAppleScript(source: source)?.executeAndReturnError(&error)
            DispatchQueue.main.async { done(error == nil ? r : nil) }
        }
    }

    /// Runs SpotX in Terminal, where you see what it does and can answer it. SpotX quits Spotify itself.
    func patch() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.tunes")
        let file = dir.appendingPathComponent("Patch Spotify with SpotX.command")
        let text = """
        #!/bin/bash
        clear
        echo "Patching Spotify with SpotX…"
        echo
        \(Self.spotxCommand)
        echo
        echo "If it said \\"Operation not permitted\\": System Settings > Privacy & Security > App Management,"
        echo "turn on Terminal, quit and reopen Terminal, then press Patch with SpotX in Tunes again."
        echo
        echo "Done. You can close this window."

        """
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        } catch { NSSound.beep(); return }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func openAppManagementSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
            NSWorkspace.shared.open(u)
        }
    }
}

/// What the window shows with Spotify picked: the app's state and what you can do with it.
struct SpotifyPanel: View {
    @ObservedObject var app = SpotifyApp.shared
    let tint = services.first { $0.isApp }!.tint

    var body: some View {
        VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(tint.gradient)
                .frame(width: 84, height: 84)
                .overlay(Image(systemName: "waveform").font(.system(size: 38, weight: .semibold)).foregroundStyle(.white))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
            Text("Spotify").font(.system(size: 26, weight: .bold))
            if app.installed {
                Text("Spotify plays in its own app. Its song shows in the sidebar, and the controls work from here.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                Label(app.patched ? "Version \(app.version) · patched with SpotX" : "Version \(app.version) · not patched",
                      systemImage: app.patched ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(app.patched ? Color.green : Color.orange)
                    .font(.system(size: 13, weight: .medium))
                HStack(spacing: 10) {
                    Button("Open Spotify") { app.open() }
                        .buttonStyle(.borderedProminent).tint(tint).keyboardShortcut(.defaultAction)
                    Button(app.patched ? "Patch Again…" : "Patch with SpotX…") { app.patch() }
                        .help("Runs SpotX in Terminal. Spotify quits while it's patched.")
                }
                .controlSize(.large)
                .padding(.top, 4)
                VStack(spacing: 4) {
                    Text("Patch again after every Spotify update, before opening the updated app.")
                    HStack(spacing: 4) {
                        Text("Terminal says \u{201C}Operation not permitted\u{201D}?")
                        Button("Allow Terminal in App Management") { SpotifyApp.openAppManagementSettings() }
                            .buttonStyle(.link).foregroundStyle(Color.accentColor)
                    }
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 10)
            } else {
                Text("Spotify isn't installed in Applications.").foregroundStyle(.secondary)
                Button("Download Spotify") { NSWorkspace.shared.open(URL(string: "https://www.spotify.com/download/mac/")!) }
                    .buttonStyle(.borderedProminent).tint(tint).controlSize(.large)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Safari's own identity: sign-in pages (Google, Apple…) refuse what they think is an embedded web view.
let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
/// Posted whenever the song or play/pause changes, so a listener (Island) can look at once.
let changedNotice = Notification.Name("local.tunes.PlaybackStateChanged")

/// The song as the page last reported it.
struct Playback: Equatable {
    var state = "stopped"          // playing, paused, stopped
    var title = "", artist = "", album = "", artwork = ""
    var position = 0.0, duration = 0.0
    var volume = 100
    var at = Date()                // when it was reported (position moves on from there while playing)
}

// MARK: - The script in every page

/// Runs in the page itself, before the site's own code, in every service.
let pageScript = """
(() => {
  if (window.__tunes) return;
  const T = window.__tunes = { handlers: {}, media: null, pos: null, all: new Set() };
  const ms = navigator.mediaSession;

  // Remember the site's own play/pause/next/previous/seek actions and position as it gives them to the Mac.
  if (ms) {
    const setHandler = ms.setActionHandler.bind(ms);
    ms.setActionHandler = (action, handler) => {
      T.handlers[action] = handler;
      // The Mac's media keys and Control Center call these directly: a play or pause from there counts
      // like one from Tunes (see T.hold below).
      const wrapped = handler && ((d) => { if (action === 'play' || action === 'pause') T.hold = action === 'pause'; return handler(d); });
      return setHandler(action, wrapped);
    };
    if (ms.setPositionState) {
      const setPos = ms.setPositionState.bind(ms);
      ms.setPositionState = (s) => { T.pos = s ? Object.assign({ at: Date.now() }, s) : null; return setPos(s); };
    }
  }
  // The element actually playing (some sites play from one that isn't on the page).
  const events = ['play', 'pause', 'playing', 'ended', 'seeked', 'loadedmetadata', 'volumechange'];
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    T.all.delete(this); T.all.add(this);
    if (T.all.size > 6) T.all.delete(T.all.values().next().value);   // keep the few most recent
    if (T.media !== this) { T.media = this; events.forEach(e => this.addEventListener(e, () => report())); }
    return play.apply(this, arguments);
  };
  const media = () => T.media || document.querySelector('video, audio');

  const report = () => {
    const el = media();
    const m = ms && ms.metadata;
    const playing = !T.hold && ((ms && ms.playbackState === 'playing') || (el && !el.paused && !el.ended));
    const state = (!m || !m.title) ? 'stopped' : (playing ? 'playing' : 'paused');
    let position = el ? el.currentTime : 0, duration = el && isFinite(el.duration) ? el.duration : 0;
    if (T.pos && T.pos.duration) {
      duration = T.pos.duration;
      position = (T.pos.position || 0) + (playing ? (Date.now() - T.pos.at) / 1000 * (T.pos.playbackRate || 1) : 0);
    }
    const art = m && m.artwork && m.artwork.length ? m.artwork[m.artwork.length - 1].src : '';
    window.webkit.messageHandlers.tunes.postMessage({
      state, title: m ? (m.title || '') : '', artist: m ? (m.artist || '') : '', album: m ? (m.album || '') : '',
      artwork: art, position: Math.max(0, position), duration, volume: el ? Math.round(el.volume * 100) : 100
    });
  };
  T.report = report;
  setInterval(report, 1000);

  // Told to pause, it stays paused. Some sites ignore their own pause button now and then (Spotify
  // during an ad break, then plays the music after it by itself), so anything that still plays is
  // paused directly, until play is pressed again: in Tunes or Island, with a media key, or in the
  // page itself (sound that starts within 1.5 s of a click or key there; a click elsewhere, such as
  // the search box, keeps it paused). Only on sites with their own pause action: the others obey a
  // plain pause, and their media keys play the element directly, which this mustn't undo.
  T.hold = false;
  let actedAt = 0;
  const allMedia = () => new Set([...T.all, ...document.querySelectorAll('video, audio')]);
  const acted = (e) => { if (e.isTrusted) actedAt = Date.now(); };
  document.addEventListener('pointerdown', acted, true);
  document.addEventListener('keydown', acted, true);
  setInterval(() => {
    if (!T.hold) return;
    if (!T.handlers.pause) { T.hold = false; return; }
    const sounding = [...allMedia()].filter(el => !el.paused);
    if (!sounding.length) return;
    if (Date.now() - actedAt < 1500) { T.hold = false; return; }    // you pressed play in the page
    sounding.forEach(el => { try { el.pause(); } catch (e) {} });
  }, 250);

  // Commands from Tunes: the site's own actions first, the element itself as a fallback.
  T.command = (cmd, value) => {
    const h = T.handlers, el = media();
    const playing = !T.hold && ((ms && ms.playbackState === 'playing') || (el && !el.paused));
    try {
      switch (cmd) {
        case 'playpause': return T.command(playing ? 'pause' : 'play');
        case 'play': T.hold = false; h.play ? h.play({ action: 'play' }) : el && el.play(); break;
        case 'pause':
          T.hold = true;
          h.pause ? h.pause({ action: 'pause' }) : el && el.pause();
          allMedia().forEach(e => { if (!e.paused) { try { e.pause(); } catch (x) {} } });
          break;
        case 'next': h.nexttrack && h.nexttrack({ action: 'nexttrack' }); break;
        case 'previous': h.previoustrack && h.previoustrack({ action: 'previoustrack' }); break;
        case 'seek': h.seekto ? h.seekto({ action: 'seekto', seekTime: value }) : el && (el.currentTime = value); break;
        case 'volume': if (el) el.volume = Math.min(1, Math.max(0, value)); break;
      }
    } catch (e) {}
    setTimeout(report, 250);
  };

  // Spotify: an ad that still gets through is muted and played at high speed, so the break is silent
  // and short; the sound comes back with the music. An ad is told apart the way Spotify labels it:
  // its media info names it "Advertisement" with no artist (a real song always has one), or its player
  // bar says "Advertisement • 1 of 2" or "…continue after the break". (Not the word alone: a song,
  // album or playlist called "Advertisement" must still play.)
  if (location.hostname === 'open.spotify.com') {
    let inAd = false;
    const isAd = () => {
      const m = ms && ms.metadata;
      if (m && /^advertisement$/i.test((m.title || '').trim()) && !(m.artist || '').trim()) return true;
      for (const sel of ['[data-testid="now-playing-widget"]', '[data-testid="now-playing-bar"]', 'footer',
                         '[data-testid="NPV_Panel_OpenDiv"]', 'aside[aria-label]']) {
        const el = document.querySelector(sel);
        if (el && /Advertisement\\s*[•·]|continue after the break/.test(el.innerText || '')) return true;
      }
      return false;
    };
    const media = () => new Set([...T.all, ...document.querySelectorAll('video, audio')]);
    setInterval(() => {
      const ad = isAd();
      if (ad) media().forEach(el => { el.muted = true; if (!el.paused) el.playbackRate = 16; });
      else if (inAd) media().forEach(el => { el.muted = false; el.playbackRate = 1; });
      inAd = ad;
    }, 250);
    T.isAd = () => inAd;
  }

  // YouTube Music: take the ads out of the player's instructions before the page reads them.
  if (location.hostname === 'music.youtube.com') {
    // YouTube Music stops after a long time without a click or key ("Continue watching?" / "Are you
    // still there?") and waits for an answer. Music is meant to be left playing: the page's own
    // "last active" time is kept fresh, and if the question shows anyway it is answered Yes.
    {
      const fresh = () => { try { window._lact = Date.now(); } catch (e) {} };
      setInterval(fresh, 60000);
      setInterval(() => {
        for (const d of document.querySelectorAll('ytmusic-you-there-renderer, yt-confirm-dialog-renderer')) {
          if (!(d.offsetWidth || d.offsetHeight)) continue;                        // not showing
          if (d.tagName === 'YT-CONFIRM-DIALOG-RENDERER' &&
              !/continue watching|still (there|watching)/i.test(d.innerText || '')) continue;   // another question
          // Yes first: one combined search would give whichever button comes first (Cancel can).
          const b = ['#confirm-button button', '#confirm-button', '#button button', 'button']
            .map(q => d.querySelector(q)).find(Boolean);
          if (b) { b.click(); fresh(); }
        }
      }, 2000);
    }

    const adKeys = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams'];
    const strip = (o) => {
      if (!o || typeof o !== 'object') return o;
      for (const k of adKeys) if (k in o) delete o[k];
      // Best sound it offers, always: YouTube sends each song in a few versions (free accounts: Opus
      // ~140 kbps and AAC ~130 kbps, "medium", and Opus ~50–70 kbps, "low") and drops to a low one when
      // the connection seems slow. Like Premium's "Always high": the low ones are left out when a
      // better one is there, so a song plays at its best version or waits to load it.
      const sd = o.streamingData;
      if (sd && Array.isArray(sd.adaptiveFormats)) {
        const isAudio = (f) => /^audio[/]/.test(f.mimeType || '');
        const isLow = (f) => /LOW$/.test(f.audioQuality || '');
        if (sd.adaptiveFormats.some(f => isAudio(f) && f.audioQuality && !isLow(f)))
          sd.adaptiveFormats = sd.adaptiveFormats.filter(f => !(isAudio(f) && isLow(f)));
      }
      if (o.playerResponse) strip(o.playerResponse);
      return o;
    };
    const parse = JSON.parse;
    JSON.parse = function () { return strip(parse.apply(this, arguments)); };
    const json = Response.prototype.json;
    Response.prototype.json = function () { return json.apply(this, arguments).then(strip); };
    let initial;
    try {
      Object.defineProperty(window, 'ytInitialPlayerResponse', {
        configurable: true, get: () => initial, set: (v) => { initial = strip(v); }
      });
    } catch (e) {}
  }
})();
"""

/// Ad and tracking servers blocked for every service (WebKit content rules; no regex alternation allowed).
let blockedHosts = ["doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com",
                    "googletagmanager.com", "googletagservices.com", "adservice.google.com", "imasdk.googleapis.com",
                    "pubads.g.doubleclick.net", "amazon-adsystem.com", "adnxs.com", "scorecardresearch.com",
                    "moatads.com", "criteo.com", "taboola.com", "outbrain.com", "branch.io", "adsrvr.org"]
let blockedPaths = ["music\\.youtube\\.com/pagead/", "youtube\\.com/api/stats/ads", "youtube\\.com/pagead/",
                    "youtube\\.com/ptracking",
                    // Spotify: its ad requests on every one of its servers (gew1-spclient, gae2-spclient…).
                    "spclient[^/]*/ads/", "spclient[^/]*/ad-logic/",
                    "spotify\\.com/ads/", "pubads\\.g\\.doubleclick"]
var contentRules: String {
    let hosts = blockedHosts.map { h in
        "{\"trigger\":{\"url-filter\":\"^https?://([^/]+\\\\.)?\(h.replacingOccurrences(of: ".", with: "\\\\."))[:/]\"},\"action\":{\"type\":\"block\"}}"
    }
    let paths = blockedPaths.map { p in
        "{\"trigger\":{\"url-filter\":\"\(p.replacingOccurrences(of: "\\", with: "\\\\"))\"},\"action\":{\"type\":\"block\"}}"
    }
    return "[" + (hosts + paths).joined(separator: ",") + "]"
}

// MARK: - Player

final class Player: NSObject, WKScriptMessageHandler {
    static let shared = Player()
    private(set) var now = Playback()
    weak var web: WKWebView?
    var serviceName = ""

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === web, let d = message.body as? [String: Any] else { return }
        var p = Playback()
        p.state = d["state"] as? String ?? "stopped"
        p.title = d["title"] as? String ?? ""
        p.artist = d["artist"] as? String ?? ""
        p.album = d["album"] as? String ?? ""
        p.artwork = d["artwork"] as? String ?? ""
        p.position = (d["position"] as? NSNumber)?.doubleValue ?? 0
        p.duration = (d["duration"] as? NSNumber)?.doubleValue ?? 0
        p.volume = (d["volume"] as? NSNumber)?.intValue ?? 100
        let expected = now.position + (now.state == "playing" ? Date().timeIntervalSince(now.at) : 0)
        let changed = p.state != now.state || p.title != now.title || p.artist != now.artist
            || abs(p.position - expected) > 2
        now = p
        if changed { announce() }
        if changed || p.artwork != TunesModel.shared.now.artwork { TunesModel.shared.now = p }
    }

    /// The page went away (a new service, a reload): nothing is playing until it says so.
    func reset() { now = Playback(); announce(); TunesModel.shared.now = now }

    private func announce() {
        DistributedNotificationCenter.default().postNotificationName(changedNotice, object: "local.tunes",
                                                                     userInfo: nil, deliverImmediately: true)
    }

    /// Seconds into the song now (moves on by itself between reports while playing).
    var position: Double {
        guard now.state == "playing" else { return now.position }
        return min(now.duration > 0 ? now.duration : .infinity, now.position + Date().timeIntervalSince(now.at))
    }

    func command(_ cmd: String, _ value: Double = 0) {
        let v = value.isFinite ? value : 0
        web?.evaluateJavaScript("window.__tunes && window.__tunes.command('\(cmd)', \(v))", completionHandler: nil)
        if cmd == "seek" { now.position = max(0, v); now.at = Date() }
    }
}

/// Play/pause, next, previous from Tunes itself (sidebar, menus): to the Spotify app or the page.
func control(_ cmd: String) {
    if SpotifyApp.shared.active { SpotifyApp.shared.command(cmd) } else { Player.shared.command(cmd) }
}

// MARK: - AppleScript

@objc(TunesTrack) final class TunesTrack: NSObject {
    @objc var name: String { Player.shared.now.title }
    @objc var artist: String { Player.shared.now.artist }
    @objc var album: String { Player.shared.now.album }
    @objc var duration: Double { Player.shared.now.duration }
    @objc var artworkURL: String { Player.shared.now.artwork }
    override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let app = NSScriptClassDescription(for: NSApplication.self) else { return nil }
        return NSPropertySpecifier(containerClassDescription: app, containerSpecifier: nil, key: "currentTrack")
    }
}

@objc(TunesCommand) final class TunesCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        switch commandDescription.commandName {
        case "playpause": Player.shared.command("playpause")
        case "play": Player.shared.command("play")
        case "pause": Player.shared.command("pause")
        case "next track": Player.shared.command("next")
        case "previous track": Player.shared.command("previous")
        default: break
        }
        return nil
    }
}

// MARK: - Sidebar (SwiftUI)

/// What the window shows: the service open and the song (the sidebar and title follow it).
final class TunesModel: ObservableObject {
    static let shared = TunesModel()
    /// The last service used (the sidebar starts there; on the first one it would switch to that).
    @Published var service = services.first { $0.name == UserDefaults.standard.string(forKey: "service") }?.name
        ?? services[0].name
    @Published var now = Playback()
}

/// A service's icon: its symbol in white on a small rounded tile of its colour, like System Settings.
struct ServiceIcon: View {
    let service: Service
    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(service.tint.gradient)
            .frame(width: 20, height: 20)
            .overlay(Image(systemName: service.symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white))
    }
}

struct Sidebar: View {
    @ObservedObject var m = TunesModel.shared
    let pick: (Service) -> Void

    var body: some View {
        List(selection: Binding<String?>(get: { m.service },
                                         set: { n in if let s = services.first(where: { $0.name == n }) { pick(s) } })) {
            Section("Services") {
                ForEach(services, id: \.name) { s in
                    Label { Text(s.name) } icon: { ServiceIcon(service: s) }
                        .tag(Optional(s.name))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !m.now.title.isEmpty { NowPlayingCard(now: m.now).padding(10) }
        }
        .animation(.easeOut(duration: 0.2), value: m.now.title.isEmpty)
    }
}

/// The song playing, at the foot of the sidebar: artwork, title, artist, play/pause and next.
struct NowPlayingCard: View {
    let now: Playback
    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: URL(string: now.artwork)) { img in img.resizable().aspectRatio(contentMode: .fill) }
                placeholder: { Rectangle().fill(.quaternary).overlay(Image(systemName: "music.note").foregroundStyle(.secondary)) }
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(now.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(now.artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { control("playpause") } label: {
                Image(systemName: now.state == "playing" ? "pause.fill" : "play.fill").font(.system(size: 14)).frame(width: 22, height: 22)
            }
            .help(now.state == "playing" ? "Pause" : "Play")
            Button { control("next") } label: {
                Image(systemName: "forward.fill").font(.system(size: 12)).frame(width: 20, height: 22)
            }
            .help("Next")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .padding(8)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
                         NSToolbarDelegate, NSToolbarItemValidation {
    var window: NSWindow!
    var web: WKWebView!
    var panel: NSHostingView<SpotifyPanel>!
    var config: WKWebViewConfiguration!
    var popups: [NSWindow] = []
    var service = services.first { $0.name == TunesModel.shared.service } ?? services[0]

    func applicationDidFinishLaunching(_ n: Notification) {
        config = WKWebViewConfiguration()
        config.websiteDataStore = .default()                       // stay signed in across launches
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.userContentController.add(Player.shared, name: "tunes")
        config.userContentController.addUserScript(WKUserScript(source: pageScript, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = safariUserAgent
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        Player.shared.web = web

        // Like Apple's own apps: a see-through sidebar of services that reaches up under the toolbar,
        // and the page beside it (kept below the toolbar).
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Tunes"
        window.minSize = NSSize(width: 720, height: 460)
        let split = NSSplitViewController()
        let sidebarView = NSHostingController(rootView: Sidebar(pick: { [weak self] s in
            guard let self, s.name != self.service.name else { return }
            self.open(s)
        }))
        sidebarView.sizingOptions = []
        let side = NSSplitViewItem(sidebarWithViewController: sidebarView)
        side.minimumThickness = 230; side.maximumThickness = 320; side.canCollapse = true
        let page = NSViewController()
        page.view = NSView()
        panel = NSHostingView(rootView: SpotifyPanel())
        panel.isHidden = true
        for v in [web!, panel!] {
            v.translatesAutoresizingMaskIntoConstraints = false
            page.view.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: page.view.safeAreaLayoutGuide.topAnchor),
                v.bottomAnchor.constraint(equalTo: page.view.bottomAnchor),
                v.leadingAnchor.constraint(equalTo: page.view.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: page.view.trailingAnchor),
            ])
        }
        split.addSplitViewItem(side)
        split.addSplitViewItem(NSSplitViewItem(viewController: page))
        split.splitView.autosaveName = "TunesSplit"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1240, height: 800))
        window.delegate = self
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "Tunes")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        watchSong()
        window.center()
        window.setFrameAutosaveName("Tunes")
        buildMenu()

        // Ad blocking first, then the last service you used.
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "TunesBlocking",
                                                                encodedContentRuleList: contentRules) { [weak self] list, _ in
            guard let self else { return }
            if let list { self.config.userContentController.add(list) }
            let last = UserDefaults.standard.string(forKey: "service")
            self.open(services.first { $0.name == last } ?? services[0], launching: true)
            self.window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    /// One service plays at a time: leaving the Spotify app pauses it; picking it empties the page.
    func open(_ s: Service, launching: Bool = false) {
        let spotify = SpotifyApp.shared
        if spotify.active && !s.isApp && spotify.running { spotify.command("pause") }
        service = s
        Player.shared.serviceName = s.name
        Player.shared.reset()
        UserDefaults.standard.set(s.name, forKey: "service")
        TunesModel.shared.service = s.name
        window.title = s.name
        spotify.active = s.isApp
        web.isHidden = s.isApp
        panel.isHidden = !s.isApp
        web.load(URLRequest(url: s.url))
        if s.isApp {
            spotify.check()
            spotify.refresh()
            if !launching { spotify.open() }        // picked in the sidebar or menu: bring the app up
        }
    }

    // Back in Tunes (after patching in Terminal, say): look at Spotify again.
    func applicationDidBecomeActive(_ n: Notification) {
        if SpotifyApp.shared.active { SpotifyApp.shared.check(); SpotifyApp.shared.refresh() }
    }

    // Closing the window keeps the music playing (like Spotify); the Dock icon brings it back.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window { sender.orderOut(nil); return false }
        return true
    }
    func windowWillClose(_ n: Notification) { popups.removeAll { $0 === n.object as? NSWindow } }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil); return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // AppleScript properties, answered by the app itself.
    func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
        ["playerState", "currentTrack", "playerPosition", "soundVolume", "shuffling", "serviceName"].contains(key)
    }
    @objc var playerState: String { Player.shared.now.state }
    @objc var currentTrack: TunesTrack { TunesTrack() }
    @objc var playerPosition: Double {
        get { Player.shared.position }
        set { Player.shared.command("seek", newValue) }
    }
    @objc var soundVolume: Int {
        get { Player.shared.now.volume }
        set { Player.shared.command("volume", Double(newValue) / 100) }
    }
    @objc var shuffling: Bool { false }
    @objc var serviceName: String { service.name }

    // A page that went away (reload, another page) stops reporting: start fresh.
    func webView(_ w: WKWebView, didCommit navigation: WKNavigation!) { if w === web { Player.shared.reset() } }

    // Sign-in windows (Google, Apple, Facebook…) open as small windows of their own, so they can
    // hand the sign-in back to the page that opened them.
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: c)
        popup.customUserAgent = safariUserAgent
        popup.uiDelegate = self
        let win = NSWindow(contentRect: popup.frame, styleMask: [.titled, .closable, .resizable],
                           backing: .buffered, defer: false)
        win.contentView = popup
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        popups.append(win)
        return popup
    }
    func webViewDidClose(_ w: WKWebView) { popups.first { $0.contentView === w }?.close() }

    // MARK: Toolbar

    // Sidebar button over the sidebar; back and forward beside the title (the service, and the song
    // under it); reload at the far end.
    private let backID = NSToolbarItem.Identifier("back")
    private let forwardID = NSToolbarItem.Identifier("forward")
    private let reloadID = NSToolbarItem.Identifier("reload")
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, backID, forwardID, .flexibleSpace, reloadID]
    }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, backID, forwardID, .flexibleSpace, .space, reloadID]
    }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let specs: [NSToolbarItem.Identifier: (String, String, Selector)] = [
            backID: ("Back", "chevron.left", #selector(goBack)),
            forwardID: ("Forward", "chevron.right", #selector(goForward)),
            reloadID: ("Reload", "arrow.clockwise", #selector(reload)),
        ]
        guard let (label, symbol, action) = specs[id] else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.target = self
        item.action = action
        item.isBordered = true
        item.isNavigational = id != reloadID
        return item
    }
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case backID: return !service.isApp && web.canGoBack
        case forwardID: return !service.isApp && web.canGoForward
        case reloadID: return !service.isApp
        default: return true
        }
    }

    /// The song under the service's name in the title bar.
    private var songWatch: AnyCancellable?
    private func watchSong() {
        songWatch = TunesModel.shared.$now
            .map { $0.title.isEmpty ? "" : ($0.artist.isEmpty ? $0.title : "\($0.title) — \($0.artist)") }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] text in self?.window.subtitle = text }
    }

    // MARK: Menus

    private func buildMenu() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let top = NSMenuItem(); let m = NSMenu(title: title)
            items.forEach(m.addItem); top.submenu = m; main.addItem(top); return m
        }
        func item(_ t: String, _ s: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: k); i.keyEquivalentModifierMask = mods; return i
        }
        _ = menu("Tunes", [item("About Tunes", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
                           item("Hide Tunes", #selector(NSApplication.hide(_:)), "h"),
                           item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                           .separator(), item("Quit Tunes", #selector(NSApplication.terminate(_:)), "q")])
        _ = menu("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]),
                          .separator(), item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                          item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a")])
        var serviceItems: [NSMenuItem] = []
        for (i, s) in services.enumerated() {
            let it = item(s.name, #selector(pickServiceMenu(_:)), "\(i + 1)")
            it.tag = i
            serviceItems.append(it)
        }
        _ = menu("Service", serviceItems)
        _ = menu("View", [item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
                          .separator(),
                          item("Back", #selector(goBack), "["), item("Forward", #selector(goForward), "]"),
                          item("Home", #selector(goHome), "h", [.command, .shift]), .separator(),
                          item("Reload", #selector(reload), "r")])
        _ = menu("Spotify", [item("Open Spotify", #selector(openSpotify), ""),
                             item("Patch Spotify with SpotX…", #selector(patchSpotify), "")])
        _ = menu("Controls", [item("Play / Pause", #selector(playPause), "p"),
                              item("Next", #selector(nextTrack), String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))),
                              item("Previous", #selector(previousTrack), String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)))])
        let win = menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                                  item("Close", #selector(NSWindow.performClose(_:)), "w"),
                                  item("Show Tunes", #selector(showWindow), "0")])
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }
    @objc func pickServiceMenu(_ sender: NSMenuItem) { if services[sender.tag].name != service.name { open(services[sender.tag]) } }
    @objc func goBack() { if !service.isApp { web.goBack() } }
    @objc func goForward() { if !service.isApp { web.goForward() } }
    @objc func goHome() { open(service) }
    @objc func reload() { if !service.isApp { web.reload() } }
    @objc func playPause() { control("playpause") }
    @objc func nextTrack() { control("next") }
    @objc func previousTrack() { control("previous") }
    @objc func openSpotify() { SpotifyApp.shared.open() }
    @objc func patchSpotify() { SpotifyApp.shared.patch() }
    @objc func showWindow() { window.makeKeyAndOrderFront(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
