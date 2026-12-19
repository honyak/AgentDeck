import SwiftUI
import AppKit
import AVFoundation
import Speech

/// Dictation into any prompt field: the New Session tasks, the Activity and Deck composers,
/// and the Deck's All Hands order. Speech is recognised on this Mac only
/// (`requiresOnDeviceRecognition`), so nothing is sent to Apple or anyone else and it costs
/// nothing. If this Mac cannot recognise the current language offline, voice says so and
/// does not fall back to Apple's servers.
///
/// One field listens at a time. Words are added after whatever the field held when listening
/// began, and are revised as the recogniser firms them up. Sending, closing the field, or
/// changing it by hand (typing, dropping a file) stops listening, so nothing typed is lost.
@MainActor @Observable
final class VoiceInput {
    static let shared = VoiceInput()

    /// The field that is listening (or waiting for permission to), if any.
    private(set) var activeKey: String?
    /// A problem for the field whose button was pressed. Its microphone turns into a crossed-out
    /// one with the message as its tooltip: nothing is drawn over the window or takes the keyboard.
    var problem: (key: String, message: String)?
    /// Where the text cursor of the listening field is, in that field's own coordinates
    /// (top left origin), while listening. The sound bar is drawn there in its place.
    private(set) var caret: CGRect?
    /// How loud the microphone is, from 0 to 1, while listening. Only the sound bar reads it.
    private(set) var level: Double = 0

    /// One press of the button, from asking for permission until the last result is in.
    private struct Run {
        let id: Int
        let key: String
        let field: Binding<String>
        /// The field up to the text cursor before the current recognition pass; a pause can
        /// start a new pass. What is heard goes in here, before `after`.
        var base: String
        /// The field after the text cursor (or the selection, which speech replaces).
        let after: String
        /// What this run last put in the field, to notice the field being changed by hand.
        var written: String
        /// Recognition passes begun; after the first, a pass ending in silence is not an error.
        var passes = 0
        /// What this pass has heard, across the phrases the recogniser starts after pauses.
        var spoken = SpokenText()
    }

    @ObservationIgnored private var run: Run?
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var feed = AudioFeed()
    /// The macOS 26 transcriber's session, when it is the one listening.
    @ObservationIgnored private var modern: AnyObject?
    @ObservationIgnored private var deviceObserver: NSObjectProtocol?
    /// The listening field's text editor, to put the cursor after each word and find it on
    /// screen; and its own cursor colour, hidden while the sound bar stands in for it.
    @ObservationIgnored private weak var editor: NSTextView?
    /// The view the sound bar is placed in: the text field, or a message box's scroll view.
    @ObservationIgnored private weak var editorHost: NSView?
    @ObservationIgnored private var editorCursorColor: NSColor?
    /// Bumped on every start and stop, so a late result or permission answer from an old run
    /// is dropped.
    @ObservationIgnored private var generation = 0

    private init() {}

    /// Where the usage strings are looked up. Tests replace it so they never reach a
    /// permission prompt: Xcode's test runner carries these strings itself.
    static var bundleInfo: () -> [String: Any] = { Bundle.main.infoDictionary ?? [:] }

    func isListening(_ key: String) -> Bool { activeKey == key }

    /// Starts listening into a field, or stops if that field is already listening. Takes
    /// effect at once, even while macOS is still asking for permission. Speech goes in at the
    /// text cursor, replacing any selection; with the field not being edited, at its end.
    /// `selection` is where the cursor was, when the caller knows better than the editor now.
    /// `current` is the field's text when the caller has just set it: a binding read straight
    /// after a write can still return the old value.
    func toggle(key: String, field: Binding<String>, current: String? = nil, selection: NSRange? = nil,
                editor knownEditor: NSTextView? = nil) {
        if activeKey == key { finish(); return }
        cancel()
        problem = nil
        generation += 1
        let id = generation
        let text = current ?? field.wrappedValue
        // Only the field's own editor, and only while that field is being edited.
        let editor = knownEditor
        let length = (text as NSString).length
        var range = selection ?? editor?.selectedRange() ?? NSRange(location: length, length: 0)
        if NSMaxRange(range) > length { range = NSRange(location: length, length: 0) }
        let ns = text as NSString
        let before = ns.substring(to: range.location)
        let after = ns.substring(from: NSMaxRange(range))
        run = Run(id: id, key: key, field: field, base: before, after: after, written: text)
        activeKey = key
        self.editor = editor
        editorHost = (editor?.delegate as? NSTextField) ?? editor?.enclosingScrollView
        if let editor {
            editorCursorColor = editor.insertionPointColor
            editor.insertionPointColor = .clear
        }
        placeCursor(at: (before as NSString).length, expecting: text)
        #if DEBUG
        if Self.skipMicrophoneForTesting { return }
        #endif
        Task { await start(id) }
    }

