// Tunes — music services from the web in one Mac app (YouTube Music, Spotify, SoundCloud, Apple Music,
// Deezer, TIDAL, Amazon Music), readable and controllable by other apps: Island shows its songs like
// Spotify's. Each service is its own real website in a WebKit view (Safari's engine): nothing of theirs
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
import WebKit

struct Service {
    let name: String
    let url: URL
    let symbol: String
}

let services: [Service] = [
    Service(name: "YouTube Music", url: URL(string: "https://music.youtube.com/")!, symbol: "play.rectangle"),
    Service(name: "Spotify", url: URL(string: "https://open.spotify.com/")!, symbol: "waveform"),
    Service(name: "SoundCloud", url: URL(string: "https://soundcloud.com/discover")!, symbol: "cloud"),
    Service(name: "Apple Music", url: URL(string: "https://music.apple.com/")!, symbol: "music.note"),
    Service(name: "Deezer", url: URL(string: "https://www.deezer.com/")!, symbol: "music.quarternote.3"),
    Service(name: "TIDAL", url: URL(string: "https://listen.tidal.com/")!, symbol: "water.waves"),
    Service(name: "Amazon Music", url: URL(string: "https://music.amazon.com/")!, symbol: "music.mic"),
]

/// Safari's own identity: sign-in pages (Google, Apple…) refuse what they think is an embedded web view.
let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
/// Posted whenever the song or play/pause changes, so a listener (Island) can look at once.
let changedNotice = Notification.Name("local.tunes.PlaybackStateChanged")

/// The song as the page last reported it.
struct Playback {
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
    ms.setActionHandler = (action, handler) => { T.handlers[action] = handler; return setHandler(action, handler); };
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
    const playing = (ms && ms.playbackState === 'playing') || (el && !el.paused && !el.ended);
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

  // Commands from Tunes: the site's own actions first, the element itself as a fallback.
  T.command = (cmd, value) => {
    const h = T.handlers, el = media();
    const playing = (ms && ms.playbackState === 'playing') || (el && !el.paused);
    try {
      switch (cmd) {
        case 'playpause': return T.command(playing ? 'pause' : 'play');
        case 'play': h.play ? h.play({ action: 'play' }) : el && el.play(); break;
        case 'pause': h.pause ? h.pause({ action: 'pause' }) : el && el.pause(); break;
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
  // "Advertisement • 1 of 2" under the title in its player bar, or "…continue after the break". (Not the
  // word alone: a song, album or playlist called "Advertisement" must still play.)
  if (location.hostname === 'open.spotify.com') {
    let inAd = false;
    const isAd = () => {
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
    const adKeys = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams'];
    const strip = (o) => {
      if (!o || typeof o !== 'object') return o;
      for (const k of adKeys) if (k in o) delete o[k];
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
    }

    /// The page went away (a new service, a reload): nothing is playing until it says so.
    func reset() { now = Playback(); announce() }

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

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
                         NSToolbarDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var config: WKWebViewConfiguration!
    var servicePicker: NSPopUpButton!
    var popups: [NSWindow] = []
    var service = services[0]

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

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Tunes"
        window.minSize = NSSize(width: 560, height: 420)
        window.contentView = web
        window.delegate = self
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "Tunes")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.center()
        window.setFrameAutosaveName("Tunes")
        buildMenu()

        // Ad blocking first, then the last service you used.
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "TunesBlocking",
                                                                encodedContentRuleList: contentRules) { [weak self] list, _ in
            guard let self else { return }
            if let list { self.config.userContentController.add(list) }
            let last = UserDefaults.standard.string(forKey: "service")
            self.open(services.first { $0.name == last } ?? services[0])
            self.window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    func open(_ s: Service) {
        service = s
        Player.shared.serviceName = s.name
        Player.shared.reset()
        UserDefaults.standard.set(s.name, forKey: "service")
        servicePicker?.selectItem(withTitle: s.name)
        window.subtitle = s.name
        web.load(URLRequest(url: s.url))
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

    private let pickerID = NSToolbarItem.Identifier("service")
    private let navID = NSToolbarItem.Identifier("nav")
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [navID, .flexibleSpace, pickerID] }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [navID, .flexibleSpace, pickerID] }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        if id == pickerID {
            let p = NSPopUpButton(frame: .zero, pullsDown: false)
            for s in services {
                p.addItem(withTitle: s.name)
                p.lastItem?.image = NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)
            }
            p.target = self
            p.action = #selector(pickService(_:))
            p.selectItem(withTitle: service.name)
            servicePicker = p
            item.view = p
            item.label = "Service"
        } else {
            let seg = NSSegmentedControl(images: [NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                                                  NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward")!,
                                                  NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload")!],
                                         trackingMode: .momentary, target: self, action: #selector(navigate(_:)))
            item.view = seg
            item.label = "Navigate"
        }
        return item
    }
    @objc func pickService(_ sender: NSPopUpButton) {
        if let s = services.first(where: { $0.name == sender.titleOfSelectedItem }), s.name != service.name { open(s) }
    }
    @objc func navigate(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 0: web.goBack()
        case 1: web.goForward()
        default: web.reload()
        }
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
        _ = menu("View", [item("Back", #selector(goBack), "["), item("Forward", #selector(goForward), "]"),
                          item("Home", #selector(goHome), "h", [.command, .shift]), .separator(),
                          item("Reload", #selector(reload), "r")])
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
    @objc func goBack() { web.goBack() }
    @objc func goForward() { web.goForward() }
    @objc func goHome() { open(service) }
    @objc func reload() { web.reload() }
    @objc func playPause() { Player.shared.command("playpause") }
    @objc func nextTrack() { Player.shared.command("next") }
    @objc func previousTrack() { Player.shared.command("previous") }
    @objc func showWindow() { window.makeKeyAndOrderFront(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
