import SwiftUI
import Charts

struct ChartDataPoint: Identifiable {
    let id = UUID()
    var label: String
    var value: Double
    var time: Date
}

/// One Netdata row: every series' value at a single timestamp.
struct ChartSample {
    var time: Date
    var values: [(label: String, value: Double)]
}

struct ChartView: View {
    var data: ServerData
    var valueScale = 1.0

    @Environment(\.redactionReasons) private var redactionReasons
    /// Where the finger or pointer is; snapped to a real sample before display. Kept as a time rather
    /// than an index so a refresh that shifts the rows keeps the readout on the same moment.
    @State private var rawSelectedTime: Date?

    var body: some View {
        let samples = prepareSamples(serverData: data)
        let isPlaceholder = redactionReasons.contains(.placeholder)
        let selected = isPlaceholder ? nil : rawSelectedTime.flatMap { Self.nearestSample(in: samples, to: $0) }

        if samples.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("Waiting for chart data")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 140)
        } else {
            let series = Array(data.labels.dropFirst())
            let chartData = samples.flatMap { sample in
                sample.values.map { ChartDataPoint(label: $0.label, value: $0.value, time: sample.time) }
            }

            Chart {
                ForEach(chartData) { dataPoint in
                    LineMark(
                        x: .value("Time", dataPoint.time),
                        y: .value(dataPoint.label, dataPoint.value)
                    )
                    .foregroundStyle(by: .value("Series", dataPoint.label))
                    .lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    // Monotone stays smooth without overshooting the real values between points.
                    .interpolationMethod(.monotone)
                }

                if let selected {
                    ForEach(selected.values, id: \.label) { entry in
                        PointMark(
                            x: .value("Time", selected.time),
                            y: .value(entry.label, entry.value)
                        )
                        .foregroundStyle(by: .value("Series", entry.label))
                        .symbolSize(36)
                    }

                    // After the points, so its callout draws over them. The callout sits beside the line,
                    // on the side with more room, so it doesn't hide the values being read.
                    let isLeftHalf = selected.time < Self.midpoint(of: samples)
                    RuleMark(x: .value("Selected", selected.time))
                        .foregroundStyle(Color.primary.opacity(0.35))
                        .lineStyle(.init(lineWidth: 1))
                        .annotation(position: isLeftHalf ? .trailing : .leading,
                                    alignment: .top,
                                    spacing: 6,
                                    overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                            ChartSelectionCallout(sample: selected,
                                                  series: series,
                                                  showsSeconds: Self.sampleSpacing(samples) < 60)
                        }
                }
            }
            // Explicit colours so the callout's dots can match the lines.
            .chartForegroundStyleScale(domain: series, range: series.indices.map(Self.seriesColor))
            // Not chartXSelection, chartGesture or a SwiftUI drag: each claims touches on the chart, so a
            // tap never reaches the pinned card around it and a swipe starting on a chart doesn't scroll.
            // UIKit's long press defers to the scroll view and lets quick taps fall through.
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .gesture(ScrubGesture { location in
                            if let location {
                                select(at: location, proxy: proxy, geometry: geometry)
                            } else {
                                rawSelectedTime = nil
                            }
                        })
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                select(at: location, proxy: proxy, geometry: geometry)
                            case .ended:
                                rawSelectedTime = nil
                            }
                        }
                }
            }
            .sensoryFeedback(trigger: selected?.time) { _, new in new == nil ? nil : .selection }
            .chartLegend(position: .bottom, alignment: .leading, spacing: 8)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel()
                }
            }
            .chartPlotStyle { plotArea in
                plotArea
                    .background(.quaternary.opacity(0.35))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .padding(.top, 8)
            // Redaction greys out text but not chart marks, so the lines need muting by hand while a
            // placeholder; otherwise the previous range's data still reads as current.
            .saturation(isPlaceholder ? 0 : 1)
            .opacity(isPlaceholder ? 0.35 : 1)
            .animation(.easeInOut(duration: 0.2), value: isPlaceholder)
            .allowsHitTesting(!isPlaceholder)
        }
    }

    private func select(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let plotFrame = proxy.plotFrame else { return }
        let x = location.x - geometry[plotFrame].origin.x
        rawSelectedTime = proxy.value(atX: x, as: Date.self)
    }

    static func seriesColor(_ index: Int) -> Color {
        dimensionPalette[index % dimensionPalette.count]
    }

    func prepareSamples(serverData: ServerData) -> [ChartSample] {
        guard serverData.labels.count > 1 else { return [] }

        // Netdata sends the newest row first. Reverse the rows, not the flattened points, so time runs
        // forwards while series keep Netdata's label order; Swift Charts orders the legend by first
        // appearance, which then matches the "Now" values.
        return serverData.data.reversed().compactMap { dataRow in
            guard dataRow.count >= serverData.labels.count, let time = dataRow[0] else { return nil }
            let values = (1..<serverData.labels.count).compactMap { labelIndex in
                dataRow[labelIndex].map { (label: serverData.labels[labelIndex], value: $0 * valueScale) }
            }
            return values.isEmpty ? nil : ChartSample(time: Date(timeIntervalSince1970: time), values: values)
        }
    }

    /// Samples are sorted by time, so a binary search finds the neighbours of the touched time.
    static func nearestSample(in samples: [ChartSample], to time: Date) -> ChartSample? {
        guard !samples.isEmpty else { return nil }
        var low = 0
        var high = samples.count - 1
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].time < time { low = mid + 1 } else { high = mid }
        }
        if low > 0, abs(samples[low - 1].time.timeIntervalSince(time)) < abs(samples[low].time.timeIntervalSince(time)) {
            return samples[low - 1]
        }
        return samples[low]
    }

    static func midpoint(of samples: [ChartSample]) -> Date {
        guard let first = samples.first?.time, let last = samples.last?.time else { return .distantPast }
        return first.addingTimeInterval(last.timeIntervalSince(first) / 2)
    }

    static func sampleSpacing(_ samples: [ChartSample]) -> TimeInterval {
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return .infinity }
        return last.time.timeIntervalSince(first.time) / Double(samples.count - 1)
    }
}