    #if DEBUG
    /// Tests and the key-handling probe drive a run without the microphone or permissions.
    static var skipMicrophoneForTesting = false
    func heardForTesting(_ text: String, final: Bool = false) {
        heard(generation, text: text, span: nil, final: final, error: nil)
    }
    #endif


    /// Once the editor shows `expected`, puts its cursor at `location` and the sound bar there.
    private func placeCursor(at location: Int, expecting expected: String) {
        let id = generation
        // The field's new text reaches the editor on the next pass of the run loop.
        DispatchQueue.main.async { [self] in
            guard id == generation, activeKey != nil else { return }
            // Focus moved to another field: AppKit shares one editor per window, so it is not
            // ours to hide any more. Words still go into the listening field.
            // A message box may not have been handed the new text yet; it is the same text
            // either way, so show it now and the cursor can go after the words.
            if let box = editor as? MessageTextView, let host = editorHost as? MessageScrollView,
               Self.isEditing(box, in: host), box.string != expected {
                box.replaceAll(with: expected)
                host.refit()
            }
            guard let editor, let host = editorHost, Self.isEditing(editor, in: host),
                  editor.string == expected, let window = editor.window else {
                releaseEditor()
                return
            }
            let at = min(location, (editor.string as NSString).length)
            editor.setSelectedRange(NSRange(location: at, length: 0))
            // A long message scrolls: keep the words being heard in view.
            editor.scrollRangeToVisible(NSRange(location: at, length: 0))
            let onScreen = editor.firstRect(forCharacterRange: NSRange(location: at, length: 0), actualRange: nil)
            var rect = host.convert(window.convertFromScreen(onScreen), from: nil)
            if !host.isFlipped { rect.origin.y = host.bounds.height - rect.maxY }
            caret = rect.height > 0 ? rect : nil
        }
    }

    /// Whether `editor` is still typing into `host`. A text field borrows the window's shared
    /// editor only while it is edited; a message box has its own, and is edited while it has
    /// the cursor.
    private static func isEditing(_ editor: NSTextView, in host: NSView) -> Bool {
        if let field = host as? NSTextField { return field.currentEditor() === editor }
        return editor.enclosingScrollView === host && editor.window?.firstResponder === editor
    }

    /// Stops the field `key` at once, if it is listening or finishing. What was already
    /// heard stays in the field. Used before sending and when a field goes away.
    func stop(_ key: String) {
        if run?.key == key { cancel() }
    }

    /// Stops whatever is listening, at once.
    func stop() { cancel() }

    /// Starts listening into a field unless it already is. Used by holding Space.
    func listen(key: String, field: Binding<String>, current: String? = nil, selection: NSRange? = nil, editor: NSTextView? = nil) {
        if activeKey != key { toggle(key: key, field: field, current: current, selection: selection, editor: editor) }
    }

    /// Stops listening in `key` and lets the last words come in. False if it was not listening.
    @discardableResult
    func finish(_ key: String) -> Bool {
        guard activeKey == key else { return false }
        finish()
        return true
    }

    /// Shows `key` as listening at `level` without a microphone, for `--render-chat --voice`,
    /// with the sound bar at `caret` if given.
    func showForRender(key: String, level: Double, caret: CGRect? = nil) {
        activeKey = key
        self.level = level
        self.caret = caret
    }

