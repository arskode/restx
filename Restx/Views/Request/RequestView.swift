import SwiftUI

struct RequestView: View {
    let request: HTTPRequest
    let folderID: UUID
    var service: Service
    @State var selectedRequestTab: RequestTab = .body

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                RequestPickerView(service: service, folderID: folderID, request: request)
                
                HStack(alignment: .center, spacing: 0) {
                    RequestTabsView(selectedRequestTab: $selectedRequestTab)
                    Spacer()
                    RequestButtonsView(request: request, service: service, folderID: folderID)
                }
            }
            
            VStack(alignment: .leading, spacing: 8) {
                if selectedRequestTab == .headers {
                    RequestHeadersView(service: service, request: request, folderID: folderID)
                } else {
                    if request.bodyType == .json {
                        RequestBodyTextEditorView(request: request, folderID: folderID, service: service)
                    } else {
                        RequestBodyFormView(service: service, folderID: folderID, request: request)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(Color.gray.opacity(0.05))
            .cornerRadius(8)
        }
    }
}
