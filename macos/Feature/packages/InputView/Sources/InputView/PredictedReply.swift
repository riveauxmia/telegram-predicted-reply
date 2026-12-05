import AppKit
import QuartzCore
import LoomNative
import ColorPalette

public final class PredictedReplyController {
    public static let appearDuration: CFTimeInterval = 0.45
    public static let fillDuration: CFTimeInterval = 0.8

    public var apply: ((String) -> Void)?
    /// Demo video: emoji that play as animated custom emoji (text → file id), and the view that plays one.
    /// In the hint they are drawn by these views over a transparent glyph; the accepted text carries them as custom emoji.
    public static var customEmoji: [String: Int64] = [:]
    public var emojiView: ((Int64, String, NSSize) -> NSView?)?
    /// The same emoji as a bare layer, for the letter swap (its letters are layers, not views); the view keeps it playing.
    public var emojiLayer: ((Int64, String, NSSize, NSView) -> CALayer?)?

    public private(set) var replies: [String] = []
    public private(set) var index: Int = 0
    public private(set) var accepted: Bool = false

    private weak var host: ChatInputTextView?
    private var ghost: (NSView & ChatInputTextLabel)?
    private var fill: (NSView & ChatInputTextLabel)?
    private var shine: (NSView & ChatInputTextLabel)?
    private var wave: (NSView & ChatInputTextLabel)?
    private let caret = CALayer()
    private let badge = PredictedReplyBadge(frame: .zero)
    private var applying = false
    private var pending: DispatchWorkItem?

    init(host: ChatInputTextView) {
        self.host = host
    }

    public var isShowingGhost: Bool {
        return ghost != nil
    }

