//
//  PairingCode.swift
//  BabyMonitor
//
//  The thing that actually travels between the two phones: a short-lived token,
//  wrapped in a version tag, drawn as a QR. The device ID is deliberately not in
//  here — a QR carrying it would be a permanent open door into a nursery for
//  anyone who ever photographed the screen (decisions.md).
//

import CoreImage.CIFilterBuiltins
import UIKit

struct PairingCode: Codable, Equatable {
    static let currentVersion = 1

    let v: Int
    let token: String

    init(token: String) {
        v = Self.currentVersion
        self.token = token
    }

    /// The exact string encoded into the QR.
    var payload: String {
        guard let data = try? JSONEncoder().encode(self),
              let string = String(data: data, encoding: .utf8)
        else { return "" }
        return string
    }

    /// Parses a scanned string. `nil` for any QR that isn't ours — a poster, a
    /// Wi-Fi code, a URL — which the scan screen reports honestly rather than
    /// calling it expired.
    static func parse(_ scanned: String) -> PairingCode? {
        guard let data = scanned.data(using: .utf8),
              let code = try? JSONDecoder().decode(PairingCode.self, from: data),
              code.v == currentVersion,
              !code.token.isEmpty
        else { return nil }
        return code
    }
}

enum QRCodeImage {
    private static let context = CIContext()

    /// Rendered at a fixed generous scale — a nursery-lit phone screen read by a
    /// second phone across a cot needs the modules crisp, not interpolated.
    static func make(from payload: String, scale: CGFloat = 12) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        // Medium correction: the screen is clean and flat, so the budget is better
        // spent on fewer, larger modules than on redundancy.
        filter.correctionLevel = "M"

        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cgImage = context.createCGImage(output, from: output.extent)
        else { return nil }

        return UIImage(cgImage: cgImage)
    }
}
