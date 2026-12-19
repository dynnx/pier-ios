import SwiftUI

/// Calendar pane: what followed shows and the picked feeds have from two weeks back to two months ahead, as a list
/// or a month.
struct LibraryCalendarView: View {
    @State private var selectedDay: Date?
    @State private var didInitialScroll = false
    @SceneStorage("library.calendar.media") private var media = CalendarMedia.all
    @AppStorage("library.calendar.month") private var asMonth = false

    /// The day Studio is on; its week or month is what shows.
    @State private var anchor = Calendar.current.startOfDay(for: Date())

    private var model: CalendarModel { .shared }

    var body: some View {
        if Studio.library { studio } else { classic }
    }

    // MARK: Studio

    private var studio: some View {
        let followed = LibraryStore.shared.followedSeries
        let days = model.shown(media)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    studioControls.padding(.top, 6)
                    if days.isEmpty { standIn(followed) } else if asMonth {
                        StudioMonth(days: days, anchor: $anchor)
                    } else {
                        StudioWeek(days: days, anchor: $anchor)
                    }
                }
                .padding(.bottom, 28)
            }
            .libraryScroll()
            // Before the inset, or the strip of days gets a pull to refresh of its own.
            .refreshable { await load(force: true) }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !days.isEmpty {
                    StudioCalendarBar(days: days, asMonth: asMonth, anchor: $anchor) { day in
                        withAnimation(.studioPage) { proxy.scrollTo(day, anchor: .top) }
                    }
                    .libraryPinned()
                }
            }
            .task(id: CalendarModel.followKey(followed)) { await load() }
            .task(id: model.feeds) { await model.loadFeeds() }
        }
    }

    private var studioControls: some View {
        HStack(spacing: 8) {
            StudioSegments(options: [(false, "Week"), (true, "Month")], selection: $asMonth).accessibilityLabel("View")
            Spacer(minLength: 0)
            Menu {
                Picker("Show", selection: $media) {
                    ForEach(CalendarMedia.allCases.filter { $0 != .anime || !ParentalStore.shared.hidesAnime }) { Text($0.title).tag($0) }
                }
            } label: { StudioMenuLabel(title: media.title, isActive: media != .all) }
                .accessibilityLabel("Show \(media.title)")
            Menu { feedOptions } label: { StudioIcon(symbol: "line.3.horizontal.decrease", size: 36, isOn: !model.feeds.isEmpty) }
                .accessibilityLabel("Calendars to show")
        }
        .padding(.leading, Spacing.page).padding(.trailing, Spacing.page - 4)
    }

    @ViewBuilder private var feedOptions: some View {
        @Bindable var model = CalendarModel.shared
        Section {
            ForEach(model.availableFeeds) { feed in
                Toggle(feed.title, isOn: Binding(get: { model.feeds.contains(feed) },
                                                 set: { _ in model.feeds.toggle(feed) }))
            }
        } header: {
            Studio.on ? AnyView(Text("Also show")) : AnyView(SettingsHeader("Also show"))
        }
        .toggleStyle(.automatic)
        Toggle("Weeks start on Monday", isOn: $model.weekStartsMonday).toggleStyle(.automatic)
    }

    /// What shows instead of the days: loading, failed, or nothing to show.
    @ViewBuilder private func standIn(_ followed: [LibraryEntry]) -> some View {
        if model.state == .loading || model.state == .idle || !model.loadingFeeds.isEmpty {
            CalendarSkeleton()
        } else if model.state == .failed {
            EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load the calendar",
                           message: "Air dates come from your addons. Check your connection and try again.",
                           actionTitle: "Try again") { Task { await load(force: true) } }
                .frame(minHeight: 460)
        } else if followed.isEmpty, model.feeds.isEmpty {
            EmptyStateView(symbol: "calendar", title: "Follow some shows to see what's coming",
                           message: "Shows you save or start appear here with their air dates. You can also pick more calendars above.")
                .frame(minHeight: 460)
        } else {
            EmptyStateView(symbol: "calendar.badge.clock", title: "Nothing scheduled",
                           message: media == .all ? "Nothing here aired in the last two weeks or has a date in the next two months."
                               : "No \(media.title.lowercased()) in the last two weeks or the next two months.")
                .frame(minHeight: 460)
        }
    }

    // MARK: Classic

    private var classic: some View {
        let followed = LibraryStore.shared.followedSeries
        let days = model.shown(media)
        let focus = days.first { $0.date >= Calendar.current.startOfDay(for: Date()) }?.date ?? days.last?.date
        return ScrollViewReader { proxy in
            ScrollView {
                if !days.isEmpty {
                    if asMonth {
                        CalendarMonthView(days: days, startsMonday: model.weekStartsMonday)
                    } else {
                        CalendarWeekAhead(days: days)
                        dayList(days)
                    }
                } else { standIn(followed) }
            }
            // Before the inset, or the strip of days gets a pull to refresh of its own.
            .refreshable { await load(force: true) }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 4) {
                    controls
                    if !days.isEmpty, !asMonth {
                        CalendarWeekStrip(days: days, selected: selectedDay ?? focus) { day in
                            selectedDay = day
                            withAnimation(.harbor(0.35)) { proxy.scrollTo(day, anchor: .top) }
                        }
                    }
                }
                .background(Color.canvas)
            }
            .task(id: CalendarModel.followKey(followed)) { await load() }
            .task(id: model.feeds) { await model.loadFeeds() }
            .onChange(of: days.first?.date, initial: true) {
                // Open on today (or the next day with something) instead of two weeks in the past.
                guard !didInitialScroll, !asMonth, let focus else { return }
                didInitialScroll = true
                selectedDay = focus
                // Today's first days are already listed under "This week", so stay at the top then.
                guard !CalendarWeekAhead.hasAny(days) else { return }
                Task { @MainActor in proxy.scrollTo(focus, anchor: .top) }
            }
        }
    }

    private func load(force: Bool = false) async {
        async let shows: Void = model.load(force: force)
        async let feeds: Void = model.loadFeeds(force: force)
        _ = await (shows, feeds)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CalendarMedia.allCases.filter { $0 != .anime || !ParentalStore.shared.hidesAnime }) { m in
                        Chip(title: m.title, isSelected: m == media) { media = m }
                    }
                }
                .padding(.leading, Spacing.page)
            }
            Button {
                Haptics.select()
                withAnimation(.harbor()) { asMonth.toggle() }
            } label: { Image(systemName: asMonth ? "list.bullet" : "calendar").frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel(asMonth ? "Show as a list" : "Show as a month")
            Menu { feedOptions } label: {
                Image(systemName: model.feeds.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Calendars to show")
            .padding(.trailing, Spacing.page - 10)
        }
        .font(.system(size: 18, weight: .medium)).foregroundStyle(Color.inkMuted)
    }

    private func dayList(_ days: [CalendarModel.Day]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            ForEach(days) { day in
                Section {
                    ForEach(day.episodes) { episode in
                        CalendarRow(episode: episode)
                        if episode.id != day.episodes.last?.id {
                            Rectangle().fill(Color.edgeSoft).frame(height: 1)
                                .padding(.leading, Spacing.page + 64)
                        }
                    }
                } header: {
                    CalendarDayHeader(date: day.date, count: day.episodes.count)
                        .id(day.date)
                }
            }
        }
        .padding(.bottom, 28)
    }
}

