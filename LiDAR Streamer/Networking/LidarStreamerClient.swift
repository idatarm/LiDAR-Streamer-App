//
//  LidarStreamerClient.swift
//  LiDAR Streamer
//
//  TCP client that delivers framed packets to the receiver on the computer.
//

import Foundation
import Network

final class LidarStreamerClient: ObservableObject {

    enum Status: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var framesSent = 0
    @Published private(set) var bytesSent = 0
    @Published private(set) var framesDropped = 0

    private let queue = DispatchQueue(label: "lidar.streamer.connection", qos: .userInitiated)
    private var connection: NWConnection?
    private var isSending = false

    // MARK: - Connection

    func connect(host: String, port: UInt16) {
        let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.async {
            self.closeConnection()
            self.resetCounters()

            guard !address.isEmpty else {
                self.publish(.failed("Enter your computer's IP address in Settings."))
                return
            }
            guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
                self.publish(.failed("Port \(port) is not a valid port."))
                return
            }

            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            tcp.connectionTimeout = 5

            let parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.allowLocalEndpointReuse = true

            let connection = NWConnection(host: NWEndpoint.Host(address),
                                          port: endpointPort,
                                          using: parameters)
            self.connection = connection
            self.publish(.connecting)
            connection.stateUpdateHandler = { [weak self] state in
                self?.handle(state)
            }
            connection.start(queue: self.queue)
        }
    }

    func disconnect() {
        queue.async {
            self.closeConnection()
            self.publish(.idle)
        }
    }

    // MARK: - Sending

    func send(_ packet: Data) {
        queue.async {
            guard let connection = self.connection, connection.state == .ready else { return }

            guard !self.isSending else {
                DispatchQueue.main.async { self.framesDropped += 1 }
                return
            }
            self.isSending = true
            let size = packet.count

            connection.send(content: packet, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    self.isSending = false
                    if let error {
                        self.publish(.failed(error.localizedDescription))
                        self.closeConnection()
                    } else {
                        DispatchQueue.main.async {
                            self.framesSent += 1
                            self.bytesSent += size
                        }
                    }
                }
            })
        }
    }

    // MARK: - Private

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            publish(.connected)

        case .waiting(let error):
            publish(.failed(message(for: error)))

        case .failed(let error):
            publish(.failed(message(for: error)))
            closeConnection()

        case .cancelled:
            closeConnection()

        default:
            break
        }
    }

    private func closeConnection() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        isSending = false
    }

    private func resetCounters() {
        DispatchQueue.main.async {
            self.framesSent = 0
            self.bytesSent = 0
            self.framesDropped = 0
        }
    }

    private func publish(_ newStatus: Status) {
        DispatchQueue.main.async {
            self.status = newStatus
        }
    }

    private func message(for error: NWError) -> String {
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED:
                return "Connection refused — is the receiver running on that port?"
            case .ETIMEDOUT:
                return "Connection timed out. Check the IP address and the Wi-Fi network."
            case .ENETUNREACH, .EHOSTUNREACH:
                return "Computer unreachable. Are both devices on the same Wi-Fi?"
            default:
                return "Network error \(code.rawValue)."
            }
        case .dns:
            return "That address could not be resolved."
        default:
            return error.localizedDescription
        }
    }
}
