import Foundation

/// A Library repository a page can be placed in.
struct LibraryRepository: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let username: String
    let isPublic: Bool
    let organization: String

    private enum CodingKeys: String, CodingKey {
        case id, name, username
        case isPublic = "is_public"
        case organization = "org_username"
    }
}

/// The part of Library's REST API that placing an artifact needs, as the signed-in user:
/// Library decides what they may see and write.
@MainActor
final class LibraryAPI {
    enum PlacingError: LocalizedError {
        case noHTMLProperty(String)

        var errorDescription: String? {
            switch self {
            case .noHTMLProperty(let repository):
                return "「\(repository)」には HTML を入れる項目がありません。Library で HTML 型の項目を足すか、別のリポジトリを選んでください。"
            }
        }
    }

    typealias MakeRequest = (_ method: String, _ path: String, _ query: [String: String], _ body: [String: Any]?)
        async throws -> URLRequest

    private struct Property: Decodable {
        let id: String
        let propertyType: String

        private enum CodingKeys: String, CodingKey {
            case id
            case propertyType = "property_type"
        }
    }

    private struct Record: Decodable {
        let url: URL
    }

    private let session: URLSession
    private let makeRequest: MakeRequest

    init(session: URLSession, makeRequest: @escaping MakeRequest) {
        self.session = session
        self.makeRequest = makeRequest
    }

    /// The repositories of the current tenant.
    func repositories() async throws -> [LibraryRepository] {
        try await call("GET", "v1beta/repos", query: ["limit": "100"])
    }

    /// Adds the page as a new record and returns its address. It never replaces a record,
    /// so what others already opened stays as it is.
    func place(title: String, html: String, in repository: LibraryRepository) async throws -> URL {
        let path = "v1beta/repos/\(repository.organization)/\(repository.username)"
        let properties: [Property] = try await call("GET", path + "/properties")
        guard let property = properties.first(where: { $0.propertyType.lowercased() == "html" }) else {
            throw PlacingError.noHTMLProperty(repository.name)
        }
        let record: Record = try await call("POST", path + "/data", body: [
            "name": title,
            "property_data": [["property_id": property.id, "value": ["html": html]]],
        ])
        return record.url
    }

    private func call<Response: Decodable>(
        _ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil
    ) async throws -> Response {
        let request = try await makeRequest(method, path, query, body)
        let (data, response) = try await session.data(for: request)
        try TachyonAPI.check(response, data)
        return try JSONDecoder().decode(Response.self, from: data)
    }
}
