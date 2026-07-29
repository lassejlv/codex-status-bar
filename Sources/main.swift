import Cocoa
import Darwin
import ImageIO

// Custom-drawn toggle. NSSwitch can't show its accent inside a menu (the menu's vibrant, non-key
// window draws the implicit accent gray), so we render the track + knob as layers and fill the
// "on" color explicitly. Layer-hosted so the knob can slide on Apple's switch spring (CASpringAnimation),
// with the track color crossfading; CA animations run in the render server, so they play during menu tracking.
final class ToggleView: NSView {
    static let w: CGFloat = 33, h: CGFloat = 16
    private let track = CALayer()
    private let knob = CALayer()
    private var lastToggle = Date.distantPast   // debounce: ignore a re-click within a short window
    private var hovered = false
    var isOn: Bool { didSet { updateState(animated: true) } }
    var onToggle: ((Bool) -> Void)?

    init(isOn: Bool) {
        self.isOn = isOn
        super.init(frame: NSRect(x: 0, y: 0, width: ToggleView.w, height: ToggleView.h))
        layer = CALayer()
        wantsLayer = true
        track.frame = bounds
        track.cornerRadius = bounds.height / 2
        layer?.addSublayer(track)
        let kh = bounds.height - 4, kw = kh + 3   // capsule: a touch wider than tall, like modern macOS
        knob.bounds = CGRect(x: 0, y: 0, width: kw, height: kh)
        knob.cornerRadius = kh / 2
        knob.backgroundColor = NSColor.white.cgColor
        layer?.addSublayer(knob)
        updateState(animated: false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: NSSize { NSSize(width: ToggleView.w, height: ToggleView.h) }

    private func knobCenter() -> CGPoint {
        let kw = knob.bounds.width
        return CGPoint(x: isOn ? bounds.width - kw / 2 - 2 : kw / 2 + 2, y: bounds.height / 2)
    }

    // Track fill. ON = accent. OFF = an explicit mid gray (the system's faint off color disappears on a
    // light menu, and a dynamic NSColor's .cgColor can latch the wrong appearance → white-on-white), so
    // pick black-on-light / white-on-dark from our OWN effectiveAppearance. Hover nudges it darker.
    private func trackColor() -> CGColor {
        if isOn {
            let accent = NSColor.controlAccentColor
            return (hovered ? (accent.blended(withFraction: 0.10, of: .white) ?? accent) : accent).cgColor
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let base: CGFloat = dark ? 1.0 : 0.0
        let alpha: CGFloat = (dark ? 0.30 : 0.34) + (hovered ? 0.10 : 0)
        return NSColor(white: base, alpha: alpha).cgColor
    }

    private func updateState(animated: Bool) {
        let toColor = trackColor()
        let toPos = knobCenter()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated {
            let spring = CASpringAnimation(keyPath: "position")
            spring.fromValue = NSValue(point: knob.presentation()?.position ?? knob.position)
            spring.toValue = NSValue(point: toPos)
            spring.damping = 16; spring.stiffness = 260; spring.mass = 1; spring.initialVelocity = 0
            spring.duration = spring.settlingDuration
            knob.add(spring, forKey: "position")
            let col = CABasicAnimation(keyPath: "backgroundColor")
            col.fromValue = track.presentation()?.backgroundColor ?? track.backgroundColor
            col.toValue = toColor
            col.duration = 0.2
            track.add(col, forKey: "backgroundColor")
        }
        knob.position = toPos
        track.backgroundColor = toColor
        CATransaction.commit()
    }

    // Recolor when the view actually lands in the menu (its effectiveAppearance only resolves to the
    // menu's light/dark then, not at init), so the off gray matches the menu it's drawn on.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateState(animated: false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; updateState(animated: false) }
    override func mouseExited(with event: NSEvent) { hovered = false; updateState(animated: false) }

    override func mouseDown(with event: NSEvent) {
        guard Date().timeIntervalSince(lastToggle) > 0.1 else { return }
        lastToggle = Date()
        isOn.toggle()
        onToggle?(isOn)
    }
}

// A session row as a custom view so a flexible spacer can pin the timer + pill to the true trailing
// edge (a plain menu-item title can't cross the menu's reserved shortcut/submenu-arrow column).
// Layout: [icon] name  <spacer>  timer  [pill], with timer+pill pinned right via autoresizing.
final class SessionRowView: NSView {
    let id: String
    var onClick: (() -> Void)?
    private let iconView = NSImageView()
    private let spinner = NSProgressIndicator()
    private let nameField = NSTextField(labelWithString: "")
    private let timerField = NSTextField(labelWithString: "")
    private let pillView = NSImageView()
    private let pad: CGFloat = 14, iconSize: CGFloat = 16, rowH: CGFloat = 24
    private let highlightView = NSVisualEffectView()  // system selection material = exact native highlight
    private var hovered = false
    private var iconBaseTint: NSColor?       // tint when not hovered (template icons); white on hover
    private var pillNormal: NSImage?, pillSelected: NSImage?
    private var nameText = "", branchText = ""

    init(id: String, width: CGFloat) {
        self.id = id
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: rowH))
        autoresizingMask = [.width]
        highlightView.material = .selection
        highlightView.state = .active
        highlightView.isEmphasized = true
        highlightView.wantsLayer = true
        highlightView.layer?.cornerRadius = 5
        highlightView.isHidden = true
        addSubview(highlightView)
        iconView.frame = NSRect(x: pad, y: (rowH - iconSize) / 2, width: iconSize, height: iconSize)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.autoresizingMask = [.maxXMargin]
        addSubview(iconView)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.frame = iconView.frame
        spinner.autoresizingMask = [.maxXMargin]
        spinner.isHidden = true
        addSubview(spinner)
        nameField.font = .menuFont(ofSize: 0)
        nameField.textColor = .labelColor
        nameField.lineBreakMode = .byTruncatingTail
        nameField.frame = NSRect(x: pad + iconSize + 8, y: (rowH - 16) / 2, width: 160, height: 16)
        nameField.autoresizingMask = [.maxXMargin]
        addSubview(nameField)
        timerField.font = NSFont.monospacedSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize - 2, weight: .regular)
        timerField.textColor = .secondaryLabelColor
        timerField.alignment = .right
        timerField.autoresizingMask = [.minXMargin]
        addSubview(timerField)
        pillView.imageScaling = .scaleNone
        pillView.autoresizingMask = [.minXMargin]
        addSubview(pillView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(icon: NSImage?, iconTint: NSColor?, spinning: Bool, name: String, branch: String, timer: String?,
                   pillNormal: NSImage?, pillSelected: NSImage?, pillInset: CGFloat, timerGap: CGFloat) {
        let w = bounds.width
        iconView.image = icon
        iconBaseTint = iconTint
        iconView.contentTintColor = hovered ? .white : iconTint
        if spinning {
            iconView.isHidden = true
            spinner.isHidden = false
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            iconView.isHidden = false
        }
        nameText = name; branchText = branch
        renderName()
        self.pillNormal = pillNormal; self.pillSelected = pillSelected
        let pill = hovered ? pillSelected : pillNormal
        var pillLeft = w - pillInset
        if let pill = pill {
            pillView.isHidden = false
            pillView.image = pill
            pillView.frame = NSRect(x: w - pillInset - pill.size.width, y: (rowH - pill.size.height) / 2,
                                    width: pill.size.width, height: pill.size.height)
            pillLeft = pillView.frame.minX
        } else { pillView.isHidden = true }
        if let timer = timer {
            timerField.isHidden = false
            timerField.stringValue = timer
            // Fit the column to the text (mono font, right edge anchored at the pill): a fixed-width
            // column reserved ~50pt of blank space that pixel-truncated the name · branch next to it.
            let font = timerField.font ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            let tw = ceil(timer.size(withAttributes: [.font: font]).width) + 2
            // The timer font is 2pt smaller than the name font; equal-height boxes at the same y center
            // the text, which leaves the smaller font's baseline higher and the digits visibly floating
            // next to the name. Offset the frame so the two baselines coincide.
            let nf = nameField.font ?? NSFont.menuFont(ofSize: 0)
            let baseline = { (f: NSFont) in (16 - (f.ascender - f.descender)) / 2 - f.descender }
            let dy = baseline(nf) - baseline(font)
            timerField.frame = NSRect(x: pillLeft - timerGap - tw, y: (rowH - 16) / 2 + dy, width: tw, height: 16)
        } else { timerField.isHidden = true }
        // Name stretches to whatever the timer/pill leave free (branch text made the fixed 160 tight);
        // pixel truncation via the paragraph style handles overflow.
        let nameRight = timer != nil ? timerField.frame.minX : pillLeft
        nameField.frame.size.width = max(40, nameRight - timerGap - nameField.frame.minX)
    }
    // name in the label color, " · branch" dimmed — mirrored on hover, where setting textColor
    // can't restyle an attributed string.
    private func renderName() {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        // Barely-overflowing text otherwise gets its tracking silently condensed to fit ("default
        // tightening"), so the same name renders visibly squished on a row whose timer narrows the
        // field. Constant tracking on every row; overflow shows an honest ellipsis instead.
        para.allowsDefaultTighteningForTruncation = false
        let font = NSFont.menuFont(ofSize: 0)
        let text = NSMutableAttributedString(string: nameText, attributes: [
            .font: font, .paragraphStyle: para,
            .foregroundColor: hovered ? NSColor.white : .labelColor,
        ])
        if !branchText.isEmpty {
            text.append(NSAttributedString(string: " · " + branchText, attributes: [
                .font: font, .paragraphStyle: para,
                .foregroundColor: hovered ? NSColor.white.withAlphaComponent(0.75) : .secondaryLabelColor,
            ]))
        }
        nameField.attributedStringValue = text
    }
    // Custom views don't get the menu's automatic hover highlight, so draw it ourselves.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }
    private func setHover(_ h: Bool) {
        hovered = h
        highlightView.isHidden = !h
        renderName()
        timerField.textColor = h ? .white : .secondaryLabelColor
        iconView.contentTintColor = h ? .white : iconBaseTint
        if !pillView.isHidden { pillView.image = h ? pillSelected : pillNormal }
    }
    override func layout() {
        super.layout()
        highlightView.frame = bounds.insetBy(dx: 5, dy: 0)
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

final class StatusController: NSObject, NSMenuDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let stateDir: String = {
        let home = ProcessInfo.processInfo.environment["CODEX_STATUSBAR_HOME"] ?? NSHomeDirectory()
        return (home as NSString).appendingPathComponent(".codex/statusbar/state.d")
    }()
    let codexDesktopBundleID = "com.openai.codex"
    var installPromptVisible = false

    var pollTimer: Timer?
    var animTimer: Timer?
    var stateWatcher: DispatchSourceFileSystemObject?
    var pendingStateRefresh: DispatchWorkItem?
    var codexDesktopIsRunning = false

    let launchedAt = Date()
    var notNeededSince: Date?
    let launchGrace: TimeInterval = 5   // settle time after launch before we may quit
    let idleQuitDelay: TimeInterval = 3 // "not needed" must persist this long before quitting
    // "Hide idle after" setting (seconds): hide a resting session's ROW once it's been quiet this long.
    // Render-only — it never deletes the file or affects liveness (that's pid-driven now), and the
    // most-recent session is always kept visible (floor at one). 0 = Never. Defaults to 30 min.
    var stalePruneAge: TimeInterval { UserDefaults.standard.object(forKey: "hideIdleAfter") as? Double ?? 900 }

    struct Session {
        var id: String, state: String, label: String, project: String, transcript: String, turnID: String
        var animation: PetAnimation
        var cwd: String         // session working directory; "" on pre-upgrade files
        var entrypoint: String  // reliable surface hint when Codex exposes one
        var termProgram: String // TERM_PROGRAM for CLI sessions: "Apple_Terminal", "iTerm.app", …
        var pid: Int32          // parent Codex process; kill(pid,0) drives CLI liveness
        var started: Bool       // true once the session had real activity (a prompt/tool); a merely-opened
                                // conversation seeds started=false and stays out of the dropdown.
        var startedAt: Double, ts: Double
        var eff: String = ""   // effective state, recomputed once per tick in evaluate()
        var branch: String = ""      // git branch (or short SHA when detached); "" outside a repo
        var displayName: String = "" // project, parent-qualified when two live sessions share a name

        init(json o: [String: Any], id: String) {
            self.id = id
            self.state = o["state"] as? String ?? "idle"
            self.label = o["label"] as? String ?? ""
            self.animation = (o["animation"] as? String).flatMap(PetAnimation.init(rawValue:))
                ?? PetAnimation.fallback(state: self.state, label: self.label)
            self.project = o["project"] as? String ?? ""
            self.transcript = o["transcript"] as? String ?? ""
            self.turnID = o["turnId"] as? String ?? ""
            self.cwd = o["cwd"] as? String ?? ""
            self.entrypoint = o["surface"] as? String ?? o["entrypoint"] as? String ?? ""
            self.termProgram = o["term_program"] as? String ?? ""
            self.pid = Int32(truncatingIfNeeded: (o["pid"] as? NSNumber)?.intValue ?? 0)
            self.started = o["started"] as? Bool ?? false
            self.startedAt = (o["startedAt"] as? NSNumber)?.doubleValue ?? 0
            self.ts = (o["ts"] as? NSNumber)?.doubleValue ?? 0
        }
    }
    var sessions: [String: Session] = [:]  // id -> latest parsed per-session state
    var fileMTimes: [String: Date] = [:]   // "<id>.json" -> last-parsed mtime (re-parse only on change)
    var menuIsOpen = false                  // refresh the dropdown's per-session timers only while open
    var sessionMenuItems: [(item: NSMenuItem, id: String)] = []
    var activeBase = ""        // label without the elapsed clock
    var startedAt: Double = 0  // unix seconds the current turn began (0 = no clock)
    var activeAnimation = PetAnimation.idle
    var animationStartedAt: Double = Date().timeIntervalSince1970
    var activeDotColor: NSColor?
    var lastRenderedTitle: String?
    var lastAnimationEnabled: Bool?
    var needsRender = true

    struct TranscriptProbe {
        let path: String
        let turnID: String
        let size: UInt64
        let modifiedAt: Date
        let aborted: Bool
    }
    var transcriptProbes: [String: TranscriptProbe] = [:]

    let amber = NSColor(srgbRed: 0.95, green: 0.73, blue: 0.18, alpha: 1) // "awaiting permission" yellow dot
    var animateIcon = true
    var showTimer = false
    var petDisplaySize = PetDisplaySize.normal

    override init() {
        super.init()
        let d = UserDefaults.standard
        if d.object(forKey: "showTimer") != nil { showTimer = d.bool(forKey: "showTimer") }
        if d.object(forKey: "animateIcon") != nil { animateIcon = d.bool(forKey: "animateIcon") }
        if d.object(forKey: "petIconSize") != nil {
            petDisplaySize = PetDisplaySize.from(persistedPoints: d.integer(forKey: "petIconSize"))
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        codexDesktopIsRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == codexDesktopBundleID
        }
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.addObserver(self, selector: #selector(workspaceApplicationLaunched(_:)),
                                           name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(workspaceApplicationTerminated(_:)),
                                           name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        startStateWatcher()
        render(label: "", animation: .idle, labelStartedAt: 0,
               animationStartedAt: launchedAt.timeIntervalSince1970)
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.showInstallPromptIfNeeded() }
    }

    var currentVersion: String { (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0" }

    var hooksURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/hooks.json") }
    var codexConfigURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml") }
    var petsURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/pets", isDirectory: true) }
    var hookHelperPath: String? { Bundle.main.path(forResource: "CodexStatusHook", ofType: nil) }
    var hooksAreInstalled: Bool {
        guard let data = try? Data(contentsOf: hooksURL) else { return false }
        return String(decoding: data, as: UTF8.self).contains(HookConfiguration.marker)
    }

    func showInstallPromptIfNeeded() {
        guard !hooksAreInstalled, !UserDefaults.standard.bool(forKey: "hookPromptShown") else { return }
        UserDefaults.standard.set(true, forKey: "hookPromptShown")
        installPromptVisible = true
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Install Codex status hooks?"
        alert.informativeText = "Codex Status Bar will add eight local command hooks to ~/.codex/hooks.json, including subagent start and stop. Existing hooks are preserved. The hooks write only task status metadata under ~/.codex/statusbar and never read your conversation."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Not Now")
        let response = alert.runModal()
        installPromptVisible = false
        if response == .alertFirstButtonReturn { installHooks() }
    }

    @objc func installHooks() {
        guard let helper = hookHelperPath else {
            showInstallError("The bundled CodexStatusHook helper is missing. Rebuild or reinstall the app.")
            return
        }
        do {
            let existing = FileManager.default.fileExists(atPath: hooksURL.path) ? try Data(contentsOf: hooksURL) : nil
            let installed = try HookConfiguration.install(existing: existing, helperPath: helper)
            try FileManager.default.createDirectory(at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let existing {
                let backup = hooksURL.appendingPathExtension("bak-codex-statusbar")
                if !FileManager.default.fileExists(atPath: backup.path) { try existing.write(to: backup, options: .atomic) }
            }
            try installed.write(to: hooksURL, options: .atomic)
            let alert = NSAlert()
            alert.messageText = "Hooks installed"
            alert.informativeText = "Open /hooks in Codex, review the new Codex Status Bar commands, and trust them. Codex will skip the hooks until you approve them."
            alert.addButton(withTitle: "Got It")
            alert.runModal()
        } catch {
            showInstallError("Codex Status Bar left your configuration unchanged. \(error.localizedDescription)\n\nFile: \(hooksURL.path)")
        }
    }

    @objc func uninstallHooks() {
        let alert = NSAlert()
        alert.messageText = "Remove Codex status hooks?"
        alert.informativeText = "Only commands marked as Codex Status Bar hooks will be removed from ~/.codex/hooks.json."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            guard FileManager.default.fileExists(atPath: hooksURL.path) else { return }
            let existing = try Data(contentsOf: hooksURL)
            let updated = try HookConfiguration.uninstall(existing: existing)
            try updated.write(to: hooksURL, options: .atomic)
        } catch {
            showInstallError("Codex Status Bar left your configuration unchanged. \(error.localizedDescription)")
        }
    }

    func showInstallError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Hook update failed"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // Numeric component-wise compare so "0.0.10" > "0.0.9".
    func versionIsNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: menu

    // The poll timer runs in .common mode, so it keeps firing while the menu tracks; we use that
    // to live-update the per-session elapsed clocks. menuNeedsUpdate rebuilds the rows on each open.
    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
    }
    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        sessionMenuItems.removeAll()
    }

    // The session SET only changes on reopen (NSMenu can't add/remove rows reliably mid-track).
    func refreshOpenMenuRows() {
        let now = Date().timeIntervalSince1970
        for (item, id) in sessionMenuItems {
            guard let s = sessions[id], let v = item.view as? SessionRowView else { continue }
            let eff = s.eff.isEmpty ? effectiveState(s, now: now) : s.eff
            configureSessionRow(v, s, eff: eff)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        sessionMenuItems.removeAll()
        let now = Date().timeIntervalSince1970
        // Gate ONLY the desktop app: opening/clicking a conversation there seeds an idle session without
        // real activity (the click-through clutter), so a desktop session stays out of the dropdown until
        // a prompt/tool fires (started=true). CLI / terminal / editor sessions are launched deliberately,
        // so they surface the moment they start. Any active state counts as started too (and covers
        // pre-upgrade files with no flag).
        let allOrdered = sessions.values.sorted { $0.ts > $1.ts }   // most-recent first
        let ordered = allOrdered.filter { s in
                let eff = s.eff.isEmpty ? effectiveState(s, now: now) : s.eff
                let resting = !(eff == "permission" || StatusPolicy.isWorking(eff))
                let gated = s.entrypoint == "codex-desktop"   // only the desktop app is gated
                return !gated || s.started || !resting
            }
        // Hide rows idle past the threshold, but ALWAYS keep the most-recent started session (floor at
        // one) so the dropdown never goes empty while a session is alive. Hiding is render-only; the file
        // (and thus liveness) is untouched — see stalePruneAge and the pid-driven reap in evaluate().
        var visible = ordered.filter { s in
            let eff = s.eff.isEmpty ? effectiveState(s, now: now) : s.eff
            let resting = !(eff == "permission" || StatusPolicy.isWorking(eff))
            return !(stalePruneAge > 0 && resting && now - s.ts > stalePruneAge)
        }
        if visible.isEmpty, let lead = ordered.first { visible = [lead] }   // floor: never empty while alive

        if !visible.isEmpty {
            menu.addItem(header("Sessions"))
            for s in visible {
                let eff = s.eff.isEmpty ? effectiveState(s, now: now) : s.eff
                let view = SessionRowView(id: s.id, width: CGFloat(uiConfig()["boxWidth"] ?? 300))
                let sid = s.id, ep = s.entrypoint, tp = s.termProgram
                view.onClick = { [weak self] in menu.cancelTracking(); self?.openSession(sid, entrypoint: ep, termProgram: tp) }
                configureSessionRow(view, s, eff: eff)
                let it = NSMenuItem()
                it.view = view
                menu.addItem(it)
                sessionMenuItems.append((it, s.id))  // kept so tick() can live-update the timers
            }
            menu.addItem(.separator())
        } else if codexDesktopRunning() {
            // No live session to pin, but the desktop app is up — give a way to jump back in.
            menu.addItem(header("Sessions"))
            let open = NSMenuItem(title: "Open Codex", action: #selector(openCodex), keyEquivalent: "")
            open.target = self
            menu.addItem(open)
            menu.addItem(.separator())
        }

        menu.addItem(header("Options"))
        menu.addItem(toggleRow(title: "Show timer", isOn: showTimer) { [weak self] on in
            self?.showTimer = on
            UserDefaults.standard.set(on, forKey: "showTimer")
            self?.applyTitle()
        })
        menu.addItem(toggleRow(title: "Animate pet", isOn: animateIcon) { [weak self] on in
            self?.animateIcon = on
            UserDefaults.standard.set(on, forKey: "animateIcon")
            self?.animTimer?.invalidate(); self?.animTimer = nil
            self?.evaluate()
        })

        let petItem = NSMenuItem(title: "Pet", action: nil, keyEquivalent: "")
        let petMenu = NSMenu()
        let pets = availablePets()
        if pets.isEmpty {
            let empty = NSMenuItem(title: "No local pets found", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            petMenu.addItem(empty)
        } else {
            for pet in pets {
                let item = NSMenuItem(title: pet.displayName, action: #selector(selectPet(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = pet.id
                item.state = pet.id == selectedPet?.id ? .on : .off
                petMenu.addItem(item)
            }
        }
        petItem.submenu = petMenu
        menu.addItem(petItem)

        let petSizeItem = NSMenuItem(title: "Pet size", action: nil, keyEquivalent: "")
        let petSizeMenu = NSMenu()
        for size in PetDisplaySize.allCases {
            let item = NSMenuItem(title: size.title, action: #selector(selectPetSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = size.rawValue
            item.state = size == petDisplaySize ? .on : .off
            petSizeMenu.addItem(item)
        }
        petSizeItem.submenu = petSizeMenu
        menu.addItem(petSizeItem)

        let reloadPetItem = NSMenuItem(title: "Reload pet", action: #selector(reloadPet), keyEquivalent: "")
        reloadPetItem.target = self
        menu.addItem(reloadPetItem)

        menu.addItem(.separator())
        let hooksItem = NSMenuItem(title: hooksAreInstalled ? "Reinstall Hooks…" : "Install Hooks…", action: #selector(installHooks), keyEquivalent: "")
        hooksItem.target = self
        menu.addItem(hooksItem)
        if hooksAreInstalled {
            let uninstall = NSMenuItem(title: "Uninstall Hooks…", action: #selector(uninstallHooks), keyEquivalent: "")
            uninstall.target = self
            menu.addItem(uninstall)
        }
        if !hooksAreInstalled {
            let trust = NSMenuItem(title: "After install: review with /hooks", action: nil, keyEquivalent: "")
            trust.isEnabled = false
            menu.addItem(trust)
        }
        menu.addItem(NSMenuItem(title: "Version \(currentVersion)", action: nil, keyEquivalent: ""))
        let q = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        q.target = self
        menu.addItem(q)
    }

    func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: title) }
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }

    func toggleRow(title: String, qualifier: String? = nil, isOn: Bool, onToggle: @escaping (Bool) -> Void) -> NSMenuItem {
        let width = CGFloat(uiConfig()["boxWidth"] ?? 300), height: CGFloat = 24, leftInset: CGFloat = 14, rightInset: CGFloat = 12
        let row = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        row.autoresizingMask = [.width]

        let labelFont = NSFont.menuFont(ofSize: 0)
        let label = NSTextField(labelWithString: title)
        label.font = labelFont
        label.textColor = .labelColor
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: leftInset, y: (height - label.frame.height) / 2))
        label.autoresizingMask = [.maxXMargin]
        row.addSubview(label)

        let toggle = ToggleView(isOn: isOn)
        toggle.onToggle = onToggle
        let toggleX = width - toggle.frame.width - rightInset
        toggle.setFrameOrigin(NSPoint(x: toggleX, y: (height - toggle.frame.height) / 2))
        toggle.autoresizingMask = [.minXMargin]
        row.addSubview(toggle)

        // Optional trailing qualifier ("5 min+") pinned just left of the toggle, in the SAME font/size/color
        // and right-alignment as the session-row timer, so the two read as the same kind of trailing note.
        if let qualifier = qualifier {
            let qW: CGFloat = 74, gap: CGFloat = 8
            let q = NSTextField(labelWithString: qualifier)
            q.font = NSFont.monospacedSystemFont(ofSize: labelFont.pointSize - 2, weight: .regular)
            q.textColor = .secondaryLabelColor
            q.alignment = .right
            q.frame = NSRect(x: toggleX - gap - qW, y: (height - 16) / 2, width: qW, height: 16)
            q.autoresizingMask = [.minXMargin]
            row.addSubview(q)
        }

        let item = NSMenuItem()
        item.view = row
        return item
    }

    func sessionMenuLine(_ s: Session) -> String {
        let now = Date().timeIntervalSince1970
        let eff = s.eff.isEmpty ? effectiveState(s, now: now) : s.eff  // cached by evaluate() each tick
        // The icon carries the state (spinner / amber dot / caret); the row text is just the project,
        // plus a live timer while working since the spinner can't convey elapsed.
        var line = truncated(sessionName(s))
        if !s.branch.isEmpty { line += " · " + truncated(s.branch, max: 22, keep: 20) }
        if StatusPolicy.isWorking(eff), s.startedAt > 0 {
            line += "  " + elapsed(max(0, Int(now - s.startedAt)))
        }
        return line
    }

    // Live layout knobs read fresh from ~/.codex/statusbar/uiconfig.json each render, so numeric
    // tweaks (timer column, pill offset, gap) take effect on the next menu open with NO rebuild.
    func uiConfig() -> [String: Double] {
        let p = (NSHomeDirectory() as NSString).appendingPathComponent(".codex/statusbar/uiconfig.json")
        guard let d = FileManager.default.contents(atPath: p),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return j.compactMapValues { ($0 as? NSNumber)?.doubleValue }
    }

    func configureSessionRow(_ v: SessionRowView, _ s: Session, eff: String) {
        let cfg = uiConfig()
        let now = Date().timeIntervalSince1970
        // Generous cap: the row's pixel truncation does the real limiting now that the name field
        // sizes to the free space; this only guards against pathological strings.
        let nameMax = Int(cfg["nameMax"] ?? 30)
        let working = StatusPolicy.isWorking(eff) && s.startedAt > 0
        let resting = !(eff == "permission" || StatusPolicy.isWorking(eff))  // the dim caret
        let tag = surfaceTag(s.entrypoint)
        v.configure(icon: sessionSymbol(s, eff: eff),
                    iconTint: resting ? .tertiaryLabelColor : .labelColor,  // caret dim; spinner matches the name font; amber image ignores tint
                    spinning: StatusPolicy.isWorking(eff),
                    name: truncated(sessionName(s), max: nameMax, keep: nameMax),
                    branch: truncated(s.branch, max: 22, keep: 20),
                    timer: working ? elapsed(max(0, Int(now - s.startedAt))) : nil,
                    pillNormal: tag.isEmpty ? nil : pillImage(tag),
                    pillSelected: tag.isEmpty ? nil : pillImage(tag, selected: true),
                    pillInset: CGFloat(cfg["pillInset"] ?? 12),
                    timerGap: CGFloat(cfg["timerGap"] ?? 10))
        // Truncated rows stay inspectable: full name, branch, and path on hover.
        var tip = sessionName(s)
        if !s.branch.isEmpty { tip += " · " + s.branch }
        if !s.cwd.isEmpty { tip += "\n" + s.cwd }
        v.toolTip = tip
    }

    func statusText(_ s: Session, eff: String) -> String {
        switch eff {
        case "permission":       return "Awaiting permission"
        case "thinking", "tool", "subagent": return StatusPolicy.displayLabel(state: s.state, storedLabel: s.label)
        default:                 return s.state == "done" ? "Done" : "Idle"
        }
    }

    // Just the repo/cwd (parent-qualified on a name collision); the surface (CLI/APP) renders as a
    // trailing badge instead of inline.
    func sessionName(_ s: Session) -> String {
        if !s.displayName.isEmpty { return s.displayName }
        return s.project.isEmpty ? "session" : s.project
    }

    // Keep surface pills uniform and avoid claiming more precision than the helper can prove.
    func surfaceTag(_ entrypoint: String) -> String {
        switch entrypoint {
        case "codex-desktop": return "APP"
        case "":               return ""
        default:               return "CLI"
        }
    }

    // CLI/APP pill rendered as an image so it can sit inside the row text (right after the timer)
    // rather than as a system badge pinned to the menu edge with a fixed, uncloseable gap.
    func pillImage(_ text: String, selected: Bool = false) -> NSImage {
        let t = text as NSString
        let font = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)  // mono -> 3 chars = uniform width
        let pad: CGFloat = 7, h: CGFloat = 15
        let cfg = uiConfig()
        let dy = CGFloat(cfg["pillTextY"] ?? -1)  // negative nudges the text down (it reads top-heavy)
        // Pill bg is a tunable gray per mode (black-on-light / white-on-dark at a low alpha) so light
        // mode can be lightened independently. On a selected (blue) row it's a light translucent pill.
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let bgAlpha = CGFloat(cfg[dark ? "pillBgDark" : "pillBgLight"] ?? (dark ? 0.14 : 0.10))
        let bg = selected ? NSColor.white.withAlphaComponent(0.22)
                          : (dark ? NSColor.white : NSColor.black).withAlphaComponent(bgAlpha)
        let fg = selected ? NSColor.white : NSColor.labelColor
        let w = ceil(t.size(withAttributes: [.font: font]).width) + pad * 2
        return NSImage(size: NSSize(width: w, height: h), flipped: false) { rect in
            bg.setFill()
            NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2).fill()
            let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
            let ts = t.size(withAttributes: a)
            t.draw(at: NSPoint(x: (rect.width - ts.width) / 2, y: (rect.height - ts.height) / 2 + dy), withAttributes: a)
            return true
        }
    }

    func sessionSymbol(_ s: Session, eff: String) -> NSImage? {
        switch eff {
        case "permission":       return symbolImage("exclamationmark.circle.fill", tint: amber)
        case "thinking", "tool", "subagent": return nil
        default:                 return restingCaret   // done/idle merged: dim "ready for input" caret
        }
    }

    // The shell-style prompt caret (U+276F) is dimmed and centered in
    // a square that matches the spinner gutter so the resting rows align with the working ones.
    lazy var restingCaret: NSImage? = {
        let glyph = "\u{276F}" as NSString
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let side: CGFloat = 15
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
            let g = glyph.size(withAttributes: attrs)
            glyph.draw(at: NSPoint(x: (side - g.width) / 2, y: (side - g.height) / 2), withAttributes: attrs)
            return true
        }
        img.isTemplate = true   // tint via contentTintColor: dim (tertiary) normally, white on hover
        return img
    }()

    func symbolImage(_ name: String, tint: NSColor? = nil) -> NSImage? {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        if let tint = tint, #available(macOS 12.0, *) {
            return img.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint]))
        }
        img.isTemplate = true
        return img
    }

    // Keep the bar narrow: over `max` chars, show the first `keep` + an ellipsis (full text stays in the tooltip).
    func truncated(_ s: String, max: Int = 20, keep: Int = 18) -> String {
        s.count > max ? String(s.prefix(keep)) + "…" : s
    }

    // Rank a session's EFFECTIVE state for surfacing (higher = more important), so a session
    // awaiting YOUR permission is never hidden behind one merely thinking. `eff` only ever yields
    // permission / thinking / tool / subagent / idle (done collapses to idle).
    func priority(of eff: String) -> Int {
        StatusPolicy.priority(of: eff)
    }

    // Compact elapsed time: "1m 1s" / "43s".
    func elapsed(_ secs: Int) -> String {
        let m = secs / 60, s = secs % 60
        return m > 0 ? "\(m)m \(s)s" : "\(s)s"
    }

    @objc func quit() { NSApp.terminate(nil) }

    @objc func selectPet(_ sender: NSMenuItem) {
        guard let petID = sender.representedObject as? String else { return }
        let config = (try? String(contentsOf: codexConfigURL, encoding: .utf8)) ?? ""
        guard let updated = PetAssetLocator.configSelectingPet(configText: config, petID: petID) else {
            showPetError("The selected pet could not be written to \(codexConfigURL.path).")
            return
        }
        do {
            let permissions = (try? FileManager.default.attributesOfItem(atPath: codexConfigURL.path)[.posixPermissions]) as? NSNumber
            try FileManager.default.createDirectory(at: codexConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updated.write(to: codexConfigURL, atomically: true, encoding: .utf8)
            if let permissions {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: codexConfigURL.path)
            }
            selectedPet = loadSelectedPet()
            invalidatePetRenderCache()
            evaluate()
        } catch {
            showPetError("Codex Status Bar could not save your pet selection. \(error.localizedDescription)")
        }
    }

    @objc func selectPetSize(_ sender: NSMenuItem) {
        guard let points = sender.representedObject as? Int else { return }
        petDisplaySize = PetDisplaySize.from(persistedPoints: points)
        UserDefaults.standard.set(petDisplaySize.points, forKey: "petIconSize")
        invalidatePetRenderCache()
        evaluate()
    }

    @objc func reloadPet() {
        selectedPet = loadSelectedPet()
        invalidatePetRenderCache()
        evaluate()
    }

    func showPetError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Pet update failed"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc func openCodex() {
        let ws = NSWorkspace.shared
        if let url = ws.urlForApplication(withBundleIdentifier: "com.openai.codex") {
            ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // Desktop rows focus Codex. CLI rows focus the originating terminal when it is known.
    func openSession(_ id: String, entrypoint: String, termProgram: String) {
        if entrypoint == "codex-desktop" { openCodex(); return }
        // Map TERM_PROGRAM to a name `open -a` understands; most terminals match verbatim.
        let app: String
        switch termProgram {
        case "Apple_Terminal": app = "Terminal"
        case "iTerm.app":      app = "iTerm"
        case "vscode":         app = "Visual Studio Code"
        case "WarpTerminal":   app = "Warp"
        case "":               return  // unknown surface, nothing to focus
        default:               app = termProgram  // Ghostty, WezTerm, Tabby, Hyper, kitty, …
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", app]
        try? p.run()
    }

    @objc func workspaceApplicationLaunched(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == codexDesktopBundleID else { return }
        codexDesktopIsRunning = true
        notNeededSince = nil
    }

    @objc func workspaceApplicationTerminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == codexDesktopBundleID else { return }
        codexDesktopIsRunning = false
        checkLifecycle()
    }

    func startStateWatcher() {
        guard stateWatcher == nil else { return }
        let descriptor = Darwin.open(stateDir, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename],
            queue: .main
        )
        watcher.setEventHandler { [weak self] in
            guard let self, let watcher = self.stateWatcher else { return }
            let flags = watcher.data
            if flags.contains(.delete) || flags.contains(.rename) {
                watcher.cancel()
                self.stateWatcher = nil
                try? FileManager.default.createDirectory(atPath: self.stateDir, withIntermediateDirectories: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.startStateWatcher() }
            }
            self.scheduleStateRefresh()
        }
        watcher.setCancelHandler { Darwin.close(descriptor) }
        watcher.resume()
        stateWatcher = watcher
    }

    func scheduleStateRefresh() {
        pendingStateRefresh?.cancel()
        let refresh = DispatchWorkItem { [weak self] in
            self?.pendingStateRefresh = nil
            self?.tick()
        }
        pendingStateRefresh = refresh
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: refresh)
    }


    // MARK: state polling

    func tick() {
        reloadSessions()
        evaluate()
        checkLifecycle()
        if menuIsOpen { refreshOpenMenuRows() }
    }

    // The .json session files currently in state.d/ (ignores the .tmp files mid-write).
    func stateFileNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: stateDir)) ?? []).filter { $0.hasSuffix(".json") }
    }

    // Refresh `sessions` from state.d/, re-parsing only files whose mtime changed (writes are
    // atomic renames, so a content update bumps mtime and is never read torn).
    func reloadSessions() {
        let fm = FileManager.default
        let files = stateFileNames()
        let present = Set(files)
        for key in Array(fileMTimes.keys) where !present.contains(key) {
            fileMTimes[key] = nil
            sessions[(key as NSString).deletingPathExtension] = nil
        }
        for f in files {
            let full = (stateDir as NSString).appendingPathComponent(f)
            guard let attrs = try? fm.attributesOfItem(atPath: full),
                  let m = attrs[.modificationDate] as? Date else { continue }
            if fileMTimes[f] == m { continue }
            fileMTimes[f] = m
            guard let data = fm.contents(atPath: full),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let id = (f as NSString).deletingPathExtension
            let s = Session(json: o, id: id)
            sessions[id] = s
        }
    }

    func evaluate() {
        let now = Date().timeIntervalSince1970

        for id in Array(sessions.keys) {
            guard var s = sessions[id] else { continue }
            s.eff = effectiveState(s, now: now)   // compute once per tick; the menu + tooltip reuse it
            // CLI state follows the parent process. Desktop shares a long-lived host process, so its
            // idle rows expire by age instead of remaining forever.
            let desktopExpired = s.entrypoint == "codex-desktop" && s.eff == "idle"
                && stalePruneAge > 0 && now - s.ts > stalePruneAge
            let dead = desktopExpired || (s.pid > 0 ? !pidAlive(s.pid)
                : (s.eff == "idle" && stalePruneAge > 0 && now - s.ts > stalePruneAge))
            if dead {
                try? FileManager.default.removeItem(atPath: (stateDir as NSString).appendingPathComponent(id + ".json"))
                sessions[id] = nil; fileMTimes[id + ".json"] = nil
                continue
            }
            sessions[id] = s
        }
        transcriptProbes = transcriptProbes.filter { sessions[$0.key] != nil }

        // Same-named projects (two clones/worktrees of one repo) get a parent-folder qualifier
        // ("work/myrepo" vs "tmp/myrepo") so their rows stay tellable apart. Runs after the reap so
        // dead sessions can't force a qualifier onto a now-unique name.
        // Only non-empty cwds count as colliding locations: a pre-upgrade/warmup file without cwd is
        // location-unknown, and counting its "" as a distinct place forced a bogus qualifier onto a
        // genuinely unique row.
        var cwdsByProject: [String: Set<String>] = [:]
        for s in sessions.values where !s.project.isEmpty && !s.cwd.isEmpty { cwdsByProject[s.project, default: []].insert(s.cwd) }
        for id in Array(sessions.keys) {
            guard var s = sessions[id] else { continue }
            if !s.cwd.isEmpty, (cwdsByProject[s.project]?.count ?? 0) > 1 {
                let parent = (((s.cwd as NSString).deletingLastPathComponent) as NSString).lastPathComponent
                s.displayName = parent.isEmpty ? s.project : parent + "/" + s.project
            } else {
                s.displayName = s.project
            }
            sessions[id] = s
        }

        // Surface the single highest-priority session (permission > working > …); ties broken by
        // recency, so within a tier the most recently active session wins.
        let lead = sessions.values.max { a, b in
            let pa = priority(of: a.eff), pb = priority(of: b.eff)
            return pa == pb ? a.ts < b.ts : pa < pb
        }
        statusItem.button?.toolTip = lead.map(sessionMenuLine)  // names repo + surface + state on hover

        guard let lead = lead else { renderResting(); return }
        switch lead.eff {
        case "permission":
            render(label: statusText(lead, eff: lead.eff), animation: .waiting, labelStartedAt: 0,
                   animationStartedAt: lead.ts, dotColor: amber)
        case "thinking", "tool", "subagent":
            render(label: statusText(lead, eff: lead.eff), animation: lead.animation,
                   labelStartedAt: lead.startedAt, animationStartedAt: lead.ts)
        case "done":
            render(label: statusText(lead, eff: lead.eff), animation: .jump,
                   labelStartedAt: 0, animationStartedAt: lead.ts)
        default:
            renderResting()
        }
    }

    func renderResting() {
        render(label: "", animation: .idle, labelStartedAt: 0,
               animationStartedAt: launchedAt.timeIntervalSince1970)
    }

    // Per-session effective state with an age cap so a missed event cannot animate forever.
    func effectiveState(_ s: Session, now: Double) -> String {
        if StatusPolicy.isWorking(s.state) || s.state == "permission" {
            let cap: Double = s.state == "permission" ? 7200 : 900
            if now - s.ts > cap { return "idle" }
            if turnWasAborted(s) { return "idle" }
            return s.state
        }
        return StatusPolicy.effectiveState(rawState: s.state, age: max(0, now - s.ts))
    }

    func turnWasAborted(_ session: Session) -> Bool {
        guard !session.transcript.isEmpty, !session.turnID.isEmpty,
              let attributes = try? FileManager.default.attributesOfItem(atPath: session.transcript),
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            transcriptProbes[session.id] = nil
            return false
        }
        if let cached = transcriptProbes[session.id],
           cached.path == session.transcript,
           cached.turnID == session.turnID,
           cached.size == size,
           cached.modifiedAt == modifiedAt {
            return cached.aborted
        }
        guard let handle = FileHandle(forReadingAtPath: session.transcript) else { return false }
        defer { try? handle.close() }
        let window: UInt64 = 32 * 1024
        try? handle.seek(toOffset: size > window ? size - window : 0)
        guard let data = try? handle.readToEnd() else { return false }
        let aborted = StatusPolicy.turnWasAborted(in: data, turnID: session.turnID)
        transcriptProbes[session.id] = TranscriptProbe(
            path: session.transcript,
            turnID: session.turnID,
            size: size,
            modifiedAt: modifiedAt,
            aborted: aborted
        )
        return aborted
    }


    // MARK: self-quit lifecycle

    func codexDesktopRunning() -> Bool {
        codexDesktopIsRunning
    }

    // Liveness probe: is this session's parent Codex process still alive? kill(pid,0) returns 0 if the
    // process exists; EPERM = exists but not ours (won't happen, same user); ESRCH = gone.
    func pidAlive(_ pid: Int32) -> Bool {
        if pid <= 0 { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    // Stay while Codex Desktop is open OR a session is active; otherwise quit after a
    // short debounced grace (warmup-session churn must not kill us).
    func checkLifecycle() {
        let now = Date()
        if installPromptVisible { notNeededSince = nil; return }
        if now.timeIntervalSince(launchedAt) < launchGrace { return }
        if codexDesktopRunning() || !sessions.isEmpty {
            notNeededSince = nil
            return
        }
        if let since = notNeededSince {
            if now.timeIntervalSince(since) >= idleQuitDelay { NSApp.terminate(nil) }
        } else {
            notNeededSince = now
        }
    }

    // MARK: render

    func render(label: String, animation: PetAnimation, labelStartedAt: Double,
                animationStartedAt: Double, dotColor: NSColor? = nil) {
        guard let button = statusItem.button else { return }
        let shouldAnimate = StatusPolicy.shouldAnimate(
            userEnabled: animateIcon,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        let changed = needsRender
            || activeBase != label
            || activeAnimation != animation
            || self.animationStartedAt != animationStartedAt
            || startedAt != labelStartedAt
            || colorKey(activeDotColor) != colorKey(dotColor)
            || lastAnimationEnabled != shouldAnimate
        guard changed else {
            applyTitle()
            return
        }

        needsRender = false
        button.contentTintColor = nil // we paint the icon color ourselves; template-tint is unreliable
        activeBase = label
        activeAnimation = animation
        self.animationStartedAt = animationStartedAt
        activeDotColor = dotColor
        startedAt = labelStartedAt
        lastAnimationEnabled = shouldAnimate
        animTimer?.invalidate()
        animTimer = nil

        if shouldAnimate {
            animStep()
        } else {
            button.image = petIcon(animation: animation, column: 0, dotColor: dotColor)
        }
        applyTitle()
        if button.image == nil { button.image = fallbackIcon() }
    }

    func animStep() {
        animTimer?.invalidate()
        animTimer = nil
        let elapsed = max(0, Int((Date().timeIntervalSince1970 - animationStartedAt) * 1000))
        let frame = activeAnimation.frameState(atMilliseconds: elapsed)
        statusItem.button?.image = petIcon(animation: activeAnimation, column: frame.column, dotColor: activeDotColor)
        applyTitle()

        guard lastAnimationEnabled == true,
              let milliseconds = frame.millisecondsUntilNextFrame else {
            if !activeAnimation.spec.repeats {
                DispatchQueue.main.async { [weak self] in self?.evaluate() }
            }
            return
        }
        let delay = max(0.01, Double(milliseconds) / 1000.0)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.animTimer = nil
            self?.animStep()
        }
        timer.tolerance = min(0.02, delay * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        animTimer = timer
    }

    func applyTitle() {
        guard let button = statusItem.button else { return }
        var text = activeBase
        if showTimer, startedAt > 0 {
            text += "  " + elapsed(max(0, Int(Date().timeIntervalSince1970 - startedAt)))
        }
        guard text != lastRenderedTitle else { return }
        lastRenderedTitle = text
        if text.isEmpty {
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")
            return
        }
        button.imagePosition = .imageLeading
        // labelColor adapts: white on a dark menu bar, black on a light one. Monospaced
        // digits keep the elapsed clock from nudging neighboring menu bar icons.
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.labelColor,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 0, weight: .regular),
        ]
        button.attributedTitle = NSAttributedString(string: " \(text)", attributes: attrs)
    }

    // MARK: icon

    struct LocalPet {
        let id: String
        let displayName: String
    }

    struct LoadedPet {
        let id: String
        let image: NSImage
        let layout: PetAtlasLayout
    }

    struct PetIconCacheKey: Hashable {
        let petID: String
        let size: Int
        let row: Int
        let column: Int
        let dotColor: UInt32?
    }

    var petIconCache: [PetIconCacheKey: NSImage] = [:]
    var fallbackIconCache: [Int: NSImage] = [:]

    lazy var selectedPet: LoadedPet? = loadSelectedPet()

    lazy var fallbackMark: NSImage = {
        if let path = Bundle.main.path(forResource: "CodexPet", ofType: "png"),
           let image = NSImage(contentsOfFile: path) { return image }
        return NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: "Codex")
            ?? NSImage(size: NSSize(width: 18, height: 18))
    }()

    func petIcon(animation: PetAnimation, column: Int, dotColor: NSColor?) -> NSImage {
        let hasPet = selectedPet != nil
        let key = PetIconCacheKey(
            petID: selectedPet?.id ?? "__fallback__",
            size: petDisplaySize.points,
            row: hasPet ? animation.spec.row : -1,
            column: hasPet ? column : -1,
            dotColor: colorKey(dotColor)
        )
        if let cached = petIconCache[key] { return cached }
        let frame = petFrame(row: animation.spec.row, column: column) ?? fallbackIcon()
        let icon = dotColor.map { dotIcon(base: frame, color: $0) } ?? frame
        icon.cacheMode = .always
        petIconCache[key] = icon
        return icon
    }

    func colorKey(_ color: NSColor?) -> UInt32? {
        guard let color = color?.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> UInt32 {
            UInt32(max(0, min(255, Int((value * 255).rounded()))))
        }
        return byte(color.alphaComponent) << 24
            | byte(color.redComponent) << 16
            | byte(color.greenComponent) << 8
            | byte(color.blueComponent)
    }

    func invalidatePetRenderCache() {
        petIconCache.removeAll(keepingCapacity: true)
        fallbackIconCache.removeAll(keepingCapacity: true)
        needsRender = true
    }

    func availablePets() -> [LocalPet] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: petsURL.path)) ?? []
        return ids.compactMap { id in
            guard PetAssetLocator.isSafePetID(id) else { return nil }
            let directory = petsURL.appendingPathComponent(id, isDirectory: true)
            let manifestURL = directory.appendingPathComponent("pet.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let relativePath = manifest["spritesheetPath"] as? String,
                  FileManager.default.fileExists(atPath: directory.appendingPathComponent(relativePath).path) else { return nil }
            let displayName = (manifest["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return LocalPet(id: id, displayName: displayName.isEmpty ? id : displayName)
        }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    func loadSelectedPet() -> LoadedPet? {
        let config = (try? String(contentsOf: codexConfigURL, encoding: .utf8)) ?? ""
        var petID = PetAssetLocator.selectedPetID(configText: config)
        if petID == nil {
            petID = (try? FileManager.default.contentsOfDirectory(atPath: petsURL.path))?
                .sorted().first { FileManager.default.fileExists(atPath: petsURL.appendingPathComponent($0).appendingPathComponent("pet.json").path) }
        }
        guard let petID else { return nil }
        let directory = petsURL.appendingPathComponent(petID, isDirectory: true)
        let manifestURL = directory.appendingPathComponent("pet.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let relativePath = manifest["spritesheetPath"] as? String else { return nil }
        let imageURL = directory.appendingPathComponent(relativePath)
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              let layout = PetAtlasLayout(width: width, height: height) else { return nil }

        let maxPoints = PetDisplaySize.allCases.map(\.points).max() ?? PetDisplaySize.large.points
        let targetCellWidth = maxPoints * 2
        let targetCellHeight = Int(ceil(Double(targetCellWidth * layout.cellHeight) / Double(layout.cellWidth)))
        let thumbnailLimit = max(targetCellWidth * layout.columns, targetCellHeight * layout.rows)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailLimit,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = NSImage(
            cgImage: thumbnail,
            size: NSSize(width: thumbnail.width, height: thumbnail.height)
        )
        image.cacheMode = .always
        return LoadedPet(id: petID, image: image, layout: layout)
    }

    func petFrame(row: Int, column: Int) -> NSImage? {
        guard let pet = selectedPet, row >= 0, row < pet.layout.rows,
              column >= 0, column < pet.layout.columns else { return nil }
        let pixelRect = pet.layout.sourceRect(row: row, column: column)
        let scaleX = pet.image.size.width / CGFloat(pet.layout.width)
        let scaleY = pet.image.size.height / CGFloat(pet.layout.height)
        let sourceRect = NSRect(x: pixelRect.origin.x * scaleX, y: pixelRect.origin.y * scaleY,
                                width: pixelRect.width * scaleX, height: pixelRect.height * scaleY)
        let side = CGFloat(petDisplaySize.points)
        let drawHeight = side
        let drawWidth = drawHeight * CGFloat(pet.layout.cellWidth) / CGFloat(pet.layout.cellHeight)
        let frame = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            pet.image.draw(in: NSRect(x: (side - drawWidth) / 2, y: 0, width: drawWidth, height: drawHeight),
                           from: sourceRect, operation: .sourceOver, fraction: 1)
            return true
        }
        frame.isTemplate = false
        frame.cacheMode = .always
        return frame
    }

    func fallbackIcon() -> NSImage {
        if let cached = fallbackIconCache[petDisplaySize.points] { return cached }
        let side = CGFloat(petDisplaySize.points)
        let inset = max(1, side * 0.05)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            self.fallbackMark.draw(in: rect.insetBy(dx: inset, dy: inset), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.cacheMode = .always
        fallbackIconCache[petDisplaySize.points] = image
        return image
    }

    func dotIcon(base: NSImage, color: NSColor) -> NSImage {
        let s = CGFloat(petDisplaySize.points)
        let d = max(4, (s * 0.3).rounded())
        let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: s - d, y: 0, width: d, height: d)).fill()
            return true
        }
        img.isTemplate = false
        img.cacheMode = .always
        return img
    }

}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = StatusController()
app.run()
