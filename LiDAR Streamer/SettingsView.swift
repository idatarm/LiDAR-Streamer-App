//
//  SettingsView.swift
//  LiDAR Streamer
//

import SwiftUI

struct SettingsView: View {

    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.1.42", text: $settings.host)
                        .keyboardType(.decimalPad)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())

                    TextField("Port", value: $settings.port, format: .number)
                        .keyboardType(.numberPad)
                        .font(.body.monospaced())
                } header: {
                    Text("Computer")
                } footer: {
                    Text("Run receiver/lidar_receiver.py on your computer, then enter the IP address it prints. Both devices must be on the same Wi-Fi network.")
                }

                Section("Stream") {
                    Stepper(value: $settings.framesPerSecond, in: 1...30) {
                        LabeledContent("Frame rate", value: "\(settings.framesPerSecond) fps")
                    }

                    Toggle("Send color frames", isOn: $settings.sendCameraImage)

                    if settings.sendCameraImage {
                        Picker("Color size", selection: $settings.imageMaxDimension) {
                            Text("Fast · 480 px").tag(480)
                            Text("Balanced · 960 px").tag(960)
                            Text("Detailed · 1440 px").tag(1440)
                        }
                    }

                    Toggle("Send confidence map", isOn: $settings.sendConfidence)

                    Toggle("Send 3D coordinates (x, y, z)", isOn: $settings.sendWorldPoints)

                    if settings.sendWorldPoints {
                        Toggle("Compress points (lossy)", isOn: $settings.compressPoints)

                        if settings.compressPoints {
                            Picker("Point detail", selection: $settings.pointStride) {
                                Text("Full · sharpest").tag(1)
                                Text("Half · balanced").tag(2)
                                Text("Quarter · lightest").tag(4)
                            }
                        }
                    }
                }

                Section("What is sent") {
                    Text("Every frame carries the camera position and its orientation. With compression on, points are quantized to 5 mm and deflated, roughly 40 KB per frame at Half detail; without it they are about 590 KB. Turning 3D coordinates off sends a half-precision depth map (about 100 KB) that the computer turns into points itself. Color frames and confidence values are optional and add a few hundred kilobytes per frame.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

#Preview {
    SettingsView(settings: AppSettings())
}
