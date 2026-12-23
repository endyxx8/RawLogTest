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
