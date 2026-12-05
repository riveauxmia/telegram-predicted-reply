#if DEBUG
import Cocoa
import Postbox
import TelegramCore
import TelegramContext

enum ConceptsPredictedReplySeed {
    private static let avatarId: Int64 = 9_101
    private static let avatarFixture = "mia.jpg"

    /// Other chats, so the collapsed chat list on the left shows a column of avatars. Mia stays on top.
    private struct Contact {
        let id: Int64
        let first: String
        let last: String
        let fixture: String
        let text: String
        let minute: Int
    }

    private static let contacts: [Contact] = [
        Contact(id: 7_770_011, first: "Noah", last: "Brooks", fixture: "people-13.jpg", text: "Sent you the slides", minute: 30),
        Contact(id: 7_770_012, first: "Emma", last: "Clarke", fixture: "people-08.jpg", text: "Coffee later?", minute: 24),
        Contact(id: 7_770_013, first: "Lucas", last: "Grant", fixture: "people-17.jpg", text: "Ha, classic 😂", minute: 17),
        Contact(id: 7_770_014, first: "Sophie", last: "Turner", fixture: "people-11.jpg", text: "See you Friday!", minute: 12),
        Contact(id: 7_770_015, first: "Jack", last: "Miller", fixture: "people-16.jpg", text: "Game at 7", minute: 8),
        Contact(id: 7_770_016, first: "Lily", last: "Evans", fixture: "people-10.jpg", text: "Thanks a lot!", minute: 3)
    ]

    static var isEnabled: Bool {
        return ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY"] == "1"
    }

    private struct Line {
        let text: String
        let incoming: Bool
        let minute: Int
        var photo: String? = nil
        /// Id of the message this one answers (shown with the quote on top).
        var reply: Int32? = nil
        /// Voice message of this many seconds instead of text.
        var voice: Int? = nil
        /// Custom emoji id of a reaction from the other side (Noto lottie stored by the chat script).
        var reaction: Int64? = nil
    }

    private static let voiceId: Int64 = 9_103
    private static let voiceFixture = "voice.ogg"
    private static let heart: Int64 = 7_770_958
    private static let thumbsUp: Int64 = 7_770_959
    /// The reactions' Noto lottie, stored with the chat so the bubbles find the files when they first lay out.
    private static let reactionFiles: [(id: Int64, fixture: String, alt: String)] = [(heart, "emoji-2764_fe0f.tgs", "❤️"), (thumbsUp, "emoji-1f44d.tgs", "👍")]
    private static let selfAvatarId: Int64 = 9_104
    private static let selfAvatarFixture = "people-20.jpg"

    private static let photoId: Int64 = 9_102

