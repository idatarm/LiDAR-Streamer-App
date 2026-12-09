//
//  ScanLibraryView.swift
//  LiDAR Streamer
//
//  Scans saved on the phone, with the share of each scan's point cloud.
//

import SwiftUI

struct ScanLibraryView: View {

    @ObservedObject var library: ScanLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Scan?

    var body: some View {
        NavigationStack {
            Group {
                if library.scans.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Scans")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { library.refresh() }
            .fullScreenCover(item: $selection) { scan in
                ScanDetailView(scan: scan, library: library)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - List

    private var list: some View {
        List {
            Section {
                ForEach(library.scans) { scan in
                    Button {
                        selection = scan
                    } label: {
                        row(scan)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            library.delete(scan)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            } header: {
                Text(library.summary)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ scan: Scan) -> some View {
        HStack(spacing: 14) {
            thumbnail(scan)
            VStack(alignment: .leading, spacing: 4) {
                Text(scan.name)
                    .font(.subheadline.weight(.semibold))
                Text(scan.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private func thumbnail(_ scan: Scan) -> some View {
        Group {
            if let image = scan.thumbnail {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "cube.transparent")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 64, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.down.right")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("No scans yet")
                .font(.headline)
            Text("Close this screen, tap the red record button and move the iPhone around the room. The scan is saved here on the phone.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Detail

struct ScanDetailView: View {

    let scan: Scan
    @ObservedObject var library: ScanLibrary

    @Environment(\.dismiss) private var dismiss
    @State private var exportURL: SharedFile?
    @State private var isExporting = false
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    preview
                    statsCard
                    shareButton
                }
                .padding(20)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(scan.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(item: $exportURL) { file in
            ShareSheet(items: [file.url])
        }
        .alert("Could not export", isPresented: isShowingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private var isShowingError: Binding<Bool> {
        Binding(get: { exportError != nil },
                set: { if !$0 { exportError = nil } })
    }

    // MARK: - Preview

    private var preview: some View {
        Group {
            if let image = scan.thumbnail {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "cube.transparent")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            Text("DEPTH")
                .font(.system(size: 10, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.85))
                .padding(10)
        }
    }

    // MARK: - Stats

    private var statsCard: some View {
        VStack(spacing: 0) {
            statRow("Captured", scan.createdAt.formatted(date: .abbreviated, time: .shortened))
            Divider()
            statRow("Duration", String(format: "%.1f seconds", scan.metadata.duration))
            Divider()
            statRow("Frames", "\(scan.metadata.frameCount)")
            Divider()
            statRow("Depth size", scan.resolutionText)
            Divider()
            statRow("On disk", scan.sizeText)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func statRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit())
        }
        .padding(.vertical, 12)
    }

    // MARK: - Share

    private var shareButton: some View {
        Button {
            export()
        } label: {
            HStack(spacing: 10) {
                if isExporting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "square.and.arrow.up")
                }
                Text(isExporting ? "Building point cloud…" : "Share .ply")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .disabled(isExporting)
    }

    private func export() {
        guard !isExporting else { return }
        isExporting = true
        let scan = self.scan

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try ScanExporter.exportPLY(for: scan) }
            DispatchQueue.main.async {
                isExporting = false
                switch result {
                case .success(let url):
                    exportURL = SharedFile(url: url)
                case .failure(let error):
                    exportError = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Share sheet

struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {

    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

#Preview {
    ScanLibraryView(library: ScanLibrary())
}
