import SwiftUI

struct ResponseView: View {
    let request: HTTPRequest
    let folderID: UUID
    @ObservedObject var service: Service
    @State var responseFormat: ResponseFormat = .pretty
    @State var selectedResponseTab: ResponseTab = .body
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if service.isRequestRunning(request.id) {
                ResponseProgressView(folderID: folderID, request: request, service: service)
            } else if let response = request.response {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .center, spacing: 10) {
                        if response.isJSON() {
                            ResponsePickerView(responseFormat: $responseFormat)
                        }
                        
                        ResponseTabsView(selectedResponseTab: $selectedResponseTab)
                        
                        Spacer()
                        
                        ResponseInfoView(response: response)
                    }
                    .lineLimit(1)
                    
                    ResponseBodyView(response: response, selectedResponseTab: $selectedResponseTab, responseFormat: $responseFormat)
                }
            } else {
                VStack {
                    Text("No response yet")
                        .font(.body)
                        .foregroundColor(.secondary)
                    Text("Click the play button to send the request")
                        .font(.body)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
           
        }
    }
}
