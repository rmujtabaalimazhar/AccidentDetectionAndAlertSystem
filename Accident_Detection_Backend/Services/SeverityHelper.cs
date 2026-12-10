using System;

namespace Accident_Detection_Backend.Services
{
    /// <summary>
    /// Helper to evaluate accident and occupant injury severity levels.
    /// Determines whether an incident qualifies as Normal or Low severity,
    /// in which case alerts must NOT be dispatched to family guardians or rescue units.
    /// </summary>
    public static class SeverityHelper
    {
        /// <summary>
        /// Determines if the provided severity string represents a Normal or Low severity incident
        /// (e.g. AIS 0 / None, AIS 1 / Minor, Safe, Normal, Low), which should NOT trigger emergency alerts to guardians and rescue teams.
        /// Returns false for Moderate, Severe, Serious, Critical, Fatal, High, Medium, or AIS 2+.
        /// </summary>
        public static bool IsNormalOrLowSeverity(string? severity)
        {
            if (string.IsNullOrWhiteSpace(severity))
                return true;

            string lower = severity.Trim().ToLowerInvariant();

            // High priority / dangerous injury indicators: Moderate, Severe, Critical, Fatal, High, Medium, AIS 2+
            if (lower.Contains("critical") ||
                lower.Contains("fatal") ||
                lower.Contains("severe") ||
                lower.Contains("serious") ||
                lower.Contains("high") ||
                lower.Contains("moderate") ||
                lower.Contains("medium") ||
                lower.Contains("ais 2") ||
                lower.Contains("ais 3") ||
                lower.Contains("ais 4") ||
                lower.Contains("ais 5") ||
                lower.Contains("ais 6"))
            {
                return false;
            }

            // Normal or low indicators: AIS 0, AIS 1, Normal, Low, Minor, Safe, None
            if (lower.Contains("normal") ||
                lower.Contains("low") ||
                lower.Contains("minor") ||
                lower.Contains("none") ||
                lower.Contains("safe") ||
                lower.Contains("ais 0") ||
                lower.Contains("ais 1"))
            {
                return true;
            }

            return false;
        }

        /// <summary>
        /// Determines whether an emergency alert should be dispatched to guardians and rescue units.
        /// An alert is sent ONLY if the occupant injury or vehicle impact exceeds normal/low severity (i.e. Moderate, Severe, or Critical).
        /// </summary>
        public static bool ShouldSendAlert(string? passengerSeverity, string? driverSeverity = null)
        {
            bool passengerIsNormalOrLow = IsNormalOrLowSeverity(passengerSeverity);
            bool driverIsNormalOrLow = string.IsNullOrWhiteSpace(driverSeverity) || IsNormalOrLowSeverity(driverSeverity);

            // If BOTH passenger and driver are normal or low severity, do NOT send alert
            return !(passengerIsNormalOrLow && driverIsNormalOrLow);
        }

        /// <summary>
        /// Resolves the overall AIS rank (0 to 6) from an AIS level string.
        /// </summary>
        public static int GetAisRank(string? ais)
        {
            if (string.IsNullOrWhiteSpace(ais)) return 0;
            if (ais.Contains("5") || ais.Contains("6")) return 5;
            if (ais.Contains("3") || ais.Contains("4")) return 3;
            if (ais.Contains("2")) return 2;
            if (ais.Contains("1")) return 1;
            return 0;
        }
    }
}
