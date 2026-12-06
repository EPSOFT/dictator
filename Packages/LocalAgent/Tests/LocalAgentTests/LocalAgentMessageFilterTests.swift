import XCTest
import Postbox
import TelegramCore
@testable import LocalAgent

final class LocalAgentMessageFilterTests: LocalAgentTestCase {
    func testContentTypesUseTelegramMediaAndEntities() {
        let id = MediaId(namespace: 0, id: 1)
        func file(_ mime: String, _ attributes: [TelegramMediaFileAttribute]) -> TelegramMediaFile {
            TelegramMediaFile(fileId: id, partialReference: nil, resource: LocalFileMediaResource(fileId: 1),
                              previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
                              mimeType: mime, size: 10, attributes: attributes, alternativeRepresentations: [])
        }
        func types(_ text: String, _ media: [Media], _ tags: MessageTags = []) -> Set<LocalAgentContentType> {
            let peer = PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(1))
            let message = Message(stableId: 1, stableVersion: 0, id: MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: 1),
                                  globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 0,
                                  flags: [], tags: tags, globalTags: [], localTags: [], customTags: [], forwardInfo: nil,
                                  author: nil, text: text, attributes: [], media: media, peers: SimpleDictionary(),
                                  associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:],
                                  associatedThreadInfo: nil, associatedStories: [:])
            return TelegramAgentEnvironment.details(message).types
        }
        let photo = TelegramMediaImage(imageId: id, representations: [], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
        let poll = TelegramMediaPoll(pollId: id, publicity: .anonymous, kind: .poll(multipleAnswers: false), text: "Question",
                                     textEntities: [], options: [], correctAnswers: nil, results: TelegramMediaPollResults(
                                        voters: nil, totalVoters: nil, recentVoters: [], solution: nil, hasUnseenVotes: nil, canViewStats: false),
                                     isClosed: false, deadlineTimeout: nil, deadlineDate: nil, pollHash: 0)
        let video = TelegramMediaFileAttribute.Video(duration: 1, size: PixelDimensions(width: 10, height: 10), flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil)
        XCTAssertEqual(types("hello", []), [.text])
        XCTAssertEqual(types("example.org", [], .webPage), [.text, .link])
        XCTAssertEqual(types("example.org", [photo], .webPage), [.photo, .link])
        XCTAssertEqual(types("", [poll]), [.poll])
        XCTAssertEqual(types("", [file("video/mp4", [video])]), [.video])
        XCTAssertEqual(types("", [file("audio/ogg", [.Audio(isVoice: true, duration: 2, title: nil, performer: nil, waveform: nil)])]), [.voice])
        XCTAssertEqual(types("", [file("audio/flac", [])]), [.audio])
        XCTAssertEqual(types("", [file("application/pdf", [])]), [.file])
        XCTAssertEqual(types("", [file("video/webm", [.Sticker(displayText: "", packReference: nil, maskData: nil), video])]), [.sticker])
    }

    func testForwardOriginsAreTheForwardsAuthorAndSourceChannel() {
        let user = TelegramUser(id: PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(5)), accessHash: nil, firstName: "Alice", lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
        let channel = TelegramChannel(id: PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(7)), accessHash: nil, title: "News", username: nil, photo: [], creationDate: 0, version: 0, participationStatus: .member, info: .broadcast(.init(flags: [])), flags: [], restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil)
        func message(_ forward: MessageForwardInfo?) -> Message {
            let peer = PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(1))
            return Message(stableId: 1, stableVersion: 0, id: MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: 1),
                           globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 0,
                           flags: [], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: forward,
                           author: nil, text: "", attributes: [], media: [], peers: SimpleDictionary(),
                           associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:],
                           associatedThreadInfo: nil, associatedStories: [:])
        }
        func forward(author: Peer?, source: Peer?, signature: String? = nil) -> MessageForwardInfo {
            MessageForwardInfo(author: author, source: source, sourceMessageId: nil, date: 0, authorSignature: signature, psaType: nil, flags: [])
        }
        XCTAssertNil(TelegramAgentEnvironment.details(message(nil)).forwardOrigins)
        XCTAssertEqual(TelegramAgentEnvironment.details(message(forward(author: user, source: nil))).forwardOrigins, [user.id.toInt64()])
        XCTAssertEqual(TelegramAgentEnvironment.details(message(forward(author: channel, source: channel))).forwardOrigins, [channel.id.toInt64()])
        XCTAssertEqual(TelegramAgentEnvironment.forwardOrigins(message(forward(author: user, source: channel))), [user.id.toInt64(), channel.id.toInt64()])
        XCTAssertEqual(TelegramAgentEnvironment.forwardOrigins(message(forward(author: nil, source: nil, signature: "Hidden"))), [])

        let alice = LocalAgentChat(id: String(user.id.toInt64()), title: "Alice", kind: .user, username: nil, unread: nil)
        let news = LocalAgentChat(id: String(channel.id.toInt64()), title: "News", kind: .channel, username: nil, unread: nil)
        let origins: [Set<Int64>?] = [nil, [user.id.toInt64()], []]
        let table: [(LocalAgentForwardFilter, [Bool])] = [
            (LocalAgentForwardFilter(only: true), [false, true, true]),
            (LocalAgentForwardFilter(only: false), [true, false, false]),
            (LocalAgentForwardFilter(only: true, source: alice), [false, true, false]),
            (LocalAgentForwardFilter(only: false, source: alice), [true, false, true]),
            (LocalAgentForwardFilter(only: true, source: news), [false, false, false])
        ]
        for (filter, expected) in table {
            XCTAssertEqual(origins.map(filter.matches), expected, filter.key)
        }
    }
}
