import CoreGraphics
import Foundation
import Testing
@testable import FoldCore

@Suite("Carte du disque")
struct TreemapTests {
    private func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let common = a.intersection(b)
        return common.isNull ? 0 : common.width * common.height
    }

    @Test func lAireDesRectanglesEstProportionnelleEtPaveTout() {
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let values: [Double] = [6, 6, 4, 3, 2, 2, 1]
        let rects = Treemap.layout(values, in: bounds)

        #expect(rects.count == values.count)
        let total = rects.reduce(0) { $0 + $1.width * $1.height }
        #expect(abs(total - bounds.width * bounds.height) < 1)
        for (index, rect) in rects.enumerated() {
            #expect(bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect))
            let expected = values[index] / values.reduce(0, +) * bounds.width * bounds.height
            #expect(abs(rect.width * rect.height - expected) < 1)
        }
    }

    @Test func lesRectanglesNeSeChevauchentPas() {
        let bounds = CGRect(x: 10, y: 20, width: 300, height: 180)
        let rects = Treemap.layout([9, 7, 5, 4, 4, 3, 2, 1, 1], in: bounds)
        for first in rects.indices {
            for second in rects.indices where second > first {
                #expect(overlap(rects[first], rects[second]) < 0.5)
            }
        }
    }

    @Test func lesValeursNullesOuInvalidesRestentVides() {
        let rects = Treemap.layout([0, 5, -3, .nan, 5], in: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(rects.count == 5)
        #expect(rects[0].isEmpty && rects[2].isEmpty && rects[3].isEmpty)
        #expect(abs(rects[1].width * rects[1].height - rects[4].width * rects[4].height) < 1)
        #expect(!rects[1].isEmpty && !rects[4].isEmpty)
    }

    @Test func rienAAfficherDonneRienPourUnCadreVide() {
        let square = CGRect(x: 0, y: 0, width: 100, height: 100)
        let none = Treemap.layout([], in: square)
        let flat = Treemap.layout([1, 2], in: .zero)
        let zeros = Treemap.layout([0, 0], in: square)
        #expect(none.isEmpty)
        #expect(flat.allSatisfy { $0.isEmpty })
        #expect(zeros.allSatisfy { $0.isEmpty })
    }

    @Test func lesFormesRestentProchesDuCarre() {
        let rects = Treemap.layout(Array(repeating: 1.0, count: 25), in: CGRect(x: 0, y: 0, width: 500, height: 500))
        for rect in rects {
            let ratio = max(rect.width / rect.height, rect.height / rect.width)
            #expect(ratio < 1.5)
        }
    }

    @Test func leVolumeDuSystemADesChiffresCoherents() throws {
        let usage = try #require(VolumeUsage.of("/"))
        #expect(usage.total > 0)
        #expect(usage.available >= 0 && usage.available <= usage.total)
        #expect(usage.used + usage.available >= usage.total)
        #expect((0...1).contains(usage.fraction))
    }
}
