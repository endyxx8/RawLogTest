import SwiftUI

/// Data gyroskopu pro stabilizaci v počítači.
struct GyroSection: View {
    @Binding var settings: CameraSettings

    var body: some View {
        Section {
            Toggle("Data gyroskopu", isOn: $settings.gyro)
        } header: {
            Text("Stabilizace")
        } footer: {
            Text("Ke klipu se uloží soubor .gcsv se stejným názvem, Gyroflow ho najde sám. Smaže a sdílí se spolu s klipem. U klipů poslaných rovnou do Fotek zůstane v aplikaci, najdeš ho v Souborech.")
        }
    }
}

/// Skutečný nástavec na telefonu. Simulace anamorfotu je jiná funkce, proto tak dlouhý název.
struct AnamorphicSection: View {
    @Binding var settings: CameraSettings

    var body: some View {
        Section {
            Picker("Nasazený anamorfot", selection: $settings.squeeze) {
                ForEach(AnamorphicSqueeze.allCases) { Text($0.rawValue).tag($0) }
            }
        } footer: {
            Text("Jen pro skutečný anamorfotický nástavec nasazený na objektiv. Náhled se narovná, klip zůstane stažený jako ze senzoru a dostane značku poměru pixelu, podle které ho střižna narovná sama. Nic nesimuluje.")
        }
    }
}
