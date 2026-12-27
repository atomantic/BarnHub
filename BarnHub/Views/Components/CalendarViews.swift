import SwiftUI

// MARK: - Shared helpers

private func isAllDay(_ date: Date) -> Bool {
    let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
    return (comps.hour ?? 0) == 0 && (comps.minute ?? 0) == 0 && (comps.second ?? 0) == 0
}

private func hourLabel(_ hour: Int) -> String {
    var comps = DateComponents()
    comps.hour = hour
    comps.minute = 0
    guard let date = Calendar.current.date(from: comps) else { return "\(hour)" }
    return date.formatted(.dateTime.hour().locale(.app))
}

private func eventYOffset(_ date: Date, hourHeight: CGFloat) -> CGFloat {
    let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
    return CGFloat(comps.hour ?? 0) * hourHeight + CGFloat(comps.minute ?? 0) / 60.0 * hourHeight
}

private func calendarDayLabel(_ date: Date, events: [ScheduleEvent], locale: Locale, isToday: Bool) -> String {
    var parts = [date.formatted(.dateTime.weekday(.wide).month(.wide).day().locale(locale))]
    if isToday {
        parts.append(appLocalized("Today", comment: "Identifies the current calendar date"))
    }
    if events.isEmpty {
        parts.append(appLocalized("No events", comment: "Calendar date without scheduled events"))
    } else {
        parts.append(appLocalized("\(events.count) events", comment: "Number of events on a calendar date"))
        let types = Set(events.map(\.type))
        parts.append(contentsOf: ScheduleEventType.allCases.filter { types.contains($0) }.map(\.label))
    }
    return parts.joined(separator: ", ")
}

private func scheduleEventLabel(
    _ event: ScheduleEvent, locale: Locale, includesDate: Bool = false, showsTime: Bool = true
) -> String {
    var parts = [event.type.label, event.title]
    if let subtitle = event.subtitle, !subtitle.isEmpty {
        parts.append(subtitle)
    }
    if includesDate {
        parts.append(event.date.formatted(.dateTime.weekday(.wide).month(.wide).day().locale(locale)))
    }
    if showsTime && !isAllDay(event.date) {
        parts.append(event.date.formatted(.dateTime.hour().minute().locale(locale)))
    }
    return parts.joined(separator: ", ")
}

private struct CalendarDayNumber: View {
    let date: Date
    let size: CGFloat
    let font: Font
    let isToday: Bool
    let isSelected: Bool

    var body: some View {
        Text(date, format: .dateTime.day())
            .font(font.weight(isToday ? .bold : .regular))
            .foregroundStyle(isToday ? Color.systemBackground : Color.primary)
            .frame(width: size, height: size)
            .background {
                Circle().fill(isToday ? Color.primary : .clear)
            }
            .overlay {
                if isSelected {
                    Circle().strokeBorder(isToday ? Color.systemBackground : Color.primary, lineWidth: 2)
                        .padding(isToday ? 2 : 0)
                }
            }
    }
}

private struct CalendarHourLines: View {
    let hourHeight: CGFloat
    let timeColWidth: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Rectangle()
                    .fill(Color.secondary.opacity(0.2))
                    .frame(height: 0.5)
                    .frame(maxWidth: .infinity)
                    .frame(height: hourHeight, alignment: .top)
                    .padding(.leading, timeColWidth)
                    .id(hour)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct CalendarHourLabels: View {
    let hourHeight: CGFloat
    let timeColWidth: CGFloat
    let font: Font

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text(hourLabel(hour))
                    .font(font)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.trailing, 4)
                    .frame(width: timeColWidth, height: hourHeight, alignment: .topTrailing)
            }
        }
        .background(Color.barnOffWhite)
    }
}

private struct CalendarEventSurface: View {
    let type: ScheduleEventType

    var body: some View {
        // The opaque card determines text contrast. The category tint is confined to the stripe.
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.barnCardBackground)
            .overlay(alignment: .leading) {
                Rectangle().fill(type.color).frame(width: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
    }
}

// MARK: - Shared Event Row

struct ScheduleEventRow: View {
    let event: ScheduleEvent
    let onTap: () -> Void
    var showTime: Bool = true
    var verticalPadding: CGFloat = 8