    /// The field's text with what was heard added after it, separated by one space.
    nonisolated static func compose(base: String, spoken: String) -> String {
        let spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return base }
        guard let last = base.last, !last.isWhitespace else { return base + spoken }
        return base + " " + spoken
    }

    /// What was heard, put between the text before the cursor and the text after it.
    nonisolated static func insert(_ spoken: String, before: String, after: String) -> (text: String, cursor: Int) {
        var spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        // The recogniser capitalises what it hears; mid-sentence, the first word is not.
        // A new line counts as the start of a sentence too.
        let lastMark = before.last { !$0.isWhitespace || $0.isNewline }
        if let lastMark, !".?!".contains(lastMark), !lastMark.isNewline {
            let word = spoken.prefix { !$0.isWhitespace && !$0.isPunctuation }
            if word != "I", !word.hasPrefix("I'"), word.dropFirst().allSatisfy({ !$0.isUppercase }) {
                spoken = spoken.prefix(1).lowercased() + spoken.dropFirst()
            }
        }
        let head = compose(base: before, spoken: spoken)
        guard !after.isEmpty, head != before else { return (head + after, (head as NSString).length) }
        let joins = after.first.map { $0.isWhitespace || ".,;:!?)".contains($0) } ?? true
        let text = head + (joins ? "" : " ") + after
        return (text, (head as NSString).length)
    }

    // MARK: - Running

    private func start(_ id: Int) async {
        // A bare debug binary has no Info.plist, and macOS ends a process that asks for the
        // microphone without saying why.
        let info = Self.bundleInfo()
        guard info["NSMicrophoneUsageDescription"] != nil, info["NSSpeechRecognitionUsageDescription"] != nil else {
            return fail(id, "Voice needs the built app (./build.sh); a bare binary cannot ask for the microphone.")
        }
        // macOS asks once per app for each. The prompts take the keyboard, so a held Space is
        // let go elsewhere and a click's moment has passed: after asking, voice only says it is
        // ready, and the next hold or click starts listening.
        guard let key = run?.key else { return }
        let asking = SFSpeechRecognizer.authorizationStatus() == .notDetermined
            || AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        let speech = await Self.speechAllowed()
        let microphone = speech ? await AVCaptureDevice.requestAccess(for: .audio) : false
        guard speech else {
            return notice(id, key, "Speech Recognition is off for AgentDeck. Turn it on in System Settings › Privacy & Security › Speech Recognition.")
        }
        guard microphone else {
            return notice(id, key, "The microphone is off for AgentDeck. Turn it on in System Settings › Privacy & Security › Microphone.")
        }
        if asking {
            // Nothing to say: the next hold or click listens.
            if id == generation { cancel() }
            return
        }
        guard id == generation else { return }
        // macOS 26's transcriber writes words as said (Dictation's recogniser turns some, like
        // "spacebar", into commands) and keeps going through pauses. Its English model comes
        // from Apple once, through macOS; speech itself never leaves the Mac.
        var session: AnyObject?
        if #available(macOS 26.0, *), Self.useModernTranscriber {
            session = await ModernTranscription.start(locale: .current)
            guard id == generation else {
                (session as? ModernTranscription)?.cancel()
                return
            }
        }
        var recognizer: SFSpeechRecognizer?
        if session == nil {
            guard let older = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(), older.isAvailable else {
                return fail(id, "Speech recognition is not available for your language right now.")
            }
            guard older.supportsOnDeviceRecognition else {
                let language = older.locale.localizedString(forIdentifier: older.locale.identifier) ?? "your language"
                return fail(id, "This Mac cannot recognise \(language) offline. Turn on Dictation in System Settings › Keyboard to download it. AgentDeck does not send your voice to Apple's servers.")
            }
            recognizer = older
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            if #available(macOS 26.0, *) { (session as? ModernTranscription)?.cancel() }
            return fail(id, "No microphone was found.")
        }
        let feed = AudioFeed { level in
            Task { @MainActor in VoiceInput.shared.heardLevel(level, run: id) }
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: feed.tap())
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            if #available(macOS 26.0, *) { (session as? ModernTranscription)?.cancel() }
            return fail(id, "Could not start the microphone: \(error.localizedDescription)")
        }
        self.recognizer = recognizer
        self.engine = engine
        self.feed = feed
        // A headset connecting or a microphone unplugged stops the engine by itself.
        deviceObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            Task { @MainActor in VoiceInput.shared.deviceChanged(id) }
        }
        if #available(macOS 26.0, *), let session = session as? ModernTranscription {
            guard let sink = session.sink(from: format) else {
                session.cancel()
                return fail(id, "Could not read this microphone's audio for speech. Try another microphone.")
            }
            modern = session
            feed.swap(to: sink, end: nil)
            session.listen { text, done, error in
                VoiceInput.shared.heardModern(id, text: text, done: done, error: error)
            }
        } else {
            beginPass(id)
        }
    }

    /// The macOS 26 transcriber can be turned off with `defaults write local.agentdeck
    /// voiceUsesDictationRecogniser -bool true`, to compare the two.
    static var useModernTranscriber: Bool {
        !UserDefaults.standard.bool(forKey: "voiceUsesDictationRecogniser")
    }

    /// Everything the macOS 26 transcriber has heard this run, settled and still forming.
    private func heardModern(_ id: Int, text: String, done: Bool, error: String?) {
        guard id == generation, var run else { return }
        if run.field.wrappedValue != run.written { return cancel() }
        let (value, cursor) = Self.insert(text, before: run.base, after: run.after)
        run.written = value
        self.run = run
        if value != run.field.wrappedValue { run.field.wrappedValue = value }
        placeCursor(at: cursor, expecting: value)
        if let error, activeKey != nil { show(run.key, "Stopped listening: \(error)") }
        if done || error != nil { cancel() }
    }

    private func modernFinish() {
        if #available(macOS 26.0, *) { (modern as? ModernTranscription)?.finish() }
    }

    private func modernCancel() {
        if #available(macOS 26.0, *) { (modern as? ModernTranscription)?.cancel() }
        modern = nil
    }

    /// Starts a recognition pass on the running microphone. The recogniser can end a pass
    /// after a pause; listening then carries on with a new pass after what was heard.
    private func beginPass(_ id: Int) {
        guard id == generation, let recognizer else { return }
        run?.passes += 1
        run?.spoken = SpokenText()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        // "Spacebar" is one of Apple's spoken commands and comes out as a space; naming it as
        // an expected phrase keeps the word some of the time.
        request.contextualStrings = ["spacebar", "space bar"]
        feed.swap(to: request)
        task = recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            // Words get their times only once their phrase is settled.
            let segments = result?.bestTranscription.segments ?? []
            let settled = segments.contains { $0.timestamp > 0 || $0.duration > 0 }
            let span = settled ? SpokenText.Span(start: segments.first?.timestamp ?? 0,
                                                 end: segments.map { $0.timestamp + $0.duration }.max() ?? 0) : nil
            let final = result?.isFinal ?? false
            let message = error?.localizedDescription
            Task { @MainActor in
                VoiceInput.shared.heard(id, text: text, span: span, final: final, error: message)
            }
        }
    }

    private func heardLevel(_ new: Double, run id: Int) {
        guard id == generation, activeKey != nil else { return }
        // Rise at once, fall a little more gently, like a meter.
        level = new > level ? new : level * 0.6 + new * 0.4
    }

    private func heard(_ id: Int, text: String?, span: SpokenText.Span?, final: Bool, error: String?) {
        guard id == generation, var run else { return }
        // Typed into, or a file dropped on it: the field is the user's again.
        if run.field.wrappedValue != run.written { return cancel() }
        if let text {
            let (value, cursor) = Self.insert(run.spoken.heard(text, span: span), before: run.base, after: run.after)
            run.written = value
            self.run = run
            if value != run.field.wrappedValue { run.field.wrappedValue = value }
            placeCursor(at: cursor, expecting: value)
        }
        let finishing = activeKey == nil
        if let error {
            // A later pass that hears nothing after a pause simply ends listening.
            if !finishing, run.passes == 1 { show(run.key, "Stopped listening: \(error)") }
            return cancel()
        }
        guard final else { return }
        if finishing { return cancel() }
        // The next pass carries on after what was heard, still before the text after the cursor.
        let written = run.written as NSString
        self.run?.base = written.substring(to: written.length - (run.after as NSString).length)
        task = nil
        beginPass(id)
    }

    /// Stops the microphone but lets the last words come in, as when the button is clicked again.
    private func finish() {
        // Still asking for permission or starting the microphone: nothing to wait for.
        guard let id = run?.id, task != nil || modern != nil else { return cancel() }
        activeKey = nil
        level = 0
        releaseEditor()
        stopMicrophone()
        feed.swap(to: nil, end: nil)
        task?.finish()
        modernFinish()
        // The final result normally arrives within a second, or a few after a long dictation;
        // do not wait on it for ever.
        Task {
            try? await Task.sleep(for: .seconds(6))
            if id == generation { cancel() }
        }
    }

    private func deviceChanged(_ id: Int) {
        guard id == generation, let key = run?.key else { return }
        let listening = activeKey != nil
        cancel()
        if listening { show(key, "The microphone changed, so listening stopped. Hold Space or click to carry on.") }
    }

    /// Ends this run if it is still current, and shows `message` by the field that started it,
    /// even if the run was ended meanwhile (the prompts above can end it).
    private func notice(_ id: Int, _ key: String, _ message: String) {
        if id == generation { cancel() }
        show(key, message)
    }

    private func fail(_ id: Int, _ message: String) {
        guard id == generation, let key = run?.key else { return }
        cancel()
        show(key, message)
    }

    /// Marks the field's microphone with a problem; its tooltip says what. Cleared by the next press.
    private func show(_ key: String, _ message: String) {
        problem = (key, message)
    }

    /// Gives the editor its own cursor back, and stops drawing the sound bar in its place.
    private func releaseEditor() {
        if let editor, let editorCursorColor { editor.insertionPointColor = editorCursorColor }
        editor = nil
        editorHost = nil
        editorCursorColor = nil
        caret = nil
    }

    private func stopMicrophone() {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        deviceObserver = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    private func cancel() {
        generation += 1
        stopMicrophone()
        feed.swap(to: nil, end: nil)
        task?.cancel()
        task = nil
        modernCancel()
        recognizer = nil
        run = nil
        activeKey = nil
        level = 0
        releaseEditor()
    }

    private nonisolated static func speechAllowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { done in
                SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }
}

