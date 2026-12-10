import SwiftUI
import Combine
import CoreLocation

// MARK: - Tab Selection Enum
enum UserHomeTab: Int, CaseIterable {
    case home = 0
    case vehicle = 1
    case guardian = 2
    case alert = 3
    
    var title: String {
        switch self {
        case .home: return "Home"
        case .vehicle: return "Vehicle"
        case .guardian: return "Guardian"
        case .alert: return "Alert"
        }
    }
    
    var iconName: String {
        switch self {
        case .home: return "house.fill"
        case .vehicle: return "car.fill"
        case .guardian: return "person.2.fill"
        case .alert: return "bell.fill"
        }
    }
    
    func icon(isSelected: Bool) -> String {
        switch self {
        case .home: return isSelected ? "house.fill" : "house"
        case .vehicle: return isSelected ? "car.fill" : "car"
        case .guardian: return isSelected ? "person.2.fill" : "person.2"
        case .alert: return isSelected ? "bell.fill" : "bell"
        }
    }
}

// MARK: - User Dashboard View Model
class UserDashboardViewModel: ObservableObject {
    let API = AppConfig.apiBaseURL
    let uid: String
    
    @Published var userName: String = ""
    @Published var vehicles: [Car] = []
    @Published var selectedCar: Car? = nil
    @Published var guardians: [FamilyMemberRecord] = []
    @Published var alerts: [EmergencyAlert] = []
    @Published var activeTab: UserHomeTab = .home
    @Published var isLoading: Bool = false
    @Published var errorMessage: String? = nil
    
    // Quick tip action sheets
    @Published var showDatasetRecorder: Bool = false
    @Published var datasetMode: DatasetRecordingMode = .rollover
    
    // Monitoring navigation
    @Published var showMonitoring: Bool = false
    
    // Add Vehicle Sheet
    @Published var showAddVehicleSheet: Bool = false
    
    // User Location Picker Sheet
    @Published var showLocationPickerSheet: Bool = false
    
    // Selected alert for tracking
    @Published var selectedAlertForTracking: EmergencyAlert? = nil
    
    init(uid: String) {
        self.uid = uid
        GeolocationService.shared.loadUserSelectedLocation(for: uid)
        // Restore cached user name if available
        if let cachedName = NotificationManager.shared.currentUserName, !cachedName.isEmpty {
            self.userName = cachedName
        }
    }
    
    var displayName: String {
        if !userName.isEmpty {
            return userName
        }
        if let prefix = uid.split(separator: "@").first {
            return prefix.capitalized
        }
        return "Traveler"
    }
    
    // MARK: - Category Helpers
    func categoryName(id: Int) -> String {
        switch id {
        case 1: return "SUV"
        case 2: return "Hatchback"
        case 3: return "Sedan"
        default: return "Vehicle"
        }
    }
    
    func categoryId(name: String) -> Int {
        switch name {
        case "SUV": return 1
        case "Hatchback": return 2
        case "Sedan": return 3
        default: return 1
        }
    }
    
    func carModelDisplay(car: Car?) -> String {
        guard let car = car else { return "No Vehicle" }
        if let make = car.make, !make.isEmpty {
            return make
        }
        switch car.categoryId {
        case 1: return "Toyota Prado"
        case 2: return "Suzuki Alto"
        case 3: return "Honda Civic"
        default: return "Vehicle"
        }
    }
    
    /// Resolves asset image: Alto for Hatchback (2), Prado for SUV (1), Civic for Sedan (3)
    func carImageName(for car: Car?) -> String {
        guard let car = car else { return "car_alto" }
        let lower = (car.make ?? "").lowercased()
        
        if car.categoryId == 2 || lower.contains("alto") || lower.contains("hatchback") || lower.contains("swift") {
            return "car_alto"
        } else if car.categoryId == 1 || lower.contains("prado") || lower.contains("suv") || lower.contains("jeep") {
            return "car_prado"
        } else if car.categoryId == 3 || lower.contains("civic") || lower.contains("sedan") || lower.contains("corolla") {
            return "car_civic"
        }
        
        switch car.categoryId {
        case 1: return "car_prado"
        case 2: return "car_alto"
        case 3: return "car_civic"
        default: return "car_alto"
        }
    }
    
    // MARK: - API Calls
    
    func loadAllData() {
        fetchUserProfile()
        fetchVehicles()
        fetchGuardians()
        fetchAlerts()
    }
    
