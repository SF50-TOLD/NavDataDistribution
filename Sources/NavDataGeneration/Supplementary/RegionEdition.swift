/// Which cycle of an open flightmaps region to use.
///
/// Regions are published separately, some of them hours after a cycle takes effect, and now and
/// then with aerodromes missing. The previous cycle stands in for a region that isn't out yet or
/// that lost aerodromes.
enum RegionEdition: Equatable {
  case current
  case previous
  case unavailable

  /// The share of its aerodromes, and the number, a region may lose between cycles.
  private static let tolerableLossShare = 0.1
  private static let tolerableLoss = 2

  /**
   Chooses the cycle to use.

   - Parameters:
     - current: How many aerodromes the current cycle lists, or `nil` if it couldn't be loaded.
     - previous: The same for the previous cycle.
   */
  init(current: Int?, previous: Int?) {
    guard let previous, previous > 0 else {
      self = current == nil ? .unavailable : .current
      return
    }
    guard let current, current > 0 else {
      self = .previous
      return
    }
    let lost = previous - current
    let isTolerable =
      lost <= Self.tolerableLoss || Double(lost) <= Double(previous) * Self.tolerableLossShare
    self = isTolerable ? .current : .previous
  }
}
