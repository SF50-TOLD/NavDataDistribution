public import Foundation
import NavData
import StreamingLZMAXZ

/**
 The database published before the one being generated.

 Its airports from OurAirports stand in when the current OurAirports data can't be loaded or has
 lost airports, so that a problem with an unofficial source never delays the official data
 generated alongside it. They rank as OurAirports records, below every other source's current
 data. Airports the FAA publishes are never read back, nor are declared distances and glide path
 data, which OurAirports doesn't publish.
 */
public struct PreviousDataset: Sendable {

  /// The smallest share of the previous airports that a complete edition still lists.
  private static let minimumRetainedShare = 0.9

  /// When the OurAirports data was retrieved.
  let ourAirportsLastUpdated: Date?

  /// The airports OurAirports contributed to, as records of that source.
  let ourAirports: [SourceAirport]

  /// Reads a compressed data file the generator wrote.
  public init(contentsOf file: URL) throws {
    let contents = try Data(contentsOf: file).xzDecompressed()
    self.init(try PropertyListDecoder().decode(AirportDataCodable.self, from: contents))
  }

  init(_ data: AirportDataCodable) {
    ourAirportsLastUpdated = data.ourAirportsLastUpdated
    ourAirports = data.airports.compactMap(Self.record)
  }

  private static func record(_ airport: AirportDataCodable.AirportCodable) -> SourceAirport? {
    let sources = airport.sources ?? [],
      keys = [airport.recordID] + (airport.aliases ?? [])
    guard sources.contains(.ourAirports), !sources.contains(.NASR),
      let id = keys.lazy.compactMap(AirportKey.ourAirportsID(in:)).first
    else { return nil }

    return SourceAirport(
      source: .ourAirports,
      sourceID: id,
      identifiers: .init(
        ICAO: airport.ICAO_ID,
        national: keys.lazy.compactMap(AirportKey.nationalCode(in:)).first,
        countryCode: airport.countryCode,
        ourAirports: id
      ),
      locationID: airport.locationID,
      name: airport.name,
      city: airport.city,
      latitude: airport.latitude,
      longitude: airport.longitude,
      elevation: airport.elevation,
      runwayEnds: airport.runways.map(runwayEnd),
      describesRunways: true
    )
  }

  private static func runwayEnd(_ runway: AirportDataCodable.RunwayCodable) -> SourceRunwayEnd {
    SourceRunwayEnd(
      name: runway.name,
      reciprocalName: runway.reciprocalName,
      trueHeading: runway.trueHeading,
      length: runway.length,
      width: runway.width,
      surface: SurfaceType(rawValue: runway.surfaceType),
      thresholdLatitude: runway.thresholdLatitude,
      thresholdLongitude: runway.thresholdLongitude,
      thresholdElevation: runway.elevation,
      displacedThresholdDistance: runway.displacedThresholdDistance
    )
  }

  /// Whether a newer edition of OurAirports still lists nearly every airport this one does.
  func isRetained(in records: [SourceAirport]) -> Bool {
    let ids = Set(records.map(\.sourceID))
    let retained = ourAirports.count { ids.contains($0.sourceID) }
    return Double(retained) >= Double(ourAirports.count) * Self.minimumRetainedShare
  }
}
