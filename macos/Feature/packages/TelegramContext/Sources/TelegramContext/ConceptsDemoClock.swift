import Foundation

/// Concept videos (`TG_CONCEPT_PREDICTED_REPLY=1`): the chat shows 9:41 at launch time.
/// Message timestamps stay real (so sending needs no re-timing); only the displayed time is shifted by `shift`.
public enum ConceptsDemoClock {
    public static let isEnabled = ProcessInfo.processInfo.environment["TG_CONCEPT_PREDICTED_REPLY"] == "1"

    /// Seconds from 9:41 today to the launch minute; 0 outside the concept.
    public static let shift: TimeInterval = {
        guard isEnabled, let start = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date()) else { return 0 }
        return floor(Date().timeIntervalSince1970 / 60) * 60 - start.timeIntervalSince1970
    }()

    /// Real timestamp that is displayed as `hour:minute` today.
    public static func timestamp(hour: Int, minute: Int) -> Int32 {
        let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        return Int32(date.timeIntervalSince1970 + shift)
    }
}
