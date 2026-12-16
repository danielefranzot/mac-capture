import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Observation
import ScreenCaptureKit

enum CaptureSource: CaseIterable, Identifiable {
    case display, window, area

    var id: Self { self }

    var title: String {
        switch self {
        case .display: "Schermo"
        case .window: "Finestra"
        case .area: "Area"
        }
    }

    var symbol: String {
        switch self {
        case .display: "display"
        case .window: "macwindow"
        case .area: "crop"
        }
    }

    var instruction: String {
        switch self {
        case .display: "Acquisisci per intero uno schermo collegato."
        case .window: "Scegli una singola finestra da acquisire."
        case .area: "Trascina per delimitare l’area da acquisire."
        }
    }
}

enum CaptureKind {
    case screenshot, video
}

@MainActor
@Observable
final class CaptureController: NSObject {
    enum Phase: Equatable {
        case idle, choosingDestination, choosing, choosingArea, takingScreenshot, starting, recording, pausing, paused, stopping
        case choosingSaveLocation, saving
    }

    private struct Request {
        let kind: CaptureKind
        let showsCursor: Bool
        let includesAudio: Bool
    }

    private struct Segment {
        let output: SCRecordingOutput
        let file: URL
    }

    private final class Recording {
        let stream: SCStream
        var segment: Segment?
        var completedSegments: [URL] = []

        init(stream: SCStream) { self.stream = stream }
    }

    var source: CaptureSource = .display {
        didSet { refreshAreaAccess() }
    }
    private(set) var needsAreaAccess = false

    func refreshAreaAccess() {
        guard phase == .idle else { return }
        needsAreaAccess = source == .area && !CGPreflightScreenCaptureAccess()
    }

    func openAreaAccessSettings() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    var showsCursor = false
    var includesAudio = false
    private(set) var phase: Phase = .idle
    private(set) var lastSavedURL: URL?
    private(set) var destination = CaptureDestination.restore()
    private var pendingFile: CaptureFile?
    private var recordedSeconds: Double = 0
    private var startedAt: ContinuousClock.Instant?

    @ObservationIgnored private var request: Request?
    @ObservationIgnored private var areaSelection: AreaSelection?
    @ObservationIgnored private var recordingBorder: RecordingBorder?
    @ObservationIgnored private var pickerIsActive = false
    @ObservationIgnored weak var controlWindow: NSWindow?
    @ObservationIgnored private weak var activeFilePanel: NSSavePanel?
    @ObservationIgnored private weak var hiddenControlWindow: NSWindow?
    @ObservationIgnored private var recording: Recording?
    @ObservationIgnored private var recordingTimeout: Task<Void, Never>?
    @ObservationIgnored private var recordingPanel: RecordingPanel?
    @ObservationIgnored private var panelScreen: NSScreen?

    var hasPendingFile: Bool { pendingFile != nil }
    var canStartCapture: Bool { phase == .idle && !hasPendingFile }
    var canControlRecording: Bool { phase == .recording || phase == .paused }
    var isPaused: Bool { phase == .paused || phase == .pausing }
    var formattedRecordingTime: String {
        var seconds = recordedSeconds
        if let startedAt {
            let interval = startedAt.duration(to: .now).components
            seconds += Double(interval.seconds) + Double(interval.attoseconds) / 1e18
        }
        let total = Int(seconds)
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    func chooseDestination() {
        guard phase == .idle else { return }
        phase = .choosingDestination
        Task {
            let panel = NSOpenPanel()
            panel.title = "Cartella di destinazione"
            panel.prompt = "Scegli cartella"
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.directoryURL = destination?.url ?? defaultSaveFolder
            if await presentFilePanel(panel) == .OK, let url = panel.url {
                destination = CaptureDestination.select(url)
            }
            phase = .idle
        }
    }

    func clearDestination() {
        guard phase == .idle else { return }
        CaptureDestination.forget()
        destination = nil
    }

    func begin(_ kind: CaptureKind, usePicker: Bool = false) {
        guard canStartCapture else { return }
        if source == .area && kind == .video && !usePicker {
            refreshAreaAccess()
            guard !needsAreaAccess else { return }
        }
        request = Request(kind: kind, showsCursor: showsCursor, includesAudio: includesAudio)
        if source == .area && kind == .video && !usePicker {
            phase = .choosingArea
            Task { await prepareAreaRecording() }
        } else if source == .display, NSScreen.screens.count == 1,
                  let displayID = NSScreen.screens.first?.captureDisplayID, CGPreflightScreenCaptureAccess() {
            phase = .choosing
            Task { await captureOnlyDisplay(displayID) }
        } else {
            presentSourcePicker()
        }
    }

    private func presentSourcePicker() {
        phase = .choosing
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = source == .window ? [.singleWindow] : [.singleDisplay]
        configuration.allowsChangingSelectedContent = false
        if let bundleID = Bundle.main.bundleIdentifier {
            configuration.excludedBundleIDs = [bundleID]
        }
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        pickerIsActive = true
        picker.present(using: source == .window ? .window : .display)
    }

    private func captureOnlyDisplay(_ displayID: CGDirectDisplayID) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let display = content.displays.first(where: { $0.displayID == displayID }) else {
            presentSourcePicker()
            return
        }
        await capture(filter: displayFilter(for: display, in: content))
    }

