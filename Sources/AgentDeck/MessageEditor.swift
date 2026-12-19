import SwiftUI
import AppKit

/// A message box that grows with its text up to `maxLines`, then scrolls.
///
/// SwiftUI's wrapping text field measures the whole message again on every keystroke, stops
/// growing at its line limit and cannot be scrolled with the wheel. This is a text view in a
/// scroll view instead: a keystroke costs the same whatever the length, and a long message
/// can be scrolled through and edited anywhere.
///
/// Return sends, Option-Return or Shift-Return starts a new line.
struct MessageEditor: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    /// The text and cursor colour; the system's label colour when nil.
    var color: NSColor? = nil
    var maxLines = 10
    /// Takes the cursor when it first appears with a value here, and each time the value changes.
    var focus: AnyHashable? = nil
    var onSubmit: () -> Void = {}
    /// Esc. When nil it goes up the responder chain, to the sheet's Cancel or the panel's exit command.
    var onEscape: (() -> Void)? = nil
    /// Tab, or Shift-Tab with `true`. When nil, Tab moves to the next control.
    var onTab: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MessageScrollView {
        let scroll = MessageScrollView()
        scroll.textView.delegate = context.coordinator
        scroll.textView.string = text
        context.coordinator.seen = text
        return scroll
    }

    func updateNSView(_ scroll: MessageScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let view = scroll.textView
        view.dictationKeys = context.environment.dictationKeys
        view.placeholder = placeholder
        scroll.maxLines = maxLines
        if view.font != font { view.font = font }
        let ink = color ?? .labelColor
        if view.textColor != ink {
            view.textColor = ink
            view.insertionPointColor = ink
            view.placeholderColor = color?.withAlphaComponent(0.45) ?? .placeholderTextColor
        }
        // A binding can still hand back its old value just after a keystroke has written a new
        // one. Only a value the binding did not have last time is a change made elsewhere
        // (sent and cleared, a dropped file, dictation); anything else would undo the typing.
        if text != view.string, text != coordinator.seen {
            view.replaceAll(with: text)
            view.scrollRangeToVisible(view.selectedRange())
        }
        coordinator.seen = text
        scroll.refit()
        if focus != coordinator.focus {
            coordinator.focus = focus
            // The box now belongs to another chat: its undo steps must not follow it there.
            coordinator.undo.removeAllActions()
            if focus != nil { view.takeCursor() }
        }
    }

    /// As wide as offered, and as tall as the text is at that width.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: MessageScrollView, context: Context) -> CGSize? {
        // A stack asks what the box would do with no room and with all of it, to learn that
        // it stretches. Neither is a width to lay the text out at.
        let width = proposal.width ?? 240
        guard width.isFinite, width >= 1 else { return CGSize(width: width, height: scroll.lineHeight) }
        return CGSize(width: width, height: scroll.height(atWidth: width))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MessageEditor
        /// The binding's value at the last update.
        var seen = ""
        var focus: AnyHashable?
        /// The box's own undo history, so it can be dropped when the text is replaced from
        /// outside: steps recorded against the old text do not fit the new one.
        let undo = UndoManager()

        init(_ parent: MessageEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? MessageTextView else { return }
            if parent.text != view.string { parent.text = view.string }
            // A binding that already reads back what was typed cannot hand an older value
            // to the next update, so from here on any other value is a change made elsewhere.
            if parent.text == view.string { seen = view.string }
            (view.enclosingScrollView as? MessageScrollView)?.refit()
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    view.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                // While dictating, Return stops listening and keeps the text.
                if (view as? MessageTextView)?.dictationKeys?.finish() == true { return true }
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                // A text view's own answer to Esc is the word-completion list.
                if let escape = parent.onEscape { escape() } else {
                    view.nextResponder?.tryToPerform(selector, with: nil)
                }
                return true
            case #selector(NSResponder.insertTab(_:)):
                if let tab = parent.onTab { tab(false) } else { view.window?.selectNextKeyView(nil) }
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                if let tab = parent.onTab { tab(true) } else { view.window?.selectPreviousKeyView(nil) }
                return true
            default:
                return false
            }
        }
    }
}

