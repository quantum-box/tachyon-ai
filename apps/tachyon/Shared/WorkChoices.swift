import Foundation

/// What was last chosen around the composer of a new session, so that the next one opens the same way.
/// The message itself is never kept here.
struct WorkChoices: Codable, Equatable {
    /// What belongs to one computer, or to the cloud.
    struct Place: Codable, Equatable {
        /// A folder, or the address of a repository in the cloud.
        var folder: String?
        var branch: String?
        /// A computer that was not set to work on its own never inherits that from another one.
        var mode: PiRemoteMode?
    }

    private(set) var computer: WorkComputer?
    private(set) var agent = WorkAgent.pi
    /// By agent, as changing the agent also changes the models. None is the default of the computer.
    private var models: [String: PiRemoteModel] = [:]
    private var places: [String: Place] = [:]

    subscript(computer: WorkComputer?) -> Place { computer.flatMap { places[$0.key] } ?? Place() }

    /// The model kept for an agent. Folders differ in their models, so one that this folder lacks is left out.
    /// Without a list yet, it is taken to be there.
    func model(_ agent: WorkAgent, in known: PiRemoteModels?) -> PiRemoteModel? {
        guard let model = models[agent.word] else { return nil }
        guard let known else { return model }
        return known.models.first { $0.same(as: model) }
    }

    mutating func choose(_ agent: WorkAgent) { self.agent = agent }

    mutating func choose(_ model: PiRemoteModel) {
        agent = model.agent
        models[model.agent.word] = model
    }

    mutating func choose(_ mode: PiRemoteMode, on computer: WorkComputer?) {
        change(computer) { $0.mode = mode }
    }

    /// A nil folder leaves the one chosen before.
    mutating func choose(_ computer: WorkComputer?, folder: String? = nil, branch: String? = nil) {
        self.computer = computer ?? self.computer
        guard let folder else { return }
        change(computer) {
            $0.folder = folder
            $0.branch = branch
        }
    }

    private mutating func change(_ computer: WorkComputer?, _ change: (inout Place) -> Void) {
        guard let computer else { return }
        change(&places[computer.key, default: Place()])
    }
}

extension WorkComputer: Codable {
    fileprivate var key: String {
        switch self {
        case .mac(let id): "mac:\(id)"
        case .cloud: "cloud"
        }
    }

    init(from decoder: Decoder) throws {
        let key = try decoder.singleValueContainer().decode(String.self)
        self = key.hasPrefix("mac:") ? .mac(String(key.dropFirst(4))) : .cloud
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(key)
    }
}