/// Everything said in one recognition pass. After a pause, the on-device recogniser settles
/// the phrase (its words get times) and starts the next one from nothing, with no sign but
/// that: its partial results then hold only the new phrase. Seen on macOS 26.7 with
/// `requiresOnDeviceRecognition`. Settled phrases are kept here so a pause loses nothing.
struct SpokenText {
    /// When a settled phrase's words were said, in seconds from the start of the pass.
    struct Span: Equatable { var start: Double; var end: Double }

    private var earlier = ""
    private var current = ""
    private var currentSpan: Span?
    private var earlierEndsSentence = false

    /// Takes one result, with its words' times if the phrase is settled, and returns the
    /// whole of what was said so far.
    mutating func heard(_ text: String, span: Span?) -> String {
        if let last = currentSpan, !current.isEmpty, !text.hasPrefix(current) {
            // After a settled phrase: unsettled words are a new phrase, and settled ones are
            // too if they were said after it ended. Otherwise it is a revision of the same one.
            let later = span.map { $0.start >= last.end - 0.05 } ?? true
            if later {
                earlier = Self.join(earlier, current, sentence: earlierEndsSentence)
                earlierEndsSentence = Self.isSentence(current)
            }
        }
        current = text
        currentSpan = span
        return Self.join(earlier, current, sentence: earlierEndsSentence)
    }

