import Foundation
import os
import Combine
import SwiftUI

let logger = Logger(subsystem: "com.arskode.restx", category: "application")


class Service: ObservableObject {
    @Published var requestFolders: [RequestFolder] = []
    private let fileManager = FileManager.default
    private var saveTask: Task<Void, Never>?
    /// Serializes encodes/writes so a newer snapshot can never be overwritten
    /// by an older one still in flight.
    private let saveQueue = DispatchQueue(label: "com.arskode.restx.collections-save", qos: .utility)
    /// Token of the in-flight call per request, so a stale task finishing late
    /// (cancelled/superseded) cannot overwrite a newer response.
    private var activeCallTokens: [UUID: UUID] = [:]
    /// RFC 3986 unreserved characters; everything else in form fields is percent-encoded.
    private static let urlFormAllowedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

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
                requestFolders[folderIndex].requests[requestIndex].task?.cancel()
                activeCallTokens.removeValue(forKey: requestID)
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
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                requestFolders[folderIndex].requests[requestIndex].name = name
                scheduleSave()
            }
        }
    }
    
    @MainActor
    func deleteFolder(folderID: UUID) -> Void {
        requestFolders
            .first(where: { $0.id == folderID })?
            .requests
            .forEach {
                $0.task?.cancel()
                activeCallTokens.removeValue(forKey: $0.id)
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
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                return requestFolders[folderIndex].requests[requestIndex]
            }
        }
        return nil
    }
    
    @MainActor
    func setRequestMethod(folderID: UUID, requestID: UUID, method: HTTPMethod) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                requestFolders[folderIndex].requests[requestIndex].method = method
                scheduleSave()
            }
        }
    }
    
    @MainActor
    func setRequestUrl(folderID: UUID, requestID: UUID, url: String) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                requestFolders[folderIndex].requests[requestIndex].url = url
                scheduleSave()
            }
        }
    }
    
    @MainActor
    func setRequestBodyType(folderID: UUID, requestID: UUID, bodyType: RequestType) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                requestFolders[folderIndex].requests[requestIndex].bodyType = bodyType
                
                var newHeader = HTTPHeader(key: "Content-Type", value: "")
                switch bodyType {
                case .json:
                    newHeader.value = "application/json"
                case .urlEncoded:
                    newHeader.value = "application/x-www-form-urlencoded"
                case .multiPart:
                    newHeader.value = "multipart/form-data"
                }
                
                if let headerIndex = requestFolders[folderIndex].requests[requestIndex].headers.firstIndex(where: { $0.key.lowercased() == "content-type"}) {
                        requestFolders[folderIndex].requests[requestIndex].headers[headerIndex] = newHeader
                } else {
                    requestFolders[folderIndex].requests[requestIndex].headers.append(newHeader)
                }
                scheduleSave()
            }
        }
    }
    
    @MainActor
    func setRequestHeader(folderID: UUID, requestID: UUID, headerID: UUID, key: String? = nil, value: String? = nil) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                if let headerIndex = requestFolders[folderIndex].requests[requestIndex].headers.firstIndex(where: { $0.id == headerID} ) {
                    if let key = key {
                        requestFolders[folderIndex].requests[requestIndex].headers[headerIndex].key = key
                    }
                    if let value = value {
                        requestFolders[folderIndex].requests[requestIndex].headers[headerIndex].value = value
                    }
                    scheduleSave()
                }
            }
        }
    }
    
    @MainActor
    func toggleRequestHeader(folderID: UUID, requestID: UUID, headerID: UUID, isEnabled: Bool) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                if let headerIndex = requestFolders[folderIndex].requests[requestIndex].headers.firstIndex(where: { $0.id == headerID} ) {
                    requestFolders[folderIndex].requests[requestIndex].headers[headerIndex].isEnabled = isEnabled
                    scheduleSave()
                }
            }
        }
    }
    
    @MainActor
    func deleteRequestHeader(folderID: UUID, requestID: UUID, headerID: UUID) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                if let headerIndex = requestFolders[folderIndex].requests[requestIndex].headers.firstIndex(where: { $0.id == headerID} ) {
                    requestFolders[folderIndex].requests[requestIndex].headers.remove(at: headerIndex)
                    scheduleSave()
                }
            }
        }
    }
    
    @MainActor
    func addRequestHeader(folderID: UUID, requestID: UUID) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                requestFolders[folderIndex].requests[requestIndex].headers.append(HTTPHeader( key: "", value: ""))
                scheduleSave()
            }
        }
    }
    
    @MainActor
    func setRequestBody(folderID: UUID, requestID: UUID, body: String) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                requestFolders[folderIndex].requests[requestIndex].body = body
                scheduleSave()
            }
        }
    }

    @MainActor
    func callRequest(folderID: UUID, requestID: UUID) async {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                let req = requestFolders[folderIndex].requests[requestIndex]
                requestFolders[folderIndex].requests[requestIndex].task?.cancel()
                let callToken = UUID()
                activeCallTokens[requestID] = callToken
                requestFolders[folderIndex].requests[requestIndex].response = nil
                
                let trimmedURL = req.url.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: trimmedURL), url.scheme != nil else {
                    activeCallTokens.removeValue(forKey: requestID)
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
                                
                                var body = Data()
                                for field in validFormFields {
                                    body.append("--\(boundary)\r\n".data(using: .utf8)!)
                                    
                                    if field.isFile {
                                        do {
                                            let fileURL = URL(fileURLWithPath: field.value)
                                            let isAccessing = fileURL.startAccessingSecurityScopedResource()
                                            defer {
                                                if isAccessing {
                                                    fileURL.stopAccessingSecurityScopedResource()
                                                }
                                            }
                                            
                                            let fileData = try Data(contentsOf: fileURL)
                                            let fileName = fileURL.lastPathComponent
                                            let mimeType = getMimeType(for: fileURL)
                                            
                                            body.append("Content-Disposition: form-data; name=\"\(Self.multipartEscaped(field.key))\"; filename=\"\(Self.multipartEscaped(fileName))\"\r\n".data(using: .utf8)!)
                                            body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
                                            body.append(fileData)
                                            body.append("\r\n".data(using: .utf8)!)
                                        } catch {
                                            throw error
                                        }
                                    } else {
                                        body.append("Content-Disposition: form-data; name=\"\(Self.multipartEscaped(field.key))\"\r\n\r\n".data(using: .utf8)!)
                                        body.append("\(field.value)\r\n".data(using: .utf8)!)
                                    }
                                }
                                body.append("--\(boundary)--\r\n".data(using: .utf8)!)
                                request.httpBody = body
                            }
                        }
                        
                        let startTime = CFAbsoluteTimeGetCurrent()
                        let (data, response) = try await URLSession.shared.data(for: request)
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
                                body: data,
                                responseTime: responseTime,
                                size: data.count,
                                error: nil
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
                requestFolders[folderIndex].requests[requestIndex].task = task
            }
        }
    }
    
    /// Applies a response by looking the request up again. Indices captured before
    /// an `await` can be stale if the user reordered or deleted rows meanwhile.
    @MainActor
    private func apply(_ response: HTTPResponse, folderID: UUID, requestID: UUID, token: UUID) {
        guard activeCallTokens[requestID] == token else { return }
        activeCallTokens.removeValue(forKey: requestID)
        guard let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }),
              let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) else {
            return
        }
        requestFolders[folderIndex].requests[requestIndex].response = response
        requestFolders[folderIndex].requests[requestIndex].task = nil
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
                requestFolders[folderIndex].requests[requestIndex].task?.cancel()
                activeCallTokens.removeValue(forKey: requestID)
                requestFolders[folderIndex].requests[requestIndex].task = nil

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
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                if let formIndex = requestFolders[folderIndex].requests[requestIndex].formData.firstIndex(where: { $0.id == formID} ) {
                        if let key = key {
                            requestFolders[folderIndex].requests[requestIndex].formData[formIndex].key = key
                        }
                        if let value = value {
                            requestFolders[folderIndex].requests[requestIndex].formData[formIndex].value = value
                        }
                        if let isFile = isFile {
                            requestFolders[folderIndex].requests[requestIndex].formData[formIndex].isFile = isFile
                        }
                        scheduleSave()
                }
            }
        }
    }
    
    @MainActor
    func toggleFormData(folderID: UUID, requestID: UUID, formID: UUID, isEnabled: Bool) {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                if let formIndex = requestFolders[folderIndex].requests[requestIndex].formData.firstIndex(where: { $0.id == formID} ) {
                    requestFolders[folderIndex].requests[requestIndex].formData[formIndex].isEnabled = isEnabled
                    scheduleSave()
                }
            }
        }
    }
    
    
    @MainActor
    func deleteRequestFormDataItem(folderID: UUID, requestID: UUID, formID: UUID) {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                if let formIndex = requestFolders[folderIndex].requests[requestIndex].formData.firstIndex(where: { $0.id == formID} ) {
                    requestFolders[folderIndex].requests[requestIndex].formData.remove(at: formIndex)
                    scheduleSave()
                }
            }
        }
    }
    
    
    @MainActor
    func addRequestFormData(folderID: UUID, requestID: UUID, isFile: Bool = false) -> Void {
        if let folderIndex = requestFolders.firstIndex(where: { $0.id == folderID }) {
            if let requestIndex = requestFolders[folderIndex].requests.firstIndex(where: { $0.id == requestID }) {
                requestFolders[folderIndex].requests[requestIndex].formData.append(FormDataField( key: "", value: "", isFile: isFile))
                scheduleSave()
            }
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
        // Snapshot on the caller's (main) executor; value semantics/CoW keep it
        // stable while the mutation methods keep editing the live copy.
        let snapshot = requestFolders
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
        let pathExtension = url.pathExtension.lowercased()
        switch pathExtension {
        case "jpg", "jpeg":
            return "image/jpeg"
        case "png":
            return "image/png"
        case "gif":
            return "image/gif"
        case "webp":
            return "image/webp"
        case "svg":
            return "image/svg+xml"
        case "pdf":
            return "application/pdf"
        case "txt":
            return "text/plain"
        case "json":
            return "application/json"
        case "xml":
            return "application/xml"
        case "html", "htm":
            return "text/html"
        case "css":
            return "text/css"
        case "js":
            return "application/javascript"
        case "zip":
            return "application/zip"
        case "tar":
            return "application/x-tar"
        case "gz":
            return "application/gzip"
        case "mp4":
            return "video/mp4"
        case "mov":
            return "video/quicktime"
        case "avi":
            return "video/x-msvideo"
        case "mp3":
            return "audio/mpeg"
        case "wav":
            return "audio/wav"
        case "csv":
            return "text/csv"
        case "doc":
            return "application/msword"
        case "docx":
            return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls":
            return "application/vnd.ms-excel"
        case "xlsx":
            return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        default:
            return "application/octet-stream"
        }
    }
}
