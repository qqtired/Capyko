import SwiftUI
import Vision

/// A separate, explicit option when the system's Live Text engine is unavailable.
/// Vision fast recognition is not a substitute for reading Cyrillic.
enum QuickText {
    static func read(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

struct QuickTextPanel: View {
    let image: CGImage
    @State private var result: String?
    @State private var problem = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(tr("Латиница и цифры", "Latin text and numbers"), systemImage: "text.viewfinder")
                .font(.headline)
            if let result, !result.isEmpty {
                ScrollView {
                    Text(verbatim: result).textSelection(.enabled).font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 186)
                Text(tr("Проверьте результат, особенно похожие буквы и цифры.",
                        "Check the result, especially similar letters and numbers."))
                    .foregroundStyle(.secondary).font(.caption)
            } else if problem || result != nil {
                Text(tr("Не удалось найти читаемый текст.", "No readable text found."))
                    .foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small) }
        }
        .padding(18).frame(width: 390)
        .task {
            do {
                let source = image
                let text = try await Task.detached(priority: .userInitiated) { try QuickText.read(source) }.value
                if !Task.isCancelled { result = text }
            } catch { if !Task.isCancelled { problem = true } }
        }
    }
}
