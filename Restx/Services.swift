import Foundation
import os
import Observation
import SwiftUI
import UniformTypeIdentifiers

let logger = Logger(subsystem: "com.arskode.restx", category: "application")


@Observable
class Service {
    var requestFolders: [RequestFolder] = []
    private let fileManager = FileManager.default
    private var saveTask: Task<Void, Never>?
    /// Serializes encodes/writes so a newer snapshot can never be overwritten
    /// by an older one still in flight.
    private let saveQueue = DispatchQueue(label: "com.arskode.restx.collections-save", qos: .utility)
    /// In-flight calls keyed by request ID. The token lets `apply` reject a
    /// stale task finishing late (cancelled/superseded) so it cannot overwrite
    /// a newer response. Published so views can show progress / disable Send.
    private struct RunningCall {
        let token: UUID
        let task: Task<Void, Never>
    }
    private var runningCalls: [UUID: RunningCall] = [:]

    func isRequestRunning(_ requestID: UUID) -> Bool {
        runningCalls[requestID] != nil
    }
    /// RFC 3986 unreserved characters; everything else in form fields is percent-encoded.
    private static let urlFormAllowedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    /// Responses are downloaded to a temp file; at most this many bytes are
    /// kept in memory / shown, the rest is reported via `isTruncated`.
    private static let maxStoredResponseBytes = 10 * 1024 * 1024

    private let collectionsFileURL: URL = {
        let fileManager = FileManager.default
        let documents = fileManager.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        let appFolder = documents.appendingPathComponent("restx")
        try? fileManager.createDirectory(
            at: appFolder,
            withIntermediateDirectories: true
        )

        return appFolder.appendingPathComponent("collections.json")
    }()
    
    init() {
        load()
    }

    /// Finds a request by folder/request ID and applies `mutate` to it in
    /// place. Saves only when the mutation reports a change.
    @MainActor
    private func updateRequest(folderID: UUID, requestID: UUID, _ mutate: (HTTPRequest) -> Bool) {
        guard let request = getRequest(folderID: folderID, requestID: requestID) else {
            return
        }
        if mutate(request) {
            scheduleSave()
        }
    }

    @MainActor
    func addRequestToFolder(folderID: UUID) -> UUID? {
        let request = HTTPRequest(
            name: "HTTP Request",
            method: .GET,
            url: "https://httpbin.org/get",
            headers: [ HTTPHeader(key: "Content-Type", value: "application/json")],
            body: ""
        )
        
        if let index = requestFolders.firstIndex(where: { $0.id == folderID }) {
            requestFolders[index].requests.insert(request, at: 0)
            scheduleSave()
            return request.id
        }
        return nil
    }
    
