import SwiftUI

struct RequestButtonsView: View {
    let request: HTTPRequest
    var service: Service
    let folderID: UUID
    
    var body: some View {
        if request.bodyType == .json {
            Button(action: {
                service.setRequestBody(folderID: folderID, requestID: request.id, body: request.formatBody())
            }) {
                Image(systemName: "textformat")
                    .foregroundColor(.primary)
                    .imageScale(.large)
            }
            .buttonStyle(.borderless)
            .buttonBorderShape(.capsule)
            .help("Format JSON")
            .padding(.trailing, 8)
        }
        
        Button(
            action: {
                Task {
                    await service.callRequest(folderID: folderID, requestID: request.id)
                }
            },
            label: {
                Image(systemName: "play.fill")
                    .foregroundColor(.primary)
                    .imageScale(.large)
            }
        )
        .disabled(service.isRequestRunning(request.id))
        .opacity(service.isRequestRunning(request.id) ? 0.5 : 1)
        .buttonBorderShape(.capsule)
        .help("Send Request")
    }
}
