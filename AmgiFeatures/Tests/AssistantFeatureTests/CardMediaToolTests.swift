import Foundation
import Testing
@testable import AssistantFeature

@Suite("viewCardMedia")
struct CardMediaToolTests {
    @Test("fields yield images, sound files and linked PDFs, each once")
    func references() {
        let html = #"<img src="chart.png"> text [sound:word.mp3] <a href="notes.pdf">pdf</a> [sound:clip.m4a] <img src='chart.png'>"#
        let refs = AssistantCardMedia.mediaReferences(in: html)
        #expect(refs.map(\.source) == ["chart.png", "word.mp3", "clip.m4a", "notes.pdf"])
        #expect(refs.map(\.kind) == [.image, .audio, .audio, .pdf])
    }

    @Test("an <img> pointing at a PDF is a PDF, not an image")
    func imagePDF() {
        #expect(AssistantCardMedia.mediaReferences(in: #"<img src="scan.pdf">"#).map(\.kind) == [.pdf])
    }

    @Test("tool media follows the round's results in every wire format", arguments: [CloudWireFormat.chatCompletions, .responses, .anthropicMessages])
    func appended(_ format: CloudWireFormat) throws {
        let endpoint = CloudEndpoint(format: format, baseURL: URL(string: "https://llm.example.com/v1")!)
        var conversation = CloudConversation(
            model: AssistantModel(provider: .custom("x"), slug: "m", name: "M"), endpoint: endpoint,
            instructions: "", tools: [], history: [], prompt: "look", attachments: []
        )
        let image = AssistantAttachment(id: UUID(), kind: .image, name: "chart.png", data: Data([1]), mimeType: "image/jpeg", thumbnail: nil)
        let audio = AssistantAttachment(id: UUID(), kind: .audio, name: "word.mp3", data: Data([2]), mimeType: "audio/mpeg", thumbnail: nil)
        let call = CloudToolCall(id: "c1", name: "viewCardMedia", arguments: "{}")
        let round = CloudRound(text: "", calls: [call], items: format == .anthropicMessages ? [] : [["type": "function_call"]])
        conversation.append(round, results: [(call, "{}")], images: [image, audio])
        let body = try #require(String(data: try conversation.request(.apiKey("k")).httpBody ?? Data(), encoding: .utf8))
        switch format {
        case .chatCompletions:
            #expect(body.contains(#""image_url""#))
            #expect(body.contains(#""input_audio""#))
        case .responses:
            #expect(body.contains(#""input_image""#))
            #expect(body.contains(#""input_audio""#))
        case .anthropicMessages:
            #expect(body.contains(#""tool_result""#))
            #expect(body.contains(#""type":"image""#))
            // Messages has no audio input: labelled, never sent.
            #expect(!body.contains("input_audio"))
        }
    }

    @Test("audio rejections are recognised")
    func audioRejection() {
        #expect(ModelCapabilities.rejectedInput(status: 400, message: "This model does not support audio input", sent: [.audio, .tools]) == .audio)
        #expect(ModelCapabilities.rejectedInput(status: 400, message: "does not support audio", sent: [.tools]) == nil)
    }
}

@Suite("viewCardMedia by filename")
struct CardMediaFilenameTests {
    @Test("bare filenames map to the kinds a model can take")
    func kinds() {
        #expect(AssistantCardMedia.kind(ofFilename: "chart.PNG") == .image)
        #expect(AssistantCardMedia.kind(ofFilename: "word.mp3") == .audio)
        #expect(AssistantCardMedia.kind(ofFilename: "notes.pdf") == .pdf)
        #expect(AssistantCardMedia.kind(ofFilename: "clip.mp4") == nil)
    }
}
