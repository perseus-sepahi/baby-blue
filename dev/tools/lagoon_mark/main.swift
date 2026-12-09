// Added by the Lagoon fork of Inco AI's Splash (Apache-2.0).
// Writes app/AppIcon.icon/Assets/mark.svg from LagoonMark, the shape the app draws, so that the icon
// and the app's mark stay one drawing:
//   swiftc -O app/Sources/Splash/LagoonMark.swift dev/tools/lagoon_mark/main.swift -o /tmp/lagoon_mark
//   /tmp/lagoon_mark > app/AppIcon.icon/Assets/mark.svg
import SwiftUI

func number(_ value: CGFloat) -> String { String(format: "%.1f", value) }

var data = ""
LagoonMark.canvasPath().cgPath.applyWithBlock { element in
    let e = element.pointee
    let p = e.points
    switch e.type {
    case .moveToPoint: data += "M\(number(p[0].x)) \(number(p[0].y)) "
    case .addLineToPoint: data += "L\(number(p[0].x)) \(number(p[0].y)) "
    case .addQuadCurveToPoint:
        data += "Q\(number(p[0].x)) \(number(p[0].y)) \(number(p[1].x)) \(number(p[1].y)) "
    case .addCurveToPoint:
        data += "C\(number(p[0].x)) \(number(p[0].y)) \(number(p[1].x)) \(number(p[1].y)) \(number(p[2].x)) \(number(p[2].y)) "
    case .closeSubpath: data += "Z "
    @unknown default: break
    }
}
print("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\"><path d=\"\(data.trimmingCharacters(in: .whitespaces))\" fill=\"#000\" fill-rule=\"nonzero\"/></svg>")
