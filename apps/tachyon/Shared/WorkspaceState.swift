import Foundation
import Observation

enum WorkComputer: Hashable {
    case mac(String)
    case cloud
}

/// A draft belongs to a destination and to the reply it came from. Leaving the
/// tab never submits the message or mixes one hand-off with the next one.
@Observable @MainActor
final class WorkRequest: Identifiable {
    enum ID: Hashable {
        case chat(String)
        case new(WorkComputer?, String?)
    }
    let id: ID
    var text: String
    var computer: WorkComputer?
    var folder: String?
    var branch = ""
    var agent = "pi"
    var model: PiRemoteModel?
    var mode: PiRemoteMode = .ai
    var submitting = false
    var notice: String?

    init(id: ID, text: String = "", computer: WorkComputer? = nil, folder: String? = nil) {
        self.id = id
        self.text = text
        self.computer = computer
        self.folder = folder
    }

    func select(_ computer: WorkComputer?) {
        guard self.computer != computer else { return }
        self.computer = computer
        folder = nil
        branch = ""
        model = nil
        mode = .ai
        notice = nil
    }
}

@Observable @MainActor
final class WorkspaceState {
    let cloud: WorkspaceCloud
    var filter: WorkComputer?
    var pairing = false
    var microphone = false
    private(set) var request = WorkRequest(id: .new(nil, nil))
    private(set) var drafts: [WorkRequest] = []
    private(set) var fromChat = false
    var reviewPath: [PiRemoteLibrary.Route]?

    init(api: WorkspaceCloudAPI? = nil) {
        cloud = WorkspaceCloud(api: api)
    }

    func open(_ session: PiRemoteSession, host: String, in library: PiRemoteLibrary) {
        let path: [PiRemoteLibrary.Route] = [.mac(host), .session(session.id)]
        reviewPath = session.state == .waiting ? path : nil
        library.path = path
    }

    func prepare(_ library: PiRemoteLibrary, computer: WorkComputer? = nil, folder: String? = nil,
                 branch: String? = nil, chat: (id: String, text: String)? = nil, voice: Bool = false) {
        let destination = computer ?? (chat == nil ? filter : nil)
        let key = chat.map { WorkRequest.ID.chat($0.id) } ?? .new(destination, folder)
        let draft = drafts.first(where: { $0.id == key }) ??
            WorkRequest(id: key, text: chat?.text ?? "", computer: destination, folder: folder)
        if !drafts.contains(where: { $0 === draft }) { draft.branch = branch ?? "" }
        show(draft, in: library)
        fromChat = chat != nil
        microphone = voice
    }

    func show(_ draft: WorkRequest, in library: PiRemoteLibrary) {
        drafts.removeAll { $0 === draft || (!$0.submitting && $0.text.isEmpty) }
        drafts.insert(draft, at: 0)
        request = draft
        fromChat = false
        microphone = false
        library.path = [.new]
    }

    func finish(_ draft: WorkRequest, path: [PiRemoteLibrary.Route], in library: PiRemoteLibrary) {
        drafts.removeAll { $0 === draft }
        guard request === draft, library.path.last == .new else { return }
        request = WorkRequest(id: .new(nil, nil))
        fromChat = false
        library.path = path
    }

    func closeRequest(in library: PiRemoteLibrary) {
        guard !request.submitting else { return }
        library.path = []
        if fromChat { library.presented = false }
        fromChat = false
    }
}