    /// A pause after a few words most likely ended a sentence; after a word or two, the
    /// speaker was more likely looking for the next word.
    static func isSentence(_ phrase: String) -> Bool {
        phrase.split(whereSeparator: \.isWhitespace).count >= 3
    }

    /// The recogniser capitalises the start of every phrase. After a sentence with no
    /// closing mark, add a full stop; otherwise carry on in lower case (but keep "I").
    static func join(_ first: String, _ second: String, sentence: Bool = true) -> String {
        let first = first.trimmingCharacters(in: .whitespaces)
        var second = second.trimmingCharacters(in: .whitespaces)
        guard !first.isEmpty else { return second }
        guard !second.isEmpty else { return first }
        if let last = first.last, ".?!".contains(last) { return first + " " + second }
        if sentence { return first + ". " + second }
        let word = second.prefix { !$0.isWhitespace && !$0.isPunctuation }
        if word != "I", !word.hasPrefix("I'"), word.dropFirst().allSatisfy({ !$0.isUppercase }) {
            second = second.prefix(1).lowercased() + second.dropFirst()
        }
        return first + " " + second
    }
}

/// The macOS 26 transcriber (`SpeechAnalyzer` with `SpeechTranscriber`), on this Mac only.
/// Results come as settled text plus text still forming; together they are all that was said.
@available(macOS 26.0, *)
@MainActor
final class ModernTranscription {
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let format: AVAudioFormat
    private var results: Task<Void, Never>?

