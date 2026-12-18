import SwiftUI
import UIKit

struct NativeNoteFocus {
    let id = UUID()
    let cursor: NativeNoteCursor
}

enum NativeNoteFormat: String, CaseIterable, Identifiable {
    case bold, italic, numbered, bullets, smaller, larger, separator
    var id: Self { self }
    var icon: String {
        switch self {
        case .bold: return "bold"
        case .italic: return "italic"
        case .numbered: return "list.number"
        case .bullets: return "list.bullet"
        case .smaller: return "textformat.size.smaller"
        case .larger: return "textformat.size.larger"
        case .separator: return "minus"
        }
    }
    var title: String {
        switch self {
        case .bold: return "Negrito"
        case .italic: return "Itálico"
        case .numbered: return "Lista numerada"
        case .bullets: return "Lista com marcadores"
        case .smaller: return "Diminuir texto"
        case .larger: return "Aumentar texto"
        case .separator: return "Separador"
        }
    }
}

struct NativeNoteFormatRequest {
    let id = UUID()
    let action: NativeNoteFormat
    let index: Int
}

struct NativeNoteToolbar: View {
    let action: (NativeNoteFormat) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(NativeNoteFormat.allCases) { format in
                Button { action(format) } label: {
                    Image(systemName: format.icon).frame(maxWidth: .infinity, minHeight: 44)
                }.accessibilityLabel(format.title)
            }
        }.buttonStyle(.borderless)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Formatação do texto")
    }
}

private extension NSAttributedString.Key {
    static let noteSize = NSAttributedString.Key("SaldoLeve.noteSize")
}

private func noteAttributes(_ run: NativeNoteRun) -> [NSAttributedString.Key: Any] {
    let sizes: [CGFloat] = [14, 17, 21, 26]
    let base = UIFont.systemFont(ofSize: sizes[run.size + 1])
    var traits: UIFontDescriptor.SymbolicTraits = []
    if run.bold { traits.insert(.traitBold) }
    if run.italic { traits.insert(.traitItalic) }
    let font = base.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: base.pointSize) } ?? base
    return [.font: UIFontMetrics(forTextStyle: .body).scaledFont(for: font), .foregroundColor: UIColor.label, .noteSize: run.size]
}