    func fetchUserProfile() {
        guard !uid.isEmpty else { return }
        guard let url = URL(string: "\(API)/Auth/\(uid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? uid)") else { return }
        
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data = data,
                  let user = try? JSONDecoder().decode(User.self, from: data) else { return }
            DispatchQueue.main.async {
                self?.userName = user.name
                UserDefaults.standard.set(user.name, forKey: "savedUserName")
            }
        }.resume()
    }
    
    func fetchVehicles() {
        guard !uid.isEmpty else { return }
        guard let url = URL(string: "\(API)/SelectVehicle/UserVehicles?uid=\(uid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? uid)") else { return }
        
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let data = data, error == nil else { return }
            do {
                let fetchedCars = try JSONDecoder().decode([Car].self, from: data)
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.vehicles = fetchedCars
                    
                    // Restore recently used car
                    let savedRecentId = UserDefaults.standard.integer(forKey: "recent_car_\(self.uid)")
                    if savedRecentId > 0, let matched = fetchedCars.first(where: { $0.carId == savedRecentId }) {
                        self.selectedCar = matched
                    } else if let firstCar = fetchedCars.first {
                        self.selectedCar = firstCar
                        if let firstId = firstCar.carId {
                            UserDefaults.standard.set(firstId, forKey: "recent_car_\(self.uid)")
                        }
                    }
                }
            } catch {
                print("[UserDashboard] Vehicle decode error: \(error)")
            }
        }.resume()
    }
    
    func selectCar(_ car: Car) {
        selectedCar = car
        if let id = car.carId {
            UserDefaults.standard.set(id, forKey: "recent_car_\(uid)")
        }
    }
    
    func addVehicle(plate: String, make: String, carType: String, steeringSide: String, completion: @escaping (Bool) -> Void) {
        guard !plate.isEmpty, !make.isEmpty, !uid.isEmpty else {
            completion(false)
            return
        }
        guard let url = URL(string: "\(API)/SelectVehicle/AddVehicle") else {
            completion(false)
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let body: [String: Any] = [
            "Registration_No": plate,
            "Make": make,
            "Uid": uid,
            "Category_Id": categoryId(name: carType),
            "Steering_Side": steeringSide
        ]
        
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        
        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            DispatchQueue.main.async {
                if let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) {
                    self?.fetchVehicles()
                    completion(true)
                } else {
                    completion(false)
                }
            }
        }.resume()
    }
    
    func removeCar(id: Int) {
        guard let url = URL(string: "\(API)/SelectVehicle/RemoveVehicle?carId=\(id)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        
        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) {
                    self.vehicles.removeAll { $0.carId == id }
                    if self.selectedCar?.carId == id {
                        self.selectedCar = self.vehicles.first
                        if let firstId = self.selectedCar?.carId {
                            UserDefaults.standard.set(firstId, forKey: "recent_car_\(self.uid)")
                        }
                    }
                }
            }
        }.resume()
    }
    
    func fetchGuardians() {
        guard !uid.isEmpty else { return }
        guard let url = URL(string: "\(API)/FamilyMembers?uid=\(uid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? uid)") else { return }
        
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let data = data, error == nil else { return }
            do {
                let decoded = try JSONDecoder().decode([FamilyMemberRecord].self, from: data)
                DispatchQueue.main.async {
                    self?.guardians = decoded
                }
            } catch {
                print("[UserDashboard] Guardians decode error: \(error)")
            }
        }.resume()
    }
    
    func addGuardian(email: String, relationship: String, completion: @escaping (Bool, String?) -> Void) {
        guard !email.trimmingCharacters(in: .whitespaces).isEmpty else {
            completion(false, "Please enter guardian email")
            return
        }
        guard let url = URL(string: "\(API)/FamilyMembers/Add") else {
            completion(false, "Invalid API URL")
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let body: [String: Any] = [
            "Uid": uid.trimmingCharacters(in: .whitespaces),
            "GuardianId": email.trimmingCharacters(in: .whitespaces),
            "Relationship": relationship
        ]
        
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                if let error = error {
                    completion(false, error.localizedDescription)
                    return
                }
                guard let httpResponse = response as? HTTPURLResponse else {
                    completion(false, "Server did not respond")
                    return
                }
                if (200...299).contains(httpResponse.statusCode) {
                    self?.fetchGuardians()
                    completion(true, nil)
                } else {
                    let errMsg = String(data: data ?? Data(), encoding: .utf8) ?? "Failed to add guardian."
                    completion(false, errMsg)
                }
            }
        }.resume()
    }
    
    func removeGuardian(member: FamilyMemberRecord) {
        guard let url = URL(string: "\(API)/FamilyMembers/Remove?familyId=\(member.family_Id)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        
        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) {
                    self.guardians.removeAll { $0.family_Id == member.family_Id }
                }
            }
        }.resume()
    }
    
    func fetchAlerts() {
        guard !uid.isEmpty else { return }
        guard let url = URL(string: "\(API)/Alerts/Guardian?guardianId=\(uid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? uid)") else { return }
        
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let data = data, error == nil else { return }
            do {
                let decoded = try JSONDecoder().decode([EmergencyAlert].self, from: data)
                DispatchQueue.main.async {
                    // Filter out Normal or Low severity alerts: guardians should not receive/see normal or low severity alerts
                    self?.alerts = decoded.filter { !isNormalOrLowSeverity($0.severity) }
                }
            } catch {
                print("[UserDashboard] Alerts decode error: \(error)")
                if let str = String(data: data, encoding: .utf8) {
                    print("[UserDashboard] Raw response: \(str)")
                }
            }
        }.resume()
    }
    
    func markAlertAsSeen(alertId: Int) {
        guard let url = URL(string: "\(API)/Alerts/MarkAsSeen?alertId=\(alertId)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        URLSession.shared.dataTask(with: req) { [weak self] _, _, _ in
            DispatchQueue.main.async {
                withAnimation {
                    self?.alerts.removeAll { $0.alertId == alertId }
                }
            }
        }.resume()
    }
}

// MARK: - Main User Dashboard Container View
struct UserHomeDashboardView: View {
    let uid: String
    var onLogout: () -> Void = {}
    
    @StateObject private var viewModel: UserDashboardViewModel
    
    init(uid: String, onLogout: @escaping () -> Void = {}) {
        self.uid = uid
        self.onLogout = onLogout
        _viewModel = StateObject(wrappedValue: UserDashboardViewModel(uid: uid))
    }
    
