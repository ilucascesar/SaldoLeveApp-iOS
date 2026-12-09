import SwiftUI
import UIKit

struct NativeNoteFocus {
    let id = UUID()
    let cursor: NativeNoteCursor
}

struct NativeNoteText: UIViewRepresentable {
    @Binding var text: String
    var editable: Bool
    var focus: NativeNoteFocus?
    var selectionChanged: (Int) -> Void

    final class Coordinator: NSObject, UITextViewDelegate {
        var editor: NativeNoteText
        var lastFocus: UUID?
        init(_ editor: NativeNoteText) { self.editor = editor }

        func textViewDidChange(_ view: UITextView) {
            editor.text = view.text
            view.invalidateIntrinsicContentSize()
            textViewDidChangeSelection(view)
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            guard view.isFirstResponder else { return }
            let text = (view.text ?? "") as NSString
            let position = min(view.selectedRange.location, text.length)
            editor.selectionChanged(text.substring(to: position).unicodeScalars.count)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textColor = .label
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityLabel = "Texto da nota"
        view.accessibilityIdentifier = "note-body"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.editor = self
        view.isEditable = editable
        if view.text != text { view.text = text }
        guard editable, let focus, context.coordinator.lastFocus != focus.id else { return }
        context.coordinator.lastFocus = focus.id
        DispatchQueue.main.async {
            guard view.window != nil, view.isEditable else { return }
            let prefix = String((view.text ?? "").unicodeScalars.prefix(focus.cursor.offset))
            view.becomeFirstResponder()
            view.selectedRange = NSRange(location: prefix.utf16.count, length: 0)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let content = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: width, height: max(26, content.height))
    }
}

struct NativeNoteMedia: View {
    let api: NativeAPI
    let file: NativeRecord
    let open: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: open) {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityLabel(file.fields.text("name"))
            } else {
                Label(file.fields.text("name"), systemImage: "doc").lineLimit(2)
            }
        }.buttonStyle(.borderless)
            .task(id: file.id) {
                image = nil
                guard file.fields.text("type").hasPrefix("image/"),
                      let bytes = try? await api.attachmentData(id: file.id), !Task.isCancelled else { return }
                image = UIImage(data: bytes)
            }
    }
}
