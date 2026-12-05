import Cocoa
import SwiftSignalKit
import TelegramCore
import Postbox
import InputTextView
import InputView
import Reactions
import InlineStickerLayer
import TGUIKit
import TelegramContext
import ThemeSettings
import TelegramMediaUtils

enum ConceptsPredictedReply {
    static var isEnabled: Bool {
        return ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY"] == "1"
    }

    /// The chat sticker ticks on its own queue: the shared Lottie queue is busy with the other animations and its timer
    /// fires 8–50 ms apart, which shows about every second frame.
    static let stickerQueue = Queue(name: "concepts.predicted-reply.sticker", qos: .userInteractive)

    static let replies: [String: [String]] = [
        "Sunday works! Cabin’s booked for two nights 🏕": [
            "Perfect, see you Sunday 👋"
        ],
        "Oh wait, what time do we leave — 8 or 9?": [
            "9 works, see you at the station",
            "Can we do 10? Sleeping in 😴",
            "8! Let’s beat the heat ☀️"
        ]
    ]

    /// The offline demo account marks a sent message failed (and clears `.Unsent`) almost at once; if that lands before
    /// the send flight finds its bubble, the flight is dropped. In the demo a failed outgoing message still counts as unsent.
    static func sendsAsUnsent(_ message: Message) -> Bool {
        return isEnabled && message.flags.contains(.Failed)
    }

