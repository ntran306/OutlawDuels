// CI check of tools/qr.py with Apple's own decoder, the one the app scans with:
//   swift tools/check_qr.swift code.png "expected text"
import Foundation
import Vision

let request = VNDetectBarcodesRequest()
request.symbologies = [.qr]
try VNImageRequestHandler(url: URL(fileURLWithPath: CommandLine.arguments[1])).perform([request])
let found = (request.results ?? []).compactMap(\.payloadStringValue)
print("decoded: \(found)")
exit(found == [CommandLine.arguments[2]] ? 0 : 1)
