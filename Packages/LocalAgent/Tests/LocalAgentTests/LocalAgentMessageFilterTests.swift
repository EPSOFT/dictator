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
}