/// The scroll view around a message: as tall as its text, between one line and `maxLines`.
final class MessageScrollView: NSScrollView {
    let textView = MessageTextView()
    var maxLines = 10 {
        didSet { if maxLines != oldValue { refit() } }
    }
    private(set) var fittedHeight: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        textView.autoresizingMask = [.width]
        documentView = textView
        refit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: fittedHeight)
    }

    override func layout() {
        super.layout()
        // Measuring at a width that was offered but not given leaves the text at that width.
        if abs(textView.frame.width - contentSize.width) > 0.5 {
            textView.setFrameSize(NSSize(width: contentSize.width, height: textView.frame.height))
        }
        refit()
    }

    var lineHeight: CGFloat {
        let font = textView.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        return ceil(textView.layoutManager?.defaultLineHeight(for: font) ?? font.pointSize * 1.2)
    }

    /// The height the box wants when it is `width` wide.
    ///
    /// SwiftUI asks at several widths on every pass, and wrapping the whole message again for
    /// each would make a keystroke cost more the longer the message is. Only the width the
    /// text is laid out at is measured exactly. Any other is answered from the start of the
    /// message, as much of it as could fill the box; once the box is given that width,
    /// `layout` measures it exactly and asks to be measured again if the answer was off.
    func height(atWidth width: CGFloat) -> CGFloat {
        if abs(textView.frame.width - width) <= 0.5 {
            refit()
            return fittedHeight
        }
        // Already full at the width it has: it is full at any narrower one.
        if width < textView.frame.width {
            refit()
            if fittedHeight >= clamped(.greatestFiniteMagnitude) { return fittedHeight }
        }
        let font = textView.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let text = textView.string as NSString
        let enough = max(1, maxLines) * max(64, Int(width / 3))
        let sample = text.length > enough ? text.substring(to: enough) as NSString : text
        var used = sample.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading],
                                       attributes: [.font: font]).height
        if sample.hasSuffix("\n") { used += lineHeight }
        return clamped(used)
    }

    private func clamped(_ used: CGFloat) -> CGFloat {
        let line = textView.layoutManager?.defaultLineHeight(for: textView.font ?? .systemFont(ofSize: NSFont.systemFontSize)) ?? lineHeight
        return ceil(min(max(used, line), line * CGFloat(max(1, maxLines))))
    }

    /// The height of the text at the current width, kept within the line limits. Says so
    /// when it changes, so the box is measured again.
    func refit() {
        guard let manager = textView.layoutManager, let container = textView.textContainer else { return }
        manager.ensureLayout(for: container)
        let height = clamped(manager.usedRect(for: container).height)
        guard abs(height - fittedHeight) > 0.5 else { return }
        fittedHeight = height
        invalidateIntrinsicContentSize()
    }
}

/// The text view of a message box: plain text only, with a placeholder, and Space reported
/// to dictation.
final class MessageTextView: NSTextView {
    var placeholder = "" {
        didSet { if placeholder != oldValue, string.isEmpty { needsDisplay = true } }
    }
    var placeholderColor = NSColor.placeholderTextColor
    var dictationKeys: DictationKeys?
    private var wantsCursor = false

    init() {
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        let manager = NSLayoutManager()
        manager.addTextContainer(container)
        let storage = NSTextStorage()
        storage.addLayoutManager(manager)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = true
        isHorizontallyResizable = false
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        font = .systemFont(ofSize: NSFont.systemFontSize)
        // What is typed here is sent to a terminal as written.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Dropped files go to the view around the box, which checks their names before adding them.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    /// Replaces the whole text from outside (sent and cleared, a dropped file, dictation).
    /// Undo steps recorded against the old text would be applied to the wrong characters,
    /// so the history starts again.
    func replaceAll(with text: String) {
        string = text
        undoManager?.removeAllActions()
    }

    /// Puts the cursor here, now or as soon as the view is in a window.
    func takeCursor() {
        wantsCursor = true
        DispatchQueue.main.async { [weak self] in
            guard let self, wantsCursor, let window else { return }
            wantsCursor = false
            window.makeFirstResponder(self)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsCursor, window != nil { takeCursor() }
    }

    override func didChangeText() {
        super.didChangeText()
        // The placeholder comes and goes with the first character.
        if (string as NSString).length <= 1 { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? .systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: placeholderColor,
            .paragraphStyle: style,
        ]
        let origin = textContainerOrigin
        let line = layoutManager?.defaultLineHeight(for: font ?? .systemFont(ofSize: NSFont.systemFontSize)) ?? bounds.height
        (placeholder as NSString).draw(with: NSRect(x: origin.x, y: origin.y, width: bounds.width - origin.x, height: line),
                                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    private static let space: UInt16 = 49

    private func chord(_ event: NSEvent) -> Bool {
        !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    override func keyDown(with event: NSEvent) {
        // Space while composing (choosing a candidate, say) belongs to the input method.
        if event.keyCode == Self.space, !hasMarkedText(), let keys = dictationKeys,
           keys.space(event.isARepeat ? .repeating : .down, chord(event)) { return }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == Self.space, let keys = dictationKeys, keys.space(.up, chord(event)) { return }
        super.keyUp(with: event)
    }
}

/// Where a message box reports the keys dictation listens for: Space held down to talk, and
/// Return to stop.
struct DictationKeys {
    enum Phase { case down, repeating, up }
    /// A Space key event and whether a modifier was held with it. True when dictation took it.
    var space: (Phase, Bool) -> Bool
    /// Stops listening if this box was. False when it was not.
    var finish: () -> Bool
}

private struct DictationKeysKey: EnvironmentKey {
    static let defaultValue: DictationKeys? = nil
}

extension EnvironmentValues {
    var dictationKeys: DictationKeys? {
        get { self[DictationKeysKey.self] }
        set { self[DictationKeysKey.self] = newValue }
    }
}
