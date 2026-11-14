//
//  LocationScreen.swift
//  AccidentDetection&AlertSystem
//
//  Created for In-App Apple MapKit Navigation, Location Selection & Route Drawing
//

import SwiftUI
import MapKit
import CoreLocation

// MARK: - 1. Interactive In-App Location Picker (Victim & Rescuer/Guardian)
struct LocationPickerMapView: View {
    let title: String
    let subtitle: String?
    let initialCoordinate: CLLocationCoordinate2D
    let originalCoordinate: CLLocationCoordinate2D?
    let userRole: String?
    let accidentId: Int?
    
    var onConfirm: (CLLocationCoordinate2D) -> Void
    var onCancel: () -> Void
    
    @State private var selectedCoordinate: CLLocationCoordinate2D
    @State private var addressText: String = "Locating address…"
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String? = nil
    @State private var showResetAlert: Bool = false
    @State private var geocodeDebounceTimer: Timer? = nil
    
    init(
        title: String = "Select Location",
        subtitle: String? = nil,
        initialCoordinate: CLLocationCoordinate2D,
        originalCoordinate: CLLocationCoordinate2D? = nil,
        userRole: String? = nil,
        accidentId: Int? = nil,
        onConfirm: @escaping (CLLocationCoordinate2D) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.initialCoordinate = initialCoordinate
        self.originalCoordinate = originalCoordinate
        self.userRole = userRole
        self.accidentId = accidentId
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        
        let validCoord = (initialCoordinate.latitude != 0 || initialCoordinate.longitude != 0)
            ? initialCoordinate
            : (GeolocationService.shared.currentCoordinate ?? CLLocationCoordinate2D(latitude: 33.6844, longitude: 73.0479))
        
        _selectedCoordinate = State(initialValue: validCoord)
    }
    
    var body: some View {
        NavigationView {
            ZStack(alignment: .bottom) {
                // Interactive MapKit Map
                InAppLocationPickerRepresentable(
                    coordinate: $selectedCoordinate,
                    originalCoordinate: originalCoordinate,
                    onCoordinateChanged: { newCoord in
                        debouncedReverseGeocode(newCoord)
                    }
                )
                .edgesIgnoringSafeArea(.all)
                
                // Top floating instructions banner
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.tap.fill")
                            .foregroundColor(.blue)
                        Text("Tap map or drag pin to adjust location")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(.systemBackground).opacity(0.92))
                    .cornerRadius(20)
                    .shadow(color: Color.black.opacity(0.12), radius: 5, y: 2)
                    .padding(.top, 10)
                    
                    Spacer()
                }
                
                // Floating Right Controls (GPS / Center Pin)
                VStack {
                    HStack {
                        Spacer()
                        VStack(spacing: 10) {
                            // Reset to Device GPS
                            Button(action: {
                                if let gps = GeolocationService.shared.currentCoordinate {
                                    #if targetEnvironment(simulator)
                                    // In simulator, if GPS is default Cupertino/San Francisco (longitude < -100),
                                    // center on local Islamabad coordinates instead of jumping to USA
                                    let effectiveGps = (gps.longitude < -100.0) ? CLLocationCoordinate2D(latitude: 33.6844, longitude: 73.0479) : gps
                                    #else
                                    let effectiveGps = gps
                                    #endif
                                    withAnimation {
                                        selectedCoordinate = effectiveGps
                                        debouncedReverseGeocode(effectiveGps)
                                    }
                                } else {
                                    let fallback = CLLocationCoordinate2D(latitude: 33.6844, longitude: 73.0479)
                                    withAnimation {
                                        selectedCoordinate = fallback
                                        debouncedReverseGeocode(fallback)
                                    }
                                }
                            }) {
                                Image(systemName: "location.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(.blue)
                                    .frame(width: 42, height: 42)
                                    .background(Color.white)
                                    .clipShape(Circle())
                                    .shadow(color: Color.black.opacity(0.2), radius: 4, y: 2)
                            }
                            
                            // Jump to Original Accident Location if available
                            if let orig = originalCoordinate, (orig.latitude != 0 || orig.longitude != 0) {
                                Button(action: {
                                    withAnimation {
                                        selectedCoordinate = orig
                                        debouncedReverseGeocode(orig)
                                    }
                                }) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.orange)
                                        .frame(width: 42, height: 42)
                                        .background(Color.white)
                                        .clipShape(Circle())
                                        .shadow(color: Color.black.opacity(0.2), radius: 4, y: 2)
                                }
                            }
                        }
                        .padding(.trailing, 16)
                        .padding(.top, 50)
                    }
                    Spacer()
                }
                
