import Foundation
import Observation

enum WorkComputer: Hashable {
    case mac(String)
    case cloud
}

/// Drafts are scoped to their destination and project. Changing tabs never submits them.
@Observable @MainActor
final class WorkRequest: Identifiable {
    enum ID: Hashable {
        case new(WorkComputer?, String?)
    }
    let id: ID
    var text: String
    /// Photos for the computer. Cloud takes none.
    var images: [PiRemoteImage] = []
    var computer: WorkComputer?
    var folder: String?
    var branch = ""
    private(set) var agent = WorkAgent.pi
    var model: PiRemoteModel?
    var mode: PiRemoteMode = .ai
    var submitting = false
    var notice: String?

    /// A new one starts with what was chosen before.
    init(id: ID, text: String = "", computer: WorkComputer? = nil, folder: String? = nil, choices: WorkChoices = .init()) {
        self.id = id
        self.text = text
        self.computer = computer
        self.folder = folder
        agent = choices.agent
        mode = choices[computer].mode ?? .ai
        leaveUnsupportedAgent()
    }

    func select(_ computer: WorkComputer?, choices: WorkChoices = .init()) {
        guard self.computer != computer else { return }
        self.computer = computer
        folder = nil
        branch = ""
        model = nil
        leaveUnsupportedAgent()
        mode = choices[computer].mode ?? .ai
        notice = nil
    }

    private func leaveUnsupportedAgent() {
        if computer == .cloud, !WorkAgent.cloud.contains(agent) { agent = .pi }
    }

    func select(_ agent: WorkAgent) {
        guard self.agent != agent else { return }
        self.agent = agent
        model = nil
        notice = nil
    }

    /// A model of another agent brings its agent.
    func choose(_ model: PiRemoteModel) {
        select(model.agent)
        self.model = model
    }
}

@Observable @MainActor
final class WorkspaceState {
    let cloud: WorkspaceCloud
    let archivedCloud: WorkspaceCloud
    var filter: WorkComputer?
    var pairing = false
    var microphone = false
    private(set) var request = WorkRequest(id: .new(nil, nil))
    private(set) var drafts: [WorkRequest] = []
    var reviewPath: [PiRemoteLibrary.Route]?

    init(api: WorkspaceCloudAPI? = nil) {
        cloud = WorkspaceCloud(api: api)
        archivedCloud = WorkspaceCloud(api: api, archived: true)
    }

    func open(_ session: PiRemoteSession, host: String, in library: PiRemoteLibrary) {
        let path: [PiRemoteLibrary.Route] = [.mac(host), .session(session.id)]
        reviewPath = session.state == .waiting ? path : nil
        library.path = path
    }

    func prepare(_ library: PiRemoteLibrary, computer: WorkComputer? = nil, folder: String? = nil,
                 branch: String? = nil, voice: Bool = false) {
        let destination = computer ?? filter
        let key = WorkRequest.ID.new(destination, folder)
        let draft = drafts.first(where: { $0.id == key }) ??
            WorkRequest(id: key, computer: destination, folder: folder, choices: library.choices)
        if !drafts.contains(where: { $0 === draft }) { draft.branch = branch ?? "" }
        show(draft, in: library)
        microphone = voice
    }

    func show(_ draft: WorkRequest, in library: PiRemoteLibrary) {
        drafts.removeAll { $0 === draft || (!$0.submitting && $0.text.isEmpty && $0.images.isEmpty) }
        drafts.insert(draft, at: 0)
        request = draft
        microphone = false
        library.path = [.new]
    }

    func finish(_ draft: WorkRequest, path: [PiRemoteLibrary.Route], in library: PiRemoteLibrary) {
        drafts.removeAll { $0 === draft }
        guard request === draft, library.path.last == .new else { return }
        request = WorkRequest(id: .new(nil, nil))
        library.path = path
    }

    func closeRequest(in library: PiRemoteLibrary) {
        guard !request.submitting else { return }
        library.path = []
    }
}
