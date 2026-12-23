import AVFoundation
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

// Records only the windows of the given processes, so nothing else on the display can appear in a video.
// One process serves every recording: the system ends the streams of a second recorder started from the same app.
//
// Commands on standard input, one per line, with tabs between fields (global coordinates, origin at the top left):
//   start <name> <out.mov> <display id> <x> <y> <width> <height> <pid,pid>
//   stop <name>
// Replies on standard output: "started <name> <epoch seconds>" with the first frame, "stopped <name>", "failed <name> <reason>".

@Sendable func reply(_ line: String) {
    FileHandle.standardOutput.write(Data((line.replacingOccurrences(of: "\n", with: " ") + "\n").utf8))
}

struct Failure: Error, CustomStringConvertible {
    let description: String
}

final class Recording: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let name: String
    private let queue: DispatchQueue
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private var stream: SCStream?
    private var failure: (any Error)?

    init(name: String, url: URL, width: Int, height: Int) throws {
        self.name = name
        queue = DispatchQueue(label: "recording.\(name)")
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422HQ, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
    }

    func start(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        // Idle notifications carry no picture.
        guard let raw = attachments?.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, sample.isValid else { return }
        if writer.status == .unknown {
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: sample.presentationTimeStamp)
            reply("started \(name) \(Date().timeIntervalSince1970)")
        }
        if writer.status == .writing, input.isReadyForMoreMediaData { input.append(sample) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { self.failure = error }
    }

    func stop() async throws {
        try? await stream?.stopCapture()
        // A still picture produces no new frames, so state the end or the clip would stop at the last change.
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        try queue.sync {
            if let failure { throw failure }
            guard writer.status == .writing else { throw writer.error ?? Failure(description: "no frame arrived") }
            input.markAsFinished()
            writer.endSession(atSourceTime: end)
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? Failure(description: "could not finish the file") }
    }
}

var recordings: [String: Recording] = [:]

@MainActor func start(_ fields: [String]) async throws {
    guard fields.count == 9, let displayID = UInt32(fields[3]), let x = Double(fields[4]), let y = Double(fields[5]),
          let width = Double(fields[6]), let height = Double(fields[7]) else { throw Failure(description: "unreadable command") }
    let pids = Set(fields[8].split(separator: ",").compactMap { pid_t($0) })
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw Failure(description: "display not found") }
    let applications = content.applications.filter { pids.contains($0.processID) }
    guard applications.count == pids.count else { throw Failure(description: "a process to record has no window") }

    let bounds = CGDisplayBounds(displayID)
    let configuration = SCStreamConfiguration()
    configuration.sourceRect = CGRect(x: x - bounds.minX, y: y - bounds.minY, width: width, height: height)
    configuration.width = Int(width * 2)
    configuration.height = Int(height * 2)
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    configuration.showsCursor = false
    configuration.captureResolution = .best
    configuration.colorSpaceName = CGColorSpace.itur_709
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    let recording = try Recording(name: fields[1], url: URL(fileURLWithPath: fields[2]), width: configuration.width, height: configuration.height)
    recordings[fields[1]] = recording
    try await recording.start(filter: SCContentFilter(display: display, including: applications, exceptingWindows: []), configuration: configuration)
}

@MainActor func run(_ line: String) async {
    let fields = line.components(separatedBy: "\t")
    guard fields.count > 1 else { return }
    do {
        if fields[0] == "start" {
            try await start(fields)
        } else {
            try await recordings.removeValue(forKey: fields[1])?.stop()
            reply("stopped \(fields[1])")
        }
    } catch {
        recordings[fields[1]] = nil
        reply("failed \(fields[1]) \(error)")
    }
}

for try await line in FileHandle.standardInput.bytes.lines {
    Task { @MainActor in await run(line) }
}
