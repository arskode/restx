import SwiftUI

struct RequestBodyTextEditorView: View {
    @EnvironmentObject var config: Config
    let request: HTTPRequest
    let folderID: UUID
    var service: Service

    var body: some View {
        TextEditor(text: Binding(
            get: { request.body },
            set: { service.setRequestBody(folderID: folderID, requestID: request.id, body: $0) }
        ))
        .textContentType(nil)
        .font(config.editorFont)
        .cornerRadius(8)
        .scrollContentBackground(.hidden)
    }
}