    public func set(_ replies: [String], delay: TimeInterval = 0) {
        pending?.cancel()
        pending = nil
        if replies == self.replies {
            return
        }
        keepPlaying(replies)
        clear(animated: true)
        guard !replies.isEmpty else { return }
        if delay > Self.thinkLead + 0.3 {
            // While the reply is on its way, the placeholder's "..." comes alive as Telegram's typing dots.
            let think = DispatchWorkItem { [weak self] in self?.startThinking() }
            thinking = think
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.thinkLead, execute: think)
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, let host = self.host, host.attributedText.string.isEmpty else { return }
            self.replies = replies
            self.index = 0
            self.accepted = false
            self.showGhost(animated: true)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public func clear(animated: Bool) {
        pending?.cancel()
        pending = nil
        stopThinking(animated: animated)
        replies = []
        index = 0
        accepted = false
        morph.cancel()
        counterMorph.cancel()
        badgeSlide = 0
        removeGhost(animated: animated)
        removeFill()
        hideBadge(animated: animated)
        host?.predictedReplyDidChangeGhost()
    }

    func handleTab() -> Bool {
        guard let host, !replies.isEmpty else { return false }
        let text = host.attributedText.string
        if !accepted {
            guard text.isEmpty else { return false }
            accepted = true
            insert(replies[index])
            return true
        }
        guard text == replies[index], replies.count > 1 else { return false }
        let old = replies[index]
        index = (index + 1) % replies.count
        cycle(from: old, to: replies[index])
        return true
    }

    func handleEscape() -> Bool {
        guard !replies.isEmpty, !accepted else { return false }
        clear(animated: true)
        return true
    }

    func textDidChange() {
        guard !applying, let host, !replies.isEmpty else { return }
        let text = host.attributedText.string
        if !accepted {
            if !text.isEmpty {
                clear(animated: true)
            }
        } else if text != replies[index] {
            clear(animated: !text.isEmpty)
        }
    }

    func layout() {
        guard let host else { return }
        let width = host.frame.width
        if let ghost {
            ghost.resize(width)
            ghost.centerY(x: 0)
        }
        if let shine, let ghost {
            shine.resize(width)
            shine.frame.origin = ghost.frame.origin
        }
        if let fill {
            fill.resize(width)
            fill.centerY(x: 0)
        }
        layoutBadge()
    }

    private func attributed(_ text: String, color: NSColor, hideEmoji: Bool = false) -> NSAttributedString {
        guard let host else { return NSAttributedString(string: text) }
        let font = host.placeholderString.flatMap { $0.length > 0 ? $0.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil } ?? NSFont.systemFont(ofSize: host.theme.fontSize)
        let string = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        if hideEmoji {
            // A colour emoji takes its alpha from the text colour: clear keeps its place but draws nothing.
            for range in emojiRanges(text) {
                string.addAttribute(.foregroundColor, value: NSColor.clear, range: range.range)
            }
        }
        return string
    }

    /// One size for every copy of a suggestion's emoji — hint, letter swap, fill cover and the field itself. Looping emoji of
    /// the same file and size share one player, so a copy that takes over from another shows the very same frame.
    public func emojiSide(for fileId: Int64) -> CGFloat? {
        guard emojiView != nil, Self.customEmoji.values.contains(fileId) else { return nil }
        return emojiSide
    }

    private var emojiSide: CGFloat {
        return ceil(attributed("😀", color: .clear).size().width) + 3
    }

    /// A hidden copy of each emoji the replies use stays in the field, so their players never stop between the hint, the
    /// swap and the field: a copy that appears later joins a running player instead of starting a new one from frame 0.
    private var keepers: [Int64: NSView] = [:]

    private func keepPlaying(_ replies: [String]) {
        guard let host else { return }
        for item in replies.flatMap({ emojiRanges($0) }) where keepers[item.id] == nil {
            guard let view = emojiView?(item.id, item.emoji, NSSize(width: emojiSide, height: emojiSide)) else { continue }
            view.frame = NSRect(x: 0, y: 0, width: emojiSide, height: emojiSide)
            view.alphaValue = 0
            host.predictedReplyContainer.addSubview(view, positioned: .below, relativeTo: nil)
            keepers[item.id] = view
        }
    }

    /// Known animated emoji in the text, as UTF-16 ranges.
    private func emojiRanges(_ text: String) -> [(range: NSRange, id: Int64, emoji: String)] {
        guard emojiView != nil else { return [] }
        let string = text as NSString
        var result: [(NSRange, Int64, String)] = []
        for (emoji, id) in Self.customEmoji {
            var from = 0
            while from < string.length {
                let range = string.range(of: emoji, range: NSRange(location: from, length: string.length - from))
                if range.location == NSNotFound { break }
                result.append((range, id, emoji))
                from = range.location + range.length
            }
        }
        return result
    }

    private enum Emoji {
        case glyph, hidden, animated
    }

    private func makeLabel(_ text: String, color: NSColor, emoji: Emoji = .glyph) -> (NSView & ChatInputTextLabel)? {
        guard let host else { return nil }
        let label = ChatInputTextLabels.make()
        label.wantsLayer = true
        let string = attributed(text, color: color, hideEmoji: emoji != .glyph)
        label.update(string, width: host.frame.width, lineLimit: 1)
        host.predictedReplyContainer.addSubview(label)
        label.centerY(x: 0)
        if emoji == .animated {
            // Each emoji's view sits on its glyph: centred on the glyph's advance and on the line.
            let line = CTLineCreateWithAttributedString(string)
            let side = emojiSide
            for item in emojiRanges(text) {
                let width = string.attributedSubstring(from: item.range).size().width
                let x = CTLineGetOffsetForStringIndex(line, item.range.location, nil)
                guard let view = emojiView?(item.id, item.emoji, NSSize(width: side, height: side)) else { continue }
                let slot = PredictedReplyEmojiSlot(frame: NSRect(x: floor(x + (width - side) / 2) + Self.emojiNudge.x, y: floor((label.frame.height - side) / 2) + Self.emojiNudge.y, width: side, height: side))
                view.frame = slot.bounds
                slot.addSubview(view)
                label.addSubview(slot)
            }
        }
        return label
    }

    /// The field's own emoji views (custom emoji of the applied text), left to right.
    private var fieldEmoji: [NSView] {
        guard let host else { return [] }
        host.textView.updateTextElements()
        return host.predictedReplyEmojiContent.subviews.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// Where the field puts an emoji relative to the label's glyph (its glyph box is not the label's line box);
    /// learnt from the field and used for the hint too, so the emoji doesn't step when Tab hands it to the field.
    private static var emojiNudge = NSPoint(x: -0.5, y: 0)

    /// Puts the label's emoji exactly over the field's, so the grey copy covers the coloured one pixel for pixel.
    private func align(_ label: NSView) {
        guard let host else { return }
        let slots = label.subviews.compactMap { $0 as? PredictedReplyEmojiSlot }.sorted { $0.frame.minX < $1.frame.minX }
        let field = fieldEmoji
        guard slots.count == field.count else { return }
        for (slot, view) in zip(slots, field) {
            let center = label.convert(NSPoint(x: view.frame.midX, y: view.frame.midY), from: host.predictedReplyEmojiContent)
            let origin = NSPoint(x: center.x - slot.frame.width / 2, y: center.y - slot.frame.height / 2)
            let nudge = NSPoint(x: Self.emojiNudge.x + origin.x - slot.frame.minX, y: Self.emojiNudge.y + origin.y - slot.frame.minY)
            if let path = ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_LOG"], let handle = FileHandle(forWritingAtPath: path) ?? (FileManager.default.createFile(atPath: path, contents: nil) ? FileHandle(forWritingAtPath: path) : nil) {
                handle.seekToEndOfFile()
                handle.write("align slot=\(slot.frame) field=\(origin) nudge=\(nudge)\n".data(using: .utf8)!)
                handle.closeFile()
            }
            Self.emojiNudge = nudge
            slot.setFrameOrigin(origin)
        }
    }

    /// Emoji for the letter swap: live layers of the shared players, in place of the glyphs.
    private func morphEmoji(_ text: String) -> PredictedReplyMorph.Emoji? {
        guard let make = emojiLayer else { return nil }
        let items = emojiRanges(text)
        guard !items.isEmpty else { return nil }
        return PredictedReplyMorph.Emoji(items: items.map { ($0.range, $0.id, $0.emoji) }, side: emojiSide, make: make)
    }

    private func showGhost(animated: Bool) {
        guard let host else { return }
        removeGhost(animated: false)
        // Taken with the dots' "..." still clear, so the letters that leave are the words and the dots fade on their own.
        let placeholder = host.attributedText.string.isEmpty ? host.placeholderString : nil
        let ghost = makeLabel(replies[index], color: host.theme.grayTextColor, emoji: .animated)
        if let ghost { Self.washOut(ghost) }
        self.ghost = ghost
        host.predictedReplyDidChangeGhost()
        stopThinking(animated: animated)
        badge.resetKey()
        // The badge comes in once the last letter has landed, so the suggestion reads first.
        showBadge(animated: animated, delay: animated && ghost != nil ? PredictedReplyMorph.inDelay + PredictedReplyMorph.stagger + PredictedReplyMorph.inDuration : 0)
        guard animated, let ghost else {
            addShine()
            return
        }
        // The placeholder turns into the suggestion letter by letter.
        ghost.alphaValue = 0
        morph.run(in: host.predictedReplyContainer, from: placeholder, to: attributed(replies[index], color: host.theme.grayTextColor, hideEmoji: true), faded: true, newEmoji: morphEmoji(replies[index])) { [weak self, weak ghost] in
            ghost?.alphaValue = 1
            if let self, let ghost, self.ghost === ghost {
                self.addShine()
            }
        }
    }

    // MARK: Typing dots

    /// From the incoming message to the dots: the bubble lands first.
    private static let thinkLead: TimeInterval = 0.3
    private var thinking: DispatchWorkItem?
    private var dots: NSView?
    private var plainPlaceholder: NSAttributedString?

    private static func ellipsis(in text: String) -> NSRange? {
        let ns = text as NSString
        for mark in ["...", "\u{2026}"] where ns.length >= (mark as NSString).length && text.hasSuffix(mark) {
            return NSRange(location: ns.length - (mark as NSString).length, length: (mark as NSString).length)
        }
        return nil
    }

    /// The "..." of the placeholder is drawn clear and three period-sized dots play in its place: every beat the first one
    /// hops over the other two to the end while they slide left by a slot. Same size, colour and spots as the real periods.
    private func startThinking() {
        thinking = nil
        guard dots == nil, let host, host.attributedText.string.isEmpty, ghost == nil, let placeholder = host.placeholderString,
              let range = Self.ellipsis(in: placeholder.string),
              let scroll = host.predictedReplyContainer.enclosingScrollView, let parent = scroll.superview else { return }
        let font = placeholder.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? NSFont.systemFont(ofSize: host.theme.fontSize)
        let color = placeholder.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor ?? host.theme.grayTextColor
        let line = CTLineCreateWithAttributedString(placeholder)
        let start = CTLineGetOffsetForStringIndex(line, range.location, nil)
        let end = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
        let period = (end - start) / 3
        // The same box as the letter swap: the line centred in the field's scroll view, baseline over the descent.
        let height = ceil(placeholder.size().height)
        let baseline = floor((scroll.frame.height - height) / 2) - font.descender
        // The period glyph's own ink box, so a dot is exactly the "." it stands in for.
        var glyph = CGGlyph()
        var unichar: UniChar = 0x2E
        var ink = CGRect(x: period * 0.3, y: 0, width: period * 0.4, height: period * 0.4)
        if CTFontGetGlyphsForCharacters(font as CTFont, &unichar, &glyph, 1) {
            ink = CTFontGetBoundingRectsForGlyphs(font as CTFont, .horizontal, &glyph, nil, 1)
        }
        let side = max(ink.width, ink.height)
        let slots = (0 ..< 3).map { CGPoint(x: start + period * CGFloat($0) + ink.midX, y: baseline + ink.midY) }
        let view = NSView(frame: scroll.frame)
        view.wantsLayer = true
        parent.addSubview(view)
        let samples = Int(Self.hopBeat * 3 * 60)
        for index in 0 ..< 3 {
            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            dot.cornerRadius = side / 2
            dot.backgroundColor = color.cgColor
            dot.position = slots[index]
            let animation = CAKeyframeAnimation(keyPath: "position")
            animation.values = (0 ... samples).map { NSValue(point: Self.hop(index, time: Double($0) / 60, slots: slots, lift: period * 0.9)) }
            animation.duration = Self.hopBeat * 3
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            dot.add(animation, forKey: "hop")
            view.layer?.addSublayer(dot)
        }
        let hidden = NSMutableAttributedString(attributedString: placeholder)
        hidden.addAttribute(.foregroundColor, value: NSColor.clear, range: range)
        plainPlaceholder = placeholder
        host.placeholderString = hidden
        dots = view
    }

    private func stopThinking(animated: Bool) {
        thinking?.cancel()
        thinking = nil
        if let plain = plainPlaceholder {
            plainPlaceholder = nil
            host?.placeholderString = plain
        }
        guard let view = dots else { return }
        dots = nil
        if animated, let layer = view.layer {
            Self.fade(layer, from: 1, to: 0, duration: 0.15) { [weak view] _ in view?.removeFromSuperview() }
        } else {
            view.removeFromSuperview()
        }
    }

    /// One beat: a still moment like a plain "...", then the hop.
    private static let hopBeat: Double = 0.45
    private static let hopHold: Double = 0.15

    private static func hop(_ index: Int, time: Double, slots: [CGPoint], lift: CGFloat) -> CGPoint {
        let beat = Int(time / hopBeat)
        let local = time - Double(beat) * hopBeat
        let progress = CGFloat(ease(max(0, min(1, (local - hopHold) / (hopBeat - hopHold)))))
        let slot = ((index - beat) % 3 + 3) % 3
        if slot == 0 {
            // Leads the row: hops over the other two to the last slot.
            let x = slots[0].x + (slots[2].x - slots[0].x) * progress
            return CGPoint(x: x, y: slots[0].y + lift * sin(.pi * progress))
        }
        let from = slots[slot], to = slots[slot - 1]
        return CGPoint(x: from.x + (to.x - from.x) * progress, y: from.y)
    }

    /// The base curve, cubic-bezier(0.4, 0, 0, 1).
    private static func ease(_ x: Double) -> Double {
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0 ..< 24 {
            t = (lo + hi) / 2
            let bx = 3 * (1 - t) * (1 - t) * t * 0.4 + t * t * t
            if bx < x { lo = t } else { hi = t }
        }
        return 3 * (1 - t) * t * t + t * t * t
    }

    private let morph = PredictedReplyMorph()
    private let counterMorph = PredictedReplyCounterMorph()

    /// Tab through the variants: the field text swaps letter by letter, the real text is hidden while the letters move.
    private func cycle(from old: String, to new: String) {
        guard let host else { return }
        removeFill()
        // Keep layout off the badge from before the text changes (applying the text relayouts the field),
        // then slide it to the end of the new text together with the letters.
        let badgeFrame = badge.frame
        let oldCounter = badge.counterString
        badgeSlide += 1
        let slide = badgeSlide
        applying = true
        apply?(new)
        applying = false
        host.predictedReplyDidChangeGhost()
        showBadge(animated: false)
        badgeSlide = 0
        layoutBadge()
        let target = badge.frame
        if let oldCounter, let newCounter = badge.counterString, badgeFrame.width > 0 {
            counterMorph.run(badge: badge, in: host.predictedReplyContainer, from: oldCounter, to: newCounter, start: badgeFrame, end: target)
        }
        if badgeFrame.minX != target.minX, badgeFrame.width > 0 {
            badgeSlide = slide
            badge.frame = NSRect(origin: badgeFrame.origin, size: target.size)
            PredictedReplyMorph.slideBadge(leftward: target.minX < badgeFrame.minX, { [weak self] in
                guard let self, self.badgeSlide == slide else { return }
                self.badge.animator().setFrameOrigin(target.origin)
            }, completion: { [weak self] in
                guard let self, self.badgeSlide == slide else { return }
                self.badgeSlide = 0
                self.layoutBadge()
            })
        }
        // The field's emoji live in their own layer next to the text: hidden with it while the letters (and the emoji, as
        // live copies of the same players) move.
        let textView = host.textView
        let emojiContent = host.predictedReplyEmojiContent
        textView.alphaValue = 0
        emojiContent.alphaValue = 0
        morph.run(in: host.predictedReplyContainer, from: attributed(old, color: host.theme.textColor, hideEmoji: true), to: attributed(new, color: host.theme.textColor, hideEmoji: true), oldEmoji: morphEmoji(old), newEmoji: morphEmoji(new)) { [weak textView, weak emojiContent] in
            textView?.alphaValue = 1
            emojiContent?.alphaValue = 1
        }
    }

    /// «Slide to unlock»: a soft white highlight runs over the suggestion left to right, again and again, while it waits for Tab.
    private func addShine() {
        guard let ghost, shine == nil, replies.indices.contains(index), let label = makeLabel(replies[index], color: .white, emoji: .hidden), let layer = label.layer else { return }
        label.frame = ghost.frame
        Self.washOut(label)
        shine = label
        let band = max(60, layer.bounds.width * 0.35)
        let mask = CAGradientLayer()
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, 0.5, 1]
        mask.frame = CGRect(x: -band, y: 0, width: band, height: layer.bounds.height)
        layer.mask = mask
        let run = CABasicAnimation(keyPath: "position.x")
        run.fromValue = -band / 2
        run.toValue = layer.bounds.width + band / 2
        run.duration = 1.3
        run.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.55, 1)
        let cycle = CAAnimationGroup()
        cycle.animations = [run]
        cycle.duration = 2.1
        cycle.repeatCount = .infinity
        cycle.beginTime = mask.convertTime(CACurrentMediaTime(), from: nil) + 0.15
        cycle.fillMode = .backwards
        mask.add(cycle, forKey: "shine")
    }

    private func removeShine() {
        shine?.removeFromSuperview()
        shine = nil
    }

    private func removeGhost(animated: Bool) {
        removeShine()
        guard let ghost else { return }
        self.ghost = nil
        if animated, let layer = ghost.layer {
            PredictedReplyController.fade(layer, from: 1, to: 0, duration: 0.2) { [weak ghost] _ in
                ghost?.removeFromSuperview()
            }
        } else {
            ghost.removeFromSuperview()
        }
    }

    /// The suggestion's emoji go grey together with its letters, so the whole line reads as a hint until it is taken.
    private static func washOut(_ view: NSView) {
        guard let filter = CIFilter(name: "CIColorControls") else { return }
        filter.setValue(0, forKey: kCIInputSaturationKey)
        view.layerUsesCoreImageFilters = true
        view.contentFilters = [filter]
    }

    private func removeFill() {
        fill?.removeFromSuperview()
        fill = nil
        wave?.removeFromSuperview()
        wave = nil
        if caret.superlayer != nil {
            caret.removeAllAnimations()
            caret.removeFromSuperlayer()
            if let host {
                setRealCaret(hidden: false, in: host)
            }
        }
    }

    /// macOS 14+ draws the caret as its own `NSTextInsertionIndicator` subview, which ignores `insertionPointColor` changes
    /// made mid-blink; hide both while the drawn caret rides the fill.
    private func setRealCaret(hidden: Bool, in host: ChatInputTextView) {
        host.textView.insertionPointColor = hidden ? .clear : host.theme.indicatorColor
        for view in host.textView.subviews where String(describing: type(of: view)).contains("InsertionIndicator") {
            view.isHidden = hidden
        }
        host.textView.updateInsertionPointStateAndRestartTimer(true)
    }

    private func insert(_ text: String) {
        guard let host else { return }
        morph.cancel()
        removeGhost(animated: false)
        removeFill()
        applying = true
        apply?(text)
        applying = false
        host.predictedReplyDidChangeGhost()

        // Right of the caret the text is still the grey hint; at the caret it turns blue and fades to white behind it.
        let wave = makeLabel(text, color: host.theme.accentColor, emoji: .hidden)
        self.wave = wave
        let cover = makeLabel(text, color: host.theme.grayTextColor, emoji: .animated)
        if let cover {
            Self.washOut(cover)
            align(cover)
        }
        fill = cover
        if let cover, let layer = cover.layer {
            if let wave, let waveLayer = wave.layer {
                let band = max(120, layer.bounds.width * 0.75)
                let mask = CAGradientLayer()
                mask.startPoint = CGPoint(x: 0, y: 0.5)
                mask.endPoint = CGPoint(x: 1, y: 0.5)
                mask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
                mask.anchorPoint = CGPoint(x: 1, y: 0.5)
                mask.frame = CGRect(x: -band, y: 0, width: band, height: waveLayer.bounds.height)
                waveLayer.mask = mask
                let run = CABasicAnimation(keyPath: "position.x")
                run.fromValue = 0
                run.toValue = layer.bounds.width
                run.duration = Self.fillDuration
                run.timingFunction = .predictedReplyFill
                run.fillMode = .forwards
                run.isRemovedOnCompletion = false
                mask.add(run, forKey: "fill")
            }
            sparks(along: cover)
            let mask = CALayer()
            mask.backgroundColor = NSColor.black.cgColor
            mask.anchorPoint = NSPoint(x: 1, y: 0.5)
            mask.frame = layer.bounds
            layer.mask = mask
            let animation = CABasicAnimation(keyPath: "bounds.size.width")
            animation.fromValue = layer.bounds.width
            animation.toValue = 0
            animation.duration = Self.fillDuration
            animation.timingFunction = .predictedReplyFill
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            mask.add(animation, forKey: "fill")
            // The caret rides the edge of the white text, then hands over to the real one at the end.
            if let container = host.predictedReplyContainer.layer {
                setRealCaret(hidden: true, in: host)
                let height = ceil(attributed("A", color: .clear).size().height) + 2
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                caret.backgroundColor = host.theme.indicatorColor.cgColor
                caret.cornerRadius = 1
                caret.frame = CGRect(x: cover.frame.minX, y: cover.frame.midY - height / 2, width: 2, height: height)
                container.addSublayer(caret)
                CATransaction.commit()
                let move = CABasicAnimation(keyPath: "position.x")
                move.fromValue = cover.frame.minX + 1
                move.toValue = cover.frame.minX + layer.bounds.width + 1
                move.duration = Self.fillDuration
                move.timingFunction = .predictedReplyFill
                move.fillMode = .forwards
                move.isRemovedOnCompletion = false
                caret.add(move, forKey: "fill")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.fillDuration) { [weak self, weak cover] in
                guard let self, let cover, self.fill === cover else { return }
                // The blue tail at the end of the line settles to white.
                if let wave = self.wave, let layer = wave.layer {
                    self.wave = nil
                    PredictedReplyController.fade(layer, from: 1, to: 0, duration: 0.4) { [weak wave] _ in
                        wave?.removeFromSuperview()
                    }
                }
                self.removeFill()
            }
        }
        // The icon stays until send, also with a single reply — the key sticker flies back into it.
        showBadge(animated: false)
    }

    private static let spark: CGImage? = {
        let side = 8
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: 1, y: 1, width: side - 2, height: side - 2))
        return ctx.makeImage()
    }()

    /// Small white sparks shed by the caret as it runs to the end of the text; drawn one level up, like the letter swap,
    /// so they can leave the one-line field.
    private func sparks(along label: NSView) {
        guard let host, let scroll = host.predictedReplyContainer.enclosingScrollView, let parent = scroll.superview else { return }
        let view = PredictedReplyOverlay(frame: parent.bounds)
        view.wantsLayer = true
        parent.addSubview(view)
        guard let layer = view.layer else { return }
        let container = host.predictedReplyContainer
        let from = container.convert(NSPoint(x: label.frame.minX + 1, y: label.frame.midY), to: view)
        let to = container.convert(NSPoint(x: label.frame.maxX + 1, y: label.frame.midY), to: view)
        let cell = CAEmitterCell()
        cell.contents = Self.spark
        cell.color = host.theme.accentColor.cgColor
        cell.birthRate = 150
        cell.lifetime = 0.5
        cell.lifetimeRange = 0.25
        cell.velocity = 30
        cell.velocityRange = 22
        cell.emissionLongitude = .pi
        cell.emissionRange = .pi * 0.6
        cell.scale = 0.5
        cell.scaleRange = 0.25
        cell.scaleSpeed = -0.5
        cell.alphaSpeed = -1.8
        let emitter = CAEmitterLayer()
        emitter.frame = layer.bounds
        emitter.contentsScale = view.window?.backingScaleFactor ?? 2
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .volume
        emitter.emitterSize = CGSize(width: 2, height: ceil(attributed("A", color: .clear).size().height))
        emitter.emitterCells = [cell]
        emitter.beginTime = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        emitter.emitterPosition = to
        layer.addSublayer(emitter)
        CATransaction.commit()
        let move = CABasicAnimation(keyPath: "emitterPosition")
        move.fromValue = NSValue(point: from)
        move.toValue = NSValue(point: to)
        move.duration = Self.fillDuration
        move.timingFunction = .predictedReplyFill
        emitter.add(move, forKey: "fill")
        // No sparks over an emoji: they stop where the first one begins.
        var stop = Self.fillDuration
        if let first = label.subviews.compactMap({ $0 as? PredictedReplyEmojiSlot }).map({ $0.frame.minX }).min(), label.frame.width > 0 {
            stop = Self.fillDuration * Self.time(at: max(0, min(1, (first - 10) / label.frame.width)), of: .predictedReplyFill)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + stop) { [weak emitter] in
            emitter?.birthRate = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fillDuration + 0.8) { [weak view] in
            view?.removeFromSuperview()
        }
    }

    /// The moment (0…1) at which a timing curve reaches `progress`.
    private static func time(at progress: CGFloat, of curve: CAMediaTimingFunction) -> CGFloat {
        var c1: [Float] = [0, 0], c2: [Float] = [0, 0]
        curve.getControlPoint(at: 1, values: &c1)
        curve.getControlPoint(at: 2, values: &c2)
        func bezier(_ s: CGFloat, _ a: Float, _ b: Float) -> CGFloat {
            let u = 1 - s
            return 3 * u * u * s * CGFloat(a) + 3 * u * s * s * CGFloat(b) + s * s * s
        }
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0 ..< 30 {
            let mid = (low + high) / 2
            if bezier(mid, c1[1], c2[1]) < progress { low = mid } else { high = mid }
        }
        return bezier((low + high) / 2, c1[0], c2[0])
    }

    private func showBadge(animated: Bool, delay: CFTimeInterval = 0) {
        guard let host else { return }
        badge.update(counter: replies.count > 1 ? "\(index + 1)/\(replies.count)" : nil, theme: host.theme)
        if badge.superview !== host.predictedReplyContainer {
            badge.removeFromSuperview()
            host.predictedReplyContainer.addSubview(badge)
        }
        badge.layer?.removeAllAnimations()
        badge.isHidden = false
        layoutBadge()
        if animated {
            if let layer = badge.layer {
                PredictedReplyController.fade(layer, from: 0, to: 1, duration: Self.appearDuration, delay: delay)
            }
        }
    }

    private func hideBadge(animated: Bool) {
        guard badge.superview != nil else { return }
        if animated, let layer = badge.layer {
            PredictedReplyController.fade(layer, from: 1, to: 0, duration: 0.2) { [weak badge] completed in
                if completed {
                    badge?.removeFromSuperview()
                    badge?.layer?.removeAllAnimations()
                }
            }
        } else {
            badge.removeFromSuperview()
        }
    }

    private var badgeSlide = 0

    private func layoutBadge() {
        guard let host, badge.superview != nil, badgeSlide == 0 else { return }
        let textWidth: CGFloat
        if let ghost {
            textWidth = ghost.frame.maxX
        } else if !replies.isEmpty {
            textWidth = ceil(attributed(replies[index], color: .clear).size().width)
        } else {
            textWidth = 0
        }
        let size = badge.fittingSize
        let x = min(textWidth + 10, max(0, host.frame.width - size.width))
        badge.frame = NSRect(x: x, y: floor((host.predictedReplyContainer.frame.height - size.height) / 2), width: size.width, height: size.height)
    }
}