    var body: some View {
        ZStack(alignment: .bottom) {
            // Screen Background
            Color(red: 247/255, green: 248/255, blue: 250/255)
                .edgesIgnoringSafeArea(.all)
            
            // Tab Content
            VStack(spacing: 0) {
                Group {
                    switch viewModel.activeTab {
                    case .home:
                        UserHomeScreen(viewModel: viewModel, onLogout: onLogout)
                    case .vehicle:
                        UserVehicleScreen(viewModel: viewModel)
                    case .guardian:
                        UserGuardianScreen(viewModel: viewModel)
                    case .alert:
                        UserAlertScreen(viewModel: viewModel)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                
                // Bottom Spacing for Floating Glassy Tab Bar
                Spacer().frame(height: 76)
            }
            
            // Modern Bottom Floating Navigation Bar
            CustomBottomTabBar(activeTab: $viewModel.activeTab, alertCount: viewModel.alerts.count)
        }
        .onAppear {
            viewModel.loadAllData()
        }
        .onChange(of: viewModel.activeTab) { newTab in
            if newTab == .alert {
                viewModel.fetchAlerts()
            }
        }
        .fullScreenCover(isPresented: $viewModel.showMonitoring) {
            if let car = viewModel.selectedCar {
                MonitoringScreen(
                    email: viewModel.uid,
                    carId: car.carId ?? 0,
                    uid: viewModel.uid,
                    make: car.make ?? viewModel.carModelDisplay(car: car),
                    plate: car.registrationNo,
                    categoryId: car.categoryId,
                    steeringSide: car.steeringSide ?? "Right-Hand",
                    onLogout: onLogout
                )
            }
        }
        .sheet(isPresented: $viewModel.showDatasetRecorder) {
            FallDatasetRecorderView(initialMode: viewModel.datasetMode)
        }
        .sheet(isPresented: $viewModel.showAddVehicleSheet) {
            AddVehicleModalSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showLocationPickerSheet) {
            LocationPickerMapView(
                title: "Set Your Location",
                subtitle: "Configure or change your present location",
                initialCoordinate: GeolocationService.shared.effectiveCurrentCoordinate,
                originalCoordinate: nil,
                userRole: "User",
                accidentId: nil,
                onConfirm: { newCoord in
                    GeolocationService.shared.setUserSelectedLocation(newCoord, for: viewModel.uid)
                    viewModel.showLocationPickerSheet = false
                },
                onCancel: {
                    viewModel.showLocationPickerSheet = false
                }
            )
        }
        .sheet(item: $viewModel.selectedAlertForTracking) { alert in
            AccidentLocationTrackingView(alert: alert)
        }
    }
}

// MARK: - 1. USER HOME TAB (Screen 1)
struct UserHomeScreen: View {
    @ObservedObject var viewModel: UserDashboardViewModel
    var onLogout: () -> Void = {}
    
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                // Top Header Greeting
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Hello, \(viewModel.displayName)!")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                        Text("Your travel companion is ready.")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(Color(white: 0.50))
                    }
                    
                    Spacer()
                    
                    // Profile Avatar with Logout Menu
                    Menu {
                        Section("Signed in as") {
                            Text(viewModel.uid)
                        }
                        Button(role: .destructive, action: onLogout) {
                            Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color(red: 254/255, green: 236/255, blue: 226/255))
                                .frame(width: 44, height: 44)
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 38))
                                .foregroundColor(Color(red: 255/255, green: 107/255, blue: 0/255))
                        }
                        .overlay(
                            Circle()
                                .stroke(Color.white, lineWidth: 2)
                        )
                        .shadow(color: Color.black.opacity(0.06), radius: 4, y: 2)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                
                // Main Page Simulation Mode Switcher (Demo 1:10 Track vs Real-World Actual Car)
                OperatingModeSwitcherCard()
                    .padding(.horizontal, 20)

                // Configure / Change Present Location Card (Live GPS only in Real-World Mode)
                PresentLocationHomeCard(viewModel: viewModel)
                    .padding(.horizontal, 20)
                
                // Hero Card: Recently Used Vehicle
                RecentlyUsedVehicleHeroCard(viewModel: viewModel)
                    .padding(.horizontal, 20)
                
                // Section: Safety Snapshot
                VStack(alignment: .leading, spacing: 12) {
                    Text("Safety Snapshot")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                    
                    HStack(spacing: 14) {
                        // Guardians Card
                        Button(action: {
                            viewModel.activeTab = .guardian
                        }) {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(spacing: 4) {
                                    // Mini overlapping avatar bubbles
                                    HStack(spacing: -8) {
                                        Circle()
                                            .fill(Color(red: 100/255, green: 116/255, blue: 139/255))
                                            .frame(width: 24, height: 24)
                                            .overlay(Text("U").font(.system(size: 10, weight: .bold)).foregroundColor(.white))
                                        Circle()
                                            .fill(Color(red: 239/255, green: 68/255, blue: 68/255).opacity(0.85))
                                            .frame(width: 24, height: 24)
                                            .overlay(Text("J").font(.system(size: 10, weight: .bold)).foregroundColor(.white))
                                        Circle()
                                            .fill(Color(red: 16/255, green: 185/255, blue: 129/255).opacity(0.85))
                                            .frame(width: 24, height: 24)
                                            .overlay(Text("G").font(.system(size: 10, weight: .bold)).foregroundColor(.white))
                                    }
                                    
                                    Spacer()
                                    
                                    // Active Badge
                                    Text("Active")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(Color(red: 16/255, green: 185/255, blue: 129/255))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color(red: 16/255, green: 185/255, blue: 129/255).opacity(0.12))
                                        .cornerRadius(12)
                                }
                                
                                Text("\(viewModel.guardians.count) Guardians")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white)
                            .cornerRadius(16)
                            .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
                        }
                        
                        // Vehicles Card
                        Button(action: {
                            viewModel.activeTab = .vehicle
                        }) {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Spacer()
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(Color(red: 255/255, green: 237/255, blue: 226/255))
                                            .frame(width: 32, height: 32)
                                        Image(systemName: "car.fill")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundColor(Color(red: 255/255, green: 107/255, blue: 0/255))
                                    }
                                }
                                
                                Text("\(viewModel.vehicles.count) Vehicle\(viewModel.vehicles.count == 1 ? "" : "s")")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white)
                            .cornerRadius(16)
                            .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
                        }
                    }
                }
                .padding(.horizontal, 20)
                
                // Section: Pre-Drive Quick Tips
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Pre-Drive Quick Tips")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                        Spacer()
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(white: 0.65))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(white: 0.65))
                        }
                    }
                    
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            PreDriveTipCard(
                                iconName: "figure.seated.side.airbag.on",
                                title: "Buckle Up",
                                subtitle: "Fasten seatbelts securely"
                            )
                            
                            PreDriveTipCard(
                                iconName: "iphone.slash",
                                title: "Stay Focused",
                                subtitle: "Hands on the steering wheel"
                            )
                            
                            PreDriveTipCard(
                                iconName: "speedometer",
                                title: "Speed Buffer",
                                subtitle: "Keep safe following distance"
                            )
                        }
                        .padding(.vertical, 4)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .refreshable {
            viewModel.loadAllData()
        }
    }
}

