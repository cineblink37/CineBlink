import Foundation

/// The classes of shot lengths shown in Analysis ▸ Average shot length.
enum ShotLengthClass {
    static let names = ["under 1 s", "1 – 2 s", "2 – 4 s", "4 – 8 s", "8 – 16 s", "16 – 32 s", "32 s and more"]
    static let limits: [Double] = [1, 2, 4, 8, 16, 32]        // the upper limits of the classes (the last one is open)
    static func index(_ seconds: Double) -> Int { limits.firstIndex(where: { seconds < $0 }) ?? limits.count }
}
