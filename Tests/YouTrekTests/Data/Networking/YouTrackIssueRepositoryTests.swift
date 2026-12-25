import XCTest
@testable import YouTrek

final class YouTrackIssueRepositoryTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        MockURLProtocol.requestHandler = nil
        MockURLProtocol.lastRequest = nil
        MockURLProtocol.requests = []
    }

    func testSearchIssuePreviewsPaginatesAndDeduplicatesReadableIDs() async throws {
        let query = "project: ABC #Unresolved"
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/yt/api/issues")
            XCTAssertEqual(request.httpMethod, "GET")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(items?.first { $0.name == "query" }?.value, query)
            XCTAssertEqual(items?.first { $0.name == "$top" }?.value, "100")
            let offset = items?.first { $0.name == "$skip" }?.value
            XCTAssertTrue(offset == "0" || offset == "100")
            let numbers = offset == "0" ? 1...100 : 100...101
            let rows = numbers.map { number in
                ["id": "0-\(number)", "idReadable": "ABC-\(number)", "summary": "Task \(number)"]
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONSerialization.data(withJSONObject: rows))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let repository = YouTrackIssueRepository(
            configuration: .init(baseURL: URL(string: "https://example.test/yt/api")!, tokenProvider: .constant("TOKEN")),
            session: URLSession(configuration: configuration)
        )
        let issues = try await repository.searchIssuePreviews(query)
        XCTAssertEqual(issues.map(\.readableID), (1...101).map { "ABC-\($0)" })
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    func testFetchIssuePreviewUsesDirectReadAndDecodesWorkflowStatus() async throws {
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/yt/api/issues/YT-19")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer TOKEN")
            let data = Data("""
            {
              "id": "0-19", "idReadable": "YT-19", "summary": "Check the import",
              "customFields": [
                {"$type": "StateIssueCustomField", "name": "Workflow", "value": {"name": "Awaiting QA"}}
              ]
            }
            """.utf8)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let repository = YouTrackIssueRepository(
            configuration: .init(baseURL: URL(string: "https://example.test/yt/api")!, tokenProvider: .constant("TOKEN")),
            session: URLSession(configuration: configuration)
        )
        let issue = try await repository.fetchIssuePreview(readableID: "YT-19")
        XCTAssertEqual(issue.readableID, "YT-19")
        XCTAssertEqual(issue.title, "Check the import")
        XCTAssertEqual(issue.status, "Awaiting QA")
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    func testFetchIssuesDecodesYouTrackResponse() async throws {
        let sampleResponse = """
        [
          {
            "id": "0-100",
            "idReadable": "YT-100",
            "summary": "Fix sync race",
            "project": {
              "name": "YouTrek",
              "shortName": "YT"
            },
            "updated": 1697040000000,
            "customFields": [
              {
                "$type": "SingleEnumIssueCustomField",
                "name": "Priority",
                "value": { "name": "High" }
              },
              {
                "$type": "StateIssueCustomField",
                "name": "State",
                "value": { "name": "In Progress" }
              },
              {
                "$type": "SingleUserIssueCustomField",
                "name": "Assignee",
                "value": {
                  "login": "morgan",
                  "name": "Morgan Chan",
                  "avatarUrl": "https://example.com/avatar.png"
                }
              }
            ],
            "tags": [
              { "name": "sync" },
              { "name": "network" }
            ]
          }
        ]
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer TOKEN" else {
                throw NSError(domain: "Auth", code: 0)
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, sampleResponse)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)

        let repo = YouTrackIssueRepository(
            configuration: YouTrackAPIConfiguration(
                baseURL: URL(string: "https://example.com/api")!,
                tokenProvider: .constant("TOKEN")
            ),
            session: session
        )

        let query = IssueQuery(
            search: "project: YT",
            filters: ["#Unresolved"],
            sort: .updated(descending: true),
            page: .init(size: 50, offset: 0)
        )

        let issues = try await repo.fetchIssues(query: query)
        let issue = try XCTUnwrap(issues.first)

        XCTAssertEqual(issue.readableID, "YT-100")
        XCTAssertEqual(issue.title, "Fix sync race")
        XCTAssertEqual(issue.projectName, "YT")
        XCTAssertEqual(issue.priority, .high)
        XCTAssertEqual(issue.status, .inProgress)
        XCTAssertEqual(issue.tags, ["sync", "network"])
        XCTAssertNotNil(issue.assignee)
        XCTAssertEqual(issue.assignee?.displayName, "Morgan Chan")
        XCTAssertEqual(issue.updatedAt.timeIntervalSince1970, 1_697_040_000.0, accuracy: 0.1)

        let lastRequest = try XCTUnwrap(MockURLProtocol.lastRequest)
        let components = try XCTUnwrap(URLComponents(url: lastRequest.url!, resolvingAgainstBaseURL: false))
        let queryItems = components.queryItems ?? []
        XCTAssertTrue(queryItems.contains(URLQueryItem(name: "\u{24}top", value: "50")))
        XCTAssertTrue(queryItems.contains(URLQueryItem(name: "\u{24}skip", value: "0")))
        XCTAssertTrue(queryItems.contains(where: { $0.name == "fields" && $0.value?.contains("idReadable") == true }))
        XCTAssertTrue(queryItems.contains(where: { $0.name == "query" && $0.value?.contains("sort by: updated desc") == true }))
    }

    func testCreateIssuePreviewOnlySendsSelectedProjectAndSummary() async throws {
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/yt/api/issues")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer TEST")
            let data = Data(#"{"id":"0-42","idReadable":"YT-42","summary":"Think again","customFields":[{"name":"State","value":{"name":"New"}}]}"#.utf8)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let repository = YouTrackIssueRepository(
            configuration: .init(baseURL: URL(string: "https://example.test/yt/api")!, tokenProvider: .constant("TEST")),
            session: URLSession(configuration: configuration)
        )
        let result = try await repository.createIssuePreview(projectID: "0-7", title: "Think again")
        XCTAssertEqual(result, IssuePreview(readableID: "YT-42", title: "Think again", status: "New"))
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
        let request = try XCTUnwrap(MockURLProtocol.lastRequest)
        let body = try XCTUnwrap(request.resolvedBody())
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["project", "summary"])
        XCTAssertEqual(payload["summary"] as? String, "Think again")
        XCTAssertEqual(payload["project"] as? [String: String], ["id": "0-7"])
    }

    func testCreateIssueBuildsPayloadAndDecodesResponse() async throws {
        let sampleResponse = """
        {
          "id": "0-123",
          "idReadable": "YT-123",
          "summary": "Ship settings panel",
          "project": {
            "name": "YouTrek",
            "shortName": "YT"
          },
          "updated": 1697040000000,
          "customFields": [
            {
              "$type": "SingleEnumIssueCustomField",
              "name": "Priority",
              "value": { "name": "High" }
            },
            {
              "$type": "StateIssueCustomField",
              "name": "State",
              "value": { "name": "Open" }
            },
            {
              "$type": "SingleUserIssueCustomField",
              "name": "Assignee",
              "value": {
                "login": "morgan",
                "name": "Morgan Chan"
              }
            }
          ],
          "tags": []
        }
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer TOKEN" else {
                throw NSError(domain: "Auth", code: 0)
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, sampleResponse)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)

        let repo = YouTrackIssueRepository(
            configuration: YouTrackAPIConfiguration(
                baseURL: URL(string: "https://example.com/api")!,
                tokenProvider: .constant("TOKEN")
            ),
            session: session
        )

        let draft = IssueDraft(
            title: "Ship settings panel",
            description: "The preferences pane should ship this week.",
            projectID: "0-1",
            module: "Settings",
            priority: .high,
            assigneeID: "morgan"
        )

        let created = try await repo.createIssue(draft: draft)
        XCTAssertEqual(created.readableID, "YT-123")
        XCTAssertEqual(created.title, "Ship settings panel")
        XCTAssertEqual(created.projectName, "YT")
        XCTAssertEqual(created.priority, .high)

        let lastRequest = try XCTUnwrap(MockURLProtocol.lastRequest)
        XCTAssertEqual(lastRequest.httpMethod, "POST")
        let components = try XCTUnwrap(URLComponents(url: lastRequest.url!, resolvingAgainstBaseURL: false))
        let queryItems = components.queryItems ?? []
        XCTAssertTrue(queryItems.contains(where: { $0.name == "fields" && $0.value?.contains("idReadable") == true }))

        let body = try XCTUnwrap(lastRequest.resolvedBody())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["summary"] as? String, "Ship settings panel")

        let project = json["project"] as? [String: Any]
        XCTAssertEqual(project?["id"] as? String, "0-1")

        let customFields = json["customFields"] as? [[String: Any]]
        let priorityField = customFields?.first(where: { $0["name"] as? String == "Priority" })
        let priorityValue = priorityField?["value"] as? [String: Any]
        XCTAssertEqual(priorityValue?["name"] as? String, "High")
        XCTAssertEqual(priorityField?["$type"] as? String, "SingleEnumIssueCustomField")

        let assigneeField = customFields?.first(where: { $0["name"] as? String == "Assignee" })
        let assigneeValue = assigneeField?["value"] as? [String: Any]
        XCTAssertEqual(assigneeValue?["login"] as? String, "morgan")

        let moduleField = customFields?.first(where: { $0["name"] as? String == "Subsystem" })
        let moduleValue = moduleField?["value"] as? [String: Any]
        XCTAssertEqual(moduleValue?["name"] as? String, "Settings")
    }
}

final class YouTrackPeopleRepositoryTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        MockURLProtocol.requestHandler = nil
        MockURLProtocol.lastRequest = nil
        MockURLProtocol.requests = []
    }

    func testFetchPeopleUsesProjectAssigneeBundleForInitialProjectScopedLoad() async throws {
        let projectFieldsResponse = """
        [
          {
            "bundle": { "id": "bundle-users" },
            "field": {
              "name": "Assignee",
              "localizedName": "Assignee",
              "fieldType": { "kind": "user" }
            }
          }
        ]
        """.data(using: .utf8)!
        let userBundleResponse = """
        {
          "values": [
            {
              "id": "2",
              "login": "morgan",
              "name": "Morgan",
              "fullName": "Morgan Chan",
              "avatarUrl": "https://example.com/morgan.png"
            },
            {
              "id": "1",
              "login": "taylor",
              "name": "Taylor",
              "fullName": "Taylor Atkins",
              "avatarUrl": "https://example.com/taylor.png"
            }
          ]
        }
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let path = request.url?.path ?? ""
            switch path {
            case "/api/admin/projects/0-1/customFields":
                return (response, projectFieldsResponse)
            case "/api/admin/customFieldSettings/bundles/user/bundle-users":
                return (response, userBundleResponse)
            default:
                XCTFail("Unexpected request path: \(path)")
                return (response, Data("[]".utf8))
            }
        }

        let repo = makePeopleRepository()
        let people = try await repo.fetchPeople(query: nil, projectID: "0-1")

        XCTAssertEqual(people.map(\.displayName), ["Morgan Chan", "Taylor Atkins"])
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
        XCTAssertEqual(MockURLProtocol.requests[0].url?.path, "/api/admin/projects/0-1/customFields")
        XCTAssertEqual(MockURLProtocol.requests[1].url?.path, "/api/admin/customFieldSettings/bundles/user/bundle-users")
    }

    func testFetchPeopleReturnsEmptyWhenProjectHasNoAssigneeBundle() async throws {
        let projectFieldsResponse = """
        [
          {
            "bundle": { "id": "bundle-watchers" },
            "field": {
              "name": "Watcher",
              "localizedName": "Watcher",
              "fieldType": { "kind": "user" }
            }
          }
        ]
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            XCTAssertEqual(request.url?.path, "/api/admin/projects/0-1/customFields")
            return (response, projectFieldsResponse)
        }

        let repo = makePeopleRepository()
        let people = try await repo.fetchPeople(query: nil, projectID: "0-1")

        XCTAssertTrue(people.isEmpty)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
        XCTAssertEqual(MockURLProtocol.requests[0].url?.path, "/api/admin/projects/0-1/customFields")
    }

    func testFetchPeopleFiltersWithinProjectAssigneeBundleForSearchQueries() async throws {
        let projectFieldsResponse = """
        [
          {
            "bundle": { "id": "bundle-users" },
            "field": {
              "name": "Assignee",
              "localizedName": "Assignee",
              "fieldType": { "kind": "user" }
            }
          }
        ]
        """.data(using: .utf8)!
        let userBundleResponse = """
        {
          "values": [
            {
              "id": "2",
              "login": "morgan",
              "name": "Morgan",
              "fullName": "Morgan Chan"
            },
            {
              "id": "3",
              "login": "priya",
              "name": "Priya",
              "fullName": "Priya Desai"
            }
          ]
        }
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let path = request.url?.path ?? ""
            switch path {
            case "/api/admin/projects/0-1/customFields":
                return (response, projectFieldsResponse)
            case "/api/admin/customFieldSettings/bundles/user/bundle-users":
                return (response, userBundleResponse)
            default:
                XCTFail("Unexpected request path: \(path)")
                return (response, Data("[]".utf8))
            }
        }

        let repo = makePeopleRepository()
        let people = try await repo.fetchPeople(query: "mor", projectID: "0-1")

        XCTAssertEqual(people.map(\.displayName), ["Morgan Chan"])
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
        XCTAssertFalse(MockURLProtocol.requests.contains { $0.url?.path == "/api/users" })
    }

    func testFetchPeopleDetectsAssigneeBundleWhenUserFieldKindIsExposedViaFieldTypeMetadata() async throws {
        let projectFieldsResponse = """
        [
          {
            "isMultiValue": false,
            "bundle": { "id": "bundle-users" },
            "field": {
              "name": "Assignee",
              "localizedName": "Assignee",
              "fieldType": {
                "id": "SingleUserIssueCustomField",
                "valueType": "User",
                "collection": false
              }
            }
          }
        ]
        """.data(using: .utf8)!
        let userBundleResponse = """
        {
          "values": [
            {
              "id": "2",
              "login": "morgan",
              "name": "Morgan",
              "fullName": "Morgan Chan"
            },
            {
              "id": "3",
              "login": "priya.desai",
              "name": "Priya",
              "fullName": "Priya Desai"
            }
          ]
        }
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let path = request.url?.path ?? ""
            switch path {
            case "/api/admin/projects/0-1/customFields":
                return (response, projectFieldsResponse)
            case "/api/admin/customFieldSettings/bundles/user/bundle-users":
                return (response, userBundleResponse)
            default:
                XCTFail("Unexpected request path: \(path)")
                return (response, Data("[]".utf8))
            }
        }

        let repo = makePeopleRepository()
        let people = try await repo.fetchPeople(query: "des", projectID: "0-1")

        XCTAssertEqual(people.map(\.displayName), ["Priya Desai"])
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
        XCTAssertFalse(MockURLProtocol.requests.contains { $0.url?.path == "/api/users" })
    }

    func testFetchPeopleMatchesMiddleOfLoginWithinProjectAssigneeBundle() async throws {
        let projectFieldsResponse = """
        [
          {
            "bundle": { "id": "bundle-users" },
            "field": {
              "name": "Assignee",
              "localizedName": "Assignee",
              "fieldType": { "kind": "user" }
            }
          }
        ]
        """.data(using: .utf8)!
        let userBundleResponse = """
        {
          "values": [
            {
              "id": "2",
              "login": "morgan.chan",
              "name": "Morgan",
              "fullName": "Morgan Chan"
            },
            {
              "id": "3",
              "login": "priya",
              "name": "Priya",
              "fullName": "Priya Desai"
            }
          ]
        }
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let path = request.url?.path ?? ""
            switch path {
            case "/api/admin/projects/0-1/customFields":
                return (response, projectFieldsResponse)
            case "/api/admin/customFieldSettings/bundles/user/bundle-users":
                return (response, userBundleResponse)
            default:
                XCTFail("Unexpected request path: \(path)")
                return (response, Data("[]".utf8))
            }
        }

        let repo = makePeopleRepository()
        let people = try await repo.fetchPeople(query: "gan.c", projectID: "0-1")

        XCTAssertEqual(people.map(\.displayName), ["Morgan Chan"])
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
        XCTAssertFalse(MockURLProtocol.requests.contains { $0.url?.path == "/api/users" })
    }

    func testFetchPeopleUsesGlobalUsersWhenProjectScopeIsNotProvided() async throws {
        let globalUsersResponse = """
        [
          {
            "id": "2",
            "login": "morgan",
            "name": "Morgan",
            "fullName": "Morgan Chan"
          }
        ]
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.path, "/api/users")
            XCTAssertTrue(components.queryItems?.contains(URLQueryItem(name: "query", value: "mor")) == true)
            return (response, globalUsersResponse)
        }

        let repo = makePeopleRepository()
        let people = try await repo.fetchPeople(query: "mor", projectID: nil)

        XCTAssertEqual(people.map(\.displayName), ["Morgan Chan"])
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    private func makePeopleRepository() -> YouTrackPeopleRepository {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)

        return YouTrackPeopleRepository(
            configuration: YouTrackAPIConfiguration(
                baseURL: URL(string: "https://example.com/api")!,
                tokenProvider: .constant("TOKEN")
            ),
            session: session
        )
    }
}

private extension URLRequest {
    func resolvedBody() throws -> Data? {
        if let body = httpBody {
            return body
        }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }

        var data = Data()
        let bufferSize = 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read < 0 {
                throw stream.streamError ?? URLError(.cannotDecodeContentData)
            }
            if read == 0 {
                break
            }
            data.append(buffer, count: read)
        }
        return data
    }
}

private final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: NSError(domain: "NoHandler", code: 0))
            return
        }

        do {
            let (response, data) = try handler(request)
            Self.lastRequest = request
            Self.requests.append(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            Self.requests.append(request)
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        // no-op
    }
}
