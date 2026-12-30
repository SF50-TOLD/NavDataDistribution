public import Foundation
public import Logging
import NavData
import StreamingLZMAXZ
import SwiftCIFP
import SwiftDOF
public import SwiftNASR
import SwiftTimeZoneLookup

/// Errors that can occur during data processing.
enum NavDataProcessorError: LocalizedError {
  case missingCycleDates(source: String)

  var errorDescription: String? {
    String(localized: "Missing cycle dates")
  }

  var failureReason: String? {
    switch self {
      case .missingCycleDates(let source):
        String(localized: "Failed to determine cycle dates for \(source) data.")
    }
  }
}

/// Orchestrates the complete airport and obstacle data processing pipeline.
///
/// ``NavDataProcessor`` coordinates the loading, merging, and output of data from multiple sources:
///
/// 1. Initialize timezone lookup database
/// 2. Download and parse FAA NASR data using SwiftNASR
/// 3. Download and parse OurAirports CSV data
/// 4. Download and parse CIFP data for departure procedures
/// 5. Download and parse DOF obstacle data
/// 6. Download and parse the supplementary sources (open flightmaps, national AIP and
///    obstacle data sets)
/// 7. Resolve every source's records into one record per airport (see `AirportResolver`)
/// 8. Write to property list format
/// 9. Compress using XZ/LZMA
///
/// ## Progress Tracking
///
/// The processor reports progress through the ``onProgress`` callback with
/// 100 total units distributed across each major step in proportion to how long
/// that step takes:
///
/// | Step             | Units | Cumulative |
/// |------------------|-------|------------|
/// | NASR loading     |    26 |         26 |
/// | OurAirports      |     3 |         29 |
/// | CIFP             |     4 |         33 |
/// | d-TPP            |    12 |         45 |
/// | DOF              |     5 |         50 |
/// | Supplementary    |     8 |         58 |
/// | Merge            |    18 |         76 |
/// | Write + compress |    24 |        100 |
public struct NavDataProcessor: Sendable {

  // MARK: - Progress Phase Boundaries

  /// Cumulative progress boundaries for each processing phase.
  private static let nasrEnd: Int64 = 26
  private static let ourAirportsEnd: Int64 = 29
  private static let cifpEnd: Int64 = 33
  private static let dtppEnd: Int64 = 45
  private static let dofEnd: Int64 = 50
  private static let supplementaryEnd: Int64 = 58
  private static let mergeEnd: Int64 = 76

  /// The NASR cycle to download (e.g., 2501 for January 2025).
  let cycle: SwiftNASR.Cycle

  /// Directory where output files will be written.
  let outputLocation: URL

  /// The database published before this one, whose OurAirports data stands in if the current
  /// data can't be used.
  let previous: PreviousDataset?

  /// Logger for status messages and errors.
  let logger: Logger

  /// Callback for progress updates (completed units out of 100, status message).
  public var onProgress: (@MainActor @Sendable (_ completed: Int64, _ description: String) -> Void)?

  // MARK: - Initializers

  /// Creates a processor for the given cycle.
  /// - Parameters:
  ///   - cycle: The NASR cycle to generate.
  ///   - outputLocation: Directory where the `<cycle>.plist.lzma` file will be written.
  ///   - previous: The database published before this one, if there is one.
  ///   - logger: Logger for status messages and errors.
  public init(
    cycle: SwiftNASR.Cycle,
    outputLocation: URL,
    previous: PreviousDataset? = nil,
    logger: Logger
  ) {
    self.cycle = cycle
    self.outputLocation = outputLocation
    self.previous = previous
    self.logger = logger
  }

  // MARK: - Main Processing Pipeline

