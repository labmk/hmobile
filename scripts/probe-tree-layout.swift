// Local-only parity probe. Arguments: pairs of graph.json and canonical-layout.json paths.
// Build after swift build, linking HMSDK.build/*.o and adding the build's Modules directory.
// Graphs may contain private data: print aggregate geometry only, never names or payloads.
import Foundation
import HMSDK

let paths = Array(CommandLine.arguments.dropFirst())
guard !paths.isEmpty, paths.count.isMultiple(of: 2) else {
    fputs("usage: probe-tree-layout graph.json canonical-layout.json [...]\n", stderr)
    exit(2)
}
var failed = false
for i in stride(from: 0, to: paths.count, by: 2) {
    let data = try Data(contentsOf: URL(fileURLWithPath: paths[i]))
    let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: paths[i+1]))) as! [String: Any]
    let gold = expected["people"] as! [String: [String: Double]]
    let layout = try WebFamilyLayout.layout(data)
    var mismatches = abs(layout.cards.count - gold.count), overlaps = 0, cardHits = 0, crossings = 0
    for card in layout.cards {
        guard let g = gold[card.id] else { mismatches += 1; continue }
        if abs(card.frame.minX - FamilyLayout.margin - g["x"]!) > 0.001 ||
           abs(card.frame.minY - FamilyLayout.margin - g["y"]!) > 0.001 ||
           abs(card.frame.width - g["w"]!) > 0.001 || abs(card.frame.height - g["h"]!) > 0.001 { mismatches += 1 }
    }
    for (j, a) in layout.cards.enumerated() {
        for b in layout.cards.dropFirst(j+1) where a.frame.intersects(b.frame) { overlaps += 1 }
    }
    typealias Line = (CGPoint, CGPoint)
    func lines(_ link: FamilyLayout.Segment) -> [Line] {
        let a = link.from, b = link.to
        if abs(a.x-b.x) < 14 { return [(a,CGPoint(x:a.x,y:b.y))] }
        let y = (a.y+b.y)/2
        return [(a,CGPoint(x:a.x,y:y)),(CGPoint(x:a.x,y:y),CGPoint(x:b.x,y:y)),(CGPoint(x:b.x,y:y),b)]
    }
    for link in layout.links {
        for (a,b) in lines(link) {
            for card in layout.cards {
                let r = card.frame.insetBy(dx: 1, dy: 1)
                let hit = a.x == b.x
                    ? r.minX < a.x && a.x < r.maxX && max(min(a.y,b.y),r.minY) < min(max(a.y,b.y),r.maxY)
                    : r.minY < a.y && a.y < r.maxY && max(min(a.x,b.x),r.minX) < min(max(a.x,b.x),r.maxX)
                if hit { cardHits += 1 }
            }
        }
    }
    for (j,a) in layout.links.enumerated() {
        for b in layout.links.dropFirst(j+1) where a.from != b.from {
            for (p,q) in lines(a) { for (r,s) in lines(b) {
                // Require an intersection beyond the rounded corners, so the straight
                // segment probe does not invent crossings that the actual path rounds away.
                if p.x == q.x && r.y == s.y && min(r.x,s.x)+16 < p.x && p.x < max(r.x,s.x)-16 && min(p.y,q.y)+16 < r.y && r.y < max(p.y,q.y)-16 { crossings += 1 }
                if p.y == q.y && r.x == s.x && min(p.x,q.x)+16 < r.x && r.x < max(p.x,q.x)-16 && min(r.y,s.y)+16 < p.y && p.y < max(r.y,s.y)-16 { crossings += 1 }
            } }
        }
    }
    print("graph \(i/2+1): cards=\(layout.cards.count) parity_mismatches=\(mismatches) overlaps=\(overlaps) connector_card_hits=\(cardHits) strict_family_crossings=\(crossings)")
    failed = failed || mismatches+overlaps+cardHits+crossings > 0
}
exit(failed ? 1 : 0)
