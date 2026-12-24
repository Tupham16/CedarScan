// Checks the cut slider's range and start height in Sources/Support/MeshLayout.swift (CI, build.yml
// "Cut range check"):
//   swiftc -O Sources/Support/MeshLayout.swift Sources/Support/MeshPreviewFile.swift tools/cut-range-check/main.swift -o crc && ./crc
import Foundation
import simd

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}

func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 1e-4 }

func near(_ r: ClosedRange<Float>, _ lo: Float, _ hi: Float) -> Bool {
    near(r.lowerBound, lo) && near(r.upperBound, hi)
}

func layout(_ floors: [Float], _ minY: Float, _ maxY: Float) -> MeshLayout {
    MeshLayout(floors: floors, wallAngle: 0, along: 0...1, across: 0...1, minY: minY, maxY: maxY)
}

// Two floors, the levels of #LS-MTR8E4ZI5.
let house = layout([-5.25, -1.5], -5.7, 1.6)
check(near(house.cutRange(nil), -5.7, 1.6), "All: the whole model")
check(near(house.cutHeight(nil, picked: nil), -3.95), "All: starts 1.30 above the lowest floor")
check(near(house.cutRange(0), -5.25, -1.8), "Floor 1: its level to the top of its band")
check(near(house.cutHeight(0, picked: nil), -3.95), "Floor 1: starts 1.30 above it")
check(near(house.cutRange(1), -1.5, 1.6), "Floor 2 (top, open band): its level to the top of the model")
check(near(house.cutHeight(1, picked: nil), -0.2), "Floor 2: starts 1.30 above it")
check(near(house.cutRange(7), -5.7, 1.6), "a floor this model does not have = All")

check(near(house.cutHeight(0, picked: -2.4), -2.4), "a picked height is kept")
check(near(house.cutHeight(nil, picked: 1.600_001), 1.6), "slider rounding at the top stays at the top")
check(near(house.cutHeight(nil, picked: -5.700_001), -5.7), "slider rounding at the bottom stays at the bottom")
check(near(house.cutHeight(1, picked: -3), -0.2), "a pick below the range starts over")
check(near(house.cutHeight(1, picked: .nan), -0.2), "a NaN pick starts over")

let noFloors = MeshLayout(boundsMin: SIMD3(0, -1, 0), boundsMax: SIMD3(4, 2, 4))
check(near(noFloors.cutRange(nil), -1, 2), "no floors: the whole model")
check(near(noFloors.cutHeight(nil, picked: nil), 0.5), "no floors: starts at mid-height")

let deck = layout([0, 3], -0.1, 3.02)
check(near(deck.cutRange(1), 3, 3.1), "a floor with nothing above it: a short range, not an empty one")
check(near(deck.cutHeight(1, picked: nil), 3.1), "a start above the range stops at its top")

let broken = MeshLayout(boundsMin: SIMD3(0, .nan, 0), boundsMax: SIMD3(0, .infinity, 0))
check(near(broken.cutRange(nil), 0, 0.1), "non-finite bounds do not trap")

print(failures == 0 ? "all checks passed" : "\(failures) check(s) FAILED")
exit(failures == 0 ? 0 : 1)
