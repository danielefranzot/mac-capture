import AppKit
import SwiftUI

@MainActor
final class RecordingPanel {
    private let window: NSPanel

    init(capture: CaptureController) {
        let frame = CGRect(x: 0, y: 0, width: 210, height: 54)
        window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Controlli registrazione"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        window.isMovableByWindowBackground = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = NSHostingView(rootView:
            RecordingControls(capture: capture)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: .capsule)
                .overlay { Capsule().strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
    }

    func show(on screen: NSScreen?) {
        if let frame = (screen ?? NSScreen.main)?.visibleFrame {
            window.setFrameOrigin(CGPoint(x: frame.maxX - window.frame.width - 18, y: frame.maxY - window.frame.height - 14))
        }
        window.orderFrontRegardless()
    }

    func hide() {
        window.orderOut(nil)
    }
}

struct RecordingControls: View {
    let capture: CaptureController

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: capture.isPaused ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(capture.isPaused ? .orange : .red)
                    .accessibilityLabel(capture.isPaused ? "Registrazione in pausa" : "Registrazione")
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    Text(capture.formattedRecordingTime)
                        .monospacedDigit()
                        .font(.system(.body, design: .monospaced).weight(.medium))
                        .frame(minWidth: 48, alignment: .leading)
                        .accessibilityLabel("Durata registrazione")
                        .accessibilityValue(capture.formattedRecordingTime)
                }
            }
            .gesture(WindowDragGesture())

            Divider().frame(height: 17)

            Button(action: capture.togglePause) {
                Image(systemName: capture.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: 19, height: 20)
            }
            .help(capture.isPaused ? "Riprendi registrazione" : "Metti in pausa")
            .accessibilityLabel(capture.isPaused ? "Riprendi registrazione" : "Metti in pausa")
            .disabled(!capture.canControlRecording)

            Button(action: capture.stopRecording) {
                Image(systemName: "stop.fill")
                    .foregroundStyle(.red)
                    .frame(width: 19, height: 20)
            }
            .help("Interrompi e salva")
            .accessibilityLabel("Interrompi e salva")
            .disabled(!capture.canControlRecording)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }
}