    @Environment(\.locale) private var locale

    var body: some View {
        Button { onTap() } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(event.type.color)
                    .frame(width: 4, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    if let sub = event.subtitle {
                        Text(sub).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if showTime && !isAllDay(event.date) {
                        Text(event.date, format: .dateTime.hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: event.type.icon)
                        .font(.caption)
                        .foregroundStyle(event.type.color)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, verticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: scheduleEventLabel(event, locale: locale, showsTime: showTime)))
    }
}

// MARK: - Calendar Month View

struct CalendarMonthView: View {
    let eventsByDay: [Date: [ScheduleEvent]]
    let monthStart: Date
    let selectedDate: Date
    let onDateSelected: (Date) -> Void
    let onEventTapped: (ScheduleEvent) -> Void
    var showEventsList: Bool = true

    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .subheadline) private var daySize: CGFloat = 28
    @ScaledMetric(relativeTo: .subheadline) private var dayRowHeight: CGFloat = 52

    /// Weeks start on the locale's first weekday (Monday in most of Europe).
    private var cal: Calendar { .weeks(startingAsIn: locale) }

    private func dayLabels(_ calendar: Calendar) -> [String] {
        var c = Calendar(identifier: .gregorian)
        c.locale = locale
        return calendar.weekdaySymbolsStartingOnFirstWeekday(c.shortWeekdaySymbols)
    }

    private func monthWeeks(_ calendar: Calendar) -> [[Date?]] {
        guard let range = calendar.range(of: .day, in: .month, for: monthStart) else { return [] }
        var weeks: [[Date?]] = []
        var week: [Date?] = Array(repeating: nil, count: calendar.leadingBlankDays(forMonthStartingOn: monthStart))
        for day in range {
            guard let date = calendar.date(byAdding: .day, value: day - 1, to: monthStart) else { continue }
            week.append(date)
            if week.count == 7 { weeks.append(week); week = [] }
        }
        if !week.isEmpty {
            while week.count < 7 { week.append(nil) }
            weeks.append(week)
        }
        return weeks
    }

