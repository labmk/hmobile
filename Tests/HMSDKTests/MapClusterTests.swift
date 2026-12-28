import Testing
@testable import HMSDK

struct MapClusterTests {
    static func geo(_ lat: Double, _ lon: Double) -> Geo {
        Geo(.object(["lat": .number(lat), "lon": .number(lon)]))!
    }

    @Test func onePlaceIsOnePinWithTheNewestAsItsFace() {
        // hmedia's shape: every photograph of a place on that place's point.
        let pts = (1...30).map { (id: "p\($0)", geo: Self.geo(48.2082, 16.3738)) } + [(id: "far", geo: Self.geo(40.4168, -3.7038))]
        let c = MapCluster.group(pts, cellLat: 0.5, cellLon: 0.5)
        #expect(c.count == 2)
        #expect(c[0].count == 30 && c[0].id == "p1" && c[0].isOnePlace)
        #expect(c[1].ids == ["far"])
    }

    @Test func nearbyPointsShareACellAndSplitWhenZoomedIn() {
        let pts = [(id: "a", geo: Self.geo(48.20, 16.37)), (id: "b", geo: Self.geo(48.21, 16.38))]
        let out = MapCluster.group(pts, cellLat: 1, cellLon: 1)
        #expect(out.count == 1 && !out[0].isOnePlace)
        #expect(abs(out[0].lat - 48.205) < 1e-9 && out[0].minLon == 16.37 && out[0].maxLon == 16.38)
        #expect(MapCluster.group(pts, cellLat: 0.001, cellLon: 0.001).count == 2)
    }

    @Test func negativeCoordinatesDoNotShareTheZeroCell() {
        let pts = [(id: "s", geo: Self.geo(-0.1, -0.1)), (id: "n", geo: Self.geo(0.1, 0.1))]
        #expect(MapCluster.group(pts, cellLat: 1, cellLon: 1).count == 2)
    }

    @Test func nearKeepsTheViewAndOneMoreOnEachSide() {
        // A street view in Nuremberg, 0.01 degrees across: Berlin is out, the next street is in.
        let pts = [(id: "here", geo: Self.geo(49.45, 11.08)), (id: "next", geo: Self.geo(49.46, 11.09)),
                   (id: "berlin", geo: Self.geo(52.52, 13.40))]
        let ids = MapCluster.near(pts, lat: 49.45, lon: 11.08, latSpan: 0.01, lonSpan: 0.01).map(\.id)
        #expect(ids == ["here", "next"])
        #expect(MapCluster.near(pts, lat: 49.45, lon: 11.08, latSpan: 60, lonSpan: 300).count == 3)
    }

    @Test func nearWrapsAtTheAntimeridian() {
        let pts = [(id: "west", geo: Self.geo(-16.0, 178.0)), (id: "east", geo: Self.geo(-14.0, -177.0)), (id: "far", geo: Self.geo(-15.0, -160.0))]
        #expect(MapCluster.near(pts, lat: -15, lon: 179.5, latSpan: 4, lonSpan: 4).map(\.id) == ["west", "east"])
    }
}