// MARK: - Studio agenda

/// The weeks and months of the calendar, and how far it reaches.
@MainActor
private enum CalendarSpan {
    static var calendar: Calendar {
        var c = Calendar.current
        c.firstWeekday = CalendarModel.shared.weekStartsMonday ? 2 : 1
        return c
    }
    static var today: Date { calendar.startOfDay(for: Date()) }

    static func interval(_ day: Date, month: Bool) -> DateInterval {
        calendar.dateInterval(of: month ? .month : .weekOfYear, for: day) ?? DateInterval(start: day, duration: 0)
    }

    /// The seven days of a week.
    static func week(of day: Date) -> [Date] {
        let start = interval(day, month: false).start
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// Where one step back or forward lands: today when it is in there, else the first day. Nil past the ends.
    static func moved(_ day: Date, by steps: Int, month: Bool) -> Date? {
        guard let next = calendar.date(byAdding: month ? .month : .weekOfYear, value: steps, to: day) else { return nil }
        let span = interval(next, month: month)
        guard span.end > (calendar.date(byAdding: .day, value: -CalendarModel.daysBack, to: today) ?? today),
              span.start <= (calendar.date(byAdding: .day, value: CalendarModel.daysAhead, to: today) ?? today) else { return nil }
        return span.start <= today && today < span.end ? today : span.start
    }

    /// "Dec 13 - 19" the way the iPhone's language writes it.
    static func title(_ day: Date) -> String {
        let week = week(of: day)
        guard let first = week.first, let last = week.last else { return "" }
        return (first..<last).formatted(.interval.month(.abbreviated).day())
    }

    static func weekName(_ day: Date) -> String? {
        let weeks = calendar.dateComponents([.weekOfYear], from: interval(today, month: false).start, to: interval(day, month: false).start).weekOfYear
        return switch weeks { case 0: "This week"; case 1: "Next week"; case -1: "Last week"; default: nil }
    }
}

/// "This week, Dec 13 - 19", Today and the arrows, with the week's days under them.
private struct StudioCalendarBar: View {
    let days: [CalendarModel.Day]
    let asMonth: Bool
    @Binding var anchor: Date
    let jump: (Date) -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                title
                Spacer(minLength: 8)
                if !CalendarSpan.calendar.isDateInToday(anchor) {
                    Button("Today") {
                        Haptics.select()
                        withAnimation(.studioBase) { anchor = CalendarSpan.today }
                        Task { @MainActor in jump(CalendarSpan.today) } // once the week's rows are there
                    }
                        .buttonStyle(.studio(.secondary, size: .small))
                        .padding(.trailing, 4)
                        .transition(.opacity)
                }
                arrow("chevron.left", -1, asMonth ? "Previous month" : "Previous week")
                arrow("chevron.right", 1, asMonth ? "Next month" : "Next week")
            }
            .padding(.leading, Spacing.page).padding(.trailing, Spacing.page - 4)
            .frame(minHeight: 48)
            if !asMonth { strip }
        }
        .padding(.top, 4).padding(.bottom, asMonth ? 0 : 8)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 30).onEnded { g in
            guard abs(g.translation.width) > abs(g.translation.height) else { return }
            move(g.translation.width < 0 ? 1 : -1)
        })
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if asMonth {
                Text(anchor.formatted(.dateTime.month(.wide).year())).font(.studio(Studio.sectionSize, .semibold)).foregroundStyle(Color.ink)
            } else {
                let name = CalendarSpan.weekName(anchor)
                if let name { Text(name).font(.studio(Studio.sectionSize, .semibold)).foregroundStyle(Color.ink).layoutPriority(1) }
                Text(CalendarSpan.title(anchor)).font(.studio(name == nil ? Studio.sectionSize : Studio.labelSize, name == nil ? .semibold : .regular))
                    .foregroundStyle(name == nil ? Color.ink : Color.inkSubtle).monospacedDigit()
            }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var strip: some View {
        let counts = Dictionary(days.map { ($0.date, $0.episodes.count) }) { a, _ in a }
        return HStack(spacing: 0) {
            ForEach(CalendarSpan.week(of: anchor), id: \.self) { cell($0, counts[$0] ?? 0) }
        }
        .padding(.horizontal, Spacing.page - 6)
    }

    private func cell(_ day: Date, _ count: Int) -> some View {
        let chosen = day == anchor, isToday = CalendarSpan.calendar.isDateInToday(day)
        return Button {
            Haptics.select()
            withAnimation(.studioBase) { anchor = day }
            jump(day)
        } label: {
            VStack(spacing: 4) {
                Text(day.formatted(.dateTime.weekday(.abbreviated))).font(.studio(Studio.microSize)).foregroundStyle(chosen || isToday ? Color.ink : Color.inkSubtle)
                Text(day.formatted(.dateTime.day())).font(.studio(Studio.bodySize, .semibold)).monospacedDigit()
                    .foregroundStyle(chosen ? Color.canvasBase : count > 0 || isToday ? Color.ink : Color.inkSubtle)
                    .frame(width: 34, height: 34)
                    .background(chosen ? Color.ink : isToday ? Color.elevated : .clear, in: Circle())
                Circle().fill(Color.inkMuted).frame(width: 4, height: 4).opacity(count > 0 ? 1 : 0)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .disabled(count == 0 && !isToday)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(count == 0 ? "No episodes" : count == 1 ? "1 episode" : "\(count) episodes")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func move(_ steps: Int) {
        guard let next = CalendarSpan.moved(anchor, by: steps, month: asMonth) else { return }
        Haptics.select()
        withAnimation(.studioBase) { anchor = next }
    }

    private func arrow(_ symbol: String, _ steps: Int, _ label: String) -> some View {
        let canMove = CalendarSpan.moved(anchor, by: steps, month: asMonth) != nil
        return Button { move(steps) } label: { StudioIcon(symbol: symbol, size: 34) }
            .buttonStyle(.pressScale)
            .disabled(!canMove).opacity(canMove ? 1 : 0.35)
            .accessibilityLabel(label)
    }
}

/// The chosen week, day by day. This week starts at today; the days before it come last.
private struct StudioWeek: View {
    let days: [CalendarModel.Day]
    @Binding var anchor: Date

    var body: some View {
        let week = Set(CalendarSpan.week(of: anchor)), today = CalendarSpan.today
        let all = days.filter { week.contains($0.date) }
        let isThisWeek = week.contains(today)
        let next = isThisWeek ? all.filter { $0.date >= today } : all
        let earlier = isThisWeek ? all.filter { $0.date < today } : []
        LazyVStack(alignment: .leading, spacing: 0) {
            if isThisWeek, next.first?.date != today { StudioDay(date: today, episodes: []).id(today) }
            ForEach(next) { day in StudioDay(date: day.date, episodes: day.episodes).id(day.date) }
            if !isThisWeek, all.isEmpty {
                StudioEmpty(symbol: "calendar", title: "Nothing this week", message: "Nothing you follow has a date in these seven days.").frame(minHeight: 300)
            }
            nextWeek
            if !earlier.isEmpty {
                ForEach(earlier.reversed()) { day in StudioDay(date: day.date, episodes: day.episodes).id(day.date) }
            }
        }
        // Not the date itself: the first day of the week already goes by that.
        .id("week \(CalendarSpan.interval(anchor, month: false).start)")
        .studioFade()
    }

    @ViewBuilder private var nextWeek: some View {
        if let next = CalendarSpan.moved(anchor, by: 1, month: false) {
            Button {
                Haptics.select()
                withAnimation(.studioBase) { anchor = next }
            } label: {
                HStack(spacing: 8) {
                    Text(CalendarSpan.weekName(next) ?? "Week after").font(.studio(Studio.labelSize, .medium)).foregroundStyle(Color.ink)
                    Text(CalendarSpan.title(next)).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkSubtle)
                }
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
            }
            .buttonStyle(PressScaleStyle(scale: 0.985))
            .padding(.horizontal, Spacing.page).padding(.top, 20)
        }
    }
}

/// One day: its name and what is on.
private struct StudioDay: View {
    let date: Date
    let episodes: [CalendarModel.Episode]

    private var isNear: Bool {
        let c = Calendar.current
        return c.isDateInToday(date) || c.isDateInTomorrow(date) || c.isDateInYesterday(date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudioSectionTitle(isNear ? CalendarDayHeader.title(for: date) : date.formatted(.dateTime.weekday(.wide)),
                               caption: date.formatted(isNear ? .dateTime.weekday(.abbreviated).month(.abbreviated).day() : .dateTime.month(.abbreviated).day()))
                .padding(.top, 20).padding(.bottom, 4)
            if episodes.isEmpty {
                Text("Nothing on this day.").font(.studio(Studio.labelSize)).foregroundStyle(Color.inkSubtle)
                    .padding(.horizontal, Spacing.page).padding(.vertical, 8)
            }
            ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                StudioAirRow(episode: episode).studioRise(index)
            }
        }
    }
}

