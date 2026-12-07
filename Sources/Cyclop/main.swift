import AppKit
import CyclopMeetings

// Top-level code runs on the main thread; make that explicit for the compiler.
MainActor.assumeIsolated {
    if let flagIndex = CommandLine.arguments.firstIndex(of: "--process-meeting"),
       flagIndex + 1 < CommandLine.arguments.count {
        let folderPath = CommandLine.arguments[flagIndex + 1]
        let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)
        guard let folder = MeetingFolder(existing: folderURL) else {
            fputs("Cyclop: Invalid meeting folder (must match 'yyyy-MM-dd HH-mm Встреча'): \(folderPath)\n", stderr)
            exit(1)
        }

        Task {
            do {
                print("Processing meeting: \(folder.url.path)")
                let duration = try await MeetingAudio.duration(of: folder.videoURL)
                let hasMic = FileManager.default.fileExists(atPath: folder.microphoneURL.path)
                let recording = MeetingRecording(duration: duration, hasMicrophoneLane: hasMic, microphoneOffset: 0)
                let processor = MeetingProcessor()
                try await processor.process(folder, recording: recording, ownerName: MeetingsController.ownerName) { progress in
                    print("[Progress] \(progress)")
                }
                print("Meeting processing completed successfully!")
                exit(0)
            } catch {
                fputs("Meeting processing failed: \(error)\n", stderr)
                exit(1)
            }
        }
        dispatchMain()
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    // Keep the delegate alive for the lifetime of the process.
    objc_setAssociatedObject(app, "cyclop.delegate", delegate, .OBJC_ASSOCIATION_RETAIN)
    app.run()
}