    private init(transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer,
                 input: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat) {
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.input = input
        self.format = format
    }

    /// Ready to take audio, or nil if this language has no on-device model (the older
    /// recogniser is used then, and macOS fetches the model for next time).
    static func start(locale: Locale) async -> ModernTranscription? {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        // fastResults: first words in about 1.2 s instead of 4.3 s on the same clips, with the
        // same settled text; later context still revises them.
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        // Not on this Mac yet: macOS fetches it in the background, and this time the older
        // recogniser listens instead of a silent wait.
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            if let install = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                Task.detached { try? await install.downloadAndInstall() }
            }
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            return nil
        }
        return ModernTranscription(transcriber: transcriber, analyzer: analyzer, input: input, format: format)
    }

    /// Reports the whole text after every result; `done` once the last one is in.
    func listen(_ heard: @escaping @MainActor (_ text: String, _ done: Bool, _ error: String?) -> Void) {
        let transcriber = transcriber
        results = Task { @MainActor in
            var settled = ""
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        settled = Self.tidy(settled) + (settled.isEmpty ? "" : " ") + Self.tidy(text)
                        heard(Self.tidy(settled), false, nil)
                    } else {
                        heard(Self.tidy(settled + text), false, nil)
                    }
                }
                heard(Self.tidy(settled), true, nil)
            } catch is CancellationError {
            } catch {
                heard(Self.tidy(settled), true, error.localizedDescription)
            }
        }
    }

    /// Converts microphone buffers to the transcriber's format and passes them on.
    func sink(from microphone: AVAudioFormat) -> ((AVAudioPCMBuffer) -> Void)? {
        Self.converter(from: microphone, to: format, into: input)
    }

    /// Built outside the main actor: it runs on the audio thread.
    private nonisolated static func converter(from source: AVAudioFormat, to target: AVAudioFormat,
                                              into input: AsyncStream<AnalyzerInput>.Continuation) -> ((AVAudioPCMBuffer) -> Void)? {
        guard let converter = AVAudioConverter(from: source, to: target) else { return nil }
        return { buffer in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / source.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var given = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
        }
    }

    /// No more audio: the last words are settled and `listen` reports done.
    func finish() {
        input.finish()
        let analyzer = analyzer
        Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
    }

    func cancel() {
        input.finish()
        results?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }

    private static func tidy(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Hands microphone buffers, which arrive on an audio thread, to whatever is transcribing.
private final class AudioFeed: @unchecked Sendable {
    typealias Sink = (AVAudioPCMBuffer) -> Void
    private let lock = NSLock()
    private var sink: Sink?
    private var end: (() -> Void)?
    private let onLevel: @Sendable (Double) -> Void

    init(onLevel: @escaping @Sendable (Double) -> Void = { _ in }) {
        self.onLevel = onLevel
    }

    /// Ends the current pass's audio and sends further buffers to `sink`. Under the same lock
    /// as the tap, so no buffer reaches a pass after its audio has ended.
    func swap(to sink: Sink?, end: (() -> Void)? = nil) {
        lock.withLock {
            self.end?()
            self.sink = sink
            self.end = end
        }
    }

    /// For the older recogniser: one request per pass.
    func swap(to request: SFSpeechAudioBufferRecognitionRequest?) {
        guard let request else { return swap(to: nil, end: nil) }
        swap(to: { request.append($0) }, end: { request.endAudio() })
    }

    /// Built outside the main actor, so the block carries no main-thread assumption.
    nonisolated func tap() -> AVAudioNodeTapBlock {
        { [self] buffer, _ in
            lock.withLock { sink?(buffer) }
            onLevel(Self.level(of: buffer))
        }
    }

    /// Loudness of a buffer from 0 (below -50 dB) to 1 (-10 dB and up).
    static func level(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let decibels = 20 * log10(max(sqrt(sum / Float(count)), 1e-6))
        return Double(min(max((decibels + 50) / 40, 0), 1))
    }
}

/// Dictation for a prompt field: a microphone at the field's end, and Space held down to talk.
/// While listening the microphone becomes a sound bar that rises and falls with your voice.
/// Return, letting go of Space, or clicking the bar stops listening and keeps the text.
struct Dictation: ViewModifier {
    let key: String
    @Binding var text: String
    var tint: Color = .secondary
    /// Space is held past the key-repeat delay and this field is listening for it.
    @State private var holding = false
    /// The field and its cursor as they were when Space went down, to undo the space it typed
    /// (wherever the cursor was, and whatever it replaced) once the press turns out to be a hold.
    @State private var beforeSpace: (text: String, selection: NSRange?, editor: NSTextView?)?
    /// Finds this field's own AppKit text field, so its editor is never confused with another's.
    @State private var locator = FieldLocator()

    private var voice: VoiceInput { .shared }

    func body(content: Content) -> some View {
        // The microphone stays on the last line as a message grows.
        HStack(alignment: .bottom, spacing: 6) {
            content
                // A message box has the keyboard to itself and reports these keys here.
                .environment(\.dictationKeys, DictationKeys(space: space, finish: { voice.finish(key) }))
                .background(FieldLocator.Marker(locator: locator))
                .onKeyPress(.space, phases: [.down, .repeat, .up]) { press in
                    let chord = !press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty
                    let phase: DictationKeys.Phase? = switch press.phase {
                    case .down: .down
                    case .repeat: .repeating
                    case .up: .up
                    default: nil
                    }
                    guard let phase else { return .ignored }
                    return space(phase, chord: chord) ? .handled : .ignored
                }
                .onKeyPress(.return) { voice.finish(key) ? .handled : .ignored }
                // The sound bar stands in for the text cursor while listening.
                .overlay(alignment: .topLeading) {
                    if voice.isListening(key), let caret = voice.caret {
                        // A little clear of the last letter, centred on the line.
                        VoiceSoundBar(lineHeight: caret.height)
                            .offset(x: caret.minX + 2, y: caret.minY - caret.height * 0.1)
                            .allowsHitTesting(false)
                    }
                }
            VoiceButton(key: key, text: $text, tint: tint, locator: locator)
        }
        // Stopped some other way (sent, clicked, cancelled): the hold is over too.
        .onChange(of: voice.activeKey) { _, active in
            if active != key { holding = false }
        }
        // The key-up goes elsewhere once AgentDeck is not in front (a permission prompt,
        // Command-Tab), so a hold ends there rather than leaving the microphone on.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            guard holding else { return }
            holding = false
            voice.finish(key)
        }
    }

    /// A tap types a space as usual. Held until the keyboard repeats, it takes back that
    /// space and listens until Space is let go. True when the key was taken.
    private func space(_ phase: DictationKeys.Phase, chord: Bool) -> Bool {
        // Caps Lock and the like do not count; Command, Option, Control and Shift do.
        guard !chord || holding else { return false }
        switch phase {
        case .down:
            // A hold that ended without its key-up reaching here is not still going.
            if holding, !voice.isListening(key) { holding = false }
            if holding { return true }
            let editor = locator.editor
            beforeSpace = (text, editor?.selectedRange(), editor)
            return false
        case .repeating:
            if !holding {
                holding = true
                let restored = beforeSpace?.text ?? text
                if text != restored { text = restored }
                let selection = beforeSpace?.selection
                let editor = beforeSpace?.editor
                beforeSpace = nil
                voice.listen(key: key, field: $text, current: restored, selection: selection, editor: editor)
            }
            return true
        case .up:
            beforeSpace = nil
            guard holding else { return false }
            holding = false
            voice.finish(key)
            return true
        }
    }
}