    @MainActor
    func deleteRequest(folderID: UUID, requestID: UUID) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                runningCalls[requestID]?.task.cancel()
                runningCalls.removeValue(forKey: requestID)
                requestFolders[folderIndex].requests.remove(at: requestIndex)
                scheduleSave()
            }
        }
    }
    
    @MainActor
    func duplicateRequest(folderID: UUID, requestID: UUID) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                let request = requestFolders[folderIndex].requests[requestIndex]
                let newRequest = HTTPRequest(
                    name: request.name + " Copy",
                    method: request.method,
                    url: request.url,
                    headers: request.headers,
                    body: request.body,
                    bodyType: request.bodyType,
                    formData: request.formData
                )
                requestFolders[folderIndex].requests.insert(newRequest, at: requestIndex + 1)
                scheduleSave()
            }
        }
    }
    
    @MainActor
    func renameRequest(folderID: UUID, requestID: UUID, name: String) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            request.name = name
            return true
        }
    }
    
    @MainActor
    func deleteFolder(folderID: UUID) -> Void {
        requestFolders
            .first(where: { $0.id == folderID })?
            .requests
            .forEach { request in
                runningCalls[request.id]?.task.cancel()
                runningCalls.removeValue(forKey: request.id)
            }
        requestFolders.removeAll(where: { $0.id == folderID })
        scheduleSave()
    }
    
    @MainActor
    func renameFolder(folderID: UUID, name: String) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            requestFolders[folderIndex].name = name
            scheduleSave()
        }
    }
    
    @MainActor
    func moveRequests(folderID: UUID, fromOffsets: IndexSet, toOffset: Int) {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID })  {
            requestFolders[folderIndex].requests.move(fromOffsets: fromOffsets, toOffset: toOffset)
            scheduleSave()
        }
    }
    
    func getRequest(folderID: UUID, requestID: UUID) -> HTTPRequest? {
        requestFolders
            .first(where: { $0.id == folderID })?
            .requests
            .first(where: { $0.id == requestID })
    }
    
    @MainActor
    func setRequestMethod(folderID: UUID, requestID: UUID, method: HTTPMethod) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            request.method = method
            return true
        }
    }
    
    @MainActor
    func setRequestUrl(folderID: UUID, requestID: UUID, url: String) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            request.url = url
            return true
        }
    }
    
    @MainActor
    func setRequestBodyType(folderID: UUID, requestID: UUID, bodyType: RequestType) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            request.bodyType = bodyType

            let contentType: String
            switch bodyType {
            case .json:
                contentType = "application/json"
            case .urlEncoded:
                contentType = "application/x-www-form-urlencoded"
            case .multiPart:
                contentType = "multipart/form-data"
            }
            let newHeader = HTTPHeader(key: "Content-Type", value: contentType)

            if let headerIndex = request.headers.firstIndex(where: { $0.key.lowercased() == "content-type" }) {
                request.headers[headerIndex] = newHeader
            } else {
                request.headers.append(newHeader)
            }
            return true
        }
    }
    
    @MainActor
    func setRequestHeader(folderID: UUID, requestID: UUID, headerID: UUID, key: String? = nil, value: String? = nil) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            guard let headerIndex = request.headers.firstIndex(where: { $0.id == headerID }) else { return false }
            if let key {
                request.headers[headerIndex].key = key
            }
            if let value {
                request.headers[headerIndex].value = value
            }
            return true
        }
    }
    
    @MainActor
    func toggleRequestHeader(folderID: UUID, requestID: UUID, headerID: UUID, isEnabled: Bool) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            guard let headerIndex = request.headers.firstIndex(where: { $0.id == headerID }) else { return false }
            request.headers[headerIndex].isEnabled = isEnabled
            return true
        }
    }
    
    @MainActor
    func deleteRequestHeader(folderID: UUID, requestID: UUID, headerID: UUID) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            guard let headerIndex = request.headers.firstIndex(where: { $0.id == headerID }) else { return false }
            request.headers.remove(at: headerIndex)
            return true
        }
    }
    
    @MainActor
    func addRequestHeader(folderID: UUID, requestID: UUID) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            request.headers.append(HTTPHeader(key: "", value: ""))
            return true
        }
    }
    
    @MainActor
    func setRequestBody(folderID: UUID, requestID: UUID, body: String) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            request.body = body
            return true
        }
    }

    @MainActor
    func callRequest(folderID: UUID, requestID: UUID) async {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                let req = requestFolders[folderIndex].requests[requestIndex]
                runningCalls[requestID]?.task.cancel()
                runningCalls.removeValue(forKey: requestID)
                let callToken = UUID()
                requestFolders[folderIndex].requests[requestIndex].response = nil

                let trimmedURL = req.url.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: trimmedURL), url.scheme != nil else {
                    requestFolders[folderIndex].requests[requestIndex].response = HTTPResponse(
                        statusCode: 0,
                        headers: [],
                        body: Data(),
                        responseTime: 0,
                        size: 0,
                        error: "Invalid URL"
                    )
                    return
                }
                
                let task = Task {
                    do {
                        var request = URLRequest(url: url)
                        request.httpMethod = req.method.rawValue
                        request.timeoutInterval = Config.shared.requestTimeout
                        for header in req.headers where header.isEnabled {
                            if !header.key.isEmpty {
                                request.addValue(header.value, forHTTPHeaderField: header.key)
                            }
                        }
                        
                        var uploadFileURL: URL?
                        switch req.bodyType {
                        case .json:
                            if !req.body.isEmpty && req.method != .GET {
                                request.httpBody = req.body.data(using: .utf8)!
                            }
                        case .urlEncoded:
                            if !req.formData.isEmpty && req.method != .GET {
                                let urlEncodedString = req.formData
                                    .filter { !$0.key.isEmpty && !$0.isFile && $0.isEnabled }
                                    .map { field in
                                        let key = (field.key.addingPercentEncoding(withAllowedCharacters: Self.urlFormAllowedCharacters) ?? field.key)
                                            .replacingOccurrences(of: "%20", with: "+")
                                        let value = (field.value.addingPercentEncoding(withAllowedCharacters: Self.urlFormAllowedCharacters) ?? field.value)
                                            .replacingOccurrences(of: "%20", with: "+")
                                        return "\(key)=\(value)"
                                    }
                                    .joined(separator: "&")
                                request.httpBody = urlEncodedString.data(using: .utf8)!
                            }
                            
                        case .multiPart:
                            let validFormFields = req.formData.filter({ !$0.key.isEmpty && $0.isEnabled })
                            if !validFormFields.isEmpty && req.method != .GET {
                                let boundary = "----Boundary\(UUID())"
                                request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

                                // Stream the body into a temp file (and upload it
                                // from there) so large attachments never sit in RAM.
                                let tempURL = FileManager.default.temporaryDirectory
                                    .appendingPathComponent("restx-upload-\(UUID().uuidString)")
                                do {
                                    guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
                                        throw URLError(.cannotCreateFile)
                                    }
                                    let out = try FileHandle(forWritingTo: tempURL)
                                    defer { try? out.close() }
                                    func write(_ string: String) throws {
                                        try out.write(contentsOf: Data(string.utf8))
                                    }

                                    for field in validFormFields {
                                        try write("--\(boundary)\r\n")

                                        if field.isFile {
                                            let fileURL = URL(fileURLWithPath: field.value)
                                            let isAccessing = fileURL.startAccessingSecurityScopedResource()
                                            defer {
                                                if isAccessing {
                                                    fileURL.stopAccessingSecurityScopedResource()
                                                }
                                            }

                                            try write("Content-Disposition: form-data; name=\"\(Self.multipartEscaped(field.key))\"; filename=\"\(Self.multipartEscaped(fileURL.lastPathComponent))\"\r\n")
                                            try write("Content-Type: \(getMimeType(for: fileURL))\r\n\r\n")

                                            let source = try FileHandle(forReadingFrom: fileURL)
                                            defer { try? source.close() }
                                            while let chunk = try source.read(upToCount: 65_536), !chunk.isEmpty {
                                                try out.write(contentsOf: chunk)
                                            }
                                            try write("\r\n")
                                        } else {
                                            try write("Content-Disposition: form-data; name=\"\(Self.multipartEscaped(field.key))\"\r\n\r\n")
                                            try write("\(field.value)\r\n")
                                        }
                                    }
                                    try write("--\(boundary)--\r\n")
                                    uploadFileURL = tempURL
                                } catch {
                                    try? FileManager.default.removeItem(at: tempURL)
                                    throw error
                                }
                            }
                        }
                        
                        let startTime = CFAbsoluteTimeGetCurrent()
                        // Download to a temp file instead of RAM (`data(for:)`
                        // buffers everything); keep at most the stored-byte cap.
                        // Multipart uploads stream from their temp file via
                        // `upload(for:fromFile:)`; their (usually small) response
                        // Data is truncated to the cap afterwards.
                        let response: URLResponse
                        let storedData: Data
                        let totalSize: Int
                        if let uploadFileURL {
                            defer { try? FileManager.default.removeItem(at: uploadFileURL) }
                            let (data, urlResponse) = try await URLSession.shared.upload(for: request, fromFile: uploadFileURL)
                            response = urlResponse
                            totalSize = data.count
                            storedData = data.prefix(Self.maxStoredResponseBytes)
                        } else {
                            let (downloadedURL, urlResponse) = try await URLSession.shared.download(for: request)
                            defer { try? FileManager.default.removeItem(at: downloadedURL) }
                            response = urlResponse
                            totalSize = (try? downloadedURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                            if totalSize > Self.maxStoredResponseBytes {
                                let handle = try FileHandle(forReadingFrom: downloadedURL)
                                defer { try? handle.close() }
                                storedData = try handle.read(upToCount: Self.maxStoredResponseBytes) ?? Data()
                            } else {
                                storedData = try Data(contentsOf: downloadedURL)
                            }
                        }
                        let responseTime = (CFAbsoluteTimeGetCurrent() - startTime) * 1000

                        let httpResponse = response as? HTTPURLResponse
                        guard let httpResponse else {
                            throw URLError(.badServerResponse)
                        }
                        let responseHeaders = httpResponse.allHeaderFields.compactMap { (key, value) -> HTTPHeader? in guard let k = key as? String, let v = value as? String else { return nil }
                            return HTTPHeader(key: k, value: v)
                        }

                        guard !Task.isCancelled else { return }
                        apply(
                            HTTPResponse(
                                statusCode: httpResponse.statusCode,
                                headers: responseHeaders,
                                body: storedData,
                                responseTime: responseTime,
                                size: totalSize,
                                error: nil,
                                isTruncated: totalSize > Self.maxStoredResponseBytes
                            ),
                            folderID: folderID,
                            requestID: requestID,
                            token: callToken
                        )
                    } catch {
                        // `cancelRequest` already replaced the response; don't overwrite
                        // it with a generic cancellation error.
                        guard !Task.isCancelled else { return }
                        apply(
                            HTTPResponse(
                                statusCode: 0,
                                headers: [],
                                body: Data(),
                                responseTime: 0,
                                size: 0,
                                error: error.localizedDescription
                            ),
                            folderID: folderID,
                            requestID: requestID,
                            token: callToken
                        )
                    }
                }
                runningCalls[requestID] = RunningCall(token: callToken, task: task)
            }
        }
    }
    
    /// Applies a response by looking the request up again. Indices captured before
    /// an `await` can be stale if the user reordered or deleted rows meanwhile.
    @MainActor
    private func apply(_ response: HTTPResponse, folderID: UUID, requestID: UUID, token: UUID) {
        guard runningCalls[requestID]?.token == token else { return }
        runningCalls.removeValue(forKey: requestID)
        guard let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }),
              let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) else {
            return
        }
        requestFolders[folderIndex].requests[requestIndex].response = response
    }

    /// Escapes a value for a quoted multipart header parameter: backslash and
    /// quote get backslash-escaped, CR/LF are percent-encoded so a field name
    /// cannot inject extra headers.
    private static func multipartEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
    
    @MainActor
    func cancelRequest(folderID: UUID, requestID: UUID) {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                runningCalls[requestID]?.task.cancel()
                runningCalls.removeValue(forKey: requestID)

                // to prevent showing the old response and `no response yet` message
                requestFolders[folderIndex].requests[requestIndex].response = HTTPResponse(
                    statusCode: 0,
                    headers: [],
                    body: Data(),
                    responseTime: 0,
                    size: 0,
                    error: "Cancelled"
                )
            }
        }
    }
    
    @MainActor
    func setFormData(folderID: UUID, requestID: UUID, formID: UUID, key: String? = nil, value: String? = nil, isFile: Bool? = nil) {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            guard let formIndex = request.formData.firstIndex(where: { $0.id == formID }) else { return false }
            if let key {
                request.formData[formIndex].key = key
            }
            if let value {
                request.formData[formIndex].value = value
            }
            if let isFile {
                request.formData[formIndex].isFile = isFile
            }
            return true
        }
    }
    
    @MainActor
    func toggleFormData(folderID: UUID, requestID: UUID, formID: UUID, isEnabled: Bool) {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            guard let formIndex = request.formData.firstIndex(where: { $0.id == formID }) else { return false }
            request.formData[formIndex].isEnabled = isEnabled
            return true
        }
    }
    
    
    @MainActor
    func deleteRequestFormDataItem(folderID: UUID, requestID: UUID, formID: UUID) {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            guard let formIndex = request.formData.firstIndex(where: { $0.id == formID }) else { return false }
            request.formData.remove(at: formIndex)
            return true
        }
    }
    
    
    @MainActor
    func addRequestFormData(folderID: UUID, requestID: UUID, isFile: Bool = false) -> Void {
        updateRequest(folderID: folderID, requestID: requestID) { request in
            request.formData.append(FormDataField(key: "", value: "", isFile: isFile))
            return true
        }
    }
    
    
    @MainActor
    func addFolder() -> RequestFolder {
        let folder = RequestFolder(name: "Untitled", requests: [])
        requestFolders.insert(folder, at: 0)
        scheduleSave()
        
        return folder
    }
    
    @MainActor
    func moveFolders(fromOffsets: IndexSet, toOffset: Int) {
        requestFolders.move(fromOffsets: fromOffsets, toOffset: toOffset)
        scheduleSave()
    }
    
    private func scheduleSave() {
        saveTask?.cancel()
        // Deep-copy on the caller's (main) executor: HTTPRequest is a class,
        // so encoding the live instances from the save queue would race with
        // ongoing edits. The copies share only CoW strings/arrays.
        let snapshot = requestFolders.map { folder in
            RequestFolder(
                id: folder.id,
                name: folder.name,
                requests: folder.requests.map { $0.snapshotCopy() }
            )
        }
        let url = collectionsFileURL
        let queue = saveQueue
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            queue.async {
                do {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
                    let data = try encoder.encode(snapshot)
                    try data.write(to: url, options: .atomic)
                    logger.debug("Saved collections to: \(url.path)")
                } catch {
                    logger.error("Failed to save collections: \(error)")
                }
            }
        }
    }
    
    private func load() {
        if !fileManager.fileExists(atPath: collectionsFileURL.path) {
            return
        }
        
        do {
            let data = try Data(contentsOf: collectionsFileURL)
            let decoder = JSONDecoder()
            let folders = try decoder.decode([RequestFolder].self, from: data)
            self.requestFolders = folders
        } catch {
            logger.error("Failed to load collections: \(error)")
        }
    }
    
    private func getMimeType(for url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}
