import SwiftUI



struct VehicleScreen: View {
    let API = AppConfig.apiBaseURL
    var uid: String = ""
    var onLogout: () -> Void = {}
    
    @State private var plateNumber = ""
    @State private var make = ""
    @State private var selectedCarType: String? = nil
    @State private var selectedSteeringSide: String = "Right-Hand"
    @State private var vehicles: [Car] = []
    @State private var showDropdown = false
    
    let carTypes = ["SUV", "Hatchback", "Sedan"]
    let steeringSides = ["Right-Hand", "Left-Hand"]
    
    // For navigation in SwiftUI
    @State private var navigateToDashboard = false
    @State private var selectedCarForDashboard: Car? = nil
    @State private var showFamilyMembers = false
    @State private var showGuardianAlerts = false
    @State private var showDatasetRecorder = false
    @State private var datasetRecorderMode: DatasetRecordingMode = .rollover
    
    func categoryName(id: Int) -> String {
        switch id {
        case 1: return "SUV"
        case 2: return "Hatchback"
        case 3: return "Sedan"
        default: return "Unknown"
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
    
    func fetchUserVehicles() {
        guard !uid.isEmpty else {
            print("⚠️ UID missing")
            return
        }
        
        print("📡 Fetching vehicles for UID: \(uid)")
        
        guard let url = URL(string: "\(API)/SelectVehicle/UserVehicles?uid=\(uid)") else { return }
        
        URLSession.shared.dataTask(with: url) { data, response, error in
            if let error = error {
                print("❌ Fetch error: \(error)")
                return
            }
            guard let data = data else { return }
            do {
                let fetchedCars = try JSONDecoder().decode([Car].self, from: data)
                DispatchQueue.main.async {
                    self.vehicles = fetchedCars
                }
            } catch {
                print("❌ Fetch decode error: \(error)")
            }
        }.resume()
    }
    
    func addVehicle() {
        guard let carType = selectedCarType, !plateNumber.isEmpty, !make.isEmpty else {
            // Alert fill all fields
            return
        }
        
        print("➕ Adding vehicle...")
        guard let url = URL(string: "\(API)/SelectVehicle/AddVehicle") else { return }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let body: [String: Any] = [
            "Registration_No": plateNumber,
            "Make": make,
            "Uid": uid,
            "Category_Id": categoryId(name: carType),
            "Steering_Side": selectedSteeringSide
        ]
        
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                print("❌ Add error: \(error)")
                return
            }
            if let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) {
                DispatchQueue.main.async {
                    fetchUserVehicles()
                    clearForm()
                }
            }
        }.resume()
    }
    
    func removeCar(id: Int) {
        print("🗑 Removing car: \(id)")
        guard let url = URL(string: "\(API)/SelectVehicle/RemoveVehicle?carId=\(id)") else { return }
        
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                print("❌ Delete error: \(error)")
                return
            }
            if let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) {
                DispatchQueue.main.async {
                    self.vehicles.removeAll { $0.carId == id }
                }
            }
        }.resume()
    }
    
    func clearForm() {
        plateNumber = ""
        make = ""
        selectedCarType = nil
        selectedSteeringSide = "Right-Hand"
    }

    @ViewBuilder
    private var monitoringDestination: some View {
        MonitoringScreen(
            email: uid,
            carId: selectedCarForDashboard?.carId ?? 0,
            uid: uid,
            make: selectedCarForDashboard?.make ?? "",
            plate: selectedCarForDashboard?.registrationNo ?? "",
            categoryId: selectedCarForDashboard?.categoryId ?? 1,
            steeringSide: selectedCarForDashboard?.steeringSide ?? "Right-Hand",
            onLogout: onLogout
        )
    }
    
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    // Quick Action Emergency, Family & Dataset Recorders
                    HStack(spacing: 6) {
                        Button(action: { showFamilyMembers = true }) {
                            HStack(spacing: 3) {
                                Image(systemName: "person.2.fill")
                                    .font(.system(size: 11))
                                Text("Guardians")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundColor(.blue)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.white)
                            .cornerRadius(10)
                            .shadow(color: Color.black.opacity(0.04), radius: 3)
                        }
                        
                        Button(action: { showGuardianAlerts = true }) {
                            HStack(spacing: 3) {
                                Image(systemName: "bell.fill")
                                    .font(.system(size: 11))
                                Text("Alerts")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundColor(.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.white)
                            .cornerRadius(10)
                            .shadow(color: Color.black.opacity(0.04), radius: 3)
                        }
                        
                        Button(action: {
                            datasetRecorderMode = .rollover
                            showDatasetRecorder = true
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                    .font(.system(size: 11))
                                Text("Rollover")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundColor(.orange)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.white)
                            .cornerRadius(10)
                            .shadow(color: Color.black.opacity(0.04), radius: 3)
                        }
                        
                        Button(action: {
                            datasetRecorderMode = .fall
                            showDatasetRecorder = true
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "record.circle.fill")
                                    .font(.system(size: 11))
                                Text("Fall")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundColor(.purple)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.white)
                            .cornerRadius(10)
                            .shadow(color: Color.black.opacity(0.04), radius: 3)
                        }
                    }
                    
                    ForEach(vehicles) { car in
                        CarCardView(car: car, onSelect: {
                            self.selectedCarForDashboard = car
                            self.navigateToDashboard = true
                        }, onRemove: {
                            if let id = car.carId { removeCar(id: id) }
                        }, categoryName: categoryName(id: car.categoryId))
                    }
                    
                    VStack(alignment: .leading) {
                        Text("Add New Vehicle").font(.headline.weight(.bold))
                        
                        Text("Car Type").padding(.top, 10)
                        Menu {
                            ForEach(carTypes, id: \.self) { type in
                                Button(type) { selectedCarType = type }
                            }
                        } label: {
                            HStack {
                                Text(selectedCarType ?? "Select car type").foregroundColor(.black)
                                Spacer()
                                Image(systemName: "chevron.down").foregroundColor(.black)
                            }
                            .padding(12)
                            .background(Color(white: 0.933))
                            .cornerRadius(8)
                        }
                        
                        Text("Steering Side").padding(.top, 10)
                        Menu {
                            ForEach(steeringSides, id: \.self) { side in
                                Button(side) { selectedSteeringSide = side }
                            }
                        } label: {
                            HStack {
                                Text(selectedSteeringSide).foregroundColor(.black)
                                Spacer()
                                Image(systemName: "chevron.down").foregroundColor(.black)
                            }
                            .padding(12)
                            .background(Color(white: 0.933))
                            .cornerRadius(8)
                        }
                        
                        Text("Car Model").padding(.top, 10)
                        TextField("Honda Civic", text: $make)
                            .padding(12)
                            .background(Color(white: 0.933))
                            .cornerRadius(8)
                        
                        Text("Plate Number").padding(.top, 10)
                        TextField("ABC-1234", text: $plateNumber)
                            .padding(12)
                            .background(Color(white: 0.933))
                            .cornerRadius(8)
                        
                        HStack {
                            Button(action: addVehicle) {
                                Text("+ Add Car")
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(12)
                                    .background(Color(red: 255/255, green: 59/255, blue: 0))
                                    .cornerRadius(10)
                            }
                            
                            Button(action: clearForm) {
                                Text("Cancel")
                                    .foregroundColor(.black)
                                    .padding(12)
                                    .background(Color(white: 0.933))
                                    .cornerRadius(10)
                            }
                        }.padding(.top, 10)
                    }
                    .padding(15)
                    .background(Color.white)
                    .cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(red: 255/255, green: 59/255, blue: 0), lineWidth: 1))
                    .padding(.top, 10)
                }
                .padding(15)
                .background(
                    NavigationLink(
                        destination: monitoringDestination,
                        isActive: $navigateToDashboard,
                        label: { EmptyView() }
                    )
                )
                .navigationTitle("Select Vehicle")
                .navigationBarTitleDisplayMode(.inline)
                .selectVehicleNavigationBarVisibility(false)
                .background(
                    NavigationConfigurator { nav in
                        nav.setNavigationBarHidden(false, animated: false)
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: { showFamilyMembers = true }) {
                            Image(systemName: "person.2.fill")
                                .foregroundColor(.blue)
                        }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        HStack(spacing: 12) {
                            Button(action: { showGuardianAlerts = true }) {
                                Image(systemName: "bell.badge.fill")
                                    .foregroundColor(.red)
                            }
                            Button(action: onLogout) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .foregroundColor(.red)
                            }
                        }
                    }
                }
            }
            .background(Color(red: 233/255, green: 227/255, blue: 221/255).edgesIgnoringSafeArea(.all))
            .sheet(isPresented: $showFamilyMembers) {
                FamilyMembersView(uid: uid)
            }
            .sheet(isPresented: $showGuardianAlerts) {
                AlertsView(mode: .guardian, identifier: uid, onLogout: onLogout, onDismiss: {
                    showGuardianAlerts = false
                })
            }
            .sheet(isPresented: $showDatasetRecorder) {
                FallDatasetRecorderView(initialMode: datasetRecorderMode)
            }
            .onAppear {
                fetchUserVehicles()
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
    
    struct CarCardView: View {
        var car: Car
        var onSelect: () -> Void
        var onRemove: () -> Void
        var categoryName: String
        
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "car.fill")
                        .padding(10)
                        .background(Color(red: 255/255, green: 77/255, blue: 0))
                        .foregroundColor(.white)
                        .clipShape(Circle())
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Text(car.make ?? "").bold()
                        HStack(spacing: 6) {
                            Text(categoryName)
                            Text("•")
                            Text(car.steeringSide ?? "Right-Hand")
                        }
                        .font(.caption)
                        .foregroundColor(.gray)
                    }
                    Spacer()
                    Button(action: onRemove) {
                        Image(systemName: "trash").foregroundColor(.red).font(.system(size: 22))
                    }
                }
                
                Text("Plate Number").foregroundColor(.gray).padding(.top, 10)
                Text(car.registrationNo).bold()
                
                Button(action: onSelect) {
                    HStack {
                        Image(systemName: "checkmark").foregroundColor(.white)
                        Text("Select This Car").foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .background(Color(red: 255/255, green: 59/255, blue: 0))
                    .cornerRadius(10)
                }.padding(.top, 10)
            }
            .padding(15)
            .background(Color(red: 240/255, green: 239/255, blue: 238/255))
            .cornerRadius(14)
        }
    }
}

// MARK: - Navigation Bar Restoration Helper
struct NavigationConfigurator: UIViewControllerRepresentable {
    var configure: (UINavigationController) -> Void
    
    class ConfigViewController: UIViewController {
        var configure: ((UINavigationController) -> Void)?
        
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if let nav = navigationController {
                configure?(nav)
            }
        }
        
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if let nav = navigationController {
                configure?(nav)
            }
        }
    }
    
    func makeUIViewController(context: Context) -> ConfigViewController {
        let vc = ConfigViewController()
        vc.view.backgroundColor = .clear
        vc.configure = configure
        return vc
    }
    
    func updateUIViewController(_ uiViewController: ConfigViewController, context: Context) {
        uiViewController.configure = configure
        if let nav = uiViewController.navigationController {
            configure(nav)
        }
    }
}

extension View {
    @ViewBuilder
    func selectVehicleNavigationBarVisibility(_ isHidden: Bool) -> some View {
        if #available(iOS 16.0, *) {
            self.toolbar(isHidden ? .hidden : .visible, for: .navigationBar)
                .navigationBarHidden(isHidden)
        } else {
            self.navigationBarHidden(isHidden)
        }
    }
}

