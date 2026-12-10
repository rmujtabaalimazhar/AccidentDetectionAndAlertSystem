import Foundation
import SwiftUI
import Combine

/// Central Configuration for the iOS Application.
///
/// 💡 CLOUD DEPLOYMENT (Render.com + Aiven MySQL — works on 4G/5G anywhere):
/// Replace `apiBaseURL` below with your Render URL + `/api`:
///     static let apiBaseURL = "https://accident-detection-api.onrender.com/api"
///
/// 💡 LOCAL MAC TESTING (same Wi-Fi only):
///     static let apiBaseURL = "http://<your-mac-ip>:5192/api"
struct AppConfig {
    /// Base URL for the ASP.NET Core Backend API
    static let apiBaseURL = "http://192.168.0.109:5192/api"
}

/// Shared App-Wide Operating Mode Manager (Demo 1:10 Track vs. Real-World Actual Car).
/// Persisted in UserDefaults so selecting a mode on the main page drives behavior across all screens & roles.
final class AppModeManager: ObservableObject {
    static let shared = AppModeManager()

    private let modeKey = "is_real_world_mode"

    @Published var isRealWorldMode: Bool {
        didSet {
            UserDefaults.standard.set(isRealWorldMode, forKey: modeKey)
        }
    }

    var modeTag: String {
        isRealWorldMode ? "[REAL-WORLD]" : "[DEMO 1:10]"
    }

    var modeTitle: String {
        isRealWorldMode ? "Real-World (Actual Car)" : "Demo (1:10 Track)"
    }

    var modeDescription: String {
        isRealWorldMode
            ? "1:1 car physics • Live GPS only • Auto speed & driving detection"
            : "1:10 toy car Froude scaling • 4m track timer • Manual pin allowed"
    }

    private init() {
        self.isRealWorldMode = UserDefaults.standard.bool(forKey: "is_real_world_mode")
    }
}

/// Reusable Demo vs. Real-World Mode Switcher for Main Pages (Login, User Home, Rescue Center).
struct OperatingModeSwitcherCard: View {
    @ObservedObject private var appMode = AppModeManager.shared
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(spacing: 6) {
                Image(systemName: appMode.isRealWorldMode ? "car.fill" : "slider.horizontal.below.rectangle")
                    .font(.system(size: compact ? 12 : 14, weight: .bold))
                    .foregroundColor(appMode.isRealWorldMode ? Color(red: 16/255, green: 185/255, blue: 129/255) : Color.blue)
                Text("Simulation Mode")
                    .font(.system(size: compact ? 12 : 13, weight: .bold))
                    .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                Spacer()
                Text(appMode.modeTag)
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(appMode.isRealWorldMode ? Color(red: 16/255, green: 185/255, blue: 129/255) : Color.blue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((appMode.isRealWorldMode ? Color(red: 16/255, green: 185/255, blue: 129/255) : Color.blue).opacity(0.14))
                    .cornerRadius(6)
            }

            Picker("Operating Mode", selection: $appMode.isRealWorldMode) {
                Text("Demo (1:10 Track)").tag(false)
                Text("Real-World (Actual Car)").tag(true)
            }
            .pickerStyle(.segmented)

            if !compact {
                Text(appMode.modeDescription)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(white: 0.45))
            }
        }
        .padding(compact ? 10 : 12)
        .background(Color.white)
        .cornerRadius(compact ? 12 : 16)
        .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
    }
}