extension PredictedReplyController {
    static func handleKey(_ event: NSEvent, in scrollView: NSScrollView?) -> Bool {
        guard let host = scrollView as? ChatInputTextView else { return false }
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        switch event.keyCode {
        case 48 where modifiers.isEmpty:
            return host.predictedReply.handleTab()
        case 53:
            return host.predictedReply.handleEscape()
        default:
            return false
        }
    }

    static func fade(_ layer: CALayer, from: CGFloat, to: CGFloat, duration: CFTimeInterval, delay: CFTimeInterval = 0, completion: ((Bool) -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            completion?(layer.animation(forKey: "predictedReplyFade") != nil)
        }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = .predictedReply
        if delay > 0 {
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        }
        animation.fillMode = delay > 0 ? .both : .forwards
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: "predictedReplyFade")
        CATransaction.commit()
        if to > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + duration) { [weak layer] in
                layer?.removeAnimation(forKey: "predictedReplyFade")
            }
        }
    }
}

/// Letter swap in ≈ 0.92 s: old letters leave upwards with fade and blur, new ones rise from below with a small overshoot,
/// left to right with a short stagger. Each letter is its own label placed at the glyph offset of the whole line;
/// the blur is one filter per word layer (old / new), not per letter, so the swap keeps 60 fps.
final class PredictedReplyMorph {
    // A slow, soft wave along the line: the first letter starts at 0, the last 0.36 s later; whole change ≈ 0.92 s.
    static let stagger: CFTimeInterval = 0.36
    static let outDuration: CFTimeInterval = 0.3
    static let inDelay: CFTimeInterval = 0.04
    static let inDuration: CFTimeInterval = 0.46
    static let outShift: CGFloat = 11
    static let inShift: CGFloat = 13
    static let blur: CGFloat = 4