    private func displayFilter(for display: SCDisplay, in content: SCShareableContent) -> SCContentFilter {
        let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        return SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
    }

    private func prepareAreaRecording() async {
        do {
            // Resolve permission before drawing. The mouse-up handler only needs to crop and start.
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let screens = NSScreen.screens.filter { screen in
                content.displays.contains { $0.displayID == screen.captureDisplayID }
            }
            guard !screens.isEmpty else {
                throw CaptureFailure(message: "Nessuno schermo disponibile per la registrazione.")
            }
            beginAreaSelection(on: screens) { [weak self] selection in
                guard let self, let display = content.displays.first(where: { $0.displayID == selection.displayID }) else {
                    return nil
                }
                return self.displayFilter(for: display, in: content)
            }
        } catch {
            showCaptureError(error)
            reset()
        }
    }

    private func beginAreaSelection(
        on screens: [NSScreen],
        filterForSelection: @escaping (AreaSelection.Selection) -> SCContentFilter?
    ) {
        phase = .choosingArea
        hideControlWindow()
        let overlay = AreaSelection(screens: screens) { [weak self] selection in
            guard let self else { return }
            self.areaSelection = nil
            guard let selection else {
                self.reset()
                return
            }
            guard let filter = filterForSelection(selection),
                  let screen = NSScreen.screens.first(where: { $0.captureDisplayID == selection.displayID }),
                  screen.frame.size == selection.screenSize else {
                self.reset()
                self.showAlert("Schermo cambiato", detail: "Seleziona di nuovo l’area da acquisire.")
                return
            }
            if self.request?.kind == .video {
                self.recordingBorder = RecordingBorder(screen: screen, area: selection.rect)
            }
            Task { await self.capture(filter: filter, area: selection.rect) }
        }
        areaSelection = overlay
        overlay.present()
    }