  /// Executes the complete data processing pipeline.
  ///
  /// NASR, CIFP, and DOF data must load. Problems with any other source only leave gaps, which are
  /// written to `<cycle>.gaps.json` as an array of sentences, empty when there are none.
  /// - Returns: The URL of the written `<cycle>.plist.lzma` file.
  @discardableResult
  public func process() async throws -> URL {
    // Load and merge all data (0 → mergeEnd)
    let loadedData = try await loadAndMergeAllData()

    // Build cycle information with effective/expiration dates
    guard let nasrEffective = cycle.effectiveDate,
      let nasrExpires = cycle.expirationDate
    else {
      throw NavDataProcessorError.missingCycleDates(source: "NASR")
    }

    var cifpInfo: AirportDataCodable.CycleInfo?
    if let cifpCycle = loadedData.cifpCycle {
      guard let effective = cifpCycle.effectiveDate,
        let expires = cifpCycle.expirationDate
      else {
        throw NavDataProcessorError.missingCycleDates(source: "CIFP")
      }
      cifpInfo = AirportDataCodable.CycleInfo(
        name: "\(cifpCycle)",
        effective: effective,
        expires: expires
      )
    }

    var dofInfo: AirportDataCodable.CycleInfo?
    if let dofCycle = loadedData.dofCycle {
      guard let effective = dofCycle.releaseDate,
        let expires = dofCycle.expirationDate
      else {
        throw NavDataProcessorError.missingCycleDates(source: "DOF")
      }
      dofInfo = AirportDataCodable.CycleInfo(
        name: "\(dofCycle)",
        effective: effective,
        expires: expires
      )
    }

    let cycles = AirportDataCodable.DataCycles(
      nasr: AirportDataCodable.CycleInfo(
        name: "\(cycle)",
        effective: nasrEffective,
        expires: nasrExpires
      ),
      cifp: cifpInfo,
      dof: dofInfo
    )

    // Create combined codable data structure with airports, obstacles, and navaids
    let codableData = AirportDataCodable(
      cycles: cycles,
      nasrCycle: .init(year: cycle.year, month: cycle.month, day: cycle.day),
      ourAirportsLastUpdated: loadedData.ourAirportsLastUpdated,
      airports: loadedData.airports,
      obstacles: loadedData.obstacles,
      navaids: loadedData.navaids,
      supplementarySources: loadedData.supplementarySources
    )

    // Write and compress combined data (100 - mergeEnd units)
    let lzmaFile = try writeAndCompressData(
      codableData,
      filename: "\(cycle)",
      dataDescription: "airport and obstacle"
    )
    try write(loadedData.gaps)
    await reportProgress(100, String(localized: "Complete!"))

    let airportCount = loadedData.airports.count
    let obstacleCount = loadedData.obstacles.count
    logger.notice("Complete - processed \(airportCount) airports and \(obstacleCount) obstacles")

    return lzmaFile
  }

  // MARK: - Progress Reporting

  /// Reports progress via the callback.
  private func reportProgress(_ completed: Int64, _ description: String) async {
    if let onProgress {
      await onProgress(completed, description)
    }
  }

  // MARK: - Data Loading

