import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var capture: CaptureController
    @State private var confirmsDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 14) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 50, height: 50)
                    .background(.tint.opacity(0.13), in: .rect(cornerRadius: 13))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cattura schermo")
                        .font(.system(size: 27, weight: .semibold))
                    Text("Crea screenshot e clip dal tuo Mac.")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Sorgente").font(.headline)
                HStack(spacing: 10) {
                    ForEach(CaptureSource.allCases) { source in
                        sourceButton(source)
                    }
                }
                Text(capture.source.instruction)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .disabled(!capture.canStartCapture)

            HStack(spacing: 24) {
                Toggle(isOn: $capture.showsCursor) {
                    Label("Mostra puntatore", systemImage: "cursorarrow")
                }
                Toggle(isOn: $capture.includesAudio) {
                    Label("Audio del Mac nei video", systemImage: "speaker.wave.2")
                }
            }
            .toggleStyle(.checkbox)
            .disabled(!capture.canStartCapture)

            destinationRow
            captureActions
            Divider()
            statusRow
        }
        .padding(28)
        .frame(width: 560)
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { capture.refreshAreaAccess() }
        }
        .tint(Color(red: 0.20, green: 0.43, blue: 0.94))
        .confirmationDialog("Eliminare la cattura?", isPresented: $confirmsDiscard) {
            Button("Elimina", role: .destructive, action: capture.discardPendingFile)
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("La cattura in attesa di salvataggio verrà eliminata.")
        }
    }

    private var destinationRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Cartella di destinazione").font(.callout.weight(.medium))
                if let folder = capture.destination?.url {
                    Text(folder.path(percentEncoded: false))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder.path(percentEncoded: false))
                } else {
                    Text("Chiedi dopo la cattura")
                }
            }
            .font(.callout)
            Spacer()
            Button(capture.destination == nil ? "Scegli…" : "Cambia…", action: capture.chooseDestination)
            if capture.destination != nil {
                Button(action: capture.clearDestination) { Image(systemName: "xmark.circle") }
                    .help("Chiedi la destinazione dopo ogni cattura")
                    .accessibilityLabel("Rimuovi la cartella di destinazione")
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 10))
        .disabled(capture.phase != .idle)
    }

    private func sourceButton(_ source: CaptureSource) -> some View {
        let isSelected = capture.source == source
        return Button {
            capture.source = source
        } label: {
            VStack(spacing: 8) {
                Image(systemName: source.symbol)
                    .font(.system(size: 22))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                Text(source.title)
                    .font(.callout.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .contentShape(.rect)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? AnyShapeStyle(.tint.opacity(0.10)) : AnyShapeStyle(.quaternary.opacity(0.45)))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? AnyShapeStyle(.tint.opacity(0.65)) : AnyShapeStyle(.quaternary), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var captureActions: some View {
        if capture.canControlRecording || capture.phase == .pausing {
            HStack(spacing: 12) {
                Text(capture.isPaused ? "Registrazione in pausa" : "Registrazione in corso")
                    .fontWeight(.medium)
                Spacer()
                RecordingControls(capture: capture)
            }
            .controlSize(.large)
        } else {
            HStack(spacing: 10) {
                Button {
                    capture.begin(.screenshot)
                } label: {
                    Label("Cattura PNG", systemImage: "camera")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    capture.begin(.video, usePicker: capture.needsAreaAccess)
                } label: {
                    Label(capture.needsAreaAccess ? "Registra con selettore…" : "Registra MP4", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .disabled(!capture.canStartCapture)
        }
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            switch capture.phase {
            case .idle:
                if capture.hasPendingFile {
                    Label("Cattura da salvare", systemImage: "doc.badge.clock")
                    Spacer()
                    Button("Elimina…") { confirmsDiscard = true }
                    Button("Salva…", action: capture.savePendingFile)
                } else if capture.needsAreaAccess {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Per registrare direttamente, aggiungi l’app evidenziata nel Finder con + in Registrazione schermo e audio di sistema. Se trovi una vecchia copia, rimuovila prima. Riapri l’app dopo la modifica.")
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Apri Impostazioni e Finder", action: capture.openAreaAccessSettings)
                            Button("Verifica accesso", action: capture.refreshAreaAccess)
                        }
                    }
                } else if let file = capture.lastSavedURL {
                    Label(file.lastPathComponent, systemImage: "checkmark.circle")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Mostra nel Finder", action: capture.revealLastSavedFile)
                } else {
                    Label("Comandi disponibili nella barra dei menu", systemImage: "menubar.rectangle")
                }
            case .choosing:
                Label("Seleziona la sorgente da acquisire", systemImage: "viewfinder")
            case .choosingArea:
                Label("Trascina sullo schermo per selezionare l’area", systemImage: "crop")
            case .choosingDestination:
                Label("Scegli la cartella di destinazione", systemImage: "folder")
            case .takingScreenshot:
                progress("Acquisizione dell’immagine…")
            case .starting:
                progress("Avvio della registrazione…")
            case .recording, .paused:
                Label("Comandi disponibili nel pannello flottante e nella barra dei menu", systemImage: "menubar.rectangle")
            case .pausing:
                progress("Messa in pausa…")
            case .stopping:
                progress("Preparazione del video…")
            case .choosingSaveLocation:
                Label("Scegli dove salvare la cattura", systemImage: "folder")
            case .saving:
                progress("Salvataggio della cattura…")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(minHeight: 24, alignment: .leading)
    }

    private func progress(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(title)
        }
    }
}

#Preview {
    ContentView(capture: CaptureController())
}