                // Bottom Location Details Card & Confirm Controls
                VStack(spacing: 12) {
                    if let error = errorMessage {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundColor(.red)
                            Text(error)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.red)
                            Spacer()
                        }
                        .padding(.horizontal, 4)
                    }
                    
                    // Selected Location Info
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Selected Target Location")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                                Text(String(format: "%.6f, %.6f", selectedCoordinate.latitude, selectedCoordinate.longitude))
                                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                            }
                            Spacer()
                            
                            if let role = userRole {
                                Text(role.capitalized)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.blue.opacity(0.12))
                                    .foregroundColor(.blue)
                                    .cornerRadius(6)
                            }
                        }
                        
                        // Address string
                        HStack(spacing: 5) {
                            Image(systemName: "mappin.circle.fill")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Text(addressText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.top, 2)
                    }
                    .padding(12)
                    .background(Color(white: 0.96))
                    .cornerRadius(10)
                    
                    // Confirm / Cancel Buttons
                    HStack(spacing: 12) {
                        Button(action: onCancel) {
                            Text("Cancel")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color(white: 0.92))
                                .cornerRadius(12)
                        }
                        
                        Button(action: {
                            submitConfirmedLocation()
                        }) {
                            HStack(spacing: 6) {
                                if isSubmitting {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                } else {
                                    Image(systemName: "checkmark.circle.fill")
                                    Text("Confirm Location")
                                        .font(.system(size: 15, weight: .bold))
                                }
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(isSubmitting ? Color.gray : Color.blue)
                            .cornerRadius(12)
                        }
                        .disabled(isSubmitting)
                    }
                }
                .padding(16)
                .background(Color.white)
                .cornerRadius(20)
                .shadow(color: Color.black.opacity(0.15), radius: 10, y: -2)
                .padding(14)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        submitConfirmedLocation()
                    }
                    .font(.body.bold())
                }
            }
            .onAppear {
                debouncedReverseGeocode(selectedCoordinate)
            }
        }
    }
    
    private func debouncedReverseGeocode(_ coord: CLLocationCoordinate2D) {
        geocodeDebounceTimer?.invalidate()
        geocodeDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in
            let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            CLGeocoder().reverseGeocodeLocation(loc) { placemarks, _ in
                DispatchQueue.main.async {
                    if let p = placemarks?.first {
                        let lines = [p.name, p.thoroughfare, p.subLocality, p.locality].compactMap { $0 }
                        self.addressText = lines.joined(separator: ", ")
                        if self.addressText.isEmpty {
                            self.addressText = p.name ?? "Custom Map Location"
                        }
                    } else {
                        self.addressText = "Custom Pin Coordinates"
                    }
                }
            }
        }
    }
    
    private func submitConfirmedLocation() {
        guard let accId = accidentId, accId > 0 else {
            // No backend accident ID yet (e.g. Victim setting location before crash)
            onConfirm(selectedCoordinate)
            return
        }
        
        isSubmitting = true
        errorMessage = nil
        
        let url = URL(string: "\(AppConfig.apiBaseURL)/DetectAccident/ChangeLocation")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let changerName = userRole != nil ? "Authorized \(userRole!.capitalized)" : "Victim"
        let body: [String: Any] = [
            "accidentId": accId,
            "latitude": selectedCoordinate.latitude,
            "longitude": selectedCoordinate.longitude,
            "changedBy": changerName,
            "role": userRole ?? "victim"
        ]
        
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        
        URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                self.isSubmitting = false
                if let error = error {
                    self.errorMessage = "Failed to save: \(error.localizedDescription)"
                    return
                }
                
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    self.errorMessage = "Server returned error while updating location."
                    return
                }
                
                self.onConfirm(self.selectedCoordinate)
            }
        }.resume()
    }
}

