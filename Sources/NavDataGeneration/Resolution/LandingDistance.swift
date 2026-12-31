/// The landing distance a runway end offers.
enum LandingDistance {

  /**
   The declared landing distance, or, where none is declared, the runway beyond a displaced
   threshold.

   A landing can't use the pavement before a displaced threshold, so the full runway length
   would overstate what is available.
   - Returns: The distance in meters, or `nil` where the whole runway is available and no
     distance is declared.
   */
  static func available(declared: Double?, length: Double?, displacedThreshold: Double?)
    -> Double?
  {
    if let declared { return declared }
    guard let length, let displacedThreshold, displacedThreshold > 0, displacedThreshold < length
    else { return nil }
    return length - displacedThreshold
  }
}