    /// Drop the badge and ghost before the native send flight snapshots the field, so only the text flies into the bubble.
    static func prepareSend(_ textView: UITextView) {
        guard isEnabled else { return }
        if let path = ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_LOG"], let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write("\(CFAbsoluteTimeGetCurrent()) send id=777095\n".data(using: .utf8)!)
            handle.closeFile()
        }
        textView.view.predictedReply.clear(animated: false)
    }

    /// The field snapshot is drawn view by view and misses the animated emoji (their frames are layer contents);
    /// in the demo each emoji's current frame is drawn over it, so the flying text keeps them.
    static func drawEmoji(_ emojis: [NSView], over image: CGImage, of view: NSView) -> CGImage {
        guard isEnabled, !emojis.isEmpty, view.bounds.width > 0 else { return image }
        let scale = CGFloat(image.width) / view.bounds.width
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        for emoji in emojis where !emoji.isHidden && emoji.alphaValue > 0 {
            for layer in emoji.layer?.sublayers ?? [] {
                guard let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { continue }
                var rect = emoji.convert(layer.frame, to: view)
                rect.origin.x -= view.bounds.minX
                rect.origin.y -= view.bounds.minY
                if view.isFlipped {
                    rect.origin.y = view.bounds.height - rect.maxY
                }
                ctx.draw(contents as! CGImage, in: CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale))
            }
        }
        return ctx.makeImage() ?? image
    }

    /// The flying copy of a sent bubble is a picture of its text lines, where custom emoji are blank; in the demo their
    /// players are laid over it, so the emoji fly in with the text instead of showing up when the bubble lands.
    static func addFlightEmoji(lines: [CTLine], origins: [CGPoint], to layer: CALayer, host: NSView, context: any AccountContextProtocol) {
        guard isEnabled else { return }
        for (line, origin) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let emoji = attributes[TextInputAttributes.customEmoji] as? TextInputTextCustomEmojiAttribute else { continue }
                var ascent: CGFloat = 0, descent: CGFloat = 0
                let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
                let range = CTRunGetStringRange(run)
                let x = origin.x + CTLineGetOffsetForStringIndex(line, range.location, nil)
                // The bubble's own frame for an embedded item (`TextView` layout): even width, 2 pt around the glyph box.
                // The picture is drawn top-down: `origin.y` is the baseline from the top.
                var itemWidth = floor(width)
                if Int(itemWidth) % 2 != 0 { itemWidth += 1 }
                let rect = CGRect(x: floor(x) + 1, y: origin.y + floor(-ascent), width: itemWidth, height: ceil(ascent + descent)).insetBy(dx: -2, dy: -2)
                let sticker = InlineStickerItemLayer(account: context.account, inlinePacksContext: context.inlinePacksContext, emoji: emoji, size: rect.size, playPolicy: .loop, textColor: .white)
                sticker.superview = host
                sticker.isPlayable = true
                sticker.frame = rect
                layer.addSublayer(sticker)
                if let path = ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_LOG"], let handle = FileHandle(forWritingAtPath: path) {
                    handle.seekToEndOfFile()
                    handle.write("\(CFAbsoluteTimeGetCurrent()) flight emoji id=\(emoji.fileId) rect=\(rect)\n".data(using: .utf8)!)
                    handle.closeFile()
                }
            }
        }
    }

    static func attach(textView: UITextView, interaction: ChatInteraction) -> Disposable? {
        guard isEnabled, interaction.mode == .history else { return nil }
        let peerId = interaction.peerId
        let controller = textView.view.predictedReply
        let delay = Double(ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_DELAY"] ?? "") ?? 0.3
        ConceptsPredictedReplyScript.shared.install(context: interaction.context, peerId: peerId)
        return (interaction.context.account.postbox.combinedView(keys: [.topChatMessage(peerIds: [peerId])])
            |> map { views -> Incoming? in
                guard let view = views.views[.topChatMessage(peerIds: [peerId])] as? TopChatMessageView, let message = view.messages[peerId], message.flags.contains(.Incoming) else {
                    return nil
                }
                return Incoming(id: message.id, text: message.text)
            }
            |> distinctUntilChanged
            |> deliverOnMainQueue).start(next: { [weak controller, weak textView] incoming in
                guard let controller else { return }
                let list = incoming.flatMap { replies[$0.text] } ?? []
                if list.isEmpty {
                    controller.clear(animated: true)
                } else if let incoming, !focusedOnce, let textView {
                    // First suggestion only: the message it answers is highlighted first, then the hint appears.
                    // The video draws its own light sweep over the bubble; the native flash is opt-in.
                    focusedOnce = true
                    if ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_FLASH"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay * 0.6) { [weak textView] in
                            if let textView { focus(incoming.id, from: textView.view) }
                        }
                    }
                    controller.set(list, delay: delay * 0.6 + focusLead)
                } else {
                    controller.set(list, delay: delay)
                }
            })
    }

    private struct Incoming: Equatable {
        let id: MessageId
        let text: String
    }

    private static var focusedOnce = false
    /// From the bubble's flash to the hint: the flash peaks at 0.5 s and the hint comes in while it fades.
    private static let focusLead: Double = 0.7

    /// The native "go to message" flash on the bubble.
    private static func focus(_ id: MessageId, from view: NSView) {
        var parent = view.superview
        while let current = parent, !(current is ChatControllerView) {
            parent = current.superview
        }
        guard let host = (parent as? ChatControllerView)?.loomHistoryList else { return }
        for index in 0 ..< host.model.count {
            let item = host.model.item(at: index)
            if (item as? ChatHistoryMessageRow)?.message?.id == id {
                host.playFocus(item: item, innerId: nil, text: nil, range: nil)
                return
            }
        }
    }
}

/// Video script: `notifyutil -p concepts.predicted-reply.incoming` adds the next incoming line from Mia,
/// `…reset` removes everything after the seed. Outgoing messages are marked delivered at once (the demo account is offline).
final class ConceptsPredictedReplyScript {
    static let shared = ConceptsPredictedReplyScript()

    /// A line from Mia; `.tgs` names an animated sticker read from `$TG_OFFLINE_SEED`.
    private static let incoming = [
        "Sunday works! Cabin’s booked for two nights 🏕",
        "wave.tgs",
        "Oh wait, what time do we leave — 8 or 9?"
    ]
    private static let seedCount: Int32 = 5

    /// Animated emoji in the bubbles: Noto lottie read from `$TG_OFFLINE_SEED/emoji-<code>.tgs`, stored as custom emoji files
    /// and attached to the text as custom emoji entities. ☀️ has no animated Noto version and plays as 🌞.
    private static let emoji: [(text: String, code: String, id: Int64)] = [
        ("😍", "1f60d", 7_770_951),
        ("🛶", "1f6f6", 7_770_952),
        ("☀️", "1f31e", 7_770_953),
        ("🏕", "1f3d5", 7_770_954),
        ("👋", "1f44b", 7_770_955),
        ("🚂", "1f682", 7_770_956),
        ("😴", "1f634", 7_770_957),
        // Reactions in the seed chat.
        ("❤️", "2764_fe0f", 7_770_958),
        ("👍", "1f44d", 7_770_959)
    ]