// MARK: - 2. UIViewRepresentable for Interactive Pin Selection
struct InAppLocationPickerRepresentable: UIViewRepresentable {
    @Binding var coordinate: CLLocationCoordinate2D
    var originalCoordinate: CLLocationCoordinate2D?
    var onCoordinateChanged: (CLLocationCoordinate2D) -> Void
    
    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: .zero)
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = true
        mapView.isRotateEnabled = true
        mapView.isPitchEnabled = false
        
        // Tap gesture to move pin
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        mapView.addGestureRecognizer(tap)
        
        // Initial center
        let span = MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
        let region = MKCoordinateRegion(center: coordinate, span: span)
        mapView.setRegion(region, animated: false)
        
        context.coordinator.mapView = mapView
        context.coordinator.setupAnnotations(mapView: mapView, selected: coordinate, original: originalCoordinate)
        return mapView
    }
    
    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.updateSelectedAnnotation(mapView: mapView, newCoordinate: coordinate)
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, MKMapViewDelegate {
        var parent: InAppLocationPickerRepresentable
        weak var mapView: MKMapView?
        var selectedPin = MKPointAnnotation()
        var originalPin = MKPointAnnotation()
        var hasLoadedInitialPins = false
        
        init(_ parent: InAppLocationPickerRepresentable) {
            self.parent = parent
        }
        
        func setupAnnotations(mapView: MKMapView, selected: CLLocationCoordinate2D, original: CLLocationCoordinate2D?) {
            mapView.removeAnnotations(mapView.annotations)
            
            selectedPin.coordinate = selected
            selectedPin.title = "Selected Location"
            mapView.addAnnotation(selectedPin)
            
            if let orig = original, (orig.latitude != 0 || orig.longitude != 0) {
                originalPin.coordinate = orig
                originalPin.title = "Original Crash Site"
                mapView.addAnnotation(originalPin)
            }
            hasLoadedInitialPins = true
        }
        
        func updateSelectedAnnotation(mapView: MKMapView, newCoordinate: CLLocationCoordinate2D) {
            if abs(selectedPin.coordinate.latitude - newCoordinate.latitude) > 0.00001 ||
               abs(selectedPin.coordinate.longitude - newCoordinate.longitude) > 0.00001 {
                selectedPin.coordinate = newCoordinate
                mapView.setCenter(newCoordinate, animated: true)
            }
        }
        
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let mapView = mapView else { return }
            let point = gesture.location(in: mapView)
            let newCoord = mapView.convert(point, toCoordinateFrom: mapView)
            
            UIView.animate(withDuration: 0.2) {
                self.selectedPin.coordinate = newCoord
            }
            parent.coordinate = newCoord
            parent.onCoordinateChanged(newCoord)
        }
        
        // MKMapViewDelegate
        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            
            if annotation === selectedPin {
                let identifier = "SelectedLocationPin"
                var view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MKMarkerAnnotationView
                if view == nil {
                    view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                    view?.markerTintColor = .systemRed
                    view?.glyphImage = UIImage(systemName: "mappin")
                    view?.isDraggable = true
                    view?.canShowCallout = true
                    view?.animatesWhenAdded = true
                } else {
                    view?.annotation = annotation
                }
                return view
            }
            
            if annotation === originalPin {
                let identifier = "OriginalCrashSitePin"
                var view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MKMarkerAnnotationView
                if view == nil {
                    view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                    view?.markerTintColor = .systemOrange
                    view?.glyphImage = UIImage(systemName: "exclamationmark.triangle.fill")
                    view?.canShowCallout = true
                    view?.isDraggable = false
                } else {
                    view?.annotation = annotation
                }
                return view
            }
            
            return nil
        }
        
        func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView, didChange newState: MKAnnotationView.DragState, fromOldState oldState: MKAnnotationView.DragState) {
            if newState == .ending || newState == .canceling {
                if let newCoord = view.annotation?.coordinate {
                    parent.coordinate = newCoord
                    parent.onCoordinateChanged(newCoord)
                }
            }
        }
    }
}

// MARK: - 3. In-App Route Map (Road Route Drawing via MKDirections)
struct InAppRouteMapView: View {
    let userCoordinate: CLLocationCoordinate2D
    let victimCoordinate: CLLocationCoordinate2D
    let originalCoordinate: CLLocationCoordinate2D?
    let driverName: String
    let isManualLocation: Bool
    let manualSetBy: String?
    