private func noteRun(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NativeNoteRun {
    let traits = (attributes[.font] as? UIFont)?.fontDescriptor.symbolicTraits ?? []
    return NativeNoteRun(text: text, bold: traits.contains(.traitBold), italic: traits.contains(.traitItalic), size: attributes[.noteSize] as? Int ?? 0)
}

private func noteMarker(_ line: String) -> String {
    line.range(of: #"^(?:• |[0-9]{1,9}\. )"#, options: .regularExpression).map { String(line[$0]) } ?? ""
}

struct NativeNoteText: UIViewRepresentable {
    @Binding var runs: [NativeNoteRun]
    var editable: Bool
    var focus: NativeNoteFocus?
    var format: NativeNoteFormatRequest?
    var formatUsed: (UUID) -> Void
    var selectionChanged: (Int) -> Void

    final class Coordinator: NSObject, UITextViewDelegate {
        var editor: NativeNoteText
        var lastFocus: UUID?
        var lastCommand: UUID?
        var displayedRuns: [NativeNoteRun]?
        init(_ editor: NativeNoteText) { self.editor = editor }

        func textViewDidChange(_ view: UITextView) {
            let content = view.textStorage
            let text = content.string as NSString
            var runs: [NativeNoteRun] = []
            content.enumerateAttributes(in: NSRange(location: 0, length: content.length), options: []) { attributes, range, _ in
                runs.append(noteRun(text.substring(with: range), attributes))
            }
            displayedRuns = runs
            editor.runs = runs
            view.invalidateIntrinsicContentSize()
            textViewDidChangeSelection(view)
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            guard view.isFirstResponder else { return }
            let text = (view.text ?? "") as NSString
            let position = min(view.selectedRange.location, text.length)
            editor.selectionChanged(text.substring(to: position).unicodeScalars.count)
        }

        func format(_ action: NativeNoteFormat, view: UITextView) {
            guard view.window != nil, view.isEditable else { return }
            view.becomeFirstResponder()
            let range = view.selectedRange
            if action == .numbered || action == .bullets {
                formatList(action, view: view, selection: range)
                return
            }
            let storage = view.textStorage
            var allEnabled = true
            if range.length > 0 && (action == .bold || action == .italic) {
                storage.enumerateAttributes(in: range, options: []) { attributes, _, _ in
                    let run = noteRun("", attributes)
                    allEnabled = allEnabled && (action == .bold ? run.bold : run.italic)
                }
            } else {
                let typing = noteRun("", view.typingAttributes)
                allEnabled = action == .bold ? typing.bold : typing.italic
            }
            func changed(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
                var run = noteRun("", attributes)
                switch action {
                case .bold: run.bold = !allEnabled
                case .italic: run.italic = !allEnabled
                case .smaller: run.size = max(-1, run.size - 1)
                case .larger: run.size = min(2, run.size + 1)
                default: break
                }
                return noteAttributes(run)
            }
            if range.length == 0 {
                view.typingAttributes = changed(view.typingAttributes)
            } else {
                var updates: [(NSRange, [NSAttributedString.Key: Any])] = []
                storage.enumerateAttributes(in: range, options: []) { attributes, part, _ in
                    updates.append((part, changed(attributes)))
                }
                storage.beginEditing()
                for (part, attributes) in updates { storage.setAttributes(attributes, range: part) }
                storage.endEditing()
                view.selectedRange = range
                textViewDidChange(view)
            }
        }

        private func formatList(_ action: NativeNoteFormat, view: UITextView, selection: NSRange) {
            let lines = (view.text ?? "").components(separatedBy: "\n")
            let last = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
            var start = 0
            var selected: [(location: Int, marker: String)] = []
            for line in lines {
                let length = line.utf16.count
                if start <= last, start + length >= selection.location {
                    selected.append((start, noteMarker(line)))
                }
                start += length + 1
            }
            let remove = selected.allSatisfy { action == .bullets ? $0.marker == "• " : !$0.marker.isEmpty && $0.marker != "• " }
            let storage = view.textStorage
            var delta = 0
            storage.beginEditing()
            for (index, line) in selected.enumerated().reversed() {
                let prefix = remove ? "" : action == .bullets ? "• " : "\(index + 1). "
                let attributes = line.location < storage.length ? storage.attributes(at: line.location, effectiveRange: nil) : view.typingAttributes
                let range = NSRange(location: line.location, length: line.marker.utf16.count)
                storage.replaceCharacters(in: range, with: NSAttributedString(string: prefix, attributes: attributes))
                delta += prefix.utf16.count - range.length
            }
            storage.endEditing()
            let lower = selected.first?.location ?? selection.location
            let end = max(lower, min(storage.length, NSMaxRange(selection) + delta))
            view.selectedRange = selection.length == 0 ? NSRange(location: end, length: 0) : NSRange(location: lower, length: end - lower)
            textViewDidChange(view)
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", range.length == 0 else { return true }
            let plain = (view.text ?? "") as NSString
            let line = plain.substring(to: range.location).components(separatedBy: "\n").last ?? ""
            let marker = noteMarker(line)
            guard !marker.isEmpty else { return true }
            let onlyMarker = line == marker
            let destination = onlyMarker ? NSRange(location: range.location - marker.utf16.count, length: marker.utf16.count) : range
            let next = marker == "• " ? marker : "\((Int(marker.prefix { $0.isNumber }) ?? 0) + 1). "
            let insertion = onlyMarker ? "" : "\n" + next
            view.textStorage.replaceCharacters(in: destination, with: NSAttributedString(string: insertion, attributes: view.typingAttributes))
            view.selectedRange = NSRange(location: destination.location + insertion.utf16.count, length: 0)
            textViewDidChange(view)
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textColor = .label
        view.typingAttributes = noteAttributes(NativeNoteRun(text: ""))
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityLabel = "Texto da nota"
        view.accessibilityIdentifier = "note-body"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.editor = self
        if view.isEditable != editable { view.isEditable = editable }
        if context.coordinator.displayedRuns != runs {
            let selected = view.selectedRange
            let display = NSMutableAttributedString(string: "")
            for run in runs { display.append(NSAttributedString(string: run.text, attributes: noteAttributes(run))) }
            if view.markedTextRange == nil {
                if !view.textStorage.isEqual(to: display) {
                    view.attributedText = display
                    let start = min(selected.location, display.length)
                    view.selectedRange = NSRange(location: start, length: min(selected.length, display.length - start))
                }
                if display.length == 0 { view.typingAttributes = noteAttributes(NativeNoteRun(text: "")) }
                context.coordinator.displayedRuns = runs
            }
        }
        if editable, let format, context.coordinator.lastCommand != format.id {
            context.coordinator.lastCommand = format.id
            let coordinator = context.coordinator
            DispatchQueue.main.async {
                coordinator.format(format.action, view: view)
                coordinator.editor.formatUsed(format.id)
            }
        }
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

// Separador horizontal dentro da nota: só organização visual, sem ligação com o servidor.
struct NativeNoteSeparatorRow: View {
    let editable: Bool
    let remove: () -> Void
    var body: some View {
        HStack {
            Rectangle().fill(.secondary.opacity(0.3)).frame(height: 1)
            if editable {
                Button(action: remove) { Image(systemName: "trash").foregroundStyle(.secondary) }
                    .accessibilityLabel("Excluir separador")
            }
        }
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
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: image.size.width, alignment: .leading)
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