    private static func storeEmoji(_ transaction: Transaction, mediaBox: MediaBox) {
        guard let seed = ProcessInfo.processInfo.environment["TG_OFFLINE_SEED"] else { return }
        var files: [Int64: TelegramMediaFile] = [:]
        defer {
            DispatchQueue.main.async { UITextView.predictedReplyEmojiFiles = files }
        }
        for item in emoji {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: seed).appendingPathComponent("emoji-\(item.code).tgs")) else { continue }
            let resource = LocalFileMediaResource(fileId: item.id, size: Int64(data.count))
            mediaBox.storeResourceData(resource.id, data: data, synchronous: true)
            let file = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: item.id), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "application/x-tgsticker", size: Int64(data.count), attributes: [.CustomEmoji(isPremium: false, isSingleColor: false, alt: item.text, packReference: nil), .Animated, .FileName(fileName: "emoji.tgs"), .ImageSize(size: PixelDimensions(width: 512, height: 512))], alternativeRepresentations: [])
            transaction.storeMediaIfNotPresent(media: file)
            files[item.id] = file
        }
    }

    /// The text's attributes with every known emoji marked as an animated custom emoji.
    private static func withEmoji(_ text: String, _ attributes: [MessageAttribute]) -> [MessageAttribute] {
        let string = text as NSString
        var entities: [MessageTextEntity] = []
        for item in emoji {
            var from = 0
            while from < string.length {
                let range = string.range(of: item.text, range: NSRange(location: from, length: string.length - from))
                if range.location == NSNotFound { break }
                entities.append(MessageTextEntity(range: range.location ..< range.location + range.length, type: .CustomEmoji(stickerPack: nil, fileId: item.id)))
                from = range.location + range.length
            }
        }
        guard !entities.isEmpty else { return attributes }
        return attributes.filter { !($0 is TextEntitiesMessageAttribute) } + [TextEntitiesMessageAttribute(entities: entities.sorted { $0.range.lowerBound < $1.range.lowerBound })]
    }

    private var postbox: Postbox?
    private var peerId: PeerId?
    private var tokens: [Int] = []
    private var next = 0
    private let delivery = MetaDisposable()

    /// Telegram pattern wallpaper behind the chat, so the glass header and input have something to refract (the cloud wallpaper never loads offline).
    /// The pattern file is the default one bundled with Telegram iOS, read from `$TG_OFFLINE_SEED/pattern.tgv`; without it a plain gradient is used.
    /// `TG_CONCEPT_PREDICTED_REPLY_WALLPAPER=colors[:intensity]`, e.g. `3B6FE0,7A45D8,2C8CE0,9A44CF:-55`.
    private static var wallpaper: (colors: [UInt32], intensity: Int32) {
        let raw = (ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_WALLPAPER"] ?? "3B6FE0,7A45D8,2C8CE0,9A44CF:-55").split(separator: ":")
        let colors = raw.first.map { $0.split(separator: ",").compactMap { UInt32($0, radix: 16) } } ?? []
        return (colors, raw.count > 1 ? Int32(raw[1]) ?? -55 : -55)
    }

    private static func applyWallpaper(_ context: any AccountContextProtocol) {
        let (colors, intensity) = wallpaper
        guard colors.count >= 2 else { return }
        let accountManager = context.sharedContext.accountManager
        let set: (Wallpaper) -> Void = { wallpaper in
            let _ = updateThemeInteractivetly(accountManager: accountManager, f: { settings in
                settings.updateWallpaper { $0.withUpdatedWallpaper(wallpaper) }
            }).start()
        }
        guard let seed = ProcessInfo.processInfo.environment["TG_OFFLINE_SEED"], let data = try? Data(contentsOf: URL(fileURLWithPath: seed).appendingPathComponent("pattern.tgv")) else {
            set(.gradient(nil, colors, 0))
            return
        }
        let postbox = context.account.postbox
        let resource = LocalFileMediaResource(fileId: 7_770_900, size: Int64(data.count))
        postbox.mediaBox.storeResourceData(resource.id, data: data)
        let file = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: 7_770_900), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "application/x-tgwallpattern", size: Int64(data.count), attributes: [.ImageSize(size: PixelDimensions(width: 1440, height: 2960))], alternativeRepresentations: [])
        let wallpaper = Wallpaper.file(slug: "concepts-predicted-reply", file: file, settings: WallpaperSettings(colors: colors, intensity: intensity, rotation: 0), isPattern: true, gift: nil)
        let _ = (moveWallpaperToCache(postbox: postbox, wallpaper: wallpaper) |> deliverOnMainQueue).start(next: set)
    }

    func install(context: any AccountContextProtocol, peerId: PeerId) {
        guard tokens.isEmpty else { return }
        let postbox = context.account.postbox
        Self.applyWallpaper(context)
        self.postbox = postbox
        self.peerId = peerId
        tokens = [1]
        // Offline the reaction list never loads and the bubbles drop their reactions; the seed's are custom emoji, so an empty list is enough.
        context.reactions.installAvailable(AvailableReactions(hash: 0, reactions: []))
        PredictedReplyController.customEmoji = Dictionary(Self.emoji.map { ($0.text, $0.id) }, uniquingKeysWith: { a, _ in a })
        let _ = postbox.transaction { transaction in
            transaction.updatePeerPresencesInternal(presences: [peerId: TelegramUserPresence(status: .present(until: Int32.max), lastActivity: 0)], merge: { _, new in new })
            Self.storeEmoji(transaction, mediaBox: postbox.mediaBox)
            var seeded: [MessageId] = []
            transaction.withAllMessages(peerId: peerId, { message in
                if Self.withEmoji(message.text, []).count > 0 { seeded.append(message.id) }
                return true
            })
            for id in seeded {
                transaction.updateMessage(id, update: { message in
                    return .update(StoreMessage(id: message.id, customStableId: message.stableId, globallyUniqueId: message.globallyUniqueId, groupingKey: message.groupingKey, threadId: message.threadId, timestamp: message.timestamp, flags: StoreMessageFlags(message.flags), tags: message.tags, globalTags: message.globalTags, localTags: message.localTags, forwardInfo: message.forwardInfo.flatMap(StoreMessageForwardInfo.init), authorId: message.author?.id, text: message.text, attributes: Self.withEmoji(message.text, message.attributes), media: message.media))
                })
            }
        }.start()
        // Glass draws its inactive (flat grey) look once the window stops being key, e.g. when a recording tool takes focus;
        // the video keeps the window active. `TG_CONCEPT_PREDICTED_REPLY_FOCUS_LOG=/path` logs each loss.
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                if let path = ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_FOCUS_LOG"], let handle = FileHandle(forWritingAtPath: path) ?? (FileManager.default.createFile(atPath: path, contents: nil) ? FileHandle(forWritingAtPath: path) : nil) {
                    handle.seekToEndOfFile()
                    handle.write("\(Date().timeIntervalSince1970) \(note.name.rawValue) front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")\n".data(using: .utf8)!)
                    handle.closeFile()
                }
                DispatchQueue.main.async {
                    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.className.contains("AppWindow") }) else { return }
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
        for name in ["incoming", "reset", "window"] {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
                guard let name = name?.rawValue as String? else { return }
                DispatchQueue.main.async { ConceptsPredictedReplyScript.shared.handle(name) }
            }, ("concepts.predicted-reply." + name) as CFString, nil, .deliverImmediately)
        }
        delivery.set((postbox.combinedView(keys: [.topChatMessage(peerIds: [peerId])])
            |> map { views -> Message? in
                guard let view = views.views[.topChatMessage(peerIds: [peerId])] as? TopChatMessageView, let message = view.messages[peerId], !message.flags.contains(.Incoming), message.id.namespace != Namespaces.Message.Cloud, !message.flags.isDisjoint(with: [.Unsent, .Failed]) else {
                    return nil
                }
                return message
            }
            |> deliverOnMainQueue).start(next: { [weak self] message in
                if let message { self?.deliver(message) }
            }))
    }

    private func handle(_ name: String) {
        switch name {
        case "concepts.predicted-reply.incoming": addIncoming()
        case "concepts.predicted-reply.reset": reset()
        case "concepts.predicted-reply.window": resizeWindow()
        default: break
        }
    }

    private func addIncoming() {
        guard let postbox, let peerId, next < Self.incoming.count else { return }
        let text = Self.incoming[next]
        let id = Int32(10 + next)
        // Real time + 1 s, so it sorts after a reply sent in the same second (the suggestion reads the top message); shown as 9:41 + minutes since launch.
        let timestamp = Int32(Date().timeIntervalSince1970) + 1
        next += 1
        let media = text.hasSuffix(".tgs") ? Self.sticker(text, postbox: postbox, id: Int64(7_770_910 + next)) : nil
        let _ = postbox.transaction { transaction in
            // Postbox holes the ids between the chat's history anchor and a message stored at `.Random` (R2 of the
            // no-hidden-gap design). With such a hole the history view stops at the seed and the chat shows the message only
            // as a held-back live-edge row, which a later delete never removes. An anchor right below the id stores it plainly.
            var anchor: Int32 = 0
            if case let .id(value)? = transaction.getMessageHistoryAnchor(peerId: peerId, namespace: Namespaces.Message.Cloud) {
                anchor = value
            }
            if anchor < id - 1 {
                transaction.setMessageHistoryAnchor(peerId: peerId, namespace: Namespaces.Message.Cloud, anchor: .id(id - 1))
            }
            let message = StoreMessage(id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: peerId, text: media == nil ? text : "", attributes: media == nil ? Self.withEmoji(text, []) : [], media: media.map { [$0] } ?? [])
            let _ = transaction.addMessages([message], location: .Random)
        }.start()
    }

    private static func sticker(_ name: String, postbox: Postbox, id: Int64) -> TelegramMediaFile? {
        guard let seed = ProcessInfo.processInfo.environment["TG_OFFLINE_SEED"], let data = try? Data(contentsOf: URL(fileURLWithPath: seed).appendingPathComponent(name)) else { return nil }
        let resource = LocalFileMediaResource(fileId: id, size: Int64(data.count))
        postbox.mediaBox.storeResourceData(resource.id, data: data, synchronous: true)
        return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: id), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "application/x-tgsticker", size: Int64(data.count), attributes: [.Sticker(displayText: "👋", packReference: nil, maskData: nil), .Animated, .FileName(fileName: "sticker.tgs"), .ImageSize(size: PixelDimensions(width: 512, height: 512))], alternativeRepresentations: [])
    }

    private var delivering = Set<MessageId>()
    private var sentCount: Int32 = 0

    /// The offline demo account flags a sent message as failed at once; the bubble draws that as "sending" in the demo
    /// (`ChatCompactChrome.Delivery.state`), so the flags are left alone until the ack, which swaps the clock for a check.
    private func deliver(_ message: Message) {
        guard let postbox else { return }
        let id = message.id
        guard !delivering.contains(id) else { return }
        delivering.insert(id)
        // The ack lands while the text is still flying, as with a real server, so the bubble settles with its time and checks
        // instead of re-drawing after the flight. `TG_CONCEPT_PREDICTED_REPLY_ACK` — delay in seconds.
        let delay = Double(ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_ACK"] ?? "") ?? 0.4
        Queue.mainQueue().after(delay) { [weak self] in
            self?.delivering.remove(id)
            guard let self else { return }
            self.sentCount += 1
            // Like a server ack: the local message becomes a cloud one (only then the bubble shows time and checks).
            self.update(postbox, id, remove: [.Unsent, .Failed, .Sending], newId: MessageId(peerId: id.peerId, namespace: Namespaces.Message.Cloud, id: 100 + self.sentCount))
        }
    }

    private func update(_ postbox: Postbox, _ id: MessageId, remove: StoreMessageFlags, insert: StoreMessageFlags = [], newId: MessageId? = nil) {
        let _ = postbox.transaction { transaction in
            transaction.updateMessage(id, update: { message in
                var flags = StoreMessageFlags(message.flags)
                flags.subtract(remove)
                flags.formUnion(insert)
                // Same stable id after the id swap: the list updates the bubble in place instead of re-creating it.
                return .update(StoreMessage(id: newId ?? message.id, customStableId: message.stableId, globallyUniqueId: message.globallyUniqueId, groupingKey: message.groupingKey, threadId: message.threadId, timestamp: message.timestamp, flags: flags, tags: message.tags, globalTags: message.globalTags, localTags: message.localTags, forwardInfo: message.forwardInfo.flatMap(StoreMessageForwardInfo.init), authorId: message.author?.id, text: message.text, attributes: Self.withEmoji(message.text, message.attributes), media: message.media))
            })
        }.start()
    }

    /// `TG_CONCEPT_PREDICTED_REPLY_WINDOW=760x820` — content size in points for the recording; the window is centred on the main screen.
    private func resizeWindow() {
        let parts = (ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_WINDOW"] ?? "760x820").split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, let window = NSApp.windows.first(where: { $0.isVisible && $0.className.contains("AppWindow") }), let screen = window.screen ?? NSScreen.main else { return }
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: parts[0], height: parts[1]))
        frame.origin = NSPoint(x: screen.visibleFrame.midX - frame.width / 2, y: screen.visibleFrame.midY - frame.height / 2)
        window.setFrame(frame, display: true, animate: false)
        // macOS draws its "window is being recorded" badge in place of the traffic lights; without them the corner stays clean.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func reset() {
        guard let postbox, let peerId else { return }
        next = 0
        // The video's way back to its first frame: the list glides up by the height of the added rows (0.8 s on the base
        // curve, `TG_CONCEPT_PREDICTED_REPLY_RESET_DURATION`) so the seed sits where it started, then the rows now below
        // the fold are deleted. A plain delete jumps the list back in the native 0.2 s.
        let isAdded: (MessageId) -> Bool = { $0.namespace != Namespaces.Message.Cloud || $0.id > Self.seedCount }
        guard let host = Self.historyHost() else { return delete(postbox, peerId, isAdded) }
        var lift: CGFloat = 0
        for index in 0 ..< host.model.count {
            if let row = host.model.item(at: index) as? ChatHistoryMessageRow, let id = row.message?.id, isAdded(id) {
                lift += row.height
            }
        }
        guard lift > 0 else { return delete(postbox, peerId, isAdded) }
        let duration = ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_RESET_DURATION"].flatMap(Double.init) ?? 0.9
        host.model.conceptScrollUp(offset: lift, duration: duration, completion: { [weak self] _ in
            self?.delete(postbox, peerId, isAdded)
        })
    }

    private static func historyHost() -> ChatLoomHistoryListHost? {
        func find(_ view: NSView) -> ChatControllerView? {
            if let view = view as? ChatControllerView { return view }
            for subview in view.subviews {
                if let found = find(subview) { return found }
            }
            return nil
        }
        for window in NSApp.windows where window.isVisible {
            if let content = window.contentView, let chat = find(content) { return chat.loomHistoryList }
        }
        return nil
    }

    private func delete(_ postbox: Postbox, _ peerId: PeerId, _ isAdded: @escaping (MessageId) -> Bool) {
        let _ = postbox.transaction { transaction in
            var ids: [MessageId] = []
            transaction.withAllMessages(peerId: peerId, { message in
                if isAdded(message.id) {
                    ids.append(message.id)
                }
                return true
            })
            transaction.deleteMessages(ids, forEachMedia: nil)
            // Holes left by an older build of this script (stored at `.Random` without an anchor); none on a clean run,
            // so the delete stays a plain history update and the list animates the removal.
            if !transaction.getHoles(peerId: peerId, namespace: Namespaces.Message.Cloud).isEmpty {
                transaction.removeHole(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... Int32.max)
            }
        }.start()
    }
}