    /// The badge slides to the end of the new text. Shorter text: it waits for the old tail to leave (the wave reaches the
    /// last letters at `stagger`), so it never runs over letters still on screen; longer text: it moves out of the way at once.
    /// Both end with the letter wave.
    static func slideBadge(leftward: Bool, _ move: @escaping () -> Void, completion: (() -> Void)? = nil) {
        let total = inDelay + stagger + inDuration
        let delay = leftward ? stagger : 0
        let run = {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = total - delay
                context.timingFunction = leftward ? .predictedReplyFill : .predictedReply
                context.allowsImplicitAnimation = true
                move()
            } completionHandler: { completion?() }
        }
        if delay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: run) } else { run() }
    }

    private final class Layer: NSView {
        var flips = false
        override var isFlipped: Bool { flips }
    }

    private var views: [NSView] = []
    private var completion: (() -> Void)?
    private var token = 0

    func cancel() {
        token += 1
        views.forEach { $0.removeFromSuperview() }
        views = []
        let completion = self.completion
        self.completion = nil
        completion?()
    }

    /// Animated emoji of a line: their ranges (the glyphs are drawn clear) and a maker of live layers at one size.
    struct Emoji {
        let items: [(range: NSRange, id: Int64, emoji: String)]
        let side: CGFloat
        let make: (Int64, String, NSSize, NSView) -> CALayer?
    }

    func run(in container: NSView, from old: NSAttributedString?, to new: NSAttributedString, faded: Bool = false, oldEmoji: Emoji? = nil, newEmoji: Emoji? = nil, completion: @escaping () -> Void) {
        cancel()
        self.completion = completion
        // The text sits in a one-line scroll view that clips; letters travel above and below it, so they are drawn one level up.
        let scroll = container.enclosingScrollView
        let host = scroll?.superview ?? container
        let rect = scroll?.frame ?? container.bounds
        let up: CGFloat = 1   // letter layers are plain CALayers in an unflipped layer space: +y is up
        if let old, old.length > 0 {
            let group = word(in: host, frame: rect, flipped: false)
            for (letter, fraction) in letters(old, in: group, emoji: oldEmoji) {
                // An emoji leaves with the first letters: the badge slides back over the old tail, and a colour emoji
                // still there would show under it.
                Self.animate(letter, delay: letter.isEmoji ? 0 : Self.stagger * fraction, duration: Self.outDuration, shift: (0, up * Self.outShift), opacity: (1, 0), sharp: (1, 0), move: .predictedReplyOut, fade: .predictedReplyOut)
            }
        }
        let group = word(in: host, frame: rect, flipped: false)
        if faded, newEmoji != nil, let filter = CIFilter(name: "CIColorControls") {
            // The letters are pre-drawn grey; the live emoji go grey with the group.
            filter.setValue(0, forKey: kCIInputSaturationKey)
            group.layerUsesCoreImageFilters = true
            group.contentFilters = [filter]
        }
        for (letter, fraction) in letters(new, in: group, faded: faded, emoji: newEmoji) {
            Self.animate(letter, delay: Self.inDelay + Self.stagger * fraction, duration: Self.inDuration, shift: (-up * Self.inShift, 0), opacity: (0, 1), sharp: (0, 1), move: .predictedReplyOvershoot, fade: .predictedReply)
        }
        let token = self.token
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.inDelay + Self.stagger + Self.inDuration) { [weak self] in
            guard let self, self.token == token else { return }
            self.cancel()
        }
    }

    private func word(in container: NSView, frame: NSRect, flipped: Bool) -> NSView {
        let view = Layer(frame: frame)
        view.flips = flipped
        view.wantsLayer = true
        container.addSubview(view)
        views.append(view)
        return view
    }

    private struct Letter {
        let layer: CALayer
        let sharp: CALayer
        let blurred: CALayer
        var isEmoji = false
    }

    private static let ciContext = CIContext()

    /// Every letter as plain CALayers (AppKit views lay themselves out and drop a layer transform, so they can't travel):
    /// a sharp picture of the letter over a pre-blurred one, on the line's baseline at its CTLine offset.
    /// The blur is a cross-fade between the two — no live filter per letter, so the change keeps 60 fps.
    private func letters(_ string: NSAttributedString, in container: NSView, faded: Bool = false, emoji: Emoji? = nil) -> [(Letter, CGFloat)] {
        guard let host = container.layer else { return [] }
        let line = CTLineCreateWithAttributedString(string)
        let text = string.string
        var ranges: [NSRange] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byComposedCharacterSequences) { letter, range, _, _ in
            if let letter, !letter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ranges.append(NSRange(range, in: text))
            }
        }
        let last = CGFloat(max(1, string.length - 1))
        let scale = container.window?.backingScaleFactor ?? 2
        let height = ceil(string.size().height)
        let pad = ceil(Self.blur * 2.5)
        let y = floor((container.frame.height - height) / 2)
        return ranges.compactMap { range in
            let letter = string.attributedSubstring(from: range)
            let size = NSSize(width: ceil(letter.size().width) + pad * 2, height: height + pad * 2)
            let pixels = (Int(size.width * scale), Int(size.height * scale))
            guard let ctx = CGContext(data: nil, width: pixels.0, height: pixels.1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            // No font smoothing: the field draws its text without it, and smoothed letters read bolder and lighter.
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            letter.draw(at: NSPoint(x: pad, y: pad))
            NSGraphicsContext.restoreGraphicsState()
            guard var sharpImage = ctx.makeImage() else { return nil }
            if faded, let gray = Self.ciContext.createCGImage(CIImage(cgImage: sharpImage).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0]), from: CGRect(x: 0, y: 0, width: sharpImage.width, height: sharpImage.height)) {
                sharpImage = gray
            }
            let input = CIImage(cgImage: sharpImage)
            let blurredImage = Self.ciContext.createCGImage(input.clampedToExtent().applyingGaussianBlur(sigma: Double(Self.blur * scale)).cropped(to: input.extent), from: input.extent)
            let frame = NSRect(x: CTLineGetOffsetForStringIndex(line, range.location, nil) - pad, y: y - pad, width: size.width, height: size.height)
            let layer = CALayer()
            layer.frame = frame
            let sharp = CALayer(), blurred = CALayer()
            for (sub, image) in [(blurred, blurredImage), (sharp, sharpImage)] {
                sub.frame = CGRect(origin: .zero, size: size)
                sub.contentsScale = scale
                sub.contents = image
                layer.addSublayer(sub)
            }
            var isEmoji = false
            if let emoji, let item = emoji.items.first(where: { $0.range.location == range.location }),
               let live = emoji.make(item.id, item.emoji, NSSize(width: emoji.side, height: emoji.side), container) {
                // The glyph is drawn clear; the emoji plays on top, centred on its advance and on the line, and travels with the letter.
                live.frame = CGRect(x: floor(pad + (letter.size().width - emoji.side) / 2), y: floor(pad + (height - emoji.side) / 2), width: emoji.side, height: emoji.side)
                sharp.addSublayer(live)
                isEmoji = true
            }
            host.addSublayer(layer)
            return (Letter(layer: layer, sharp: sharp, blurred: blurred, isEmoji: isEmoji), CGFloat(range.location) / last)
        }
    }

    /// Each letter on its own: travels, fades, and goes from blurred to sharp (or back).
    private static func animate(_ letter: Letter, delay: CFTimeInterval, duration: CFTimeInterval, shift: (CGFloat, CGFloat), opacity: (Float, Float), sharp: (Float, Float), move: CAMediaTimingFunction, fade: CAMediaTimingFunction) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        letter.layer.opacity = opacity.1
        letter.sharp.opacity = sharp.1
        letter.blurred.opacity = 1 - sharp.1
        CATransaction.commit()
        let begin = letter.layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        func add(_ layer: CALayer, _ keyPath: String, _ from: Any, _ to: Any, _ timing: CAMediaTimingFunction, additive: Bool = false) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            animation.beginTime = begin
            animation.duration = duration
            animation.timingFunction = timing
            animation.isAdditive = additive
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: keyPath)
        }
        add(letter.layer, "position.y", shift.0, shift.1, move, additive: true)
        add(letter.layer, "opacity", opacity.0, opacity.1, fade)
        add(letter.sharp, "opacity", sharp.0, sharp.1, fade)
        add(letter.blurred, "opacity", 1 - sharp.0, 1 - sharp.1, fade)
    }
}

