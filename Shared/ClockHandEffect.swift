import Foundation
import SwiftUI
import WidgetKit

/// Continuous rotation inside a widget, using the same private
/// `_ClockHandRotationEffect` modifier Apple's own Clock widget uses.
///
/// WidgetKit has no public continuous animation: a widget view is
/// archived once and the render server animates archivable modifiers.
/// `_ClockHandRotationEffect` is one of those (it was public in the
/// iOS 14-15.6 SDK interface, then removed from the interface while
/// staying exported by WidgetKit). The modifier type is looked up at
/// runtime by its mangled name and constructed through its Codable
/// form: `{period, timeZone, anchor, honorIdealizedDate}` where period
/// is seconds per full turn (43200 hour hand, 3600 minute, 60 second,
/// anything else = custom turn time). iOS 27 requires the
/// `honorIdealizedDate` key; false means "rotate by the real time".
///
/// Mechanism verified against the open-source ClockHandKit (MIT),
/// which builds the same effect at runtime for Xcode 26.1+; this is
/// an independent implementation of that mechanism.
///
/// If the type is missing or refuses to decode (future iOS), callers
/// get a static rotation by `fallbackAngle` instead, and the widget
/// provider falls back to per-minute timeline entries, so the clock
/// still tells the right time and the orbit ring still steps around.
enum ClockHand {
    enum Period {
        case hourHand
        case minuteHand
        case secondHand
        case custom(TimeInterval)

        var seconds: TimeInterval {
            switch self {
            case .hourHand: return 12 * 60 * 60
            case .minuteHand: return 60 * 60
            case .secondHand: return 60
            case .custom(let value): return value
            }
        }
    }

    /// Whether the private modifier can be constructed in this process.
    /// Checked by the widget provider (for the timeline fallback and
    /// diagnostics) and shown on the diagnostics page.
    static func effectAvailable() -> Bool {
        makeModifier(period: .secondHand, timeZone: .current, anchor: .center) != nil
    }

    private struct Payload: Encodable {
        var period: TimeInterval
        var timeZone: TimeZone
        var anchor: UnitPoint

        enum CodingKeys: String, CodingKey {
            case period, timeZone, anchor, honorIdealizedDate
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(period, forKey: .period)
            try container.encode(timeZone, forKey: .timeZone)
            try container.encode(false, forKey: .honorIdealizedDate)
            var anchorContainer = container.nestedUnkeyedContainer(forKey: .anchor)
            try anchorContainer.encode(Double(anchor.x))
            try anchorContainer.encode(Double(anchor.y))
        }
    }

    private static func makeModifier(period: Period, timeZone: TimeZone,
                                     anchor: UnitPoint) -> (any ViewModifier)? {
        guard let type = _typeByName("9WidgetKit24_ClockHandRotationEffectV"),
              let decodable = type as? any Decodable.Type,
              let json = try? JSONEncoder().encode(
                Payload(period: period.seconds, timeZone: timeZone, anchor: anchor)),
              let decoded = try? JSONDecoder().decode(decodable, from: json),
              let modifier = decoded as? any ViewModifier else {
            return nil
        }
        return modifier
    }

    private static func apply<V: View, M: ViewModifier>(_ view: V, _ modifier: M) -> some View {
        view.modifier(modifier)
    }

    /// Rotate `view` continuously. The view should be drawn pointing
    /// straight up (12 o'clock); the effect turns it to the current
    /// time. When `enabled` is false (in-app preview, where we drive
    /// the angle ourselves) or the private modifier is unavailable,
    /// the view is statically rotated by `fallbackAngle` degrees.
    static func rotating<V: View>(_ view: V, period: Period,
                                  fallbackAngle: Double,
                                  enabled: Bool = true,
                                  anchor: UnitPoint = .center) -> AnyView {
        if enabled,
           let modifier = makeModifier(period: period, timeZone: .current, anchor: anchor) {
            return AnyView(apply(view, modifier))
        }
        return AnyView(view.rotationEffect(.degrees(fallbackAngle), anchor: anchor))
    }
}

extension View {
    /// Clock-hand rotation with a static-angle fallback; see `ClockHand`.
    func clockHandRotating(period: ClockHand.Period, fallbackAngle: Double,
                           enabled: Bool = true) -> some View {
        ClockHand.rotating(self, period: period,
                           fallbackAngle: fallbackAngle, enabled: enabled)
    }
}
