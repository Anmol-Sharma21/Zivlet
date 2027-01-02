import SwiftUI
import ZivletEngineKit
import ZivletSettings

/// Advanced: the helper versions, the command-line tool, diagnostics and the acknowledgements.
struct AdvancedPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section("Helpers") {
                ForEach(model.helperVersions, id: \.name) { helper in
                    LabeledContent(helper.name, value: helper.version ?? "Not found")
                }
                if model.helperVersions.isEmpty { Text("Checking…").foregroundStyle(.secondary) }
            }
            if let tool = model.commandLineTool { CommandLineToolSection(model: tool) }
            Section {
                if let copy = model.commands.copyDiagnostics { Button("Copy Diagnostics", action: copy) }
                Button("Acknowledgements…") { model.commands.openAcknowledgements?() }
                    .disabled(model.commands.openAcknowledgements == nil)
            }
        }
    }
}