extension View {
    func dictation(key: String, text: Binding<String>, tint: Color = .secondary) -> some View {
        modifier(Dictation(key: key, text: text, tint: tint))
    }
}

/// Finds the AppKit text field or message box behind a SwiftUI one: a marker view drawn
/// behind the field knows where it is in the window, and the text input there is the one.
/// Its editor is returned only while that field is being edited.
@MainActor
final class FieldLocator {
    fileprivate weak var marker: NSView?

    var editor: NSTextView? {
        guard let marker, let window = marker.window, let root = window.contentView else { return nil }
        let frame = marker.convert(marker.bounds, to: nil)
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        switch Self.textInput(in: root, at: centre) {
        case let field as NSTextField: return field.currentEditor() as? NSTextView
        case let box as MessageTextView: return window.firstResponder === box ? box : nil
        default: return nil
        }
    }

    private static func textInput(in view: NSView, at point: CGPoint) -> NSView? {
        if let field = view as? NSTextField, field.isEditable,
           field.convert(field.bounds, to: nil).contains(point) { return field }
        if let box = view as? MessageTextView, box.isEditable,
           box.convert(box.visibleRect, to: nil).contains(point) { return box }
        for sub in view.subviews.reversed() where !sub.isHidden {
            if let found = textInput(in: sub, at: point) { return found }
        }
        return nil
    }

