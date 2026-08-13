import EPUBCore
import SwiftUI

/// Reader-local "Aa" type controls: text size, reader width, and appearance,
/// without a trip to Settings.
struct TypeControlsButton: View {
    @Environment(AppSettings.self) private var settings
    @State private var showingPopover = false

    var body: some View {
        Button("Text Appearance", systemImage: "textformat.size") {
            showingPopover.toggle()
        }
        .help("Text size and appearance")
        .popover(isPresented: $showingPopover, arrowEdge: .bottom) {
            TypeControlsPopover()
        }
    }
}

private struct TypeControlsPopover: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 14) {
            LabeledContent("Size") {
                Slider(value: $settings.fontSize, in: 12...32, step: 1) {
                    Text("Text size")
                } minimumValueLabel: {
                    Text("A").font(.footnote)
                } maximumValueLabel: {
                    Text("A").font(.title3)
                }
            }
            LabeledContent("Width") {
                Slider(value: $settings.readerWidth, in: 440...900, step: 20) {
                    Text("Reader width")
                }
            }
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(16)
        .frame(width: 300)
    }
}

/// Transient hint shown while a sentence is pending confirmation.
struct PendingSelectionHint: View {
    var body: some View {
        Label("Click the sentence again to read from there", systemImage: "cursorarrow.click.2")
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: .capsule)
            .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.5))
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .accessibilityLabel("A sentence is selected. Click it again to read from there.")
    }
}