// MARK: - Present Location Configuration Card (Home Screen)
struct PresentLocationHomeCard: View {
    @ObservedObject var viewModel: UserDashboardViewModel
    @ObservedObject private var geo = GeolocationService.shared
    @ObservedObject private var appMode = AppModeManager.shared

    private var isManualPinShown: Bool {
        !appMode.isRealWorldMode && geo.userSelectedCoordinate != nil
    }
    
    private var displayedCoordinateText: String {
        if !appMode.isRealWorldMode, let selected = geo.userSelectedCoordinate {
            return GeolocationService.formatCoordinate(selected)
        }
        if let gps = geo.currentCoordinate {
            return GeolocationService.formatCoordinate(gps)
        }
        return appMode.isRealWorldMode ? "Acquiring live GPS…" : "Tap to set location"
    }
    
    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(isManualPinShown
                          ? Color(red: 255/255, green: 237/255, blue: 226/255)
                          : Color(red: 239/255, green: 246/255, blue: 255/255))
                    .frame(width: 42, height: 42)
                Image(systemName: isManualPinShown ? "mappin.and.ellipse" : "location.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(isManualPinShown
                                     ? Color(red: 255/255, green: 107/255, blue: 0/255)
                                     : Color.blue)
            }
            
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Present Location")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                    
                    Text(isManualPinShown ? "Selected" : "Live GPS")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(isManualPinShown
                                         ? Color(red: 255/255, green: 107/255, blue: 0/255)
                                         : Color(red: 16/255, green: 185/255, blue: 129/255))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (isManualPinShown
                             ? Color(red: 255/255, green: 107/255, blue: 0/255)
                             : Color(red: 16/255, green: 185/255, blue: 129/255)).opacity(0.14)
                        )
                        .cornerRadius(6)
                }
                
                Text(displayedCoordinateText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(white: 0.45))
                    .lineLimit(1)
            }
            
            Spacer()
            
            // Manual location controls are available ONLY in Demo Mode; Real-World Mode uses pure Live GPS
            if !appMode.isRealWorldMode {
                HStack(spacing: 6) {
                    if geo.userSelectedCoordinate != nil {
                        Button(action: {
                            GeolocationService.shared.setUserSelectedLocation(nil, for: viewModel.uid)
                        }) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.secondary)
                                .frame(width: 32, height: 32)
                                .background(Color(white: 0.94))
                                .cornerRadius(9)
                        }
                    }
                    
                    Button(action: {
                        viewModel.showLocationPickerSheet = true
                    }) {
                        Text(geo.userSelectedCoordinate != nil ? "Change" : "Set Location")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.blue)
                            .cornerRadius(9)
                    }
                }
            } else {
                Text("Auto GPS")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(red: 16/255, green: 185/255, blue: 129/255))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(red: 16/255, green: 185/255, blue: 129/255).opacity(0.12))
                    .cornerRadius(8)
            }
        }
        .padding(12)
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
    }
}

// MARK: - Hero Card: Recently Used Vehicle
struct RecentlyUsedVehicleHeroCard: View {
    @ObservedObject var viewModel: UserDashboardViewModel
    
    var body: some View {
        VStack(spacing: 14) {
            // Card Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recently Used Vehicle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.65))
                    
                    if let car = viewModel.selectedCar {
                        Text(viewModel.categoryName(id: car.categoryId))
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                        
                        Text("(\(viewModel.carModelDisplay(car: car)) - \(car.registrationNo))")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.85))
                    } else {
                        Text("No Vehicle Selected")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                        Text("Add or select a vehicle below")
                            .font(.system(size: 12))
                            .foregroundColor(Color.white.opacity(0.7))
                    }
                }
                
                Spacer()
                
                // "Active & Ready" Badge
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(red: 52/255, green: 211/255, blue: 153/255))
                        .frame(width: 6, height: 6)
                    Text("Active & Ready")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(red: 52/255, green: 211/255, blue: 153/255))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(red: 16/255, green: 185/255, blue: 129/255).opacity(0.18))
                .cornerRadius(20)
            }
            
            // Dynamic Car Image Render (Alto / Prado / Civic)
            ZStack {
                let imgName = viewModel.carImageName(for: viewModel.selectedCar)
                Image(imgName)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 140)
                    .cornerRadius(10)
                    .shadow(color: Color.black.opacity(0.35), radius: 8, y: 4)
            }
            .frame(maxWidth: .infinity)
            
            // "Start Monitoring" Button
            Button(action: {
                if viewModel.selectedCar != nil {
                    viewModel.showMonitoring = true
                } else if !viewModel.vehicles.isEmpty {
                    viewModel.selectedCar = viewModel.vehicles.first
                    viewModel.showMonitoring = true
                } else {
                    viewModel.showAddVehicleSheet = true
                }
            }) {
                HStack(spacing: 8) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                    Text(viewModel.selectedCar != nil ? "Start Monitoring" : "Add Vehicle to Start")
                        .font(.system(size: 15, weight: .bold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 255/255, green: 118/255, blue: 0/255),
                            Color(red: 255/255, green: 80/255, blue: 0/255)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .cornerRadius(12)
                .shadow(color: Color(red: 255/255, green: 90/255, blue: 0/255).opacity(0.35), radius: 8, y: 4)
            }
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 26/255, green: 32/255, blue: 44/255),
                    Color(red: 15/255, green: 19/255, blue: 27/255)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 10, y: 4)
    }
}

