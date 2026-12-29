// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation

public enum CameraModel: String, CaseIterable, Sendable {
    case lite = "O4 Lite"
    case pro = "O4 Pro"
    case wide = "O4 Wide"
    case unknown = "Unknown model"

    /// Nazwa z telemetrii, np. "DJI O4P".
    public init(telemetryName: String) {
        let name = telemetryName.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        if name.contains("O4P") { self = .pro
        } else if name.contains("O4W") { self = .wide
        } else if name.contains("O4") { self = .lite
        } else { self = .unknown }
    }

    /// Największy kąt widzenia po przekątnej według specyfikacji DJI [°].
    var fieldOfView: Double {
        switch self {
        case .lite: return 117.6
        case .pro, .unknown: return 155
        case .wide: return 159
        }
    }
}

/// Parametry optyczne jednego trybu nagrywania.
public struct CameraProfile: Hashable, Identifiable, Sendable {
    public enum Origin: String, Sendable {
        case file
        case specification
        case image
    }

    public let model: CameraModel
    public let width: Int
    public let height: Int
    public var focal: Double
    public var distortion: [Double]
    /// Czas odczytu matrycy; zero wyłącza korekcję rolling shutter.
    public var readoutTime: Double
    public var origin: Origin

    public var id: String { "\(model.rawValue) \(width)x\(height) \(origin.rawValue)" }

    public init(model: CameraModel, width: Int, height: Int, focal: Double, distortion: [Double], readoutTime: Double, origin: Origin) {
        (self.model, self.width, self.height) = (model, width, height)
        (self.focal, self.distortion, self.readoutTime, self.origin) = (focal, distortion, readoutTime, origin)
    }

    /// Nazwa rozdzielczości i proporcji, np. "4K 4:3".
    public var mode: String { Self.modeName(width, height) }

    public static func modeName(_ width: Int, _ height: Int) -> String {
        let ratio = Double(width) / Double(max(height, 1))
        let shape = abs(ratio - 4.0 / 3) < 0.03 ? "4:3" : abs(ratio - 16.0 / 9) < 0.03 ? "16:9" : "\(width)×\(height)"
        let size = width >= 3800 ? "4K" : width >= 2600 ? "2.7K" : height >= 1000 && height <= 1100 ? "1080p" : "\(height)p"
        return size + " " + shape
    }

    /// Kąt widzenia po przekątnej [°].
    public var fieldOfView: Double {
        let lens = LensModel(focal: focal, width: width, height: height, k: distortion)
        return 2 * lens.angle(hypot(Double(width), Double(height)) / 2 / focal) * 180 / .pi
    }

    /// Ten sam obiektyw dla obrazu o innej szerokości.
    public func scaled(toWidth width: Int) -> Double { focal * Double(width) / Double(self.width) }

    /// Krzywa obiektywu O4 Pro odczytana z telemetrii nagrań. Dla pozostałych modeli to punkt wyjścia o właściwym kącie widzenia.
    static let measuredCurve = [0.155131, 0.137141, -0.093861, 0.004170]

    /// Profil wyliczony z podanego przez DJI kąta widzenia. Tryby 16:9 mają tę samą szerokość obrazu co 4:3.
    public static func calculated(_ model: CameraModel, width: Int, height: Int) -> CameraProfile {
        let unit = LensModel(focal: 1, width: 4, height: 3, k: measuredCurve)
        let radius = unit.radius(min(model.fieldOfView / 2 * .pi / 180, unit.maxAngle))
        let diagonal = Double(width) * 5 / 4 / 2
        return CameraProfile(model: model, width: width, height: height, focal: diagonal / radius, distortion: measuredCurve,
                             readoutTime: 0, origin: .specification)
    }

    /// Rozdzielczości ze specyfikacji DJI O4 Air Unit, O4 Air Unit Pro i O4 Wide Air Unit.
    public static let catalog: [CameraProfile] = [CameraModel.lite, .pro, .wide].flatMap { model -> [CameraProfile] in
        let medium = model == .pro ? [(2688, 2016), (2688, 1512)] : []
        return ([(3840, 2880), (3840, 2160)] + medium + [(1440, 1080), (1920, 1080)]).map { calculated(model, width: $0.0, height: $0.1) }
    }
}
