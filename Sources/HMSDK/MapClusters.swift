import Foundation

/// The map layout's pins, grouped (hmobile#7, M3): the items on a `geo` field, gathered into one
/// pin per cell of a grid sized to what the map shows, so a place with thirty photographs is one
/// pin with a count, not thirty stacked on the same point. hmedia gives every photograph of a
/// place that place's coordinates, so without grouping a whole archive drew as a handful of pins
/// (operator on mkphone, 2026-10-24).
public struct MapCluster: Sendable, Hashable, Identifiable {
    /// The items in the order they were given (the list's: newest first); the first is the face.
    public let ids: [String]
    public let lat: Double
    public let lon: Double
    /// The items' bounding box, for zooming into the cluster.
    public let minLat: Double, maxLat: Double, minLon: Double, maxLon: Double

    public var id: String { ids[0] }
    public var count: Int { ids.count }
    /// Every item on (practically) one point: zooming in cannot split it.
    public var isOnePlace: Bool { maxLat - minLat < 1e-4 && maxLon - minLon < 1e-4 }

    /// Grid cells of `cellLat` by `cellLon` degrees; the pin sits at the members' mean. Cells
    /// are fixed to the globe, not to the view, so a pan does not regroup what stays on screen.
    public static func group(_ points: [(id: String, geo: Geo)], cellLat: Double, cellLon: Double) -> [MapCluster] {
        let h = max(cellLat, 1e-9), w = max(cellLon, 1e-9)
        var order: [Cell] = []
        var cells: [Cell: [(id: String, geo: Geo)]] = [:]
        for p in points {
            let c = Cell(y: Int((p.geo.lat / h).rounded(.down)), x: Int((p.geo.lon / w).rounded(.down)))
            if cells[c] == nil { order.append(c) }
            cells[c, default: []].append(p)
        }
        return order.map { c in
            let m = cells[c]!
            let lats = m.map(\.geo.lat), lons = m.map(\.geo.lon)
            return MapCluster(ids: m.map(\.id), lat: lats.reduce(0, +) / Double(m.count),
                              lon: lons.reduce(0, +) / Double(m.count),
                              minLat: lats.min()!, maxLat: lats.max()!, minLon: lons.min()!, maxLon: lons.max()!)
        }
    }

    /// The points within `around` spans of a view centred on `lat`/`lon` (1: one more view on
    /// every side). Grouping every point of the list at street zoom made one pin per photo
    /// worldwide, thousands of map annotations, and the map froze while dragged (operator,
    /// 2026-11-22). Longitude wraps at the antimeridian.
    public static func near(_ points: [(id: String, geo: Geo)], lat: Double, lon: Double,
                            latSpan: Double, lonSpan: Double, around: Double = 1) -> [(id: String, geo: Geo)] {
        let dy = latSpan * (0.5 + around), dx = lonSpan * (0.5 + around)
        guard dx < 180 else { return points.filter { abs($0.geo.lat - lat) <= dy } }
        return points.filter { p in
            let d = abs((p.geo.lon - lon + 540).truncatingRemainder(dividingBy: 360) - 180)
            return abs(p.geo.lat - lat) <= dy && d <= dx
        }
    }

    private struct Cell: Hashable { let y: Int, x: Int }
}
