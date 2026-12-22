import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Server") {
                TextField("Server address", text: $settings.server)
                if let err = model.connectionError {
                    Text(err).foregroundColor(.orange)
                } else {
                    Text("Connected: \(model.songs.count) songs")
                }
            }
            Section("Singing") {
                Picker("Players", selection: $settings.players) {
                    Text("1").tag(1)
                    Text("2").tag(2)
                    Text("3").tag(3)
                    Text("4").tag(4)
                }
                Picker("Difficulty", selection: $settings.difficulty) {
                    Text("Easy").tag(0)
                    Text("Medium").tag(1)
                    Text("Hard").tag(2)
                }
                Picker("Microphone delay", selection: $settings.micDelayMs) {
                    ForEach([-300, -200, -100, 0, 100, 200, 300, 400, 500], id: \.self) { ms in
                        Text("\(ms) ms").tag(ms)
                    }
                }
            }
            Section("Phone microphones") {
                Text("Each singer opens this on their phone: \(model.api.micPageURL)")
                Text("(The phone will warn about the certificate once; accept it.)")
                    .font(.callout).opacity(0.7)
            }
        }
    }
}
