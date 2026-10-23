import AppKit
import SwiftUI

/// The Emoji tool's popover: recent picks, a set chosen for marking up
/// screenshots, and a field that takes any emoji from the system picker.
struct EmojiPickerView: View {
    let recent: [String]
    let pick: (String) -> Void
    @State private var typed = ""
    @FocusState private var fieldFocused: Bool

    static let common = [
        "👍", "👎", "✅", "❌", "⚠️", "❗", "❓", "💡",
        "👀", "🔥", "💯", "🎉", "❤️", "⭐", "🐛", "🚀",
        "👉", "👈", "👆", "👇", "😂", "🤔", "😬", "🙏",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !recent.isEmpty {
                Text("Recent").font(.caption).foregroundStyle(.secondary)
                grid(recent)
                Divider()
            }
            grid(Self.common)
            TextField("Any emoji: type one, or press ⌃⌘Space", text: $typed)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onChange(of: typed) { _, text in
                    // The system picker inserts one character; take the last
                    // one typed, whole (a flag or skin tone is several scalars).
                    guard let last = text.last, !last.isWhitespace else { return }
                    pick(String(last))
                }
        }
        .padding(12)
        .frame(width: 300)
    }

    private func grid(_ emoji: [String]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 8), spacing: 4) {
            ForEach(emoji, id: \.self) { item in
                Button { pick(item) } label: {
                    Text(item).font(.system(size: 22)).frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .help("Place \(item)")
            }
        }
    }

    /// The emoji as a toolbar button image.
    static func image(for emoji: String, size: CGFloat = 16) -> NSImage {
        let attributes = AnnotationRenderer.emojiAttributes(size: size)
        let text = emoji as NSString
        let measured = text.size(withAttributes: attributes)
        let image = NSImage(size: NSSize(width: ceil(measured.width), height: ceil(measured.height)), flipped: false) { _ in
            text.draw(at: .zero, withAttributes: attributes)
            return true
        }
        image.accessibilityDescription = "Emoji \(emoji)"
        return image
    }
}
