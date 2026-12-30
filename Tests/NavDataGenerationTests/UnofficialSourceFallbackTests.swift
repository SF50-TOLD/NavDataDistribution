import NavData
import Testing

@testable import NavDataGeneration

@Suite
struct `Unofficial source fallback` {
  private typealias F = ResolverFixtures

  private func dataset(
    NASR: [AirportDataCodable.AirportCodable] = [],
    _ records: [SourceAirport]
  ) -> PreviousDataset {
    PreviousDataset(
      AirportDataCodable(
        cycles: .init(nasr: nil, cifp: nil, dof: nil),
        ourAirportsLastUpdated: nil,
        airports: F.resolve(NASR: NASR, records).airports.compactMap(F.build),
        obstacles: []
      )
    )
  }

  @Test(
    arguments: [
      (100, 100, .current), (91, 100, .current), (3, 5, .current), (80, 100, .previous),
      (0, 5, .previous), (nil, 5, .previous), (5, nil, .current), (nil, nil, .unavailable)
    ] as [(Int?, Int?, RegionEdition)]
  )
  func `uses a region's previous cycle when the current one is missing or loses aerodromes`(
    current: Int?,
    previous: Int?,
    expected: RegionEdition
  ) {
    #expect(RegionEdition(current: current, previous: previous) == expected)
  }

  @Test
  func `restores the previous database's OurAirports airports under the same keys`() throws {
    let records = [
      F.record(.ourAirports, ICAO: "EDDM", ourAirportsID: "1", at: (48.35, 11.78)),
      F.record(.ourAirports, national: "XY1", country: "BR", ourAirportsID: "2", at: (-10, -50)),
      F.record(.ourAirports, country: "AR", ourAirportsID: "3", at: (-30, -60))
    ]
    let previous = dataset(
      NASR: [F.NASR()],
      records + [F.record(.openFlightmaps, openFlightmapsCode: "EDXQ", at: (52, 13))]
    )

    let restored = F.resolve(NASR: [F.NASR()], previous.ourAirports).airports
    #expect(Set(restored.map(\.key)) == ["FAA:04508.*A", "ICAO:EDDM", "LOC:BR:XY1", "OA:3"])
    let munich = try #require(restored.first { $0.key == "ICAO:EDDM" }.flatMap(F.build))
    #expect(munich.runways.map(\.name) == ["09", "27"])
    #expect(munich.runways.map(\.length) == [1000, 1000])
  }

  @Test
  func `notices when OurAirports loses airports`() {
    let records = (0..<20).map {
      F.record(.ourAirports, ourAirportsID: "\($0)", at: (Double($0), 11))
    }
    let previous = dataset(records)
    #expect(previous.isRetained(in: Array(records.dropLast())))
    #expect(!previous.isRetained(in: Array(records.dropLast(5))))
  }
}