    struct Marker: NSViewRepresentable {
        let locator: FieldLocator
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            locator.marker = view
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { locator.marker = view }
    }
}

/// The microphone at the end of a prompt field, or the sound bar while it listens.
struct VoiceButton: View {
    let key: String
    @Binding var text: String
    var tint: Color = .secondary
    var locator: FieldLocator?

    private var voice: VoiceInput { .shared }

    var body: some View {
        let listening = voice.isListening(key)
        Button { voice.toggle(key: key, field: $text, editor: locator?.editor) } label: {
            Group {
                if listening, voice.caret != nil {
                    // The bar is at the text cursor; here, a way to stop.
                    Image(systemName: "mic.fill").font(.system(size: 14)).foregroundStyle(Color.accentColor)
                } else if listening {
                    // Not editing the field (no cursor to stand in for): the bar shows here.
                    VoiceSoundBar(lineHeight: 16)
                } else if voice.problem?.key == key {
                    Image(systemName: "mic.slash").font(.system(size: 14)).foregroundStyle(Palette.orange)
                } else {
                    Image(systemName: "mic").font(.system(size: 14)).foregroundStyle(tint)
                }
            }
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(listening ? "Listening. Let go of Space, press Return or click to stop; what you said stays in the field."
              : voice.problem?.key == key ? voice.problem!.message
              : "Dictate: click, or hold Space. Recognised on this Mac only; nothing is sent anywhere.")
        .accessibilityLabel(listening ? "Stop dictation" : "Dictate")
        .onChange(of: key) { old, _ in voice.stop(old) }
        .onDisappear { voice.stop(key) }
    }
}

/// A caret-like bar whose height follows the microphone and whose colour drifts round the
/// spectrum. With Reduce Motion the colour holds still; the height still shows you are heard.
struct VoiceSoundBar: View {
    /// The height of a line of text: the bar fills it at full volume, like a tall cursor.
    var lineHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let hue = reduceMotion ? 0.58 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) / 4
            Capsule()
                .fill(Color(hue: hue, saturation: 0.8, brightness: 0.85))
                .frame(width: 3.5, height: lineHeight * (0.5 + 0.7 * VoiceInput.shared.level))
                .animation(.easeOut(duration: 0.08), value: VoiceInput.shared.level)
        }
        .frame(width: 4, height: lineHeight * 1.2)
    }
}