  /// Loads all data sources and merges them into the final airport list.
  private func loadAndMergeAllData() async throws -> LoadedData {
    logger.notice("Initializing timezone lookup database…")
    await reportProgress(0, String(localized: "Initializing…"))
    let timezoneLookup = try SwiftTimeZoneLookup()
    var gaps = [String]()

    try Task.checkCancellation()

    // Load NASR data (0 → nasrEnd)
    logger.notice("Loading NASR data for cycle \(cycle)…")
    await reportProgress(0, String(localized: "Loading NASR data…"))
    let nasrProcessor = NASRProcessor(logger: logger)
    let nasrResult = try await nasrProcessor.loadNASRData(
      cycle: cycle,
      timezoneLookup: timezoneLookup
    ) { completed, total in
      let mapped = Int64(Double(completed) / Double(total) * Double(Self.nasrEnd))
      await self.reportProgress(mapped, String(localized: "Loading NASR data…"))
    }

    try Task.checkCancellation()

    // Load OurAirports data (nasrEnd → ourAirportsEnd)
    let ourAirportsSpan = Self.ourAirportsEnd - Self.nasrEnd
    logger.notice("Loading OurAirports data…")
    await reportProgress(Self.nasrEnd, String(localized: "Loading OurAirports data…"))
    let ourAirports = try await loadOurAirports { completed, total in
      let mapped = Self.nasrEnd + Int64(Double(completed) / Double(total) * Double(ourAirportsSpan))
      await self.reportProgress(mapped, String(localized: "Loading OurAirports data…"))
    }

    try Task.checkCancellation()

    // Load CIFP data (ourAirportsEnd → cifpEnd)
    let cifpSpan = Self.cifpEnd - Self.ourAirportsEnd
    logger.notice("Loading CIFP data…")
    await reportProgress(Self.ourAirportsEnd, String(localized: "Loading CIFP data…"))
    let cifpProcessor = CIFPProcessor(logger: logger)
    let cifpResult = try await cifpProcessor.loadCIFPData(cycle: cycle) { completed, total in
      let mapped = Self.ourAirportsEnd + Int64(Double(completed) / Double(total) * Double(cifpSpan))
      await self.reportProgress(mapped, String(localized: "Loading CIFP data…"))
    }
    await reportProgress(Self.cifpEnd, String(localized: "Loading CIFP data…"))

    try Task.checkCancellation()

    // Load d-TPP chart names (cifpEnd → dtppEnd). Naming is a nicety, so a
    // failure here degrades procedure names rather than failing the build.
    let dtppSpan = Self.dtppEnd - Self.cifpEnd
    logger.notice("Loading d-TPP chart data…")
    await reportProgress(Self.cifpEnd, String(localized: "Loading d-TPP chart data…"))
    let dtppLoader = DTPPLoader(logger: logger)
    var nameResolver: ProcedureNameResolver?
    do {
      let charts = try await dtppLoader.loadCharts(cycle: cycle) { completed, total in
        let mapped = Self.cifpEnd + Int64(Double(completed) / Double(total) * Double(dtppSpan))
        await self.reportProgress(mapped, String(localized: "Loading d-TPP chart data…"))
      }
      nameResolver = .init(charts: charts, departureNames: nasrResult.departureNames)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      logger.warning(
        """
        Could not load d-TPP data; departures keep their NASR names, and approaches will use \
        generated names: \(error)
        """
      )
      nameResolver = .init(charts: [:], departureNames: nasrResult.departureNames)
      gaps.append("d-TPP data is missing, so approaches have generated names.")
    }
    await reportProgress(Self.dtppEnd, String(localized: "Loading d-TPP chart data…"))

    // Load DOF data (dtppEnd → dofEnd)
    let dofSpan = Self.dofEnd - Self.dtppEnd
    logger.notice("Loading DOF data…")
    await reportProgress(Self.dtppEnd, String(localized: "Loading DOF data…"))
    let dofProcessor = DOFProcessor(logger: logger)
    let dofResult = try await dofProcessor.loadDOFData { completed, total in
      let mapped = Self.dtppEnd + Int64(Double(completed) / Double(total) * Double(dofSpan))
      await self.reportProgress(mapped, String(localized: "Loading DOF data…"))
    }
    await reportProgress(Self.dofEnd, String(localized: "Loading DOF data…"))

    try Task.checkCancellation()

    // Load supplementary sources (dofEnd → supplementaryEnd)
    logger.notice("Loading supplementary data…")
    await reportProgress(Self.dofEnd, String(localized: "Loading supplementary data…"))
    let supplementary = try await loadSupplementaryData(CIFPCycle: cifpResult.cycle)
    await reportProgress(Self.supplementaryEnd, String(localized: "Loading supplementary data…"))

    try Task.checkCancellation()

    // Merge and de-duplicate (supplementaryEnd → mergeEnd)
    logger.notice("Merging and de-duplicating airport data…")
    await reportProgress(
      Self.supplementaryEnd,
      String(localized: "Merging and de-duplicating airport data…")
    )
    let mergedAirports = await mergeAirports(
      NASRAirports: nasrResult.airports,
      records: ourAirports.records + supplementary.airports,
      timezoneLookup: timezoneLookup,
      cifpData: cifpResult.data,
      cifpProcessor: cifpProcessor,
      nameResolver: nameResolver
    )
    let obstacles = ObstacleMerger.merge([dofResult.obstacles] + supplementary.obstacles)
    logger.notice("Kept \(obstacles.count) obstacles after resolving repeats across sources")
    await reportProgress(Self.mergeEnd, String(localized: "Merging complete"))

    try Task.checkCancellation()

    // Extract DME-capable navaids from CIFP data
    let navaids: [NavaidCodable]?
    if let cifpData = cifpResult.data {
      navaids = await extractDMENavaids(from: cifpData)
    } else {
      navaids = nil
    }

    return LoadedData(
      airports: mergedAirports,
      ourAirportsLastUpdated: ourAirports.lastUpdated,
      cifpCycle: cifpResult.cycle,
      dofCycle: dofResult.cycle,
      obstacles: obstacles,
      navaids: navaids,
      supplementarySources: supplementary.sources,
      gaps: gaps + ourAirports.gaps + supplementary.gaps
    )
  }

