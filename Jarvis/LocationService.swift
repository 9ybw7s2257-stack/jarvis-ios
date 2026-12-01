import Foundation
import CoreLocation

/// 当前位置 + 天气（天气走服务器接口，避免 WeatherKit 付费依赖）
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var place: String = "—"
    @Published var coord: String = "—"

    private let mgr = CLLocationManager()

    override init() {
        super.init()
        mgr.delegate = self
        mgr.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func start() {
        mgr.requestWhenInUseAuthorization()
        mgr.requestLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let loc = locs.last else { return }
        let lat = String(format: "%.4f", loc.coordinate.latitude)
        let lon = String(format: "%.4f", loc.coordinate.longitude)
        DispatchQueue.main.async {
            self.coord = "\(lat), \(lon)"
            self.place = "定位精度 \(Int(loc.horizontalAccuracy))m"
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async { self.place = "定位失败" }
    }
}