/// Shortcut hint in the placeholder colour: a small Tab key icon and then the optional `1/3` (a keycap with «tab»), drawn here so the
/// colour is exactly the placeholder's. On Tab the icon pops out — in the demo video it turns into the big key sticker — and comes back.
final class PredictedReplyBadge: NSView {
    private var counter: NSAttributedString?
    private(set) var counterString: String?
    /// Hidden while `PredictedReplyCounterMorph` draws the change one level up.
    var counterHidden = false {
        didSet { needsDisplay = true }
    }
    private var color: NSColor = .gray
    private let key = CALayer()
    static let keySize = NSSize(width: 28, height: 17)
    private static let gap: CGFloat = 7

    /// Video script: `notifyutil -p concepts.predicted-reply.key` sends the icon out ahead of Tab — the video flies it
    /// in as the big key sticker, and its press is the Tab itself.
    /// The sticker stays on screen through a run of Tabs; `…keyback` brings the icon back after the last one.
    private static let scriptKey = Notification.Name("PredictedReplyScriptKey")
    private static let scriptKeyBack = Notification.Name("PredictedReplyScriptKeyBack")
    private static let observeScript: Void = {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: PredictedReplyBadge.scriptKey, object: nil) }
        }, "concepts.predicted-reply.key" as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: PredictedReplyBadge.scriptKeyBack, object: nil) }
        }, "concepts.predicted-reply.keyback" as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: PredictedReplyBadge.scriptWobble, object: nil) }
        }, "concepts.predicted-reply.wobble" as CFString, nil, .deliverImmediately)
    }()
    /// Video script: `…wobble` when the big key sticker leaves the icon and again when it lands back — the icon rocks,
    /// as if something really pushed off it or hit it.
    private static let scriptWobble = Notification.Name("PredictedReplyScriptWobble")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // The key swells past the badge's height when it rocks.
        if #available(macOS 14.0, *) { clipsToBounds = false }
        layer?.masksToBounds = false
        layer?.addSublayer(key)
        _ = Self.observeScript
        NotificationCenter.default.addObserver(self, selector: #selector(sendKeyOut), name: Self.scriptKey, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(bringKeyBack), name: Self.scriptKeyBack, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(wobble), name: Self.scriptWobble, object: nil)
    }

    private(set) var keyIsOut = false

    @objc private func sendKeyOut() {
        guard superview != nil, !isHidden, !keyIsOut else { return }
        keyIsOut = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        key.opacity = 0
        CATransaction.commit()
        let out = CABasicAnimation(keyPath: "opacity")
        out.fromValue = 1
        out.toValue = 0
        out.duration = 0.08
        key.add(out, forKey: "launch")
    }

    /// Launches and landings alternate through the whole script, also across a change of suggestion.
    private static var wobbles = 0

    /// Only the scale, as the sticker's own motion carried on: it grows as it flies off, so the icon swells after it and
    /// springs back; it shrinks as it lands, so the icon gives in a little more and bounces out.
    @objc private func wobble() {
        guard superview != nil, !isHidden else { return }
        let landing = Self.wobbles % 2 == 1
        Self.wobbles += 1
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        // The hit shows at once (the dip is reached in 3 frames) and settles in one bounce, without rocking on.
        scale.values = landing ? [1, 0.84, 1.05, 1] : [1, 1.12, 0.98, 1]
        scale.keyTimes = landing ? [0, 0.12, 0.5, 1] : [0, 0.3, 0.65, 1]
        scale.timingFunctions = [CAMediaTimingFunction(controlPoints: 0, 0, 0.2, 1), CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(controlPoints: 0.4, 0, 0, 1)]
        scale.duration = landing ? 0.42 : 0.4
        key.add(scale, forKey: "wobble")
    }

    @objc private func bringKeyBack() {
        guard keyIsOut else { return }
        returnKey(after: 0)
    }

    /// A new suggestion starts with the icon in place.
    func resetKey() {
        keyIsOut = false
        key.removeAnimation(forKey: "launch")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        key.opacity = 1
        CATransaction.commit()
    }

    func returnKey(after delay: CFTimeInterval) {
        keyIsOut = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        key.opacity = 1
        CATransaction.commit()
        let back = CABasicAnimation(keyPath: "opacity")
        back.fromValue = 0
        back.toValue = 1
        back.beginTime = key.convertTime(CACurrentMediaTime(), from: nil) + delay
        back.duration = 0.3
        back.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0, 1)
        back.fillMode = .backwards
        key.add(back, forKey: "launch")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(counter: String?, theme: InputViewTheme) {
        color = theme.grayTextColor
        self.counterString = counter
        self.counter = counter.map { counterText($0) }
        key.contents = keyImage()
        key.contentsScale = window?.backingScaleFactor ?? 2
        setFrameSize(fittingSize)
        needsLayout = true
        needsDisplay = true
    }

    /// Monospaced digits: `1/3` → `2/3` keeps its width, so only the digit itself moves.
    func counterText(_ string: String) -> NSAttributedString {
        return NSAttributedString(string: string, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: color])
    }

    static var counterX: CGFloat { keySize.width + gap }

    private func keyImage() -> NSImage {
        let size = Self.keySize
        let color = self.color
        return NSImage(size: size, flipped: false) { rect in
            let body = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 4.5, yRadius: 4.5)
            color.setStroke()
            body.lineWidth = 1.3
            body.stroke()
            let label = NSAttributedString(string: "tab", attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .semibold), .foregroundColor: color])
            let s = label.size()
            label.draw(at: NSPoint(x: floor((rect.width - s.width) / 2), y: floor((rect.height - s.height) / 2) + 0.5))
            return true
        }
    }

    /// The key leaves the field (the video flies it out as the sticker) and settles back once the text has changed.
    func launchKey() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        key.opacity = 1
        CATransaction.commit()
        keyIsOut = false
        let out = CABasicAnimation(keyPath: "opacity")
        out.fromValue = 1
        out.toValue = 0
        out.duration = 0.08
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.fromValue = 0
        hold.toValue = 0
        hold.beginTime = 0.08
        hold.duration = 0.62
        let back = CABasicAnimation(keyPath: "opacity")
        back.fromValue = 0
        back.toValue = 1
        back.beginTime = 0.7
        back.duration = 0.3
        back.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0, 1)
        let group = CAAnimationGroup()
        group.animations = [out, hold, back]
        group.duration = 1.0
        key.add(group, forKey: "launch")
    }

    override var fittingSize: NSSize {
        let counterWidth = counter.map { ceil($0.size().width) + Self.gap } ?? 0
        return NSSize(width: counterWidth + Self.keySize.width, height: 20)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        key.frame = CGRect(x: 0, y: floor((frame.height - Self.keySize.height) / 2), width: Self.keySize.width, height: Self.keySize.height)
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let counter, !counterHidden else { return }
        let s = counter.size()
        counter.draw(at: NSPoint(x: Self.counterX, y: floor((bounds.height - s.height) / 2)))
    }
}

