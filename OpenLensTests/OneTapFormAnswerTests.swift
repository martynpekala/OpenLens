import Foundation
import Testing
@testable import OpenLens

struct OneTapFormAnswerTests {

    @Test func aSingleChoiceQuestionAnswersWithOneTap() throws {
        let form = try decodeForm(#"""
        {"id":"frm_1","sessionID":"ses_1","title":"Which **branch**?","fields":[
          {"key":"branch","type":"string","title":"Pick one","required":true,"custom":true,
           "options":[{"value":"main","label":"`main`"},{"value":"dev","label":"Dev","description":"Unstable"}]}
        ]}
        """#)

        let field = try #require(InteractiveFormSafety.oneTapChoiceField(for: form))

        #expect(field.key == "branch")
        #expect(field.custom)
        #expect(InteractiveFormSafety.oneTapAnswer("main", for: field, in: form) == ["branch": .string("main")])
    }

    @Test func multipleChoiceAndMultiFieldFormsKeepSubmit() throws {
        let multiselect = try decodeForm(#"""
        {"id":"frm_2","sessionID":"ses_1","title":"Pick","fields":[
          {"key":"tags","type":"multiselect","options":[{"value":"a","label":"A"},{"value":"b","label":"B"}]}
        ]}
        """#)
        let twoFields = try decodeForm(#"""
        {"id":"frm_3","sessionID":"ses_1","title":"Two","fields":[
          {"key":"branch","type":"string","options":[{"value":"main","label":"Main"}]},
          {"key":"note","type":"string"}
        ]}
        """#)
        let freeText = try decodeForm(#"""
        {"id":"frm_4","sessionID":"ses_1","title":"Free","fields":[{"key":"note","type":"string"}]}
        """#)

        #expect(InteractiveFormSafety.oneTapChoiceField(for: multiselect) == nil)
        #expect(InteractiveFormSafety.oneTapChoiceField(for: twoFields) == nil)
        #expect(InteractiveFormSafety.oneTapChoiceField(for: freeText) == nil)
    }

    @Test func globalFormsKeepTheFullFormAndItsWorkspaceNotice() throws {
        let form = try decodeForm(#"""
        {"id":"frm_g","sessionID":"global","title":"MCP","fields":[
          {"key":"branch","type":"string","options":[{"value":"main","label":"Main"}]}
        ]}
        """#)

        #expect(form.isGlobal)
        #expect(InteractiveFormSafety.oneTapChoiceField(for: form) == nil)
    }

    @Test(arguments: [
        (#"{"_tag":"FormAlreadySettledError","id":"frm_1","message":"settled"}"#, OCFormReplyFailure.settledElsewhere),
        (#"{"_tag":"FormNotFoundError","id":"frm_1","message":"gone"}"#, .settledElsewhere),
        (#"{"_tag":"FormInvalidAnswerError","id":"frm_1","message":"Too short"}"#, .invalidAnswer("Too short")),
        (#"{"_tag":"FormInvalidAnswerError","id":"frm_1","message":" "}"#, .invalidAnswer(AppText.formAnswerRejected)),
        (#"{"_tag":"InvalidRequestError","message":"bad"}"#, .other),
    ])
    func replyFailuresAreClassifiedByTheirServerTag(body: String, expected: OCFormReplyFailure) throws {
        let payload = try JSONDecoder().decode(OpenCodeAPIErrorPayload.self, from: Data(body.utf8))

        #expect(OCFormReplyFailure(OpenCodeError.apiError(statusCode: 400, payload: payload)) == expected)
        #expect(OCFormReplyFailure(OpenCodeError.httpError(statusCode: 409)) == .other)
    }

    @Test func aCustomAnswerIsSentOnlyWhenTheQuestionAllowsIt() throws {
        let closed = try decodeForm(#"""
        {"id":"frm_5","sessionID":"ses_1","title":"Pick","fields":[
          {"key":"branch","type":"string","options":[{"value":"main","label":"Main"}]}
        ]}
        """#)
        let field = try #require(InteractiveFormSafety.oneTapChoiceField(for: closed))

        #expect(!field.custom)
        #expect(InteractiveFormSafety.oneTapAnswer("feature/x", for: field, in: closed) == nil)
        #expect(InteractiveFormSafety.oneTapAnswer("main", for: field, in: closed) == ["branch": .string("main")])
    }

    @MainActor @Test func aValidationErrorStaysWithTheFormAndKeepsItOpen() async throws {
        let transport = FormReplyTransport(replyStatus: 400,
            replyBody: #"{"_tag":"FormInvalidAnswerError","id":"frm_1","message":"Pick a listed branch"}"#)
        let chat = try await makeChat(transport, form: try choiceForm())

        chat.respondToForm(answer: ["branch": .string("main")])
        try await waitUntil { !chat.isResolvingForm }

        #expect(chat.formSubmissionError == "Pick a listed branch")
        #expect(chat.pendingForm?.id == "frm_1")
        #expect(chat.showFormSheet)
        #expect(chat.errorMessage == nil)
    }

    @MainActor @Test(arguments: [
        (409, #"{"_tag":"FormAlreadySettledError","id":"frm_1","message":"Form frm_1 is already settled"}"#),
        (404, #"{"_tag":"FormNotFoundError","id":"frm_1","message":"Form frm_1 not found"}"#),
    ])
    func aFormAnsweredElsewhereClosesWithoutAnError(status: Int, body: String) async throws {
        let transport = FormReplyTransport(replyStatus: status, replyBody: body)
        let chat = try await makeChat(transport, form: try choiceForm())

        chat.respondToForm(answer: ["branch": .string("main")])
        try await waitUntil { !chat.isResolvingForm }

        #expect(chat.pendingForm == nil)
        #expect(!chat.showFormSheet)
        #expect(chat.errorMessage == nil)
        #expect(chat.formSubmissionError == nil)
    }

    @MainActor @Test func aSuccessfulAnswerClearsAnEarlierError() async throws {
        let transport = FormReplyTransport(replyStatus: 400,
            replyBody: #"{"_tag":"FormInvalidAnswerError","id":"frm_1","message":"Pick a listed branch"}"#)
        let chat = try await makeChat(transport, form: try choiceForm())
        chat.respondToForm(answer: ["branch": .string("main")])
        try await waitUntil { !chat.isResolvingForm }

        transport.setReply(status: 204, body: "")
        chat.respondToForm(answer: ["branch": .string("main")])
        try await waitUntil { !chat.isResolvingForm && chat.pendingForm == nil }

        #expect(chat.formSubmissionError == nil)
    }

    @Test func theChangedFormSchemasDecode() throws {
        // 2026-12 snapshot: Form.*_1 duplicates, bounded min/max lengths and a
        // flattened Form.Value. "Infinity" stays a string answer value.
        let form = try decodeForm(#"""
        {"id":"frm_6","sessionID":"ses_1","title":"Schema","fields":[
          {"key":"name","type":"string","minLength":1,"maxLength":9007199254740991},
          {"key":"tags","type":"multiselect","minItems":0,"maxItems":9007199254740991,
           "options":[{"value":"a","label":"A"}]},
          {"key":"budget","type":"number","maximum":"Infinity",
           "when":[{"key":"name","op":"neq","value":"NaN"},{"key":"name","op":"eq","value":3}]},
          {"key":"mood","type":"rating"}
        ]}
        """#)

        #expect(form.fields.map(\.kind) == [.string, .multiselect, .number, .unsupported])
        #expect(form.fields[0].stringMaximum == 9007199254740991)
        #expect(form.fields[2].conditions?.count == 2)
        #expect(form.hasUnsupportedFields)
    }

    private func choiceForm() throws -> OCFormRequest {
        try decodeForm(#"""
        {"id":"frm_1","sessionID":"ses_1","title":"Which branch?","fields":[
          {"key":"branch","type":"string","required":true,"options":[{"value":"main","label":"Main"}]}
        ]}
        """#)
    }

    @MainActor
    private func makeChat(_ transport: FormReplyTransport, form: OCFormRequest) async throws -> ChatClient {
        let api = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        let connection = ConnectionManager(testClient: api, capabilities: try await api.probeCapabilities())
        let chat = ChatClient(
            connection: connection, liveActivity: TestLiveActivityProvider(),
            sessionsService: SessionsService(connection: connection), messagesService: MessagesService(connection: connection),
            providersService: ProvidersService(connection: connection), questionService: QuestionService(connection: connection),
            savedConnectionsStore: SavedConnectionsStore(initialConnections: []), recordedReplayStore: RecordedReplayStore()
        )
        chat.currentSession = OCSession(id: "ses_1", title: "Forms", time: .init(created: 0, updated: 0))
        chat.pendingForm = form
        chat.showFormSheet = true
        return chat
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    private func decodeForm(_ json: String) throws -> OCFormRequest {
        try JSONDecoder().decode(OCFormRequest.self, from: Data(json.utf8))
    }
}

nonisolated final class FormReplyTransport: OpenCodeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var replyStatus: Int
    private var replyBody: String

    init(replyStatus: Int, replyBody: String) {
        self.replyStatus = replyStatus
        self.replyBody = replyBody
    }

    func setReply(status: Int, body: String) {
        lock.withLock {
            replyStatus = status
            replyBody = body
        }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let (status, body): (Int, String) = lock.withLock {
            switch url.path {
            case "/api/info": (200, #"{"version":"2.4.6"}"#)
            case let path where path.hasSuffix("/reply"): (replyStatus, replyBody)
            default: (200, #"{"data":[]}"#)
            }
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func makeEventStream(
        request: URLRequest,
        deliveryQueue: DispatchQueue,
        callbacks: OpenCodeEventStreamCallbacks
    ) -> any OpenCodeEventStream {
        JobsEventStream()
    }
}