private struct StudioAirRow: View {
    let episode: CalendarModel.Episode

    private var detail: String {
        let line = [episode.tag.map(LibraryTag.studio), episode.title.nilIfEmpty].compactMap { $0 }.joined(separator: "  ")
        return line.isEmpty ? MediaTypes.singular(episode.show.type) : line
    }

    /// Many sources only know the day, which arrives as midnight here or in London.
    private var time: String? {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = .gmt
        guard episode.date != Calendar.current.startOfDay(for: episode.date), episode.date != london.startOfDay(for: episode.date) else { return nil }
        return episode.date.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        let aired = episode.hasAired, when = episode.date.formatted(.relative(presentation: .named))
        NavigationLink(value: episode.show) {
            StudioRow(title: episode.show.name, detail: detail) {
                LibraryThumb(meta: episode.show, width: 44)
            } trailing: {
                VStack(alignment: .trailing, spacing: 3) {
                    if let time { Text(time).foregroundStyle(aired ? Color.inkSubtle : Color.ink) }
                    if aired { Text("Aired").foregroundStyle(Color.inkSubtle) }
                }
                .font(.studio(12)).monospacedDigit().fixedSize()
            }
            .padding(.horizontal, Spacing.page)
        }
        .buttonStyle(PressScaleStyle(scale: 0.985))
        .metaContextMenu(episode.show)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(episode.show.name), \(episode.label), \(aired ? "aired" : "airs") \(when)")
        .accessibilityAddTraits(.isButton)
    }
}

