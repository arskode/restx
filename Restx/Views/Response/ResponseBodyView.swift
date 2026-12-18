import SwiftUI

struct ResponseBodyView: View {
    let response: HTTPResponse
    @Binding var selectedResponseTab: ResponseTab
    @Binding var responseFormat: ResponseFormat
    @EnvironmentObject var config: Config

    /// SwiftUI `Text` lays out the whole string, so cap what's rendered and
    /// tell the user the rest is still there (or wasn't stored at all).
    private static let maxDisplayedCharacters = 512_000

    private var displayedBody: (text: String, omittedCount: Int) {
        let full = response.body(format: responseFormat)
        guard full.count > Self.maxDisplayedCharacters else { return (full, 0) }
        return (String(full.prefix(Self.maxDisplayedCharacters)), full.count - Self.maxDisplayedCharacters)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = response.error {
                VStack(alignment: .center, spacing: 8) {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text("Request Failed")
                            .font(.headline)
                            .fontWeight(.semibold)
                            .foregroundColor(.red)
                    }
                    
                    Text(error.capitalized)
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.primary)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.1))
                .cornerRadius(8)
            } else if selectedResponseTab == .headers {
                ScrollView {
                    ForEach(response.headers, id: \.id) { header in
                        HStack {
                            Text("\(header.key) : \(header.value)")
                                .font(.system(.body, design: .monospaced))
                                .fontWeight(.medium)
                                .textSelection(.enabled)
                            
                            Spacer()
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                        .cornerRadius(4)
                    }
                }
                .padding(.horizontal, 4)
                .scrollIndicators(.hidden)
            } else if response.isBinaryBody() {
                let size = ByteCountFormatter.string(fromByteCount: Int64(response.size), countStyle: .file)
                VStack(alignment: .center, spacing: 8) {
                    Image(systemName: "doc.binary")
                        .font(.title)
                        .foregroundColor(.secondary)
                    Text("Binary response (\(size))")
                        .font(.headline)
                    Text("This content can't be displayed as text.")
                        .font(.body)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                let shown = displayedBody
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if response.isTruncated || shown.omittedCount > 0 {
                            Text(truncationNotice(omittedCount: shown.omittedCount))
                                .font(.caption.monospaced())
                                .foregroundColor(.secondary)
                        }
                        Text(shown.text)
                            .font(config.editorFont)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.gray.opacity(0.05))
        .cornerRadius(8)
    }

    private func truncationNotice(omittedCount: Int) -> String {
        var parts: [String] = []
        if response.isTruncated {
            parts.append("Response is larger than 10 MB; only the first part was stored.")
        }
        if omittedCount > 0 {
            parts.append("Showing first \(Self.maxDisplayedCharacters) characters; \(omittedCount) more stored.")
        }
        return parts.joined(separator: " ")
    }
}