// MARK: - Pre-Drive Quick Tip Card
struct PreDriveTipCard: View {
    let iconName: String
    let title: String
    let subtitle: String
    
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(red: 255/255, green: 242/255, blue: 232/255))
                    .frame(width: 44, height: 44)
                Image(systemName: iconName)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(Color(red: 255/255, green: 107/255, blue: 0/255))
            }
            
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
            
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundColor(Color(white: 0.55))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(width: 120, height: 110)
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.04), radius: 4, y: 2)
    }
}

// MARK: - 2. VEHICLE TAB (Screen 2)
struct UserVehicleScreen: View {
    @ObservedObject var viewModel: UserDashboardViewModel
    
    var body: some View {
        VStack(spacing: 0) {
            // Top Orange Header Banner
            HStack {
                Text("Select Vehicle")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(.white)
                
                Spacer()
                
                Button(action: {
                    viewModel.showAddVehicleSheet = true
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                        Text("Add")
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.22))
                    .cornerRadius(8)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 16)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 255/255, green: 118/255, blue: 0/255),
                        Color(red: 255/255, green: 85/255, blue: 0/255)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            
            // Vehicles List
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Registered Vehicles (\(viewModel.vehicles.count))")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                        .padding(.top, 16)
                        .padding(.horizontal, 20)
                    
                    if viewModel.vehicles.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "car.2.fill")
                                .font(.system(size: 44))
                                .foregroundColor(Color(white: 0.65))
                            Text("No Vehicles Registered")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                            Text("Add your vehicle to enable real-time accident monitoring and vehicle-specific deformation simulation.")
                                .font(.system(size: 13))
                                .foregroundColor(Color(white: 0.55))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                            
                            Button(action: {
                                viewModel.showAddVehicleSheet = true
                            }) {
                                HStack {
                                    Image(systemName: "plus.circle.fill")
                                    Text("Add Your Vehicle")
                                }
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(Color(red: 255/255, green: 107/255, blue: 0/255))
                                .cornerRadius(10)
                            }
                            .padding(.top, 8)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                        .background(Color.white)
                        .cornerRadius(18)
                        .padding(.horizontal, 20)
                    } else {
                        ForEach(viewModel.vehicles) { car in
                            RegisteredVehicleCard(
                                car: car,
                                isPrimary: viewModel.selectedCar?.carId == car.carId,
                                onSelect: {
                                    viewModel.selectCar(car)
                                },
                                onRemove: {
                                    if let id = car.carId {
                                        viewModel.removeCar(id: id)
                                    }
                                }
                            )
                            .padding(.horizontal, 20)
                        }
                    }
                    
                    // Fixed "+ Add Vehicle" Primary Button at Bottom of List
                    Button(action: {
                        viewModel.showAddVehicleSheet = true
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .bold))
                            Text("Add Vehicle")
                                .font(.system(size: 16, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color(red: 240/255, green: 65/255, blue: 50/255))
                        .cornerRadius(14)
                        .shadow(color: Color(red: 240/255, green: 65/255, blue: 50/255).opacity(0.3), radius: 8, y: 4)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
        }
    }
}

// MARK: - Registered Vehicle Card Component
struct RegisteredVehicleCard: View {
    let car: Car
    let isPrimary: Bool
    let onSelect: () -> Void
    let onRemove: () -> Void
    
    var categoryTitle: String {
        switch car.categoryId {
        case 1: return "SUV"
        case 2: return "Hatchback"
        case 3: return "Sedan"
        default: return "Vehicle"
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header: Car Icon + Name + Primary Badge
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color(red: 255/255, green: 107/255, blue: 0/255))
                        .frame(width: 44, height: 44)
                    Image(systemName: "car.fill")
                        .font(.system(size: 20))
                        .foregroundColor(.white)
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(categoryTitle)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                    
                    Text(car.make ?? "Custom Vehicle")
                        .font(.system(size: 13))
                        .foregroundColor(Color(white: 0.50))
                }
                
                Spacer()
                
                if isPrimary {
                    Text("Primary")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(red: 90/255, green: 100/255, blue: 130/255))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 235/255, green: 238/255, blue: 245/255))
                        .cornerRadius(8)
                }
            }
            
            // Plate Number
            VStack(alignment: .leading, spacing: 2) {
                Text("Plate Number")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(white: 0.55))
                Text(car.registrationNo)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
            }
            
            // Action Buttons
            HStack(spacing: 10) {
                Button(action: onSelect) {
                    Text(isPrimary ? "Selected Car" : "Select This Car")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color(red: 255/255, green: 125/255, blue: 30/255),
                                    Color(red: 255/255, green: 80/255, blue: 0/255)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .cornerRadius(10)
                        .shadow(color: Color(red: 255/255, green: 100/255, blue: 0/255).opacity(0.25), radius: 5, y: 2)
                }
                
                Button(action: onRemove) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(red: 254/255, green: 238/255, blue: 238/255))
                            .frame(width: 44, height: 44)
                        Image(systemName: "trash")
                            .font(.system(size: 16))
                            .foregroundColor(Color.red)
                    }
                }
            }
        }
        .padding(16)
        .background(Color.white)
        .cornerRadius(18)
        .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
    }
}