    private static let lines: [Line] = [
        Line(text: "Look where we’re going 😍", incoming: true, minute: 22, photo: "lake.jpg", reaction: heart),
        Line(text: "Wait, the cabin is right on the lake?!", incoming: false, minute: 24),
        Line(text: "Yep, and a canoe is included 🛶", incoming: true, minute: 25, reply: 2),
        Line(text: "", incoming: true, minute: 36, voice: 7),
        Line(text: "Then we finally do the ridge trail", incoming: false, minute: 38, reaction: thumbsUp)
    ] + (ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY_SCRIPT"] == "1" ? [] : [
        Line(text: "Sunday works! Cabin’s booked for two nights 🏕", incoming: true, minute: 41)
    ])

    static func storeMedia(mediaBox: MediaBox, fixtures: String) {
        guard isEnabled, let data = FileManager.default.contents(atPath: fixtures + "/" + avatarFixture) else { return }
        mediaBox.storeResourceData(LocalFileMediaResource(fileId: avatarId).id, data: data, synchronous: true)
        for line in lines {
            if let photo = line.photo, let data = FileManager.default.contents(atPath: fixtures + "/" + photo) {
                mediaBox.storeResourceData(LocalFileMediaResource(fileId: photoId).id, data: data, synchronous: true)
            }
        }
        for file in reactionFiles {
            if let data = FileManager.default.contents(atPath: fixtures + "/" + file.fixture) {
                mediaBox.storeResourceData(LocalFileMediaResource(fileId: file.id, size: Int64(data.count)).id, data: data, synchronous: true)
            }
        }
        if let data = FileManager.default.contents(atPath: fixtures + "/" + selfAvatarFixture) {
            mediaBox.storeResourceData(LocalFileMediaResource(fileId: selfAvatarId).id, data: data, synchronous: true)
        }
        if let data = FileManager.default.contents(atPath: fixtures + "/" + voiceFixture) {
            mediaBox.storeResourceData(LocalFileMediaResource(fileId: voiceId).id, data: data, synchronous: true)
        }
        for contact in contacts {
            if let data = FileManager.default.contents(atPath: fixtures + "/" + contact.fixture) {
                mediaBox.storeResourceData(LocalFileMediaResource(fileId: contact.id).id, data: data, synchronous: true)
            }
        }
    }

    private static func photo(_ fileId: Int64, _ fixture: String, fixtures: String) -> [TelegramMediaImageRepresentation] {
        guard FileManager.default.fileExists(atPath: fixtures + "/" + fixture) else { return [] }
        return [TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: 640, height: 640), resource: LocalFileMediaResource(fileId: fileId), progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)]
    }

    private static func user(_ id: PeerId, _ firstName: String, _ lastName: String, photo: [TelegramMediaImageRepresentation]) -> TelegramUser {
        return TelegramUser(id: id, accessHash: nil, firstName: firstName, lastName: lastName, username: nil, phone: nil, photo: photo, botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
    }

    /// Telegram's voice waveform: 5-bit samples packed little-endian.
    private static func waveform() -> Data {
        let samples: [Int] = (0 ..< 64).map { i in
            let x = Double(i) / 63
            return max(2, min(31, Int((sin(x * 19) * 0.5 + 0.5) * (sin(x * 3.1 + 0.4) * 0.5 + 0.6) * 27 + Double((i * 7) % 5))))
        }
        var bytes = [UInt8](repeating: 0, count: (samples.count * 5 + 7) / 8)
        for (i, value) in samples.enumerated() {
            for bit in 0 ..< 5 where (value >> bit) & 1 == 1 {
                let at = i * 5 + bit
                bytes[at / 8] |= UInt8(1 << (at % 8))
            }
        }
        return Data(bytes)
    }

    private static func media(_ line: Line, fixtures: String) -> [Media] {
        if let photo = line.photo {
            return [TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: photoId), representations: [TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: 1280, height: 853), resource: LocalFileMediaResource(fileId: photoId), progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])]
        }
        if let voice = line.voice {
            let size = (try? FileManager.default.attributesOfItem(atPath: fixtures + "/" + voiceFixture)[.size] as? Int).flatMap { $0 } ?? 0
            return [TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: voiceId), partialReference: nil, resource: LocalFileMediaResource(fileId: voiceId, size: Int64(size)), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "audio/ogg", size: Int64(size), attributes: [.Audio(isVoice: true, duration: voice, title: nil, performer: nil, waveform: waveform())], alternativeRepresentations: [])]
        }
        return []
    }

    private static func attributes(_ line: Line, selfId: PeerId, friendId: PeerId) -> [MessageAttribute] {
        var attributes: [MessageAttribute] = []
        if let reply = line.reply {
            attributes.append(ReplyMessageAttribute(messageId: MessageId(peerId: friendId, namespace: Namespaces.Message.Cloud, id: reply), threadMessageId: nil, quote: nil, isQuote: false, innerSubject: nil))
        }
        if let reaction = line.reaction {
            // My reaction on Mia's message, Mia's on mine.
            let from = line.incoming ? selfId : friendId
            attributes.append(ReactionsMessageAttribute(canViewList: false, isTags: false, reactions: [MessageReaction(value: .custom(reaction), count: 1, chosenOrder: line.incoming ? 0 : nil)], recentPeers: [ReactionsMessageAttribute.RecentPeer(value: .custom(reaction), isLarge: false, isUnseen: false, isMy: line.incoming, peerId: from, timestamp: nil)], topPeers: []))
        }
        if line.voice != nil {
            attributes.append(ConsumableContentMessageAttribute(consumed: true))
        }
        return attributes
    }

    static func populate(transaction: Transaction, selfId: PeerId, friendId: PeerId, fixtures: String) -> Bool {
        guard isEnabled else { return false }
        let others = contacts.map { contact in
            user(PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(contact.id)), contact.first, contact.last, photo: photo(contact.id, contact.fixture, fixtures: fixtures))
        }
        transaction.updatePeersInternal([user(selfId, "Alex", "Reed", photo: photo(selfAvatarId, selfAvatarFixture, fixtures: fixtures)), user(friendId, "Mia", "Carter", photo: photo(avatarId, avatarFixture, fixtures: fixtures))] + others, update: { _, updated in
            return updated
        })
        transaction.setState(AuthorizedAccountState(isTestingEnvironment: true, masterDatacenterId: 2, peerId: selfId, state: nil, invalidatedChannels: []))
        transaction.updatePeerChatListInclusion(friendId, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
        for file in reactionFiles {
            let size = (try? FileManager.default.attributesOfItem(atPath: fixtures + "/" + file.fixture)[.size] as? Int).flatMap { $0 } ?? 0
            guard size > 0 else { continue }
            let resource = LocalFileMediaResource(fileId: file.id, size: Int64(size))
            transaction.storeMediaIfNotPresent(media: TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: file.id), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "application/x-tgsticker", size: Int64(size), attributes: [.CustomEmoji(isPremium: false, isSingleColor: false, alt: file.alt, packReference: nil), .Animated, .FileName(fileName: "emoji.tgs"), .ImageSize(size: PixelDimensions(width: 512, height: 512))], alternativeRepresentations: []))
        }
        // Offline the reaction list never loads and bubbles drop their reactions (it keeps retrying and resets to nil);
        // the seed's reactions are custom emoji, so an empty cached list is enough.
        let reactionsKey = ValueBoxKey(length: 8)
        reactionsKey.setInt64(0, value: 0)
        if let entry = CodableEntry(AvailableReactions(hash: 0, reactions: [])) {
            transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.availableReactions, key: reactionsKey), entry: entry)
        }

        var messages: [StoreMessage] = []
        for line in lines {
            let id = Int32(messages.count + 1)
            let timestamp = ConceptsDemoClock.timestamp(hour: 9, minute: line.minute)
            messages.append(StoreMessage(id: MessageId(peerId: friendId, namespace: Namespaces.Message.Cloud, id: id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp, flags: line.incoming ? [.Incoming] : [], tags: line.photo != nil ? [.photoOrVideo, .photo] : line.voice != nil ? [.voiceOrInstantVideo] : [], globalTags: [], localTags: [], forwardInfo: nil, authorId: line.incoming ? friendId : selfId, text: line.text, attributes: attributes(line, selfId: selfId, friendId: friendId), media: media(line, fixtures: fixtures)))
        }
        let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
        transaction.removeHole(peerId: friendId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... Int32.max)
        for contact in contacts {
            let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(contact.id))
            transaction.updatePeerChatListInclusion(peerId, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
            let timestamp = ConceptsDemoClock.timestamp(hour: 9, minute: contact.minute)
            let _ = transaction.addMessages([StoreMessage(id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 1), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: peerId, text: contact.text, attributes: [], media: [])], location: .UpperHistoryBlock)
            transaction.removeHole(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... Int32.max)
        }
        for hole in transaction.allChatListHoles(groupId: .root) {
            transaction.replaceChatListHole(groupId: .root, index: hole.index, hole: nil)
        }
        return true
    }
}
#endif