  /// Loads OurAirports, or the previous database's OurAirports data if the current data can't be
  /// loaded or has lost airports. With neither, the FAA's airports are still published.
  private func loadOurAirports(
    onProgress: @escaping @Sendable (Int, Int) async -> Void
  ) async throws -> OurAirportsData {
    do {
      let (records, lastUpdated) = try await OurAirportsLoader(logger: logger)
        .loadAirports(onProgress: onProgress)
      guard !records.isEmpty, previous?.isRetained(in: records) ?? true else {
        throw OurAirportsLoaderError.airportsMissing
      }
      return OurAirportsData(records: records, lastUpdated: lastUpdated)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      logger.warning(
        "Could not use the current OurAirports data: \(detailedDescription(of: error))"
      )
      guard let previous else {
        return OurAirportsData(gaps: ["OurAirports data is missing."])
      }
      return OurAirportsData(
        records: previous.ourAirports,
        lastUpdated: previous.ourAirportsLastUpdated,
        gaps: ["OurAirports data is from the previous database."]
      )
    }
  }

  // MARK: - File Output

  /// Writes what is missing from the database, or taken from an earlier edition.
  private func write(_ gaps: [String]) throws {
    for gap in gaps { logger.warning("\(gap)") }
    try JSONEncoder().encode(gaps)
      .write(to: outputLocation.appendingPathComponent("\(cycle).gaps.json"))
  }

  /// Writes data to plist and compresses with XZ/LZMA.
  private func writeAndCompressData<T: Encodable>(
    _ data: T,
    filename: String,
    dataDescription: String
  ) throws -> URL {
    logger.notice("Writing \(dataDescription) data to file…")

    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    let encodedData = try encoder.encode(data)

    let plistFile = outputLocation.appendingPathComponent("\(filename).plist")
    if FileManager.default.fileExists(atPath: plistFile.path) {
      logger.warning("Overwriting existing file: \(plistFile.lastPathComponent)")
    }
    try encodedData.write(to: plistFile)

    logger.notice("Compressing \(dataDescription) data…")

    let compressedData = try encodedData.xzCompressed()
    let lzmaFile = outputLocation.appendingPathComponent("\(filename).plist.lzma")
    if FileManager.default.fileExists(atPath: lzmaFile.path) {
      logger.warning("Overwriting existing file: \(lzmaFile.lastPathComponent)")
    }
    try compressedData.write(to: lzmaFile)

    return lzmaFile
  }

  // MARK: - Airport Merging

  /// Resolves every source's records into one record per airport, and attaches CIFP
  /// procedures to those with an ICAO identifier.
  private func mergeAirports(
    NASRAirports: [AirportDataCodable.AirportCodable],
    records: [SourceAirport],
    timezoneLookup: SwiftTimeZoneLookup,
    cifpData: CIFPData?,
    cifpProcessor: CIFPProcessor,
    nameResolver: ProcedureNameResolver?
  ) async -> [AirportDataCodable.AirportCodable] {
    let resolution = AirportResolver(NASRAirports: NASRAirports, records: records).resolve()
    log(resolution.statistics)

    let builder = GoldenRecordBuilder { latitude, longitude in
      timezoneLookup.simple(latitude: Float(latitude), longitude: Float(longitude))
    }
    var stats = NamingStats()
    var mergedAirports = [AirportDataCodable.AirportCodable]()

    for resolved in resolution.airports {
      guard let airport = builder.build(resolved) else { continue }
      guard let cifpData, let icaoId = airport.ICAO_ID else {
        mergedAirports.append(airport)
        continue
      }

      let departures = await cifpProcessor.extractDepartureProcedures(
        icaoId: icaoId,
        cifpData: cifpData,
        nameResolver: nameResolver
      )
      let approaches = await cifpProcessor.extractApproachProcedures(
        icaoId: icaoId,
        cifpData: cifpData,
        nameResolver: nameResolver
      )
      stats += departures.stats
      stats += approaches.stats
      let procedures = departures.procedures + approaches.procedures
      mergedAirports.append(airport.with(procedures: procedures.isEmpty ? nil : procedures))
    }

    logger.notice("Total airports after merge: \(mergedAirports.count)")
    logger.notice(
      """
      Named \(stats.approachesNamed)/\(stats.approachesTotal) approaches \
      (\(NamingStats.percentage(stats.approachesNamed, of: stats.approachesTotal)))
      """
    )
    logger.notice(
      """
      Named \(stats.departuresNamed)/\(stats.departuresTotal) departures \
      (\(NamingStats.percentage(stats.departuresNamed, of: stats.departuresTotal)))
      """
    )

    return mergedAirports
  }

