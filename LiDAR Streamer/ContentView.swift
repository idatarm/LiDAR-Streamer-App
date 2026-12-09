//
//  ContentView.swift
//  LiDAR Streamer
//

import ARKit
import SceneKit
import SwiftUI

struct ContentView: View {

    @StateObject private var capture = LidarCaptureService()
    @StateObject private var streamer = LidarStreamerClient()
    @StateObject private var settings = AppSettings()
    @StateObject private var library = ScanLibrary()

    @State private var isShowingSettings = false
    @State private var isShowingLibrary = false
    @State private var recorder: ScanRecorder?
    @State private var recordingError: String?

    private var isStreaming: Bool { streamer.status == .connected }
    private var isRecording: Bool { recorder != nil }

    var body: some View {
        ZStack {
            CameraPreview(session: capture.session)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                header

                if let message = streamer.status.errorText {
                    MessageBanner(text: message, actionTitle: "Settings") {
                        isShowingSettings = true
                    }
                } else if capture.needsCameraPermission {
                    MessageBanner(text: "Camera access is off. Allow it in Settings to scan.",
                                  actionTitle: "Open Settings") {
                        openSystemSettings()
                    }
                } else if let message = capture.failureMessage {
                    MessageBanner(text: message)
                } else if let message = recordingError {
                    MessageBanner(text: message)
                }

                Spacer(minLength: 0)

                footer
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .animation(.snappy(duration: 0.25), value: streamer.status)

            if !capture.isSupported {
                unsupportedNotice
            }
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .onAppear {
            capture.startSession()
            library.refresh()
        }
        .onChange(of: streamer.status) { _, newStatus in
            updateCaptureHandler(for: newStatus)
        }
        .onChange(of: isStreaming) { _, streaming in
            UIApplication.shared.isIdleTimerDisabled = streaming || isRecording
        }
        .onChange(of: isRecording) { _, recording in
            UIApplication.shared.isIdleTimerDisabled = isStreaming || recording
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(settings: settings)
        }
        .sheet(isPresented: $isShowingLibrary) {
            ScanLibraryView(library: library)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            statusPill
            Spacer()
            HStack(spacing: 10) {
                circleButton(systemImage: "square.stack.3d.down.right", label: "Scans") {
                    isShowingLibrary = true
                }
                circleButton(systemImage: "slider.horizontal.3", label: "Settings") {
                    isShowingSettings = true
                }
            }
        }
    }

    private func circleButton(systemImage: String,
                              label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(.ultraThinMaterial, in: Circle())
        .accessibilityLabel(label)
    }

    private var statusPill: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.footnote.weight(.semibold))
            }
            Text(endpointText)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var statusTitle: String {
        switch streamer.status {
        case .idle: return "Not streaming"
        case .connecting: return "Connecting…"
        case .connected: return "Streaming"
        case .failed: return "Connection failed"
        }
    }

    private var endpointText: String {
        guard !settings.host.isEmpty else { return "Computer not set" }
        return "\(settings.host):\(settings.port)"
    }

    private var indicatorColor: Color {
        switch streamer.status {
        case .connected: return .green
        case .connecting: return .yellow
        case .failed: return .red
        case .idle: return .white.opacity(0.4)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 12) {
            if let recorder {
                recordingPill(recorder)
            }

            HStack(alignment: .center, spacing: 12) {
                depthThumbnail
                Spacer(minLength: 0)
                stats
            }

            HStack(spacing: 12) {
                recordButton
                if isRecording {
                    pauseButton
                }
                primaryButton
            }
        }
    }

    private func recordingPill(_ recorder: ScanRecorder) -> some View {
        TimelineView(.periodic(from: Date.now, by: 0.5)) { _ in
            HStack(spacing: 8) {
                Circle()
                    .fill(recorder.isPaused ? Color.orange : Color.red)
                    .frame(width: 8, height: 8)
                Text(recorder.isPaused ? "Paused" : "Recording")
                    .font(.footnote.weight(.semibold))
                Text(recorder.statusLine)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("Saved on this iPhone")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
        }
    }

    @ViewBuilder
    private var depthThumbnail: some View {
        if let preview = capture.depthPreview {
            Image(uiImage: preview)
                .resizable()
                .scaledToFill()
                .frame(width: 104, height: 78)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                }
                .overlay(alignment: .bottomLeading) {
                    Text("DEPTH")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(6)
                }
                .accessibilityLabel("Live LiDAR depth map")
        } else {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
                .frame(width: 104, height: 78)
                .overlay {
                    Image(systemName: capture.isSupported ? "viewfinder" : "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
        }
    }

    private var stats: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text("\(streamer.framesSent) frames")
                .font(.footnote.monospacedDigit().weight(.medium))
            Text(byteCountText)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            if streamer.framesDropped > 0 {
                Text("\(streamer.framesDropped) dropped")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var byteCountText: String {
        ByteCountFormatter.string(fromByteCount: Int64(streamer.bytesSent), countStyle: .file)
    }

    // MARK: - Buttons

    private var recordButton: some View {
        Button {
            toggleRecording()
        } label: {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 58, height: 58)
                if isRecording {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(.red)
                        .frame(width: 20, height: 20)
                } else {
                    Circle()
                        .fill(.red)
                        .frame(width: 26, height: 26)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!capture.isSupported)
        .accessibilityLabel(isRecording ? "Stop recording" : "Record scan")
    }

    private var pauseButton: some View {
        Button {
            togglePause()
        } label: {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 58, height: 58)
                Image(systemName: recorder?.isPaused == true ? "play.fill" : "pause.fill")
                    .font(.system(size: 20, weight: .semibold))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recorder?.isPaused == true ? "Resume recording" : "Pause recording")
    }

    private var primaryButton: some View {
        Button {
            toggleStreaming()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isStreaming ? "stop.fill" : "dot.radiowaves.left.and.right")
                Text(buttonTitle)
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 17)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(isStreaming ? Color.red : Color.accentColor)
        .disabled(!capture.isSupported || streamer.status == .connecting)
    }

    private var buttonTitle: String {
        switch streamer.status {
        case .connected: return "Stop Streaming"
        case .connecting: return "Connecting…"
        default: return "Start Streaming"
        }
    }

    // MARK: - Unsupported

    private var unsupportedNotice: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.metering.unknown")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("LiDAR scanner not available")
                .font(.headline)
            Text("Depth capture needs an iPhone or iPad Pro with a LiDAR scanner.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: 300)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: - Streaming

    private func toggleStreaming() {
        switch streamer.status {
        case .connected, .connecting:
            streamer.disconnect()

        case .idle, .failed:
            guard !settings.host.isEmpty else {
                isShowingSettings = true
                return
            }
            streamer.connect(host: settings.host, port: UInt16(clamping: settings.port))
        }
    }

    private func updateCaptureHandler(for status: LidarStreamerClient.Status) {
        guard status == .connected else {
            capture.frameHandler = nil
            return
        }

        capture.configuration = settings.streamConfiguration
        let client = streamer
        capture.frameHandler = { packet in
            client.send(packet)
        }
    }

    // MARK: - Recording

    private func toggleRecording() {
        if let recorder {
            stopRecording(recorder)
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        do {
            capture.configuration = settings.streamConfiguration
            let recorder = try library.makeRecorder(
                name: "Scan " + Date.now.formatted(date: .omitted, time: .shortened)
            )
            capture.recorder = recorder
            self.recorder = recorder
            recordingError = nil
        } catch {
            recordingError = "The scan could not be saved: \(error.localizedDescription)"
        }
    }

    private func stopRecording(_ recorder: ScanRecorder) {
        capture.recorder = nil

        if recorder.frameCount == 0 {
            recorder.discard()
        } else {
            recorder.finish()
            library.refresh()
        }
        self.recorder = nil
    }

    private func togglePause() {
        guard let recorder else { return }
        if recorder.isPaused {
            recorder.resume()
            capture.recorder = recorder
        } else {
            recorder.pause()
            capture.recorder = nil
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Camera preview

struct CameraPreview: UIViewRepresentable {

    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = session
        view.scene = SCNScene()
        view.automaticallyUpdatesLighting = false
        view.isUserInteractionEnabled = false
        view.preferredFramesPerSecond = 60
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

// MARK: - Banner

struct MessageBanner: View {

    let text: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.yellow)
            Text(text)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

// MARK: - Status helpers

extension LidarStreamerClient.Status {

    var errorText: String? {
        if case let .failed(message) = self { return message }
        return nil
    }
}

#Preview {
    ContentView()
}