    private func screen(for filter: SCContentFilter) -> NSScreen? {
        let screens = NSScreen.screens
        if #available(macOS 15.2, *), let displayID = filter.includedDisplays.first?.displayID {
            return screens.first { $0.captureDisplayID == displayID }
        }
        if screens.count == 1 { return screens.first }
        // macOS 15.0 and 15.1 expose the display's bounds through the filter.
        return screens.first { screen in
            guard let displayID = screen.captureDisplayID else { return false }
            return CGDisplayBounds(displayID) == filter.contentRect
        }
    }

    private func capture(filter: SCContentFilter, area: CGRect? = nil) async {
        guard phase == .choosing || phase == .choosingArea, let request else { return }
        let isVideo = request.kind == .video
        phase = isVideo ? .starting : .takingScreenshot

        if area == nil && (isVideo || source == .display) {
            hideControlWindow()
        }
        if source != .window {
            if area == nil || !isVideo { try? await Task.sleep(for: .milliseconds(250)) }
            if isVideo, let screen = screen(for: filter) {
                panelScreen = NSScreen.screens.first { $0.captureDisplayID != screen.captureDisplayID }
            }
        }

        let size = area?.size ?? filter.contentRect.size
        let width = size.width * CGFloat(filter.pointPixelScale)
        let height = size.height * CGFloat(filter.pointPixelScale)
        guard width >= 2, height >= 2 else {
            reset()
            showAlert("Sorgente non disponibile", detail: "Scegli una finestra o uno schermo visibile e riprova.")
            return
        }

        let configuration = SCStreamConfiguration()
        configuration.showsCursor = request.showsCursor
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        if let area { configuration.sourceRect = area }

        do {
            if isVideo {
                // H.264 requires even dimensions. Keep the aspect ratio within a 4K frame.
                let scale = min(1, 3840 / max(width, height), 2160 / min(width, height))
                configuration.width = max(2, Int(width * scale) / 2 * 2)
                configuration.height = max(2, Int(height * scale) / 2 * 2)
                configuration.capturesAudio = request.includesAudio
                configuration.excludesCurrentProcessAudio = true
                try await startRecording(filter: filter, configuration: configuration)
            } else {
                configuration.width = Int(width.rounded())
                configuration.height = Int(height.rounded())
                let image = try await captureScreenshot(filter: filter, configuration: configuration)
                guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    reset()
                    showAlert("Impossibile creare il PNG", detail: "Riprova a catturare l’immagine.")
                    return
                }
                completeCapture(.png(png))
            }
        } catch {
            if let recording {
                await finishRecording(recording, error: error)
            } else {
                showCaptureError(error)
                reset()
            }
        }
    }

    private func startRecording(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws {
        recordedSeconds = 0
        startedAt = nil
        let session = Recording(stream: SCStream(filter: filter, configuration: configuration, delegate: self))
        recording = session
        try startSegment(in: session)
        do {
            try await session.stream.startCapture()
        } catch {
            guard recording === session else { return }
            throw error
        }
    }

    private func startSegment(in recording: Recording) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        let outputConfiguration = SCRecordingOutputConfiguration()
        outputConfiguration.outputURL = file
        outputConfiguration.outputFileType = .mp4
        outputConfiguration.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: outputConfiguration, delegate: self)
        try recording.stream.addRecordingOutput(output)
        recording.segment = Segment(output: output, file: file)
        phase = .starting
        scheduleRecordingTimeout(for: recording, message: "La registrazione non si è avviata.")
    }

    func togglePause() {
        guard canControlRecording, let recording else { return }
        if phase == .paused {
            do {
                try startSegment(in: recording)
            } catch {
                showAlert("Impossibile riprendere la registrazione", detail: error.localizedDescription)
            }
        } else if let segment = recording.segment {
            do {
                try recording.stream.removeRecordingOutput(segment.output)
                freezeRecordingClock()
                phase = .pausing
                scheduleRecordingTimeout(for: recording, message: "Impossibile finalizzare il segmento in corso.")
            } catch {
                showAlert("Impossibile mettere in pausa", detail: error.localizedDescription)
            }
        }
    }

    func stopRecording() {
        guard canControlRecording, let recording else { return }
        freezeRecordingClock()
        phase = .stopping
        scheduleRecordingTimeout(for: recording, message: "Il video non è stato finalizzato.")
        Task {
            do {
                try await recording.stream.stopCapture()
                guard self.recording === recording, recording.segment == nil else { return }
                await finishRecording(recording, stopStream: false)
            } catch {
                guard self.recording === recording else { return }
                if (error as? SCStreamError)?.code != .attemptToStopStreamState || recording.segment == nil {
                    await finishRecording(recording, stopStream: false, error: error)
                }
            }
        }
    }

    private func freezeRecordingClock() {
        if let startedAt {
            let interval = startedAt.duration(to: .now).components
            recordedSeconds += Double(interval.seconds) + Double(interval.attoseconds) / 1e18
            self.startedAt = nil
        }
    }

    private func scheduleRecordingTimeout(for recording: Recording, message: String) {
        recordingTimeout?.cancel()
        recordingTimeout = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard self.recording === recording else { return }
            await finishRecording(recording, error: CaptureFailure(message: message))
        }
    }

    private func finishRecording(_ recording: Recording, stopStream: Bool = true, error: Error? = nil) async {
        guard self.recording === recording else { return }
        self.recording = nil
        recordingTimeout?.cancel()
        freezeRecordingClock()
        phase = .stopping
        if stopStream { try? await recording.stream.stopCapture() }
        if let file = recording.segment?.file { try? FileManager.default.removeItem(at: file) }

        if recording.completedSegments.isEmpty {
            showCaptureError(error ?? CaptureFailure(message: "La registrazione non contiene fotogrammi."))
            reset()
        } else {
            if let error {
                showAlert("Registrazione interrotta", detail: "\(error.localizedDescription) I segmenti completati verranno salvati.")
            }
            completeCapture(.video(recording.completedSegments))
        }
    }

    private func showCaptureError(_ error: Error) {
        if source == .area, !pickerIsActive, (error as? SCStreamError)?.code == .userDeclined {
            needsAreaAccess = true
            return
        }
        let detail = (error as? SCStreamError)?.code == .userDeclined
            ? "Per avviare la cattura, seleziona la sorgente e conferma nel selettore di macOS."
            : error.localizedDescription
        showAlert("Cattura non riuscita", detail: detail)
    }

    private func completeCapture(_ file: CaptureFile) {
        pendingFile = file
        reset()
        if let destination {
            phase = .saving
            Task {
                do {
                    lastSavedURL = try await file.write(toFolder: destination.url, named: suggestedName(for: file))
                    discardPendingFile()
                } catch {
                    showAlert("Impossibile salvare nella cartella scelta", detail: "\(error.localizedDescription) Usa «Salva…» per scegliere un’altra destinazione.")
                }
                phase = .idle
            }
        } else {
            savePendingFile()
        }
    }

    private var defaultSaveFolder: URL? {
        lastSavedURL?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    }

    private func suggestedName(for file: CaptureFile) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        return "\(file.name) \(formatter.string(from: .now))"
    }

    func savePendingFile() {
        guard phase == .idle, let file = pendingFile else { return }
        phase = .choosingSaveLocation
        Task {
            let panel = NSSavePanel()
            panel.title = "Salva \(file.name.lowercased())"
            panel.directoryURL = defaultSaveFolder
            panel.allowedContentTypes = [file.type]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = suggestedName(for: file)

            let response = await presentFilePanel(panel)
            if response == .OK, let url = panel.url {
                phase = .saving
                do {
                    let hasAccess = url.startAccessingSecurityScopedResource()
                    defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                    try await file.write(to: url)
                    lastSavedURL = url
                    discardPendingFile()
                } catch {
                    showAlert("Impossibile salvare il file", detail: error.localizedDescription)
                }
            }
            phase = .idle
        }
    }

    private func presentFilePanel(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        activeFilePanel = panel
        defer { activeFilePanel = nil }

        if let window = controlWindow, window.isVisible || window.isMiniaturized {
            bringForward(window)
            return await panel.beginSheetModal(for: window)
        }

        return await withCheckedContinuation { continuation in
            panel.begin { response in continuation.resume(returning: response) }
            bringForward(panel)
        }
    }

    func bringControlsForward() {
        // A standalone panel can be open when a capture was started from the menu bar.
        if let panel = activeFilePanel {
            bringForward(panel.sheetParent ?? panel)
        } else {
            bringForward(controlWindow)
        }
    }

    private func bringForward(_ window: NSWindow?) {
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func discardPendingFile() {
        pendingFile?.removeTemporaryFiles()
        pendingFile = nil
    }

    func revealLastSavedFile() {
        guard let lastSavedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastSavedURL])
    }

    private func reset() {
        recordingPanel?.hide()
        recordingPanel = nil
        panelScreen = nil
        recordingTimeout?.cancel()
        recordingTimeout = nil
        if pickerIsActive {
            let picker = SCContentSharingPicker.shared
            picker.remove(self)
            picker.isActive = false
            pickerIsActive = false
        }
        hiddenControlWindow?.orderFront(nil)
        hiddenControlWindow = nil
        recordingBorder?.orderOut(nil)
        recordingBorder = nil
        request = nil
        phase = .idle
    }

    private func hideControlWindow() {
        guard let window = controlWindow, window.isVisible else { return }
        hiddenControlWindow = window
        window.orderOut(nil)
    }

    private func showAlert(_ title: String, detail: String) {
        bringForward(nil)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.window.orderFrontRegardless()
        alert.runModal()
    }
}