// MARK: - 3. GUARDIAN TAB (Screen 3)
struct UserGuardianScreen: View {
    @ObservedObject var viewModel: UserDashboardViewModel
    
    @State private var guardianEmail = ""
    @State private var selectedRelationship = "Parent"
    @State private var isSubmitting = false
    @State private var alertMessage: String? = nil
    @State private var isErrorAlert = false
    
    let relationships = ["Parent", "Father", "Mother", "Spouse", "Sibling", "Brother", "Sister", "Child", "Friend", "Guardian"]
       
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                // Header
                VStack(alignment: .leading, spacing: 3) {
                    Text("Family & Guardians")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                    Text("Emergency notifications for your family & loved ones.")
                        .font(.system(size: 13))
                        .foregroundColor(Color(white: 0.50))
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                
                // Emergency Contact Network Banner Card
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color(red: 254/255, green: 243/255, blue: 199/255))
                            .frame(width: 36, height: 36)
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color(red: 217/255, green: 119/255, blue: 6/255))
                    }
                    
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Emergency Contact Network")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Color(red: 146/255, green: 64/255, blue: 14/255))
                        Text("Guardians added here receive secondary contact alerts with real-time tracking whenever an accident is detected.")
                            .font(.system(size: 11))
                            .foregroundColor(Color(red: 161/255, green: 98/255, blue: 7/255))
                            .lineSpacing(2)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 255/255, green: 251/255, blue: 235/255))
                .cornerRadius(14)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color(red: 254/255, green: 215/255, blue: 170/255), lineWidth: 1)
                )
                .padding(.horizontal, 20)
                
                // Add Guardian Card
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.plus")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(Color(red: 255/255, green: 107/255, blue: 0/255))
                        Text("Add Guardian / Family Member")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                    }
                    
                    // Email Input
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Guardian User ID (Email)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(white: 0.45))
                        
                        HStack {
                            Image(systemName: "envelope.fill")
                                .font(.system(size: 14))
                                .foregroundColor(Color(white: 0.65))
                            TextField("Enter guardian's email...", text: $guardianEmail)
                                .font(.system(size: 14))
                                .keyboardType(.emailAddress)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }
                        .padding(12)
                        .background(Color(red: 245/255, green: 246/255, blue: 248/255))
                        .cornerRadius(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color(white: 0.88), lineWidth: 1)
                        )
                    }
                    
                    // Relationship Picker
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Relationship")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(white: 0.45))
                        
                        Menu {
                            ForEach(relationships, id: \.self) { rel in
                                Button(rel) {
                                    selectedRelationship = rel
                                }
                            }
                        } label: {
                            HStack {
                                Image(systemName: "person.2.fill")
                                    .font(.system(size: 14))
                                    .foregroundColor(Color(white: 0.65))
                                Text(selectedRelationship)
                                    .font(.system(size: 14))
                                    .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                                Spacer()
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Color(white: 0.55))
                            }
                            .padding(12)
                            .background(Color(red: 245/255, green: 246/255, blue: 248/255))
                            .cornerRadius(10)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color(white: 0.88), lineWidth: 1)
                            )
                        }
                    }
                    
                    // Add Button
                    Button(action: {
                        isSubmitting = true
                        viewModel.addGuardian(email: guardianEmail, relationship: selectedRelationship) { success, msg in
                            isSubmitting = false
                            if success {
                                guardianEmail = ""
                                alertMessage = "Guardian added successfully!"
                                isErrorAlert = false
                            } else {
                                alertMessage = msg ?? "Failed to add guardian."
                                isErrorAlert = true
                            }
                        }
                    }) {
                        HStack(spacing: 6) {
                            if isSubmitting {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            } else {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 15, weight: .bold))
                                Text("Add Guardian")
                                    .font(.system(size: 15, weight: .bold))
                            }
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color(red: 255/255, green: 107/255, blue: 0/255))
                        .cornerRadius(12)
                        .shadow(color: Color(red: 255/255, green: 107/255, blue: 0/255).opacity(0.3), radius: 6, y: 3)
                    }
                    .disabled(isSubmitting)
                    
                    if let msg = alertMessage {
                        Text(msg)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(isErrorAlert ? .red : .green)
                            .padding(.top, 2)
                    }
                }
                .padding(16)
                .background(Color.white)
                .cornerRadius(18)
                .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
                .padding(.horizontal, 20)
                
                // Section: Your Added Guardians
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your Added Guardians (\(viewModel.guardians.count))")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                    
                    if viewModel.guardians.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "person.2.slash")
                                .font(.system(size: 32))
                                .foregroundColor(Color(white: 0.65))
                            Text("No Guardians Added")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                            Text("Add family members above so they receive instant alerts and live GPS tracking during an emergency.")
                                .font(.system(size: 12))
                                .foregroundColor(Color(white: 0.55))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .background(Color.white)
                        .cornerRadius(16)
                    } else {
                        ForEach(viewModel.guardians) { member in
                            AddedGuardianRow(member: member) {
                                viewModel.removeGuardian(member: member)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
    }
}

// MARK: - Added Guardian Row
struct AddedGuardianRow: View {
    let member: FamilyMemberRecord
    let onRemove: () -> Void
    
    var initials: String {
        let name = member.guardianName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            let parts = name.split(separator: " ")
            if parts.count >= 2 {
                return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased()
            }
            return String(name.prefix(2)).uppercased()
        }
        return String(member.guardian_Id.prefix(2)).uppercased()
    }
    
    var body: some View {
        HStack(spacing: 12) {
            // Initials Avatar
            ZStack {
                Circle()
                    .fill(Color(red: 100/255, green: 116/255, blue: 139/255))
                    .frame(width: 42, height: 42)
                Text(initials)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
            }
            
            // Info
            VStack(alignment: .leading, spacing: 2) {
                Text(member.guardian_Id)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                    .lineLimit(1)
                
                if !member.guardianContact.isEmpty {
                    Text("Contact: \(member.guardianContact)")
                        .font(.system(size: 11))
                        .foregroundColor(Color(white: 0.55))
                }
            }
            
            Spacer()
            
            // Relationship Pill Badge
            Text(member.relationship)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color(red: 194/255, green: 65/255, blue: 12/255))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(red: 254/255, green: 237/255, blue: 226/255))
                .cornerRadius(12)
            
            // Delete Button
            Button(action: onRemove) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(red: 254/255, green: 238/255, blue: 238/255))
                        .frame(width: 32, height: 32)
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .foregroundColor(Color.red)
                }
            }
        }
        .padding(14)
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.03), radius: 4, y: 2)
    }
}