/// The `1/3` counter changes like the text: the characters that differ leave upwards with fade and blur and the new ones rise
/// from below with the same overshoot, timed as the tail of the letter wave (the counter sits right after the last letter).
/// Drawn one level up like the letter swap, so the digits can leave the one-line field; it rides along with the sliding badge.
final class PredictedReplyCounterMorph {
    private var view: NSView?
    private weak var badge: PredictedReplyBadge?
    private var token = 0

    func cancel() {
        token += 1
        view?.removeFromSuperview()
        view = nil
        badge?.counterHidden = false
        badge = nil
    }

    func run(badge: PredictedReplyBadge, in container: NSView, from old: String, to new: String, start: NSRect, end: NSRect) {
        cancel()
        guard old != new else { return }
        let host = container.enclosingScrollView?.superview ?? container
        let overlay = NSView(frame: container.convert(start, to: host))
        overlay.wantsLayer = true
        overlay.layerUsesCoreImageFilters = true
        host.addSubview(overlay)
        view = overlay
        self.badge = badge
        badge.counterHidden = true

        let oldText = badge.counterText(old), newText = badge.counterText(new)
        let oldLetters = letters(oldText, in: overlay), newLetters = letters(newText, in: overlay)
        let delay = PredictedReplyMorph.stagger
        for (index, letter) in oldLetters.enumerated() {
            if index < newLetters.count, newLetters[index].0 == letter.0, newLetters[index].1.frame == letter.1.frame {
                letter.1.removeFromSuperlayer()
                continue
            }
            Self.animate(letter.1, delay: delay, duration: PredictedReplyMorph.outDuration, shift: (0, PredictedReplyMorph.outShift), opacity: (1, 0), blur: (0, PredictedReplyMorph.blur), move: .predictedReplyOut, fade: .predictedReplyOut)
        }
        for (index, letter) in newLetters.enumerated() {
            if index < oldLetters.count, oldLetters[index].0 == letter.0, oldLetters[index].1.frame == letter.1.frame {
                continue
            }
            Self.animate(letter.1, delay: delay + PredictedReplyMorph.inDelay, duration: PredictedReplyMorph.inDuration, shift: (-PredictedReplyMorph.inShift, 0), opacity: (0, 1), blur: (PredictedReplyMorph.blur, 0), move: .predictedReplyOvershoot, fade: .predictedReply)
        }
        let total = PredictedReplyMorph.inDelay + PredictedReplyMorph.stagger + PredictedReplyMorph.inDuration
        if start.origin != end.origin {
            let target = container.convert(end, to: host).origin
            PredictedReplyMorph.slideBadge(leftward: end.minX < start.minX, { [weak overlay] in
                overlay?.animator().setFrameOrigin(target)
            })
        }
        let token = self.token
        DispatchQueue.main.asyncAfter(deadline: .now() + total) { [weak self] in
            guard let self, self.token == token else { return }
            self.cancel()
        }
    }

