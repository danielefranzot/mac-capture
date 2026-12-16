import AppKit
import SwiftUI

@main
struct MyApp: App {
    @State private var capture = CaptureController()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Mac Capture", id: "capture") {
            ContentView(capture: capture)
                .background(ControlWindowReference(capture: capture))
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            Button("Apri Mac Capture", action: openControls)
            Divider()
            if capture.canControlRecording {
                Button(capture.isPaused ? "Riprendi registrazione" : "Metti in pausa", action: capture.togglePause)
                Button("Interrompi registrazione", action: capture.stopRecording)
            } else if capture.hasPendingFile {
                Button("Salva cattura…", action: capture.savePendingFile)
                    .disabled(capture.phase != .idle)
            } else {
                Menu("Sorgente") {
                    Picker("Sorgente", selection: $capture.source) {
                        ForEach(CaptureSource.allCases) { source in
                            Label(source.title, systemImage: source.symbol).tag(source)
                        }
                    }
                }
                .disabled(!capture.canStartCapture)
                Button("Cartella di destinazione…", action: capture.chooseDestination)
                    .disabled(capture.phase != .idle)
                Button("Cattura PNG") { capture.begin(.screenshot) }
                    .disabled(!capture.canStartCapture)
                Button(capture.needsAreaAccess ? "Registra con selettore…" : "Registra MP4") {
                    capture.begin(.video, usePicker: capture.needsAreaAccess)
                    if capture.needsAreaAccess && capture.phase == .idle { openControls() }
                }
                    .disabled(!capture.canStartCapture)
            }
        } label: {
            if capture.isPaused {
                Label("Mac Capture, registrazione in pausa", systemImage: "pause.circle")
            } else if capture.phase == .recording {
                Label("Mac Capture, registrazione in corso", systemImage: "record.circle.fill")
            } else {
                Label("Mac Capture", systemImage: "viewfinder")
            }
        }
    }

    private func openControls() {
        openWindow(id: "capture")
        capture.bringControlsForward()
    }
}

private struct ControlWindowReference: NSViewRepresentable {
    let capture: CaptureController

    func makeNSView(context: Context) -> WindowObserver {
        WindowObserver(capture: capture)
    }

    func updateNSView(_ nsView: WindowObserver, context: Context) {}

    final class WindowObserver: NSView {
        private weak var capture: CaptureController?
        private weak var observedWindow: NSWindow?

        init(capture: CaptureController) {
            self.capture = capture
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                capture?.controlWindow = window
            } else if capture?.controlWindow === observedWindow {
                capture?.controlWindow = nil
            }
            observedWindow = window
        }
    }
}
