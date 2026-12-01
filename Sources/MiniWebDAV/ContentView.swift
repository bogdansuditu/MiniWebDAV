import SwiftUI

/// The menu bar window.
struct ContentView: View {
    @Bindable var controller: ServerController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            fields
                .disabled(controller.isRunning || controller.isBusy)
            if let error = controller.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if controller.isRunning, let address = controller.address {
                Divider()
                HStack {
                    Text(address)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                    Spacer()
                    Button("Copy", systemImage: "doc.on.doc") { controller.copyAddress() }
                        .buttonStyle(.glass)
                        .labelStyle(.titleOnly)
                }
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { controller.refresh() }
    }

    private var header: some View {
        HStack {
            Text("MiniWebDAV").font(.headline)
            Spacer()
            Label(controller.isRunning ? "Running" : "Stopped", systemImage: "circle.fill")
                .font(.caption.weight(.semibold))
                .labelStyle(StatusLabelStyle())
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .glassEffect(.regular.tint(controller.isRunning ? .green.opacity(0.35) : .gray.opacity(0.2)),
                             in: .capsule)
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Folder").font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Label(controller.folderDisplayName, systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(controller.folderPath)
                    Button("Choose…") { controller.chooseFolder() }
                        .buttonStyle(.glass)
                }
                if controller.folderPath.isEmpty {
                    Text("Choose a folder to share").font(.caption).foregroundStyle(.secondary)
                }
                if let warning = controller.folderWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Username")
                    TextField("Username", text: $controller.username)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Password")
                    SecureField("Password", text: $controller.password)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Port")
                    TextField("Port", value: $controller.port, format: .number.grouping(.never))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                }
            }
            if !controller.portIsValid {
                Text("Port must be between 1024 and 65535").font(.caption).foregroundStyle(.red)
            }
            Toggle("Start server on launch", isOn: $controller.autoStart)
                .toggleStyle(.checkbox)
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button {
                controller.toggle()
            } label: {
                Text(controller.isRunning ? "Stop Server" : "Start Server")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(controller.isRunning ? .red : .green)
            .controlSize(.large)
            .disabled(controller.isBusy || (!controller.isRunning && !controller.canStart))

            HStack(alignment: .firstTextBaseline) {
                Text("Unencrypted HTTP — use on trusted networks only")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.glass)
            }
        }
    }
}

/// Small colored dot + title for the status pill.
private struct StatusLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 7))
            configuration.title
        }
    }
}