    /// Each character as its own layer at its offset in the line, vertically centred like the badge draws it.
    private func letters(_ string: NSAttributedString, in view: NSView) -> [(String, CALayer)] {
        guard let host = view.layer else { return [] }
        let line = CTLineCreateWithAttributedString(string)
        let scale = view.window?.backingScaleFactor ?? 2
        let height = ceil(string.size().height)
        let pad = ceil(PredictedReplyMorph.blur * 2.5)
        let y = floor((view.frame.height - height) / 2)
        var result: [(String, CALayer)] = []
        let text = string.string as NSString
        for location in 0 ..< text.length {
            let range = NSRange(location: location, length: 1)
            let letter = string.attributedSubstring(from: range)
            let size = NSSize(width: ceil(letter.size().width) + pad * 2, height: height + pad * 2)
            let image = NSImage(size: size, flipped: false) { _ in
                letter.draw(at: NSPoint(x: pad, y: pad))
                return true
            }
            let layer = CALayer()
            layer.frame = NSRect(x: PredictedReplyBadge.counterX + CTLineGetOffsetForStringIndex(line, location, nil) - pad, y: y - pad, width: size.width, height: size.height)
            layer.contentsScale = scale
            layer.contents = image.layerContents(forContentsScale: scale)
            host.addSublayer(layer)
            result.append((text.substring(with: range), layer))
        }
        return result
    }

