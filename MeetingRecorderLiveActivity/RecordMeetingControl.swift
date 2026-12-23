import SwiftUI
import WidgetKit

// The control people can add to Control Center, or keep in the menu bar.
struct RecordMeetingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: RecordingControl.kind, provider: Provider()) { isRecording in
            ControlWidgetToggle("Record Meeting", isOn: isRecording, action: RecordMeetingIntent()) { isRecording in
                Label(
                    isRecording ? "Recording" : "Off",
                    systemImage: isRecording ? "record.circle.fill" : "record.circle"
                )
            }
            .tint(.red)
        }
        .displayName("Record Meeting")
        .description("Starts and stops recording a meeting.")
    }

    private struct Provider: ControlValueProvider {
        let previewValue = false

        func currentValue() async throws -> Bool {
            RecordingStatus.isRecording()
        }
    }
}