    var onRecenterRequested: (() -> Void)? = nil
    
    @State private var distanceKm: Double = 0.0
    @State private var travelTimeMinutes: Double = 0.0
    @State private var routeStatusText: String = "Calculating road route…"
    @State private var routeError: String? = nil
    @State private var triggerRecenterId: UUID = UUID()
    
    var body: some View {
        ZStack(alignment: .bottom) {
            InAppRouteMapRepresentable(
                userCoordinate: userCoordinate,
                victimCoordinate: victimCoordinate,
                originalCoordinate: originalCoordinate,
                driverName: driverName,
                isManualLocation: isManualLocation,
                recenterTrigger: triggerRecenterId,
                onRouteCalculated: { dist, mins, err in
                    self.distanceKm = dist
                    self.travelTimeMinutes = mins
                    self.routeError = err
                    if err == nil {
                        if dist < 0.04 {
                            self.routeStatusText = "At same location (Nearby)"
                        } else {
                            self.routeStatusText = "Active road route"
                        }
                    } else {
                        self.routeStatusText = err!
                    }
                }
            )
            .edgesIgnoringSafeArea(.all)
            
            // Top Status & Recenter Row
            VStack {
                HStack {
                    // Route Status Pill
                    HStack(spacing: 6) {
                        Circle()
                            .fill(routeError == nil ? (distanceKm < 0.04 ? Color.green : Color.blue) : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(routeStatusText)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color(.systemBackground).opacity(0.92))
                    .cornerRadius(18)
                    .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
                    
                    Spacer()
                    
                    // Recenter on Route Button
                    Button(action: {
                        triggerRecenterId = UUID()
                    }) {
                        Image(systemName: "arrow.triangle.swap")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.blue)
                            .frame(width: 40, height: 40)
                            .background(Color.white)
                            .clipShape(Circle())
                            .shadow(color: Color.black.opacity(0.2), radius: 5, y: 2)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                
                Spacer()
            }
            
            // Floating Route Stats Card
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ESTIMATED TRAVEL")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if distanceKm < 0.04 {
                                Text("At Scene")
                                    .font(.system(size: 22, weight: .heavy, design: .rounded))
                                    .foregroundColor(.primary)
                                Text("•")
                                    .foregroundColor(.secondary)
                                Text("Same Location")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.secondary)
                            } else {
                                Text(travelTimeMinutes >= 1.0 ? String(format: "%.0f min", travelTimeMinutes) : "< 1 min")
                                    .font(.system(size: 22, weight: .heavy, design: .rounded))
                                    .foregroundColor(.primary)
                                Text("•")
                                    .foregroundColor(.secondary)
                                Text(String(format: "%.1f km", distanceKm))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    
                    Spacer()
                    
                    // Location Type Badge
                    VStack(alignment: .trailing, spacing: 2) {
                        if isManualLocation {
                            HStack(spacing: 4) {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 10))
                                Text("Manual Confirmed")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .foregroundColor(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.orange.opacity(0.12))
                            .cornerRadius(6)
                            
                            if let by = manualSetBy, !by.isEmpty {
                                Text("By \(by)")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                        } else {
                            HStack(spacing: 4) {
                                Circle().fill(Color.green).frame(width: 6, height: 6)
                                Text("Live GPS")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .foregroundColor(.green)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.green.opacity(0.12))
                            .cornerRadius(6)
                        }
                    }
                }
                
                if let err = routeError {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle")
                            .foregroundColor(.orange)
                        Text(err)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(14)
            .background(Color(.systemBackground).opacity(0.95))
            .cornerRadius(16)
            .shadow(color: Color.black.opacity(0.12), radius: 8, y: -2)
            .padding(.horizontal, 16)
            .padding(.bottom, 120)
        }
    }
}

// MARK: - 4. UIViewRepresentable for Road Route Drawing via MKDirections
struct InAppRouteMapRepresentable: UIViewRepresentable {
    let userCoordinate: CLLocationCoordinate2D
    let victimCoordinate: CLLocationCoordinate2D
    let originalCoordinate: CLLocationCoordinate2D?
    let driverName: String
    let isManualLocation: Bool
    let recenterTrigger: UUID
    var onRouteCalculated: (Double, Double, String?) -> Void
    
    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: .zero)
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = false
        mapView.isRotateEnabled = true
        mapView.isPitchEnabled = false
        context.coordinator.mapView = mapView
        