    private static func animate(_ layer: CALayer, delay: CFTimeInterval, duration: CFTimeInterval, shift: (CGFloat, CGFloat), opacity: (Float, Float), blur: (CGFloat, CGFloat), move: CAMediaTimingFunction, fade: CAMediaTimingFunction) {
        let filter = CIFilter(name: "CIGaussianBlur")
        filter?.name = "blur"
        filter?.setValue(blur.1, forKey: kCIInputRadiusKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity.1
        layer.filters = filter.map { [$0] }
        CATransaction.commit()
        let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        func add(_ keyPath: String, _ from: Any, _ to: Any, _ timing: CAMediaTimingFunction, additive: Bool = false) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            animation.beginTime = begin
            animation.duration = duration
            animation.timingFunction = timing
            animation.isAdditive = additive
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: keyPath)
        }
        add("position.y", shift.0, shift.1, move, additive: true)
        add("opacity", opacity.0, opacity.1, fade)
        add("filters.blur.inputRadius", blur.0, blur.1, fade)
    }
}

/// Draws over the input without taking clicks.
/// Holds one emoji view of a label, so the fill can find and line it up with the field's.
private final class PredictedReplyEmojiSlot: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PredictedReplyOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private extension CAMediaTimingFunction {
    static let predictedReply = CAMediaTimingFunction(controlPoints: 0.4, 0, 0, 1)
    static let predictedReplyOut = CAMediaTimingFunction(controlPoints: 0.2, 0, 0.8, 1)
    static let predictedReplyFill = CAMediaTimingFunction(controlPoints: 0.15, 0.45, 0.2, 1)
    static let predictedReplyOvershoot = CAMediaTimingFunction(controlPoints: 0.3, 1.45, 0.45, 1)
}
