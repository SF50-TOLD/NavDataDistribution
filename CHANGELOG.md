# Change Log

## [Unreleased]

A problem with a source other than the FAA no longer stops or thins out a
release. An open flightmaps region that has not been published, or that lost more
than a tenth of its aerodromes, uses its previous cycle, and the source's edition
names those countries. OurAirports data that cannot be loaded, or that lost more
than a tenth of its airports, is taken from the previous database, passed with
`--previous`. `NavDataProcessor` takes it as a `PreviousDataset`. Each fallback or
missing source is listed in `<cycle>.gaps.json`.

A runway end with a displaced threshold and no declared landing distance is given
the length beyond the threshold. It had none, which the app reads as the full
length of the runway.

A release that failed is retried every six hours, and one with gaps is rebuilt
during the first week of its cycle until its sources have published. On Linux, a
download whose connection drops partway is now retried.

## [3.0.0] - 2026-10-31

**Breaking:** airport `recordID`s are namespaced keys taken from each airport's most
authoritative identifier (`FAA:<site number>`, `ICAO:<indicator>`,
`LOC:<country>:<code>`, `OA:<OurAirports id>`, or `OFM:<region>:<code>`), and each
airport lists its other identifiers, including the bare site number or OurAirports
id earlier files used, as `aliases`. Requires NavData 2.0.0.

Add open flightmaps, the NATS UK AIP and obstacle data sets, LFV's Swedish
threshold points and obstacles, and the Austro Control and Swiss FOCA obstacle
data sets, read with SwiftAIXM. Records from every source are resolved into one
airport each, matched by ICAO indicator, national code, or position and shared
runway, with each value taken from the highest-priority source that has it.
Outside the US, runway ends gain threshold positions, declared distances, glide
path angles, and threshold crossing heights where these sources publish them.

Runway gradient is computed only from official national threshold elevations,
and a declared distance longer than its runway, or equal to the runway's length
read in the wrong unit, is passed over for the next source's value. Where two
sources publish the same obstacle, the taller record is kept; a source's own
obstacles are never merged with each other.

Move to SwiftNASR 5.0.1, whose coordinates are exact on Apple platforms.

Airport `dataSource` is written as `NASR` or `OurAirports`, the spellings the
app reads; it was `nasr` and `ourAirports`, which the app read as NASR for every
airport. The file lists its supplementary sources, with the attribution each
requires, in `supplementarySources`.

## [2.0.0] - 2026-10-28

**Breaking:** the package now requires macOS 27 and Swift tools 6.4, which
SwiftNASR 5's `ProgressManager` progress reporting requires, and
`NavDataProcessor.init(cycle:outputLocation:logger:)` takes a SwiftNASR 5
`Cycle`. A consumer that also depends on SwiftNASR must move to 5.0.0.

Move to SwiftNASR 5.0.0, SwiftCIFP 3.0.0, SwiftDOF 3.0.0, StreamingCSV 3.0.0,
StreamingLZMA 2.1.0, and NavData 1.0.1, each pinned to its release rather than
a branch. NASR load progress comes from a `ProgressManager`.

SwiftCIFP 3.0.0 reads an altitude published with a blank description as the
"at" restriction ARINC 424 defines, where 2.0.0 dropped it. In the 2026-10-29
cycle, 139 departure and missed approach legs gain an "at" restriction, and
the 36 departures that cross one have their required climb gradient computed
with it. A leg whose course is charted in degrees true is treated as having no
magnetic course rather than a misread one; the FAA publishes no such legs
today.

The DOF cycle's effective date is now the day the FAA releases it, two days
after the currency date in the file's header, and it expires when the next
cycle is released. Both dates were two days early.

A runway whose surface is blank or unrecognized is still treated as paved, as
it was before SwiftNASR 5 began reporting that surface as unknown.

## [1.4.0] - 2026-09-17

Move to SwiftCIFP 2.0.0, which stops losing NDB navaids. `ndbNavaids` was keyed
by identifier alone, but an NDB identifier is unique only within an ICAO region,
so beacons sharing one overwrote each other as records were read — cycle 2610
lost 32 of its 382 beacons that way. Fix and navaid resolution now carry the
region, so a procedure leg naming one of those identifiers links to the right
beacon rather than whichever record happened to be read last. Every generated
cycle gains the missing beacons and the corrected leg references.

Move to SwiftDOF 2.0.0, which splits the obstacle accuracy category into the
separate horizontal and vertical code sets the FAA actually defines and reads the
marking indicator from the column that holds it. The generator takes only an
obstacle's height and position, so the distribution's obstacle records are
unchanged.

Move to SwiftNASR 4.3.0, which distinguishes a PCR pavement classification from a
PCN one, exposes the airway MEA gap indicator, and reads the required navigation
performance the fixed-width parser had been transforming but discarding.

Raise the remaining dependency floors to the current releases: NavData 1.0.1,
StreamingLZMA 2.0.1, StreamingCSV 2.1.2, and swift-log 1.15.1.

## [1.3.0] - 2026-09-02

Move to SwiftNASR 4.1.1, which survives the FAA's airport layout effective
2026-09-03. That layout widens the runway record's Pavement Classification field
for the ICAO PCR transition and shifts the trailing filler past the end of the
1532-byte records it describes, which crashed the generator outright — the
scheduled publish for that cycle died with `SIGILL` while parsing airports.

Retry transient download failures. Every FAA and OurAirports download now makes
up to three attempts with exponential backoff, retrying only lost connections,
timeouts, and the server-side and rate-limit statuses that clear on their own. A
cycle is published once every 28 days, and the FAA's hosts flap often enough
that a single 503 previously cost the whole cycle.

Report the full detail of a failure. ArgumentParser prints only an error's
description, which reduced every download problem to "Couldn't download
distribution" and discarded the failure reason naming the actual HTTP response.
Failures now go to standard error with their reason, recovery suggestion, and
underlying case.

## [1.2.0] - 2026-08-18

Move to StreamingLZMA 2.0.0.

## [1.1.0] - 2026-07-22

Store official FAA procedure names for approaches and departures. Approaches now
carry their as-charted title from the d-TPP metafile (`ILS RWY 28L`) rather than a
name synthesized from CIFP metadata, and departures — previously unnamed — are
named by bridging CIFP identifiers to NASR `STARDP` computer codes and the chart
title (`SSTIK FIVE (RNAV)`). Roughly 99.8% of approaches and 99.5% of departures
receive an official name; the rest fall back to the prior behavior, so a naming
gap never fails the build. Also fixes `runwayName`, which SwiftCIFP left unset for
airport approaches, by parsing the runway from the CIFP identifier.

Report accurate, monotonic pipeline progress. Phase weights are reweighted from
measured Release-build durations, and every phase now scopes and cancels its
progress poller, so the reported value climbs monotonically from 0 to 100 instead
of oscillating backward.

## [1.0.0] - 2026-07-06

Initial release.

The `nav-data-generator` command-line tool: downloads and merges FAA NASR, OurAirports,
CIFP, and DOF data into the shared `NavData` schema, then writes the result as an
XZ/LZMA-compressed binary property list (`<cycle>.plist.lzma`) for distribution to the
SF50 TOLD app. Ported from the app's in-process nav-data pipeline so it can run
standalone in Linux CI.