/// A month of days, with the chosen day's episodes under it.
private struct StudioMonth: View {
    let days: [CalendarModel.Day]
    @Binding var anchor: Date

    private var cells: [Date] {
        let calendar = CalendarSpan.calendar, span = CalendarSpan.interval(anchor, month: true)
        var out: [Date] = [], at = CalendarSpan.interval(span.start, month: false).start
        while at < span.end || out.count % 7 != 0, out.count < 42 {
            out.append(at)
            at = calendar.date(byAdding: .day, value: 1, to: at) ?? span.end
        }
        return out
    }

    var body: some View {
        let counts = Dictionary(days.map { ($0.date, $0.episodes.count) }) { a, _ in a }, cells = cells
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(Array(cells.prefix(7).enumerated()), id: \.offset) { _, d in
                    Text(d.formatted(.dateTime.weekday(.abbreviated))).font(.studio(Studio.microSize)).foregroundStyle(Color.inkSubtle)
                        .lineLimit(1).minimumScaleFactor(0.7).padding(.bottom, 4).accessibilityHidden(true)
                }
                ForEach(cells, id: \.self) { cell($0, counts[$0] ?? 0) }
            }
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.page).padding(.top, 14)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 40).onEnded { g in
                guard abs(g.translation.width) > abs(g.translation.height),
                      let next = CalendarSpan.moved(anchor, by: g.translation.width < 0 ? 1 : -1, month: true) else { return }
                Haptics.select()
                withAnimation(.studioBase) { anchor = next }
            })
            StudioDay(date: anchor, episodes: days.first { $0.date == anchor }?.episodes ?? []).id(anchor)
        }
    }

    private func cell(_ d: Date, _ count: Int) -> some View {
        let calendar = CalendarSpan.calendar
        let inMonth = calendar.isDate(d, equalTo: anchor, toGranularity: .month), chosen = d == anchor, isToday = calendar.isDateInToday(d)
        return Button {
            guard inMonth || CalendarSpan.moved(anchor, by: d < anchor ? -1 : 1, month: true) != nil else { return }
            Haptics.select()
            withAnimation(.studioBase) { anchor = d }
        } label: {
            VStack(spacing: 3) {
                Text(d.formatted(.dateTime.day())).font(.studio(Studio.bodySize, isToday || chosen ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(chosen ? Color.canvasBase : !inMonth ? Color.inkSubtle.opacity(0.5) : count > 0 || isToday ? Color.ink : Color.inkMuted)
                HStack(spacing: 2) {
                    ForEach(0..<min(count, 3), id: \.self) { _ in Circle().fill(chosen ? Color.canvasBase : Color.inkMuted).frame(width: 4, height: 4) }
                }
                .frame(height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(chosen ? Color.ink : isToday ? Color.elevated : count > 0 && inMonth ? Color.surface : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(d.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(count == 0 ? "Nothing" : "\(count) on this day")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// MARK: - Day header

struct CalendarDayHeader: View {
    let date: Date
    let count: Int

    static func title(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    var body: some View {
        let isToday = Calendar.current.isDateInToday(date)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Self.title(for: date))
                .font(.display(19, weight: .medium))
                .foregroundStyle(isToday ? Color.accent : Color.ink)
            if isToday || Calendar.current.isDateInTomorrow(date) || Calendar.current.isDateInYesterday(date) {
                Text(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSubtle)
            }
            Spacer(minLength: 8)
            Text("\(count)")
                .font(.footnote)
                .foregroundStyle(Color.inkSubtle)
        }
        .lineLimit(1)
        .padding(.horizontal, Spacing.page)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.canvas)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Row

struct CalendarRow: View {
    let episode: CalendarModel.Episode

    var body: some View {
        let aired = episode.hasAired
        let when = episode.date.formatted(.relative(presentation: .named))
        NavigationLink(value: episode.show) {
            HStack(spacing: 14) {
                LibraryThumb(meta: episode.show)
                VStack(alignment: .leading, spacing: 3) {
                    Text(episode.show.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    Text(episode.label)
                        .font(.subheadline)
                        .foregroundStyle(Color.inkMuted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        Badge(text: aired ? "AIRED" : "UPCOMING", tint: aired ? .inkMuted : .accent)
                        Text(when)
                            .font(.footnote)
                            .foregroundStyle(Color.inkSubtle)
                            .lineLimit(1)
                    }
                    .padding(.top, 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.inkSubtle)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.page)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.985))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(episode.show.name), \(episode.label), \(aired ? "aired" : "airs") \(when)")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Week strip

/// Horizontally scrolling run of days; days with episodes are tappable and jump the list.
private struct CalendarWeekStrip: View {
    let days: [CalendarModel.Day]
    let selected: Date?
    let onSelect: (Date) -> Void

    private struct Cell: Identifiable {
        let date: Date
        let count: Int
        var id: Date { date }
    }

    /// Every calendar day from the first to the last one shown (always including today).
    private var cells: [Cell] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let counts = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0.episodes.count) })
        guard let first = days.first?.date, let last = days.last?.date else { return [] }
        var out: [Cell] = []
        var day = min(first, today)
        let end = max(last, today)
        while day <= end, out.count < 120 {
            out.append(Cell(date: day, count: counts[day] ?? 0))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(cells) { cell in
                        cellView(cell).id(cell.date)
                    }
                }
                .padding(.horizontal, Spacing.page)
            }
            .frame(height: 66)
            .onChange(of: selected, initial: true) { old, new in
                guard let new else { return }
                if old == new {
                    proxy.scrollTo(new, anchor: .center)
                } else {
                    withAnimation(.harbor(0.35)) { proxy.scrollTo(new, anchor: .center) }
                }
            }
        }
        .padding(.bottom, 4)
    }

    private func cellView(_ cell: Cell) -> some View {
        let isSelected = cell.date == selected
        let isToday = Calendar.current.isDateInToday(cell.date)
        let hasEpisodes = cell.count > 0
        return Button {
            Haptics.select()
            onSelect(cell.date)
        } label: {
            VStack(spacing: 3) {
                Text(cell.date.formatted(.dateTime.weekday(.abbreviated)))
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(isSelected ? Color.canvasBase.opacity(0.7) : (isToday ? Color.accent : Color.inkSubtle))
                Text(cell.date.formatted(.dateTime.day()))
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.canvasBase : (hasEpisodes ? Color.ink : Color.inkSubtle.opacity(0.6)))
                Circle()
                    .fill(isSelected ? Color.canvasBase : Color.accent)
                    .frame(width: 4, height: 4)
                    .opacity(hasEpisodes ? 1 : 0)
            }
            .frame(width: 46, height: 60)
            .background(isSelected ? AnyShapeStyle(Color.ink) : AnyShapeStyle(hasEpisodes ? Color.surface : Color.clear),
                        in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                .strokeBorder(isToday && !isSelected ? Color.accent.opacity(0.6) : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .disabled(!hasEpisodes)
        .animation(.harbor(), value: isSelected)
        .accessibilityLabel(cell.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(hasEpisodes ? (cell.count == 1 ? "1 episode" : "\(cell.count) episodes") : "No episodes")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - This week

/// Posters of what comes in the next seven days, above the list.
struct CalendarWeekAhead: View {
    let days: [CalendarModel.Day]

    private static func items(_ days: [CalendarModel.Day]) -> [CalendarModel.Episode] {
        let today = Calendar.current.startOfDay(for: Date())
        guard let end = Calendar.current.date(byAdding: .day, value: 7, to: today) else { return [] }
        var seen = Set<String>()
        return days.filter { $0.date >= today && $0.date < end }.flatMap(\.episodes).filter { seen.insert($0.show.id).inserted }
    }
    static func hasAny(_ days: [CalendarModel.Day]) -> Bool { !items(days).isEmpty }

    var body: some View {
        let items = Self.items(days)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Upcoming this week")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Spacing.rail) {
                        ForEach(items) { e in
                            NavigationLink(value: e.show) {
                                VStack(alignment: .leading, spacing: 5) {
                                    PosterCard(meta: e.show, width: 104)
                                    Text(CalendarDayHeader.title(for: e.date)).font(.caption.weight(.semibold)).foregroundStyle(Color.accent).lineLimit(1)
                                    Text(e.label).font(.caption).foregroundStyle(Color.inkMuted).lineLimit(2).multilineTextAlignment(.leading)
                                }
                                .frame(width: 104, alignment: .leading)
                            }
                            .buttonStyle(.pressScale)
                            .metaContextMenu(e.show)
                        }
                    }
                    .padding(.horizontal, Spacing.page)
                }
                .scrollClipDisabled()
            }
            .padding(.vertical, 10)
        }
    }
}

// MARK: - Month

/// A month at a time, with the chosen day's entries under it.
private struct CalendarMonthView: View {
    let days: [CalendarModel.Day]
    let startsMonday: Bool
    @State private var month = Date()
    @State private var day = Calendar.current.startOfDay(for: Date())

    private var calendar: Calendar {
        var c = Calendar.current
        c.firstWeekday = startsMonday ? 2 : 1
        return c
    }

    private var cells: [Date] {
        guard let span = calendar.dateInterval(of: .month, for: month), let first = calendar.dateInterval(of: .weekOfYear, for: span.start)?.start else { return [] }
        var out: [Date] = [], at = first
        while at < span.end || out.count % 7 != 0, out.count < 42 {
            out.append(at)
            at = calendar.date(byAdding: .day, value: 1, to: at) ?? span.end
        }
        return out
    }

    private func canMove(_ months: Int) -> Bool {
        guard let next = calendar.date(byAdding: .month, value: months, to: month), let span = calendar.dateInterval(of: .month, for: next) else { return false }
        let today = calendar.startOfDay(for: Date())
        return span.end > (calendar.date(byAdding: .day, value: -CalendarModel.daysBack, to: today) ?? today)
            && span.start <= (calendar.date(byAdding: .day, value: CalendarModel.daysAhead, to: today) ?? today)
    }

    var body: some View {
        let counts = Dictionary(days.map { ($0.date, $0.episodes.count) }) { a, _ in a }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.display(22, weight: .medium)).foregroundStyle(Color.ink)
                Spacer()
                arrow("chevron.left", -1, "Previous month")
                arrow("chevron.right", 1, "Next month")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                // Counted, as the same days come again below and a grid wants every id once.
                ForEach(Array(cells.prefix(7).enumerated()), id: \.offset) { _, d in
                    Text(d.formatted(.dateTime.weekday(.narrow))).font(.caption.weight(.semibold)).foregroundStyle(Color.inkSubtle).accessibilityHidden(true)
                }
                ForEach(cells, id: \.self) { d in cell(d, counts[d] ?? 0) }
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, Spacing.page).padding(.top, 8)
        .gesture(DragGesture(minimumDistance: 40).onEnded { g in
            guard abs(g.translation.width) > abs(g.translation.height) else { return }
            move(g.translation.width < 0 ? 1 : -1)
        })
        VStack(alignment: .leading, spacing: 0) {
            if let shown = days.first(where: { $0.date == day }) {
                CalendarDayHeader(date: day, count: shown.episodes.count)
                ForEach(shown.episodes) { CalendarRow(episode: $0) }
            } else {
                CalendarDayHeader(date: day, count: 0)
                Text("Nothing on this day.").font(.subheadline).foregroundStyle(Color.inkMuted).padding(.horizontal, Spacing.page)
            }
        }
        .padding(.bottom, 28)
    }

    private func move(_ months: Int) {
        guard canMove(months), let next = calendar.date(byAdding: .month, value: months, to: month) else { return }
        Haptics.select()
        withAnimation(.harbor()) { month = next }
    }

    private func arrow(_ symbol: String, _ months: Int, _ label: String) -> some View {
        Button { move(months) } label: {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(!canMove(months)).opacity(canMove(months) ? 1 : 0.3)
        .accessibilityLabel(label)
    }

    private func cell(_ d: Date, _ count: Int) -> some View {
        let inMonth = calendar.isDate(d, equalTo: month, toGranularity: .month), chosen = d == day
        return Button {
            Haptics.select()
            day = d
        } label: {
            VStack(spacing: 3) {
                Text(d.formatted(.dateTime.day())).font(.callout.weight(calendar.isDateInToday(d) ? .bold : .medium)).monospacedDigit()
                    .foregroundStyle(chosen ? Color.canvasBase : calendar.isDateInToday(d) ? Color.accent : inMonth ? Color.ink : Color.inkSubtle.opacity(0.5))
                HStack(spacing: 2) {
                    ForEach(0..<min(count, 3), id: \.self) { _ in Circle().fill(chosen ? Color.canvasBase : Color.accent).frame(width: 4, height: 4) }
                }
                .frame(height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(chosen ? AnyShapeStyle(Color.ink) : AnyShapeStyle(count > 0 ? Color.surface : .clear), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(d.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(count == 0 ? "Nothing" : "\(count) on this day")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// MARK: - Skeleton

private struct CalendarSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<2, id: \.self) { _ in
                Skeleton(radius: 6).frame(width: 130, height: 20)
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 14) {
                        Skeleton(radius: Radius.sm).frame(width: 50, height: 75)
                        VStack(alignment: .leading, spacing: 8) {
                            Skeleton(radius: 5).frame(width: 170, height: 16)
                            Skeleton(radius: 5).frame(width: 230, height: 13)
                            Skeleton(radius: 5).frame(width: 90, height: 12)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.page)
        .padding(.top, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading calendar")
    }
}