extension CaptureController: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor in
            if pickerIsActive, phase == .choosing { reset() }
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor in
            guard pickerIsActive, phase == .choosing else { return }
            if source == .area {
                guard let screen = screen(for: filter) else {
                    reset()
                    showAlert("Schermo non disponibile", detail: "Scegli uno schermo collegato al Mac e riprova.")
                    return
                }
                beginAreaSelection(on: [screen]) { _ in filter }
            } else {
                await capture(filter: filter)
            }
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            guard pickerIsActive, phase == .choosing else { return }
            reset()
            showAlert("Impossibile aprire il selettore", detail: error.localizedDescription)
        }
    }
}

extension CaptureController: SCRecordingOutputDelegate, SCStreamDelegate {
    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard recording?.segment?.output === recordingOutput, phase == .starting else { return }
            recordingTimeout?.cancel()
            startedAt = .now
            phase = .recording
            recordingBorder?.orderFrontRegardless()
            if recordingPanel == nil {
                let panel = RecordingPanel(capture: self)
                recordingPanel = panel
                panel.show(on: panelScreen)
            }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard let recording, let segment = recording.segment, segment.output === recordingOutput else { return }
            recording.segment = nil
            recordingTimeout?.cancel()
            let size = try? segment.file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            if let size, size > 0 {
                recording.completedSegments.append(segment.file)
            } else {
                try? FileManager.default.removeItem(at: segment.file)
            }
            if phase == .pausing {
                phase = .paused
            } else {
                await finishRecording(recording, stopStream: phase != .stopping)
            }
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            guard let recording, recording.segment?.output === recordingOutput else { return }
            await finishRecording(recording, error: error)
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard let recording, recording.stream === stream else { return }
            switch (error as? SCStreamError)?.code {
            case .userStopped, .systemStoppedStream:
                freezeRecordingClock()
                phase = .stopping
                if recording.segment == nil {
                    await finishRecording(recording, stopStream: false)
                } else {
                    scheduleRecordingTimeout(for: recording, message: "Il sistema ha interrotto la registrazione.")
                }
            default:
                await finishRecording(recording, stopStream: false, error: error)
            }
        }
    }
}