    var body: some View {
        // Built once per render, not once per day cell.
        let calendar = cal
        let today = calendar.startOfDay(for: .now)
        let selectedDay = calendar.startOfDay(for: selectedDate)
        let labels = dayLabels(calendar)

        return ScrollView {
            VStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    monthGrid(calendar: calendar, today: today, selectedDay: selectedDay, labels: labels)
                        .frame(minWidth: 7 * (daySize + 4))
                    ScrollView(.horizontal) {
                        monthGrid(calendar: calendar, today: today, selectedDay: selectedDay, labels: labels)
                            .frame(minWidth: 7 * (daySize + 4))
                    }
                }
                if showEventsList {
                    Divider()
                    selectedDayList(selectedDay)
                }
            }
        }
    }

    private func monthGrid(calendar: Calendar, today: Date, selectedDay: Date, labels: [String]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(labels[i])
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .accessibilityHidden(true)

            Divider()

            ForEach(Array(monthWeeks(calendar).enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                        if let day {
                            monthDayCell(day, calendar: calendar, today: today, selectedDay: selectedDay)
                        } else {
                            Color.clear.frame(minWidth: 0, maxWidth: .infinity).frame(minHeight: dayRowHeight)
                                .accessibilityHidden(true)
                        }
                    }
                }
                Divider().opacity(0.3)
            }
        }
    }

    private func monthDayCell(_ date: Date, calendar: Calendar, today: Date, selectedDay: Date) -> some View {
        let day = calendar.startOfDay(for: date)
        let isToday = day == today
        let isSelected = day == selectedDay
        let dayEvents = eventsByDay[day] ?? []
        let types = Set(dayEvents.map(\.type))

        return Button { onDateSelected(date) } label: {
            VStack(spacing: 3) {
                CalendarDayNumber(date: date, size: daySize, font: .subheadline,
                                  isToday: isToday, isSelected: isSelected)
                HStack(spacing: 2) {
                    ForEach(ScheduleEventType.allCases.filter { types.contains($0) }.prefix(3), id: \.self) { type in
                        Image(systemName: type.icon)
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(type.color)
                            .frame(width: 9, height: 9)
                    }
                }
                .frame(height: 9)
                .accessibilityHidden(true)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: dayRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: calendarDayLabel(date, events: dayEvents, locale: locale, isToday: isToday)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectedDayList(_ day: Date) -> some View {
        // `ScheduleEventIndex` already sorts each day by time.
        let dayEvents = eventsByDay[day] ?? []

        return VStack(alignment: .leading, spacing: 0) {
            Text(selectedDate, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 6)

            if dayEvents.isEmpty {
                Text("No events")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ForEach(dayEvents) { event in
                    ScheduleEventRow(event: event, onTap: { onEventTapped(event) })
                    Divider().padding(.leading, 30)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Calendar Week View

struct CalendarWeekView: View {
    let eventsByDay: [Date: [ScheduleEvent]]
    let weekStart: Date
    let selectedDate: Date
    let onDateSelected: (Date) -> Void
    let onEventTapped: (ScheduleEvent) -> Void

    private let cal = Calendar.current
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var timeColumnOffset: CGFloat = 0
    @ScaledMetric(relativeTo: .caption2) private var hourHeight: CGFloat = 64
    @ScaledMetric(relativeTo: .caption2) private var timeColWidth: CGFloat = 48
    @ScaledMetric(relativeTo: .caption) private var daySize: CGFloat = 24
    @ScaledMetric(relativeTo: .caption2) private var accessibleDayWidth: CGFloat = 56
    // Keep the unavoidably enlarged hit region for very short events below 23 minutes.
    @ScaledMetric(relativeTo: .caption2) private var minimumEventHeight: CGFloat = 24

    private var weekDays: [Date] {
        (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
    }

    var body: some View {
        let allDayEvents = weekDays.map { day in
            (eventsByDay[cal.startOfDay(for: day)] ?? []).filter { isAllDay($0.date) }
        }
        GeometryReader { geo in
            let minimumDayWidth = dynamicTypeSize.isAccessibilitySize ? accessibleDayWidth : daySize + 4
            let minimumWidth = timeColWidth + 7 * minimumDayWidth
            let maxAllDayHeight = geo.size.height / 3
            if geo.size.width < minimumWidth {
                ScrollView(.horizontal) {
                    weekCalendar(
                        width: minimumWidth,
                        timeColumnOffset: timeColumnOffset,
                        allDayEvents: allDayEvents,
                        maxAllDayHeight: maxAllDayHeight
                    )
                    .frame(width: minimumWidth)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        -proxy.frame(in: .named("weekHorizontalScroll")).minX
                    } action: { offset in
                        timeColumnOffset = offset
                    }
                }
                .coordinateSpace(name: "weekHorizontalScroll")
            } else {
                weekCalendar(
                    width: geo.size.width,
                    timeColumnOffset: 0,
                    allDayEvents: allDayEvents,
                    maxAllDayHeight: maxAllDayHeight
                )
            }
        }
    }

    private func weekCalendar(
        width: CGFloat,
        timeColumnOffset: CGFloat,
        allDayEvents: [[ScheduleEvent]],
        maxAllDayHeight: CGFloat
    ) -> some View {
        let dayWidth = max(0, (width - timeColWidth) / 7)
        return VStack(spacing: 0) {
            weekDayHeaders(dayWidth: dayWidth)
                .overlay(alignment: .leading) {
                    Color.barnOffWhite
                        .frame(width: timeColWidth)
                        .offset(x: timeColumnOffset)
                        .accessibilityHidden(true)
                }
            Divider()
            if allDayEvents.contains(where: { !$0.isEmpty }) {
                ViewThatFits(in: .vertical) {
                    allDayStrip(allDayEvents, dayWidth: dayWidth, timeColumnOffset: timeColumnOffset)
                    ScrollView {
                        allDayStrip(allDayEvents, dayWidth: dayWidth, timeColumnOffset: timeColumnOffset)
                    }
                    .scrollIndicators(.hidden)
                }
                .frame(maxHeight: maxAllDayHeight)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    weekTimeGrid(width: width, dayWidth: dayWidth, timeColumnOffset: timeColumnOffset)
                }
                .onAppear {
                    DispatchQueue.main.async {
                        let hour = max(0, cal.component(.hour, from: .now) - 1)
                        proxy.scrollTo(hour, anchor: .top)
                    }
                }
            }
        }
    }

    private func allDayStrip(
        _ eventsByColumn: [[ScheduleEvent]],
        dayWidth: CGFloat,
        timeColumnOffset: CGFloat
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: timeColWidth).accessibilityHidden(true)
            ForEach(eventsByColumn.indices, id: \.self) { column in
                VStack(spacing: 2) {
                    ForEach(eventsByColumn[column]) { event in
                        Button { onEventTapped(event) } label: {
                            Text(event.title)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.calendarEventText)
                                .lineLimit(1)
                                .padding(.leading, 5)
                                .padding(.trailing, 4)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background { CalendarEventSurface(type: event.type) }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: scheduleEventLabel(event, locale: locale, includesDate: true, showsTime: false)))
                    }
                }
                .padding(.horizontal, 2)
                .frame(width: dayWidth)
            }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .topLeading) {
            Text("All-day")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.trailing, 4)
                .padding(.vertical, 4)
                .frame(width: timeColWidth, alignment: .trailing)
                .frame(maxHeight: .infinity, alignment: .topTrailing)
                .background(Color.barnOffWhite)
                .offset(x: timeColumnOffset)
        }
    }
    private func weekDayHeaders(dayWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: timeColWidth).accessibilityHidden(true)
            ForEach(weekDays, id: \.self) { day in
                let isToday = cal.isDateInToday(day)
                let isSelected = cal.isDate(day, inSameDayAs: selectedDate)
                let events = eventsByDay[cal.startOfDay(for: day)] ?? []
                Button { onDateSelected(day) } label: {
                    VStack(spacing: 2) {
                        Text(day, format: .dateTime.weekday(.short))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        CalendarDayNumber(date: day, size: daySize, font: .caption,
                                          isToday: isToday, isSelected: isSelected)
                    }
                    .frame(width: dayWidth)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: calendarDayLabel(day, events: events, locale: locale, isToday: isToday)))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func weekTimeGrid(width: CGFloat, dayWidth: CGFloat, timeColumnOffset: CGFloat) -> some View {
        let totalHeight = CGFloat(24) * hourHeight

        return ZStack(alignment: .topLeading) {
            CalendarHourLines(hourHeight: hourHeight, timeColWidth: timeColWidth)
            // Column separators
            ForEach(0..<8, id: \.self) { idx in
                Rectangle()
                    .fill(Color.secondary.opacity(0.1))
                    .frame(width: 0.5, height: totalHeight)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                    .offset(x: timeColWidth + CGFloat(idx) * dayWidth)
            }
            // Events
            ForEach(Array(weekDays.enumerated()), id: \.offset) { idx, day in
                let timedEvents = (eventsByDay[cal.startOfDay(for: day)] ?? []).filter { !isAllDay($0.date) }
                ForEach(timedEvents) { event in
                    weekEventChip(
                        event: event,
                        xOffset: timeColWidth + CGFloat(idx) * dayWidth + 2,
                        width: max(0, dayWidth - 4)
                    )
                }
            }
            // Current time indicator
            if let todayIdx = weekDays.firstIndex(where: { cal.isDateInToday($0) }) {
                let y = eventYOffset(.now, hourHeight: hourHeight)
                HStack(spacing: 0) {
                    Circle().fill(.red).frame(width: 7, height: 7)
                    Rectangle().fill(.red).frame(width: dayWidth, height: 1.5)
                }
                .offset(x: timeColWidth + CGFloat(todayIdx) * dayWidth - 3, y: y)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
            CalendarHourLabels(hourHeight: hourHeight, timeColWidth: timeColWidth, font: .caption2)
                .offset(x: timeColumnOffset)
        }
        .frame(width: width, height: totalHeight)
    }

    private func weekEventChip(event: ScheduleEvent, xOffset: CGFloat, width: CGFloat) -> some View {
        let height = max(minimumEventHeight, CGFloat(event.durationMinutes) / 60 * hourHeight)
        return Button { onEventTapped(event) } label: {
            Text(event.title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color.calendarEventText)
                .lineLimit(height >= 2 * minimumEventHeight ? 2 : 1)
                .padding(.leading, 5)
                .padding(.trailing, 2)
                .padding(.vertical, 2)
                .frame(width: width, height: height, alignment: .topLeading)
                .background { CalendarEventSurface(type: event.type) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: scheduleEventLabel(event, locale: locale, includesDate: true)))
        .offset(x: xOffset, y: eventYOffset(event.date, hourHeight: hourHeight))
    }
}

// MARK: - Calendar Day View

struct CalendarDayView: View {
    let events: [ScheduleEvent]
    let date: Date
    let onEventTapped: (ScheduleEvent) -> Void

    private let cal = Calendar.current
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .subheadline) private var hourHeight: CGFloat = 60
    @ScaledMetric(relativeTo: .caption) private var timeColWidth: CGFloat = 56
    @ScaledMetric(relativeTo: .subheadline) private var minimumEventHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .subheadline) private var subtitleEventHeight: CGFloat = 48

    private var timedEvents: [ScheduleEvent] { events.filter { !isAllDay($0.date) } }
    private var allDayEvents: [ScheduleEvent] { events.filter { isAllDay($0.date) } }

    var body: some View {
        VStack(spacing: 0) {
            if !allDayEvents.isEmpty {
                allDayStrip
                Divider()
            }
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        dayTimeGrid(width: geo.size.width)
                    }
                    .onAppear {
                        DispatchQueue.main.async {
                            let hour = max(0, cal.component(.hour, from: .now) - 1)
                            proxy.scrollTo(hour, anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private var allDayStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("All-day")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .frame(minWidth: timeColWidth, alignment: .trailing)
                ForEach(allDayEvents) { event in
                    Button { onEventTapped(event) } label: {
                        Label(event.title, systemImage: event.type.icon)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.calendarEventText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background { CalendarEventSurface(type: event.type) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: scheduleEventLabel(event, locale: locale)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func dayTimeGrid(width: CGFloat) -> some View {
        let contentWidth = width - timeColWidth
        let totalHeight = CGFloat(24) * hourHeight

        return ZStack(alignment: .topLeading) {
            CalendarHourLines(hourHeight: hourHeight, timeColWidth: timeColWidth)
            CalendarHourLabels(hourHeight: hourHeight, timeColWidth: timeColWidth, font: .caption)
            // Events
            ForEach(timedEvents) { event in
                dayEventBlock(event: event, contentWidth: contentWidth)
            }
            // Current time indicator
            if cal.isDateInToday(date) {
                let y = eventYOffset(.now, hourHeight: hourHeight)
                HStack(spacing: 0) {
                    Circle().fill(.red).frame(width: 10, height: 10)
                    Rectangle().fill(.red).frame(width: contentWidth, height: 2)
                }
                .offset(x: timeColWidth - 5, y: y - 1)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: totalHeight)
    }

    private func dayEventBlock(event: ScheduleEvent, contentWidth: CGFloat) -> some View {
        let height = max(minimumEventHeight, CGFloat(event.durationMinutes) / 60 * hourHeight)
        return Button { onEventTapped(event) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let subtitle = event.subtitle, height >= subtitleEventHeight {
                    Text(subtitle).font(.caption).lineLimit(1)
                }
            }
            .foregroundStyle(Color.calendarEventText)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .frame(width: contentWidth - 4, height: height, alignment: .topLeading)
            .background { CalendarEventSurface(type: event.type) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: scheduleEventLabel(event, locale: locale)))
        .offset(x: timeColWidth + 2, y: eventYOffset(event.date, hourHeight: hourHeight))
    }
}

private extension Color {
    static let calendarEventText = Color(light: .black, dark: .white)
}