// MARK: - 4. ALERT TAB (Screen 4)
struct UserAlertScreen: View {
    @ObservedObject var viewModel: UserDashboardViewModel
    @State private var selectedAlertForDetail: EmergencyAlert? = nil
    
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack {
                    Text("Guardian Emergency Alerts")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                    
                    Spacer()
                    
                    Button(action: {
                        viewModel.fetchAlerts()
                    }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color(white: 0.45))
                            .padding(8)
                            .background(Color.white)
                            .clipShape(Circle())
                            .shadow(color: Color.black.opacity(0.04), radius: 3)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                
                if viewModel.alerts.isEmpty {
                    // Safe State Top Banner
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(Color(red: 16/255, green: 185/255, blue: 129/255))
                        
                        VStack(alignment: .leading, spacing: 1) {
                            Text("ALL FAMILY MEMBERS ARE SAFE")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(red: 6/255, green: 95/255, blue: 70/255))
                            Text("No active accident alerts reported")
                                .font(.system(size: 11))
                                .foregroundColor(Color(red: 4/255, green: 120/255, blue: 87/255))
                        }
                        Spacer()
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity)
                    .background(Color(red: 236/255, green: 253/255, blue: 245/255))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color(red: 167/255, green: 243/255, blue: 208/255), lineWidth: 1)
                    )
                    .padding(.horizontal, 20)
                    
                    // Center Animated Radar & Shield Graphic
                    VStack(spacing: 20) {
                        RadarSafeGraphic()
                            .frame(width: 180, height: 180)
                            .padding(.top, 40)
                        
                        VStack(spacing: 6) {
                            Text("All Family Members Are Safe")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(Color(red: 24/255, green: 28/255, blue: 36/255))
                            
                            Text("Your loved ones haven't reported any accidents.")
                                .font(.system(size: 13))
                                .foregroundColor(Color(white: 0.50))
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                } else {
                    // Emergency Alerts List with dynamic severity badge colors and location
                    VStack(spacing: 14) {
                        ForEach(viewModel.alerts) { alert in
                            AlertCard(
                                alert: alert,
                                mode: .guardian,
                                onViewDetail: {
                                    selectedAlertForDetail = alert
                                },
                                onTrackLocation: {
                                    viewModel.selectedAlertForTracking = alert
                                },
                                onAcknowledge: {
                                    viewModel.markAlertAsSeen(alertId: alert.alertId)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 24)
        }
        .onAppear {
            viewModel.fetchAlerts()
        }
        .refreshable {
            viewModel.fetchAlerts()
        }
        .sheet(item: $selectedAlertForDetail) { alert in
            AlertDetailSheet(
                alert: alert,
                onTrackLocation: {
                    selectedAlertForDetail = nil
                    viewModel.selectedAlertForTracking = alert
                },
                onAcknowledge: {
                    selectedAlertForDetail = nil
                    viewModel.markAlertAsSeen(alertId: alert.alertId)
                }
            )
        }
    }
}

// MARK: - Animated Radar Graphic for Safe State
struct RadarSafeGraphic: View {
    @State private var isPulsing = false
    
    var body: some View {
        ZStack {
            // Concentric Rings
            ForEach(0..<3) { i in
                Circle()
                    .stroke(
                        Color(red: 16/255, green: 185/255, blue: 129/255).opacity(0.18 - Double(i) * 0.05),
                        lineWidth: 1.5
                    )
                    .frame(width: CGFloat(60 + i * 45), height: CGFloat(60 + i * 45))
            }
            
            // Soft Radial Glow
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 16/255, green: 185/255, blue: 129/255).opacity(0.20),
                            Color(red: 16/255, green: 185/255, blue: 129/255).opacity(0.0)
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 80
                    )
                )
                .frame(width: 160, height: 160)
                .scaleEffect(isPulsing ? 1.08 : 0.94)
                .animation(Animation.easeInOut(duration: 2.2).repeatForever(autoreverses: true), value: isPulsing)
            
            // Center Shield
            ZStack {
                Circle()
                    .fill(Color(red: 236/255, green: 253/255, blue: 245/255))
                    .frame(width: 58, height: 58)
                    .overlay(
                        Circle()
                            .stroke(Color(red: 16/255, green: 185/255, blue: 129/255).opacity(0.4), lineWidth: 1.5)
                    )
                
                Image(systemName: "shield.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(Color(red: 16/255, green: 185/255, blue: 129/255))
            }
        }
        .onAppear {
            isPulsing = true
        }
    }
}

// MARK: - Rounded Corners Shape Helper
struct RoundedCornersShape: Shape {
    var radius: CGFloat = .infinity
    var corners: UIRectCorner = .allCorners

    func path(in rect: CGRect) -> Path {
        let path = UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        )
        return Path(path.cgPath)
    }
}