  private func log(_ statistics: Resolution.Statistics) {
    logger.notice(
      """
      Resolved \(statistics.airports) airports: \(statistics.identifierLinks) identifier links, \
      \(statistics.geometricLinks) geometric links, \(statistics.distanceVetoes) links vetoed by \
      distance, \(statistics.conflictVetoes) by conflicting identifiers; dropped \
      \(statistics.droppedWithoutRunways) records without a runway layout
      """
    )
  }

  /// Loads the supplementary sources for the AIRAC cycle in effect when the NASR cycle
  /// starts. A failure to load them leaves the airports as the core sources describe them.
  private func loadSupplementaryData(CIFPCycle: SwiftCIFP.Cycle?) async throws -> SupplementaryData
  {
    guard let effectiveDate = cycle.effectiveDate,
      let AIRAC = CIFPCycle ?? SwiftCIFP.Cycle.cycle(for: effectiveDate)
    else {
      logger.warning("No AIRAC cycle for \(cycle); continuing without supplementary data")
      return SupplementaryData(gaps: ["Data for the AIRAC cycle is missing."])
    }
    return try await SupplementaryDataLoader(logger: logger)
      .load(AIRAC: AIRAC.id, previousAIRAC: AIRAC.previous?.id, effectiveDate: effectiveDate)
  }

  // MARK: - Navaid Extraction

  /// Extracts DME-capable navaids from CIFP data.
  private func extractDMENavaids(from cifpData: CIFPData) async -> [NavaidCodable] {
    let vhfNavaids = await cifpData.vhfNavaids
    var navaids = [NavaidCodable]()

    for (_, navaid) in vhfNavaids {
      guard navaid.hasDME else { continue }

      // Prefer DME transponder coordinate, fall back to VOR
      guard let coordinate = navaid.dmeCoordinate ?? navaid.vorCoordinate else { continue }

      let navaidCodable = NavaidCodable(
        identifier: navaid.identifier,
        icaoRegion: navaid.icaoRegion,
        type: navaid.navaidClass.description,
        latitude: coordinate.latitudeDeg,
        longitude: coordinate.longitudeDeg,
        elevationFt: navaid.dmeElevationFt.map { Double($0) }
      )
      navaids.append(navaidCodable)
    }

    logger.notice("Extracted \(navaids.count) DME-capable navaids from CIFP data")
    return navaids
  }

  // MARK: - Nested Types

  /// Container for all loaded data sources.
  private struct LoadedData {
    let airports: [AirportDataCodable.AirportCodable]
    let ourAirportsLastUpdated: Date?
    let cifpCycle: SwiftCIFP.Cycle?
    let dofCycle: SwiftDOF.Cycle?
    let obstacles: [AirportDataCodable.ObstacleCodable]
    let navaids: [NavaidCodable]?
    let supplementarySources: [AirportDataCodable.SupplementarySource]
    let gaps: [String]
  }

  /// The OurAirports records to use, and when they were retrieved.
  private struct OurAirportsData {
    var records = [SourceAirport]()
    var lastUpdated: Date?
    var gaps = [String]()
  }
}
