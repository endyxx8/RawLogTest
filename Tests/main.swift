import Foundation
import simd

// Spouští se při sestavení v cloudu: swiftc App/ColorScience.swift Tests/main.swift

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print(ok ? "OK    \(name)" : "CHYBA \(name)")
    if !ok { failures += 1 }
}
func close(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }

// Referenční hodnota z knihovny colour-science
check("18% šedá", close(ColorScience.encodeAppleLog(0.18), 0.48827245852686763, 1e-6))
check("křivka navazuje", close(ColorScience.encodeAppleLog(0.01), ColorScience.encodeAppleLog(0.0099999), 1e-4))

// Publikovaná matice Apple Gamut -> XYZ
let expected = simd_double3x3(rows: [
    SIMD3(0.6514914802, 0.2215531133, 0.0774113336),
    SIMD3(0.2704812904, 0.8160372589, -0.0865185493),
    SIMD3(-0.0233638324, -0.0350875971, 1.1475091803),
])
let difference = ColorScience.rgbToXYZ(.appleLog2) - expected
let worst = [difference.columns.0, difference.columns.1, difference.columns.2].map { simd_reduce_max(simd_abs($0)) }.max()!
check("Apple Gamut -> XYZ", worst < 1e-3)

// Umělá kamera pod denním světlem i pod žárovkou
let camera = simd_double3x3(rows: [
    SIMD3(0.95, -0.35, -0.08), SIMD3(-0.45, 1.35, 0.12), SIMD3(-0.08, 0.22, 0.55),
])
for (name, white) in [("denní světlo", SIMD2(0.3127, 0.3290)), ("žárovka", SIMD2(0.4476, 0.4074))] {
    var info = RawColorInfo()
    info.colorMatrix1 = camera
    info.colorMatrix2 = camera
    let response = camera * ColorScience.xyToXYZ(white)
    info.neutral = response / response.y
    for target in LogTarget.allCases {
        guard let m = ColorScience.cameraToTarget(info, target: target),
              let solved = ColorScience.solveWhite(info) else {
            check("\(name), \(target.rawValue)", false)
            continue
        }
        let grey = m * SIMD3(1, 1, 1)
        check("\(name), \(target.rawValue): šedá zůstane šedá",
              close(grey.x, 1, 1e-9) && close(grey.y, 1, 1e-9) && close(grey.z, 1, 1e-9))
        check("\(name), \(target.rawValue): nalezený bílý bod",
              close(solved.xy.x, white.x, 1e-4) && close(solved.xy.y, white.y, 1e-4))
    }
}

print(failures == 0 ? "Všechny testy prošly" : "Selhalo testů: \(failures)")
exit(failures == 0 ? 0 : 1)