// MARK: - Modern Bottom Glassy Navigation Bar
struct CustomBottomTabBar: View {
    @Binding var activeTab: UserHomeTab
    var alertCount: Int = 0
    
    var body: some View {
        HStack(spacing: 0) {
            ForEach(UserHomeTab.allCases, id: \.self) { tab in
                Button(action: {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) {
                        activeTab = tab
                    }
                }) {
                    VStack(spacing: 4) {
                        // Signature Peach Capsule Pill around Active Icon
                        ZStack {
                            if activeTab == tab {
                                Capsule()
                                    .fill(Color(red: 254/255, green: 237/255, blue: 226/255))
                                    .frame(width: 52, height: 28)
                                    .transition(.scale.combined(with: .opacity))
                            }
                            
                            Image(systemName: tab.icon(isSelected: activeTab == tab))
                                .font(.system(size: 18, weight: activeTab == tab ? .bold : .medium))
                                .foregroundColor(activeTab == tab ? Color(red: 255/255, green: 107/255, blue: 0/255) : Color(red: 148/255, green: 163/255, blue: 184/255))
                            
                            // Badge for Alert Tab
                            if tab == .alert && alertCount > 0 {
                                Circle()
                                    .fill(Color(red: 224/255, green: 30/255, blue: 36/255))
                                    .frame(width: 8, height: 8)
                                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                    .offset(x: 14, y: -8)
                            }
                        }
                        .frame(height: 30)
                        
                        Text(tab.title)
                            .font(.system(size: 11, weight: activeTab == tab ? .bold : .medium))
                            .foregroundColor(activeTab == tab ? Color(red: 255/255, green: 107/255, blue: 0/255) : Color(red: 148/255, green: 163/255, blue: 184/255))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .background(
            ZStack {
                // Glassy Frosted UltraThinMaterial
                Color.white.opacity(0.85)
                    .background(.ultraThinMaterial)
            }
            .clipShape(RoundedCornersShape(radius: 24, corners: [.topLeft, .topRight]))
            .shadow(color: Color.black.opacity(0.06), radius: 14, x: 0, y: -4)
            .ignoresSafeArea(edges: .bottom)
        )
        .overlay(
            VStack {
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.9),
                                Color.black.opacity(0.07),
                                Color.white.opacity(0.9)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 0.6)
                Spacer()
            }
        )
    }
}

// MARK: - Add Vehicle Modal Sheet
struct AddVehicleModalSheet: View {
    @ObservedObject var viewModel: UserDashboardViewModel
    @Environment(\.presentationMode) var presentationMode
    
    @State private var plateNumber = ""
    @State private var make = ""
    @State private var selectedCarType = "Hatchback"
    @State private var selectedSteeringSide = "Right-Hand"
    @State private var isSubmitting = false
    @State private var errorMessage: String? = nil
    
    let carTypes = ["Hatchback", "SUV", "Sedan"]
    let steeringSides = ["Right-Hand", "Left-Hand"]
    
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Header Subtitle
                    Text("Register your vehicle to calibrate crash sensors and dynamic structural damage propagation.")
                        .font(.system(size: 13))
                        .foregroundColor(Color(white: 0.50))
                        .padding(.top, 4)
                    
                    // Plate Number Field
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Registration / Plate Number")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(white: 0.45))
                        
                        TextField("e.g. ASD-567", text: $plateNumber)
                            .padding(12)
                            .background(Color(red: 245/255, green: 246/255, blue: 248/255))
                            .cornerRadius(10)
                            .autocapitalization(.allCharacters)
                    }
                    
                    // Make Field
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Vehicle Make / Model")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(white: 0.45))
                        
                        TextField("e.g. Suzuki Alto, Toyota Prado, Honda Civic", text: $make)
                            .padding(12)
                            .background(Color(red: 245/255, green: 246/255, blue: 248/255))
                            .cornerRadius(10)
                    }
                    
                    // Car Category Picker
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Vehicle Category")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(white: 0.45))
                        
                        Picker("Category", selection: $selectedCarType) {
                            ForEach(carTypes, id: \.self) { type in
                                Text(type).tag(type)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    
                    // Steering Side Picker
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Steering Orientation")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(white: 0.45))
                        
                        Picker("Steering", selection: $selectedSteeringSide) {
                            ForEach(steeringSides, id: \.self) { side in
                                Text(side).tag(side)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    
                    if let err = errorMessage {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundColor(.red)
                    }
                    
                    // Submit Button
                    Button(action: {
                        guard !plateNumber.trimmingCharacters(in: .whitespaces).isEmpty,
                              !make.trimmingCharacters(in: .whitespaces).isEmpty else {
                            errorMessage = "Please enter both Plate Number and Make."
                            return
                        }
                        isSubmitting = true
                        errorMessage = nil
                        viewModel.addVehicle(
                            plate: plateNumber.trimmingCharacters(in: .whitespaces),
                            make: make.trimmingCharacters(in: .whitespaces),
                            carType: selectedCarType,
                            steeringSide: selectedSteeringSide
                        ) { success in
                            isSubmitting = false
                            if success {
                                presentationMode.wrappedValue.dismiss()
                            } else {
                                errorMessage = "Failed to add vehicle. Please try again."
                            }
                        }
                    }) {
                        HStack(spacing: 6) {
                            if isSubmitting {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            } else {
                                Image(systemName: "plus.circle.fill")
                                Text("Add Vehicle")
                            }
                        }
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color(red: 255/255, green: 107/255, blue: 0/255))
                        .cornerRadius(12)
                        .shadow(color: Color(red: 255/255, green: 107/255, blue: 0/255).opacity(0.3), radius: 6, y: 3)
                    }
                    .disabled(isSubmitting)
                    .padding(.top, 10)
                }
                .padding(20)
            }
            .navigationTitle("Add Vehicle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
    }
}
