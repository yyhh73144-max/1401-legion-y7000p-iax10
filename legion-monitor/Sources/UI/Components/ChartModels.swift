import SwiftUI

struct ChartSeriesPoint: Identifiable, Sendable {
    let id: Int
    let date: Date
    let value: Double
}

struct ChartSeries: Identifiable, Sendable {
    let id: String
    let label: String
    let color: Color
    let points: [ChartSeriesPoint]
    let showsArea: Bool

    init(id: String, label: String, color: Color, points: [ChartSeriesPoint], showsArea: Bool = true) {
        self.id = id
        self.label = label
        self.color = color
        self.points = points
        self.showsArea = showsArea
    }
}
