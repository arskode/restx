import SwiftUI

struct RequestPickerView: View {
    @ObservedObject var service: Service
    let folderID: UUID
    let request: HTTPRequest
    
    var body: some View {
        Picker("Body type", selection: Binding(
            get: { request.bodyType },
            set: { newType in
                service.setRequestBodyType(
                    folderID: folderID,
                    requestID: request.id,
                    bodyType: newType
                )
            }
        )) {
            ForEach(RequestType.allCases, id: \.self) { type in
                Text(type.rawValue).tag(type)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
    }
}