        context.coordinator.updateMap(
            userCoord: userCoordinate,
            victimCoord: victimCoordinate,
            origCoord: originalCoordinate,
            driverName: driverName,
            isManual: isManualLocation,
            forceRecenter: true
        )
        return mapView
    }
    
    func updateUIView(_ mapView: MKMapView, context: Context) {
        let forceRecenter = context.coordinator.lastRecenterId != recenterTrigger
        if forceRecenter {
            context.coordinator.lastRecenterId = recenterTrigger
        }
        
        context.coordinator.updateMap(
            userCoord: userCoordinate,
            victimCoord: victimCoordinate,
            origCoord: originalCoordinate,
            driverName: driverName,
            isManual: isManualLocation,
            forceRecenter: forceRecenter
        )
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, MKMapViewDelegate {
        var parent: InAppRouteMapRepresentable
        weak var mapView: MKMapView?
        
        var userPin = MKPointAnnotation()
        var victimPin = MKPointAnnotation()
        var origCrashPin = MKPointAnnotation()
        
        var lastCalculatedDestination: CLLocationCoordinate2D?
        var lastCalculatedOrigin: CLLocationCoordinate2D?
        var lastRecenterId: UUID?
        var isDirectFallbackRoute: Bool = false
        
        var currentDirections: MKDirections?
        var currentRouteTask: URLSessionDataTask?
        
        init(_ parent: InAppRouteMapRepresentable) {
            self.parent = parent
        }
        
        func updateMap(
            userCoord: CLLocationCoordinate2D,
            victimCoord: CLLocationCoordinate2D,
            origCoord: CLLocationCoordinate2D?,
            driverName: String,
            isManual: Bool,
            forceRecenter: Bool
        ) {
            guard let mapView = mapView else { return }
            
            // 1. Update Annotations
            let distBetween = GeolocationService.distanceInKm(from: userCoord, to: victimCoord)
            if distBetween < 0.005 {
                // If user and victim are at practically identical coordinates (< 5m),
                // slightly offset userPin by ~8m so both pins are visible side-by-side
                userPin.coordinate = CLLocationCoordinate2D(
                    latitude: userCoord.latitude + 0.00007,
                    longitude: userCoord.longitude - 0.00007
                )
            } else {
                userPin.coordinate = userCoord
            }
            userPin.title = "Your Location"
            userPin.subtitle = "Emergency Responder"
            
            victimPin.coordinate = victimCoord
            victimPin.title = "\(driverName.isEmpty ? "Driver" : driverName) (Victim)"
            victimPin.subtitle = isManual ? "Confirmed Location" : "Live GPS"
            
            var annotationsToAdd: [MKAnnotation] = []
            if !mapView.annotations.contains(where: { $0 === userPin }) {
                annotationsToAdd.append(userPin)
            }
            if !mapView.annotations.contains(where: { $0 === victimPin }) {
                annotationsToAdd.append(victimPin)
            }
            
            if let orig = origCoord, (orig.latitude != 0 || orig.longitude != 0) {
                let distFromCurrent = GeolocationService.distanceInKm(from: orig, to: victimCoord)
                if distFromCurrent > 0.03 { // > 30 meters difference
                    origCrashPin.coordinate = orig
                    origCrashPin.title = "Original Crash Site"
                    if !mapView.annotations.contains(where: { $0 === origCrashPin }) {
                        annotationsToAdd.append(origCrashPin)
                    }
                } else {
                    mapView.removeAnnotation(origCrashPin)
                }
            } else {
                mapView.removeAnnotation(origCrashPin)
            }
            
            if !annotationsToAdd.isEmpty {
                mapView.addAnnotations(annotationsToAdd)
            }
            
            // 2. Check if route needs calculation
            let destMoved = lastCalculatedDestination == nil ||
                GeolocationService.distanceInKm(from: lastCalculatedDestination!, to: victimCoord) > 0.01
            let originMoved = lastCalculatedOrigin == nil ||
                GeolocationService.distanceInKm(from: lastCalculatedOrigin!, to: userCoord) > 0.02
            
            if destMoved || originMoved || forceRecenter {
                calculateRoadRoute(from: userCoord, to: victimCoord, forceRecenter: forceRecenter || destMoved)
            }
        }
        
        func calculateRoadRoute(from startCoord: CLLocationCoordinate2D, to endCoord: CLLocationCoordinate2D, forceRecenter: Bool) {
            guard let mapView = mapView else { return }
            
            lastCalculatedOrigin = startCoord
            lastCalculatedDestination = endCoord
            
            currentDirections?.cancel()
            currentRouteTask?.cancel()
            
            let distKm = GeolocationService.distanceInKm(from: startCoord, to: endCoord)
            if distKm < 0.04 { // Under 40 meters: same location / sitting in same place
                mapView.removeOverlays(mapView.overlays)
                self.isDirectFallbackRoute = false
                self.parent.onRouteCalculated(0.0, 0.0, nil)
                
                if forceRecenter {
                    let center = CLLocationCoordinate2D(
                        latitude: (startCoord.latitude + endCoord.latitude) / 2.0,
                        longitude: (startCoord.longitude + endCoord.longitude) / 2.0
                    )
                    let region = MKCoordinateRegion(center: center, latitudinalMeters: 300, longitudinalMeters: 300)
                    mapView.setRegion(region, animated: true)
                }
                return
            }
            
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: startCoord))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: endCoord))
            request.transportType = .automobile
            request.requestsAlternateRoutes = false
            
            let directions = MKDirections(request: request)
            currentDirections = directions
            
            directions.calculate { [weak self, weak mapView] response, error in
                guard let self = self, let mapView = mapView else { return }
                
                if let route = response?.routes.first {
                    DispatchQueue.main.async {
                        self.applyRoadRoute(
                            mapView: mapView,
                            polyline: route.polyline,
                            distanceKm: route.distance / 1000.0,
                            timeMinutes: route.expectedTravelTime / 60.0,
                            forceRecenter: forceRecenter
                        )
                    }
                } else {
                    // Apple Directions unavailable in this region (e.g. Pakistan) or failed.
                    // Immediately fetch the real road route using OpenStreetMap routing (OSRM).
                    self.fetchOSRMRoute(from: startCoord, to: endCoord, forceRecenter: forceRecenter)
                }
            }
        }
        
        private func fetchOSRMRoute(from startCoord: CLLocationCoordinate2D, to endCoord: CLLocationCoordinate2D, forceRecenter: Bool) {
            guard let mapView = mapView else { return }
            
            // OSRM coordinates format: {lon1},{lat1};{lon2},{lat2}
            let urlString = "https://router.project-osrm.org/route/v1/driving/\(startCoord.longitude),\(startCoord.latitude);\(endCoord.longitude),\(endCoord.latitude)?overview=full&geometries=geojson"
            
            guard let url = URL(string: urlString) else {
                DispatchQueue.main.async {
                    self.fallbackToDirectLine(from: startCoord, to: endCoord, forceRecenter: forceRecenter)
                }
                return
            }
            
            var request = URLRequest(url: url)
            request.timeoutInterval = 10.0
            
            currentRouteTask = URLSession.shared.dataTask(with: request) { [weak self, weak mapView] data, response, error in
                guard let self = self, let mapView = mapView else { return }
                
                guard let data = data, error == nil else {
                    DispatchQueue.main.async {
                        self.fallbackToDirectLine(from: startCoord, to: endCoord, forceRecenter: forceRecenter)
                    }
                    return
                }
                
                do {
                    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let code = json["code"] as? String, code == "Ok",
                          let routes = json["routes"] as? [[String: Any]],
                          let firstRoute = routes.first,
                          let geometry = firstRoute["geometry"] as? [String: Any],
                          let rawCoords = geometry["coordinates"] as? [[Double]],
                          rawCoords.count >= 2 else {
                        DispatchQueue.main.async {
                            self.fallbackToDirectLine(from: startCoord, to: endCoord, forceRecenter: forceRecenter)
                        }
                        return
                    }
                    
                    var roadCoordinates: [CLLocationCoordinate2D] = []
                    roadCoordinates.reserveCapacity(rawCoords.count)
                    for pt in rawCoords {
                        if pt.count >= 2 {
                            let lon = pt[0]
                            let lat = pt[1]
                            roadCoordinates.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                        }
                    }
                    
                    let roadPolyline = MKPolyline(coordinates: &roadCoordinates, count: roadCoordinates.count)
                    let distanceMeters = firstRoute["distance"] as? Double ?? 0.0
                    let durationSeconds = firstRoute["duration"] as? Double ?? 0.0
                    
                    let distKm = distanceMeters / 1000.0
                    let timeMinutes = max(1.0, durationSeconds / 60.0)
                    
                    DispatchQueue.main.async {
                        self.applyRoadRoute(
                            mapView: mapView,
                            polyline: roadPolyline,
                            distanceKm: distKm,
                            timeMinutes: timeMinutes,
                            forceRecenter: forceRecenter
                        )
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.fallbackToDirectLine(from: startCoord, to: endCoord, forceRecenter: forceRecenter)
                    }
                }
            }
            currentRouteTask?.resume()
        }
        
        private func applyRoadRoute(
            mapView: MKMapView,
            polyline: MKPolyline,
            distanceKm: Double,
            timeMinutes: Double,
            forceRecenter: Bool
        ) {
            mapView.removeOverlays(mapView.overlays)
            self.isDirectFallbackRoute = false
            mapView.addOverlay(polyline, level: .aboveRoads)
            self.parent.onRouteCalculated(distanceKm, timeMinutes, nil)
            
            if forceRecenter {
                let rect = polyline.boundingMapRect
                mapView.setVisibleMapRect(
                    rect,
                    edgePadding: UIEdgeInsets(top: 100, left: 60, bottom: 220, right: 60),
                    animated: true
                )
            }
        }
        
        private func fallbackToDirectLine(from startCoord: CLLocationCoordinate2D, to endCoord: CLLocationCoordinate2D, forceRecenter: Bool) {
            guard let mapView = mapView else { return }
            mapView.removeOverlays(mapView.overlays)
            self.isDirectFallbackRoute = true
            var coords = [startCoord, endCoord]
            let directLine = MKPolyline(coordinates: &coords, count: 2)
            mapView.addOverlay(directLine, level: .aboveRoads)
            
            let distKm = GeolocationService.distanceInKm(from: startCoord, to: endCoord)
            let timeMinutes = (distKm / 35.0) * 60.0
            let errMsg = "Road route unavailable. Showing direct path."
            self.parent.onRouteCalculated(distKm, timeMinutes, errMsg)
            
            if forceRecenter {
                let rect = directLine.boundingMapRect
                mapView.setVisibleMapRect(
                    rect,
                    edgePadding: UIEdgeInsets(top: 100, left: 60, bottom: 220, right: 60),
                    animated: true
                )
            }
        }
        
        // MKMapViewDelegate
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                if isDirectFallbackRoute {
                    renderer.strokeColor = UIColor.systemOrange.withAlphaComponent(0.85)
                    renderer.lineWidth = 5.0
                    renderer.lineDashPattern = [8, 6]
                } else {
                    renderer.strokeColor = UIColor.systemBlue
                    renderer.lineWidth = 6.0
                }
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
        
        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            
            if annotation === userPin {
                let id = "UserNavigationPin"
                var view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
                if view == nil {
                    view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                    view?.markerTintColor = .systemBlue
                    view?.glyphImage = UIImage(systemName: "location.north.fill")
                    view?.canShowCallout = true
                } else {
                    view?.annotation = annotation
                }
                return view
            }
            
            if annotation === victimPin {
                let id = "VictimNavigationPin"
                var view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
                if view == nil {
                    view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                    view?.markerTintColor = .systemRed
                    view?.glyphImage = UIImage(systemName: "car.circle.fill")
                    view?.canShowCallout = true
                } else {
                    view?.annotation = annotation
                }
                return view
            }
            
            if annotation === origCrashPin {
                let id = "OriginalCrashSitePin"
                var view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
                if view == nil {
                    view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                    view?.markerTintColor = .systemGray
                    view?.glyphImage = UIImage(systemName: "cross.fill")
                    view?.canShowCallout = true
                } else {
                    view?.annotation = annotation
                }
                return view
            }
            
            return nil
        }
    }
}