/// Reports the touch location while held, then nil once lifted or cancelled (e.g. by a scroll).
private struct ScrubGesture: UIGestureRecognizerRepresentable {
    var onChange: (CGPoint?) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.25
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChange(context.converter.localLocation)
        default:
            onChange(nil)
        }
    }
}

private struct ChartSelectionCallout: View {
    let sample: ChartSample
    let series: [String]
    let showsSeconds: Bool

    private let maxRows = 6

    var body: some View {
        // Past a handful of series (per-core CPU, many disks) list the largest so the callout stays small.
        let rows = sample.values.count > maxRows
            ? Array(sample.values.sorted { abs($0.value) > abs($1.value) }.prefix(maxRows))
            : sample.values

        VStack(alignment: .leading, spacing: 3) {
            Text(sample.time, format: showsSeconds ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(rows, id: \.label) { entry in
                HStack(spacing: 6) {
                    Circle()
                        .fill(ChartView.seriesColor(series.firstIndex(of: entry.label) ?? 0))
                        .frame(width: 6, height: 6)
                    Text(entry.label)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(MetricFormat.number(entry.value))
                        .monospacedDigit()
                }
                .font(.caption2)
            }

            if sample.values.count > rows.count {
                Text("+\(sample.values.count - rows.count) more")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(8)
        .frame(minWidth: 110, maxWidth: 180)
        // Solid rather than a material: a material inside the plot smears the lines behind it into the text.
        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.quaternary))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .accessibilityElement(children: .combine)
    }
}

struct ChartView_Previews: PreviewProvider {
    static var previews: some View {
        ChartView(data: .empty)
    }
}

extension Double {

    /// Converts a Double into string representation
    /// ```
    /// Convert 1.2345 to "1.23"
    /// ```
    func asNumberString() -> String {
        return String(format: "%.2f", self)
    }

    /// Converts a Double into string representation with percent symbol
    /// ```
    /// Convert 1.2345 to "1.23%"
    /// ```
    func asPercentString() -> String {
        return asNumberString() + "%"
    }

}
