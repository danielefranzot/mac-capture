import AVFoundation
import Foundation
import UniformTypeIdentifiers

nonisolated enum CaptureFile: Sendable {
    case png(Data)
    case video([URL])

    var type: UTType {
        switch self {
        case .png: .png
        case .video: .mpeg4Movie
        }
    }

    var name: String {
        switch self {
        case .png: "Screenshot"
        case .video: "Clip"
        }
    }

    @concurrent nonisolated func write(to url: URL) async throws {
        switch self {
        case .png(let data):
            try data.write(to: url, options: .atomic)
        case .video(let segments):
            let source = segments.count == 1 ? segments[0] : try await joinVideoSegments(segments)
            defer { if segments.count > 1 { try? FileManager.default.removeItem(at: source) } }
            let data = try Data(contentsOf: source, options: .alwaysMapped)
            try data.write(to: url, options: .atomic)
        }
    }

    @concurrent nonisolated func write(toFolder folder: URL, named filename: String) async throws -> URL {
        let hasAccess = folder.startAccessingSecurityScopedResource()
        defer { if hasAccess { folder.stopAccessingSecurityScopedResource() } }

        let temporary = folder.appendingPathComponent(".mac-capture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await write(to: temporary)

        let fileExtension = type.preferredFilenameExtension ?? ""
        var index = 1
        while true {
            let name = index == 1 ? filename : "\(filename) (\(index))"
            let target = folder.appendingPathComponent(name).appendingPathExtension(fileExtension)
            do {
                try FileManager.default.moveItem(at: temporary, to: target)
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                index += 1
            }
        }
    }

    func removeTemporaryFiles() {
        if case .video(let segments) = self {
            for url in segments { try? FileManager.default.removeItem(at: url) }
        }
    }
}

private nonisolated func joinVideoSegments(_ segments: [URL]) async throws -> URL {
    let composition = AVMutableComposition()
    guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
        throw CaptureFailure(message: "Impossibile creare la traccia video.")
    }
    var audio: AVMutableCompositionTrack?
    var cursor = CMTime.zero

    for url in segments {
        let asset = AVURLAsset(url: url)
        guard let segmentVideo = try await asset.loadTracks(withMediaType: .video).first else {
            throw CaptureFailure(message: "Un segmento della registrazione è privo di video.")
        }
        let range = try await segmentVideo.load(.timeRange)
        if cursor == .zero { video.preferredTransform = try await segmentVideo.load(.preferredTransform) }
        try video.insertTimeRange(range, of: segmentVideo, at: cursor)

        if let segmentAudio = try await asset.loadTracks(withMediaType: .audio).first {
            let overlap = try await segmentAudio.load(.timeRange).intersection(range)
            if !overlap.isEmpty {
                if audio == nil {
                    audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                let start = cursor + (overlap.start - range.start)
                try audio?.insertTimeRange(overlap, of: segmentAudio, at: start)
            }
        }
        cursor = cursor + range.duration
    }

    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
        throw CaptureFailure(message: "Impossibile unire i segmenti della registrazione.")
    }
    if let audio {
        // Render silence between audio segments so the MP4 has a continuous audio timeline.
        let parameters = AVMutableAudioMixInputParameters(track: audio)
        parameters.setVolume(1, at: .zero)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        exporter.audioMix = mix
    }
    do {
        try await exporter.export(to: url, as: .mp4)
        return url
    } catch {
        try? FileManager.default.removeItem(at: url)
        throw error
    }
}

nonisolated struct CaptureFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
