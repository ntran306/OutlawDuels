import Foundation

/// Pixels per inch by model, to draw the sync marker at its true size (PLAN.md §6).
/// Models that are not listed get 460, right for most since the iPhone X.
public enum DisplayTable {
    private static let ppi: [String: Double] = [
        "iPhone11,8": 326, "iPhone12,1": 326,                      // XR, 11
        "iPhone10,1": 326, "iPhone10,4": 326,                      // 8
        "iPhone12,8": 326, "iPhone14,6": 326,                      // SE 2, SE 3
        "iPhone10,2": 401, "iPhone10,5": 401,                      // 8 Plus
        "iPhone13,1": 476, "iPhone14,4": 476,                      // 12 mini, 13 mini
        "iPhone10,3": 458, "iPhone10,6": 458, "iPhone11,2": 458,   // X, XS
        "iPhone11,4": 458, "iPhone11,6": 458,                      // XS Max
        "iPhone12,3": 458, "iPhone12,5": 458,                      // 11 Pro, 11 Pro Max
        "iPhone13,4": 458, "iPhone14,3": 458, "iPhone14,8": 458,   // 12 and 13 Pro Max, 14 Plus
    ]

    /// `model`: e.g. "iPhone13,2", the iPhone 12.
    public static func ppi(model: String) -> Double { ppi[model] ?? 460 }

    /// `nativeScale`: physical pixels per point (`UIScreen.nativeScale`).
    public static func points(millimetres: Double, model: String, nativeScale: Double) -> Double {
        millimetres / 25.4 * ppi(model: model) / max(1, nativeScale)
    }
}
