import Foundation

public enum GuestArchitecture {
    #if arch(x86_64)
    public static let debian = "amd64"
    public static let usesGoldenImage = false
    #else
    public static let debian = "arm64"
    public static let usesGoldenImage = true
    #endif
}
