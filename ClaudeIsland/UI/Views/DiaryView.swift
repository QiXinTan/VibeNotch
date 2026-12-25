//
//  DiaryView.swift
//  VibeNotchMulti
//
//  Dedicated Daily Diary page (分篇独立于「我的待办」与「AI 状态」):
//  - Daily date navigation (< / Date Calendar Drawer / > / 回今天) with midnight auto-rollover
//  - Inline collapsible dark-glass Monthly Calendar with written-day mood indicators
//  - Distraction-free native AppKit writing surface with instant debounced auto-save
//  - Mood selector, custom tags, quick timestamp insertion, opt-in Today's Completed Todos import
//  - Archive / Timeline view with full-text search, mood filter, Markdown copy & full export
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DiaryView: View {
    @ObservedObject var diaryStore: DiaryStore
    @ObservedObject private var todoStore = TodoStore.shared

    @State private var todayKey: String = DiaryDateHelper.dateKey(for: Date())
    @State private var selectedDateKey: String = DiaryDateHelper.dateKey(for: Date())
    @State private var calendarMonthKey: String = DiaryDateHelper.monthKey(for: DiaryDateHelper.dateKey(for: Date()))

    @State private var draftTitle: String = ""
    @State private var draftContent: String = ""
    @FocusState private var isTitleFocused: Bool
    @State private var isEditorFocused: Bool = false
    @State private var bodyFocusToken: Int = 0
    @State private var pendingInsertion: DiaryTextInsertionRequest? = nil

    @State private var showCalendar: Bool = false
    @State private var showArchive: Bool = false
    @State private var showMoodPicker: Bool = false
    @State private var isAddingTag: Bool = false
    @State private var draftNewTag: String = ""
    @FocusState private var isTagFieldFocused: Bool

    @State private var searchQuery: String = ""
    @State private var archiveMoodFilter: DiaryMood? = nil

    @State private var didCopyFeedback: Bool = false
    @State private var exportNotice: String? = nil

    private var currentEntry: DiaryEntry? {
        diaryStore.entry(for: selectedDateKey)
    }

    private var isViewingToday: Bool {
        selectedDateKey == todayKey
    }

    private var canNavigateNextDay: Bool {
        selectedDateKey < todayKey
    }

    private var currentCharCount: Int {
        let tCount = draftTitle.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        let cCount = draftContent.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        return tCount + cCount
    }

    private var todayCompletedTodos: [PersonalTodoItem] {
        let cal = Calendar.current
        return todoStore.completedItems.filter { item in
            guard let doneAt = item.completedAt else { return false }
            return DiaryDateHelper.dateKey(for: doneAt, calendar: cal) == todayKey
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topNavigationBar
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 6)

            if let undoMessage = diaryStore.deletedUndoBanner {
                undoDeleteBanner(message: undoMessage)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let notice = exportNotice {
                transientNoticeBanner(notice)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if showArchive {
                archiveView
                    .transition(.opacity)
            } else {
                writeView
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            refreshTodayIfRolledOver()
            syncDraftsFromStore(for: selectedDateKey)
        }
        .onDisappear {
            commitDraftsImmediately(for: selectedDateKey)
            diaryStore.flushPendingSave()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refreshTodayIfRolledOver()
        }
        .onChange(of: currentEntry) { _, updated in
            // Keep Notch & Floating Window live-synced when edited from the other window or restored via Undo
            let storedTitle = updated?.title ?? ""
            let storedContent = updated?.content ?? ""
            if !isTitleFocused && draftTitle != storedTitle {
                draftTitle = storedTitle
            }
            if !isEditorFocused && draftContent != storedContent {
                draftContent = storedContent
            }
        }
    }

    // MARK: - Top Navigation Bar

    private var topNavigationBar: some View {
        HStack(spacing: 6) {
            if showArchive {
                HStack(spacing: 6) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(TerminalColors.amber)
                    Text("往期日记")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                    Text("共 \(diaryStore.totalEntriesCount) 篇")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.48))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.06))
                        .clipShape(Capsule())
                }

                Spacer(minLength: 4)

                Button {
                    TaskHaptics.toggleFold()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        showArchive = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 10, weight: .semibold))
                        Text("返回书写")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.92))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                // Previous day button
                Button {
                    if let prev = DiaryDateHelper.addingDays(-1, to: selectedDateKey) {
                        switchToDate(prev)
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.65))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("前一天")

                // Clickable Date Header -> toggles inline monthly calendar
                Button {
                    TaskHaptics.toggleFold()
                    calendarMonthKey = DiaryDateHelper.monthKey(for: selectedDateKey)
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        showCalendar.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(DiaryDateHelper.fullChineseDateAndWeekday(for: selectedDateKey))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.94))
                            .lineLimit(1)

                        if let rel = DiaryDateHelper.relativeBadge(for: selectedDateKey, todayKey: todayKey) {
                            Text(rel)
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(isViewingToday ? .black : .white.opacity(0.75))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(isViewingToday ? TerminalColors.amber : Color.white.opacity(0.12))
                                .clipShape(Capsule())
                        }

                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.42))
                            .rotationEffect(.degrees(showCalendar ? 180 : 0))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(showCalendar ? TerminalColors.catCardHover : TerminalColors.catCardGlass)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(
                                showCalendar ? TerminalColors.catLavender.opacity(0.58) : TerminalColors.catCardBorder,
                                lineWidth: 0.75
                            )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("点击展开/收起月历挑选日期")

                // Next day button (capped at today)
                Button {
                    guard canNavigateNextDay,
                          let next = DiaryDateHelper.addingDays(1, to: selectedDateKey) else { return }
                    switchToDate(min(next, todayKey))
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(canNavigateNextDay ? .white.opacity(0.65) : .white.opacity(0.18))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(canNavigateNextDay ? 0.06 : 0.025))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canNavigateNextDay)
                .help(canNavigateNextDay ? "后一天" : "已是今天")

                if !isViewingToday {
                    Button {
                        switchToDate(todayKey)
                    } label: {
                        Text("回今天")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(TerminalColors.amber)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(TerminalColors.amber.opacity(0.14))
                            .overlay(
                                Capsule().strokeBorder(TerminalColors.amber.opacity(0.32), lineWidth: 0.6)
                            )
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                // Streak / total pill
                let streak = diaryStore.currentStreakDays(todayKey: todayKey)
                if streak > 0 {
                    HStack(spacing: 3) {
                        Text("🔥")
                            .font(.system(size: 9.5))
                        Text("\(streak)天")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(TerminalColors.amber.opacity(0.95))
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3)
                    .background(TerminalColors.amber.opacity(0.11))
                    .clipShape(Capsule())
                    .help("连续写日记 \(streak) 天 · 累计共 \(diaryStore.totalEntriesCount) 篇")
                } else if diaryStore.totalEntriesCount > 0 {
                    Text("\(diaryStore.totalEntriesCount)篇")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.05))
                        .clipShape(Capsule())
                }

                // Calendar button
                Button {
                    TaskHaptics.toggleFold()
                    calendarMonthKey = DiaryDateHelper.monthKey(for: selectedDateKey)
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        showCalendar.toggle()
                    }
                } label: {
                    Image(systemName: "calendar")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(showCalendar ? TerminalColors.amber : .white.opacity(0.56))
                        .frame(width: 24, height: 22)
                        .background(showCalendar ? TerminalColors.amber.opacity(0.15) : Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("展开 / 收起月历")

                // Archive / History button
                Button {
                    TaskHaptics.toggleFold()
                    commitDraftsImmediately(for: selectedDateKey)
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        showCalendar = false
                        showArchive = true
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 10, weight: .semibold))
                        Text("往期")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundColor(.white.opacity(0.72))
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(Color.white.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看与搜索全部往期日记")
            }
        }
    }

    // MARK: - Write View

    private var writeView: some View {
        VStack(spacing: 0) {
            // Collapsible Monthly Calendar Drawer
            SmoothAccordion(isExpanded: showCalendar) {
                monthlyCalendarDrawer
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            // Metadata & Quick Actions Strip (Mood + Today Completed Import + Timestamp + Actions)
            metadataBar
                .padding(.horizontal, 10)
                .padding(.bottom, 7)

            // Main Paper Card (Title + Multiline Editor)
            VStack(spacing: 0) {
                // Optional daily headline
                HStack(spacing: 6) {
                    TextField("今日标题（可选）…", text: $draftTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white.opacity(0.94))
                        .focused($isTitleFocused)
                        .onChange(of: draftTitle) { _, newVal in
                            diaryStore.updateContent(for: selectedDateKey, title: newVal)
                        }
                        .onChange(of: isTitleFocused) { _, focused in
                            if !focused {
                                diaryStore.flushPendingSave()
                            }
                        }
                        .onSubmit {
                            bodyFocusToken += 1
                        }

                    if !draftTitle.isEmpty {
                        Button {
                            draftTitle = ""
                            diaryStore.updateContent(for: selectedDateKey, title: "", immediate: true)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundColor(.white.opacity(0.25))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 8)

                Divider()
                    .background(Color.white.opacity(0.06))
                    .padding(.horizontal, 12)

                // Full-height native AppKit multiline text editor
                ZStack(alignment: .topLeading) {
                    if draftContent.isEmpty {
                        Text(isViewingToday
                             ? "在星海下写下今天的所思所感、收获或复盘…\n（自动保存 · 支持多段写作与时间点记录）"
                             : "补记 \(selectedDateKey) 这一天的故事或复盘…")
                            .font(.system(size: 13))
                            .foregroundColor(TerminalColors.catStarlight.opacity(0.32))
                            .lineSpacing(5)
                            .padding(.leading, 15)
                            .padding(.top, 11)
                            .allowsHitTesting(false)
                    }

                    DiaryTextEditor(
                        text: $draftContent,
                        dateKey: selectedDateKey,
                        focusRequestToken: bodyFocusToken,
                        insertionRequest: pendingInsertion,
                        onFocusChange: { focused in
                            isEditorFocused = focused
                            if !focused {
                                diaryStore.flushPendingSave()
                            }
                        }
                    )
                    .onChange(of: draftContent) { _, newVal in
                        diaryStore.updateContent(for: selectedDateKey, content: newVal)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(TerminalColors.catCardGlassStrong)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(
                        isEditorFocused ? TerminalColors.catLavender.opacity(0.55) : TerminalColors.catCardBorder,
                        lineWidth: isEditorFocused ? 0.95 : 0.75
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 10)

            // Bottom Tags & Status Footer
            bottomStatusBar
                .padding(.horizontal, 11)
                .padding(.top, 7)
                .padding(.bottom, 9)
        }
    }

    // MARK: - Inline Monthly Calendar Drawer

    private var monthlyCalendarDrawer: some View {
        let cells = DiaryDateHelper.monthGridCells(for: calendarMonthKey)
        let currentMonthKey = DiaryDateHelper.monthKey(for: todayKey)
        let canGoNextMonth = calendarMonthKey < currentMonthKey
        let monthEntryCount = diaryStore.sortedEntries.filter {
            DiaryDateHelper.monthKey(for: $0.dateKey) == calendarMonthKey
        }.count
        let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    if let prev = DiaryDateHelper.addingMonths(-1, to: calendarMonthKey) {
                        calendarMonthKey = prev
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.65))
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)

                Text(DiaryDateHelper.monthChineseLabel(for: calendarMonthKey))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.90))

                Button {
                    guard canGoNextMonth,
                          let next = DiaryDateHelper.addingMonths(1, to: calendarMonthKey) else { return }
                    calendarMonthKey = next
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(canGoNextMonth ? .white.opacity(0.65) : .white.opacity(0.18))
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(canGoNextMonth ? 0.06 : 0.02))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .disabled(!canGoNextMonth)

                Spacer()

                Text("本月 \(monthEntryCount) 篇")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.45))

                if calendarMonthKey != currentMonthKey || !isViewingToday {
                    Button("今天") {
                        switchToDate(todayKey)
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                            showCalendar = false
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(TerminalColors.amber)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(TerminalColors.amber.opacity(0.14))
                    .clipShape(Capsule())
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
                ForEach(weekdays, id: \.self) { wd in
                    Text(wd)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.35))
                        .frame(height: 15)
                }

                ForEach(cells) { cell in
                    if let key = cell.dateKey, let day = cell.dayNumber {
                        let isFuture = key > todayKey
                        let isSelected = key == selectedDateKey
                        let isToday = key == todayKey
                        let entry = diaryStore.entry(for: key)
                        let hasContent = entry != nil && !(entry!.isMeaningfullyEmpty)
                        let dotColor = entry?.mood?.tintColor ?? TerminalColors.amber

                        Button {
                            guard !isFuture else { return }
                            switchToDate(key)
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                showCalendar = false
                            }
                        } label: {
                            VStack(spacing: 1.5) {
                                Text("\(day)")
                                    .font(.system(size: 10.5, weight: isSelected || isToday ? .bold : .medium, design: .monospaced))
                                    .foregroundColor(
                                        isSelected ? .black
                                            : (isFuture ? .white.opacity(0.18)
                                                : (hasContent ? .white.opacity(0.94) : .white.opacity(0.60)))
                                    )

                                Circle()
                                    .fill(hasContent ? (isSelected ? Color.black.opacity(0.68) : dotColor) : .clear)
                                    .frame(width: 4, height: 4)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(
                                        isSelected ? Color.white.opacity(0.92)
                                            : (hasContent ? dotColor.opacity(0.11) : Color.clear)
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        isToday && !isSelected ? TerminalColors.amber.opacity(0.65) : Color.clear,
                                        lineWidth: 0.9
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isFuture)
                    } else {
                        Color.clear.frame(height: 26)
                    }
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(TerminalColors.catCardGlassStrong)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(TerminalColors.catCardBorder, lineWidth: 0.75)
        )
    }

    // MARK: - Metadata & Quick Actions Bar

    private var metadataBar: some View {
        HStack(spacing: 5) {
            if showMoodPicker {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(DiaryMood.allCases) { mood in
                            let isSelected = currentEntry?.mood == mood
                            Button {
                                TaskHaptics.toggleFold()
                                diaryStore.toggleMood(for: selectedDateKey, mood: mood)
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                                    showMoodPicker = false
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(mood.emoji)
                                        .font(.system(size: 10.5))
                                    Text(mood.label)
                                        .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                }
                                .foregroundColor(isSelected ? .black : .white.opacity(0.78))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3)
                                .background(isSelected ? mood.tintColor : Color.white.opacity(0.07))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                                showMoodPicker = false
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(.white.opacity(0.45))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                // Compact Mood Pill
                Button {
                    TaskHaptics.toggleFold()
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        showMoodPicker = true
                    }
                } label: {
                    if let mood = currentEntry?.mood {
                        HStack(spacing: 3.5) {
                            Text(mood.emoji)
                                .font(.system(size: 10.5))
                            Text(mood.label)
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundColor(mood.tintColor)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(mood.tintColor.opacity(0.14))
                        .overlay(
                            Capsule().strokeBorder(mood.tintColor.opacity(0.32), lineWidth: 0.6)
                        )
                        .clipShape(Capsule())
                    } else {
                        HStack(spacing: 3.5) {
                            Image(systemName: "face.smiling")
                                .font(.system(size: 10))
                            Text("心情")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.06))
                        .clipShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
                .help("记录今天的心情")

                // Opt-in one-click import of today's completed todos (VibeNotch synergy!)
                if isViewingToday && !todayCompletedTodos.isEmpty {
                    Button {
                        TaskHaptics.toggleFold()
                        insertTodayCompletedTodos()
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("引入今日完成(\(todayCompletedTodos.count))")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(TerminalColors.green.opacity(0.92))
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(TerminalColors.green.opacity(0.12))
                        .overlay(
                            Capsule().strokeBorder(TerminalColors.green.opacity(0.28), lineWidth: 0.6)
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("将今天在「我的待办」完成的任务一键插入日记正文")
                }

                Spacer(minLength: 4)

                // Insert current HH:mm timestamp
                Button {
                    TaskHaptics.toggleFold()
                    let stamp = "[\(DiaryDateHelper.shortTimeString(for: Date()))] "
                    pendingInsertion = DiaryTextInsertionRequest(text: stamp)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("时间戳")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundColor(.white.opacity(0.55))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.055))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("在正文光标处插入当前时间，方便一天分段记录")

                // Copy current day Markdown
                if currentCharCount > 0 {
                    Button {
                        copyCurrentEntryMarkdown()
                    } label: {
                        Image(systemName: didCopyFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(didCopyFeedback ? TerminalColors.green : .white.opacity(0.52))
                            .frame(width: 22, height: 20)
                            .background(Color.white.opacity(0.055))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(didCopyFeedback ? "已复制 Markdown" : "复制本日日记 (Markdown)")
                }

                // More actions menu
                Menu {
                    if let older = diaryStore.adjacentWrittenDateKey(from: selectedDateKey, older: true) {
                        Button("跳到上一篇日记 (\(older))") {
                            switchToDate(older)
                        }
                    }
                    if let newer = diaryStore.adjacentWrittenDateKey(from: selectedDateKey, older: false) {
                        Button("跳到下一篇日记 (\(newer))") {
                            switchToDate(newer)
                        }
                    }
                    if diaryStore.adjacentWrittenDateKey(from: selectedDateKey, older: true) != nil
                        || diaryStore.adjacentWrittenDateKey(from: selectedDateKey, older: false) != nil {
                        Divider()
                    }

                    Button("插入当前时间 [\(DiaryDateHelper.shortTimeString(for: Date()))]") {
                        let stamp = "[\(DiaryDateHelper.shortTimeString(for: Date()))] "
                        pendingInsertion = DiaryTextInsertionRequest(text: stamp)
                    }

                    if currentCharCount > 0 {
                        Button("复制本日日记 (Markdown)") {
                            copyCurrentEntryMarkdown()
                        }
                    }

                    Button("导出全部日记为 Markdown 文件…") {
                        exportAllDiaryMarkdown()
                    }

                    if diaryStore.hasEntry(for: selectedDateKey) {
                        Divider()
                        Button("删除本日日记", role: .destructive) {
                            deleteCurrentDayEntry()
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.52))
                        .frame(width: 22, height: 20)
                        .background(Color.white.opacity(0.055))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 22, height: 20)
                .help("更多日记操作")
            }
        }
        .frame(height: 24)
    }

    // MARK: - Bottom Tag & Status Footer

    private var bottomStatusBar: some View {
        let tags = currentEntry?.tags ?? []
        let suggestedTags = diaryStore.allTags.filter { candidate in
            !tags.contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame })
        }.prefix(3)

        return HStack(spacing: 6) {
            // Left: Tag chips & inline tag adder
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 3) {
                            Text("#\(tag)")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.72))
                            Button {
                                diaryStore.removeTag(for: selectedDateKey, tag: tag)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 7.5, weight: .bold))
                                    .foregroundColor(.white.opacity(0.38))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.07))
                        .clipShape(Capsule())
                    }

                    if isAddingTag {
                        HStack(spacing: 4) {
                            Text("#")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(TerminalColors.amber)
                            TextField("标签名", text: $draftNewTag)
                                .textFieldStyle(.plain)
                                .font(.system(size: 10))
                                .foregroundColor(.white.opacity(0.9))
                                .frame(width: 68)
                                .focused($isTagFieldFocused)
                                .onSubmit {
                                    submitNewTag()
                                }
                                .onExitCommand {
                                    isAddingTag = false
                                    draftNewTag = ""
                                }

                            Button {
                                submitNewTag()
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundColor(TerminalColors.green)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.09))
                        .overlay(
                            Capsule().strokeBorder(TerminalColors.amber.opacity(0.45), lineWidth: 0.65)
                        )
                        .clipShape(Capsule())

                        if draftNewTag.isEmpty {
                            ForEach(Array(suggestedTags), id: \.self) { suggestion in
                                Button {
                                    _ = diaryStore.addTag(for: selectedDateKey, rawTag: suggestion)
                                    isAddingTag = false
                                    draftNewTag = ""
                                } label: {
                                    Text("+\(suggestion)")
                                        .font(.system(size: 9.5))
                                        .foregroundColor(.white.opacity(0.5))
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 2)
                                        .background(Color.white.opacity(0.04))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        Button {
                            isAddingTag = true
                            draftNewTag = ""
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                                isTagFieldFocused = true
                            }
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 8.5, weight: .bold))
                                Text("标签")
                                    .font(.system(size: 9.5, weight: .medium))
                            }
                            .foregroundColor(.white.opacity(0.42))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color.white.opacity(0.045))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right: Character count & Save status
            HStack(spacing: 7) {
                Text("\(currentCharCount) 字")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(TerminalColors.catStarlight.opacity(0.75))

                HStack(spacing: 4) {
                    Circle()
                        .fill(
                            diaryStore.isSaving
                                ? TerminalColors.amber
                                : (currentEntry != nil ? TerminalColors.green : Color.white.opacity(0.32))
                        )
                        .frame(width: 5.5, height: 5.5)

                    if diaryStore.isSaving {
                        Text("保存中…")
                            .font(.system(size: 10))
                            .foregroundColor(TerminalColors.catStarlight.opacity(0.78))
                    } else if let savedAt = currentEntry?.updatedAt {
                        Text("已保存 \(DiaryDateHelper.shortTimeString(for: savedAt))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(TerminalColors.catStarlight.opacity(0.72))
                    } else {
                        Text("自动保存")
                            .font(.system(size: 10))
                            .foregroundColor(TerminalColors.catStarlight.opacity(0.58))
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(TerminalColors.catCardGlass)
            .overlay(
                Capsule().strokeBorder(TerminalColors.catCardBorder.opacity(0.75), lineWidth: 0.6)
            )
            .clipShape(Capsule())
            .fixedSize()
        }
    }

    // MARK: - Archive / Timeline Sub-view

    private var archiveView: some View {
        let groups = diaryStore.groupedEntries(query: searchQuery, moodFilter: archiveMoodFilter)

        return VStack(spacing: 7) {
            // Search box
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.42))

                TextField("搜索标题、正文、标签或日期（如 2026-12）…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.90))

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.38))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(TerminalColors.catCardGlassStrong)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(TerminalColors.catCardBorder, lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 10)

            // Mood filter strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    archiveMoodPill(title: "全部", isActive: archiveMoodFilter == nil, tint: .white) {
                        archiveMoodFilter = nil
                    }
                    ForEach(DiaryMood.allCases) { mood in
                        archiveMoodPill(
                            title: "\(mood.emoji) \(mood.label)",
                            isActive: archiveMoodFilter == mood,
                            tint: mood.tintColor
                        ) {
                            archiveMoodFilter = (archiveMoodFilter == mood) ? nil : mood
                        }
                    }
                }
                .padding(.horizontal, 10)
            }

            if groups.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    VStack(spacing: 10) {
                        if diaryStore.totalEntriesCount == 0 {
                            StarCatIcon(size: 30)
                        } else {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 22))
                                .foregroundColor(TerminalColors.catLavender.opacity(0.7))
                        }

                        Text(diaryStore.totalEntriesCount == 0 ? "还没有留下猫猫日记足迹 🐾" : "没有找到匹配的日记")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(TerminalColors.catStarlight.opacity(0.85))

                        if diaryStore.totalEntriesCount == 0 {
                            Button {
                                showArchive = false
                                switchToDate(todayKey)
                                bodyFocusToken += 1
                            } label: {
                                Text("开始写今天的日记")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(TerminalColors.catMidnightDeep)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5.5)
                                    .background(TerminalColors.catLavender)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button("清除筛选条件") {
                                searchQuery = ""
                                archiveMoodFilter = nil
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(TerminalColors.catLavender)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(TerminalColors.catCardGlass)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(TerminalColors.catCardBorder, lineWidth: 0.75)
                    )
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Text(group.displayTitle)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.58))
                                    Text("· \(group.entries.count) 篇")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.35))
                                }
                                .padding(.horizontal, 3)

                                ForEach(group.entries) { entry in
                                    DiaryArchiveRowCard(
                                        entry: entry,
                                        isToday: entry.dateKey == todayKey,
                                        isCurrentlySelected: entry.dateKey == selectedDateKey,
                                        onSelect: {
                                            switchToDate(entry.dateKey)
                                            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                                showArchive = false
                                            }
                                        },
                                        onCopyMarkdown: {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(entry.formattedMarkdown(), forType: .string)
                                            TaskHaptics.toggleFold()
                                            showTransientNotice("已复制 \(entry.dateKey) 的日记")
                                        },
                                        onDelete: {
                                            TaskHaptics.deleteImpact()
                                            diaryStore.deleteEntry(for: entry.dateKey)
                                            if entry.dateKey == selectedDateKey {
                                                draftTitle = ""
                                                draftContent = ""
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private func archiveMoodPill(title: String, isActive: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: isActive ? .semibold : .medium))
                .foregroundColor(isActive ? .black : .white.opacity(0.62))
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3)
                .background(isActive ? tint.opacity(0.92) : Color.white.opacity(0.06))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Banners

    private func undoDeleteBanner(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(TerminalColors.amber)

            Text(message)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.88))

            Spacer()

            Button("撤回删除") {
                if let restored = diaryStore.undoLastDelete() {
                    TaskHaptics.uncheck()
                    selectedDateKey = restored.dateKey
                    syncDraftsFromStore(for: restored.dateKey)
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(.black)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(TerminalColors.amber)
            .clipShape(Capsule())
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background(TerminalColors.amber.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(TerminalColors.amber.opacity(0.36), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func transientNoticeBanner(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10.5))
                .foregroundColor(TerminalColors.green)
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.white.opacity(0.86))
            Spacer()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(TerminalColors.green.opacity(0.11))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(TerminalColors.green.opacity(0.30), lineWidth: 0.7)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Actions & Sync Helpers

    private func switchToDate(_ newDateKey: String) {
        guard newDateKey != selectedDateKey else { return }
        commitDraftsImmediately(for: selectedDateKey)
        TaskHaptics.toggleFold()
        selectedDateKey = newDateKey
        calendarMonthKey = DiaryDateHelper.monthKey(for: newDateKey)
        showMoodPicker = false
        isAddingTag = false
        draftNewTag = ""
        syncDraftsFromStore(for: newDateKey)
    }

    private func syncDraftsFromStore(for dateKey: String) {
        let entry = diaryStore.entry(for: dateKey)
        draftTitle = entry?.title ?? ""
        draftContent = entry?.content ?? ""
    }

    private func commitDraftsImmediately(for dateKey: String) {
        diaryStore.updateContent(for: dateKey, title: draftTitle, content: draftContent, immediate: true)
    }

    private func refreshTodayIfRolledOver() {
        let actualToday = DiaryDateHelper.dateKey(for: Date())
        let wasOnPreviousToday = (selectedDateKey == todayKey)
        todayKey = actualToday
        if wasOnPreviousToday && selectedDateKey != actualToday {
            commitDraftsImmediately(for: selectedDateKey)
            selectedDateKey = actualToday
            calendarMonthKey = DiaryDateHelper.monthKey(for: actualToday)
            syncDraftsFromStore(for: actualToday)
        }
    }

    private func submitNewTag() {
        let raw = draftNewTag
        draftNewTag = ""
        isAddingTag = false
        _ = diaryStore.addTag(for: selectedDateKey, rawTag: raw)
    }

    private func insertTodayCompletedTodos() {
        let items = todayCompletedTodos
        guard !items.isEmpty else { return }
        let lines = items.map { item -> String in
            let proj = item.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
            if proj.isEmpty || proj == RecentProjectsStore.globalPlanName {
                return "- \(item.title)"
            }
            return "- [\(proj)] \(item.title)"
        }
        let block = "【今日已完成待办】\n" + lines.joined(separator: "\n") + "\n"
        pendingInsertion = DiaryTextInsertionRequest(text: block)
    }

    private func copyCurrentEntryMarkdown() {
        commitDraftsImmediately(for: selectedDateKey)
        let entry = diaryStore.entry(for: selectedDateKey) ?? DiaryEntry(
            dateKey: selectedDateKey,
            title: draftTitle,
            content: draftContent
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.formattedMarkdown(), forType: .string)
        TaskHaptics.toggleFold()
        didCopyFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            didCopyFeedback = false
        }
    }

    private func deleteCurrentDayEntry() {
        TaskHaptics.deleteImpact()
        diaryStore.deleteEntry(for: selectedDateKey)
        draftTitle = ""
        draftContent = ""
    }

    private func exportAllDiaryMarkdown() {
        commitDraftsImmediately(for: selectedDateKey)
        let markdown = diaryStore.exportAllAsMarkdown()
        let panel = NSSavePanel()
        panel.title = "导出全部日记为 Markdown"
        panel.nameFieldStringValue = "VibeNotch-日记-\(todayKey).md"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try markdown.write(to: url, atomically: true, encoding: .utf8)
                DispatchQueue.main.async {
                    showTransientNotice("已导出全部日记至 \(url.lastPathComponent)")
                }
            } catch {
                DispatchQueue.main.async {
                    showTransientNotice("导出失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func showTransientNotice(_ message: String) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            exportNotice = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            if exportNotice == message {
                withAnimation(.easeOut(duration: 0.2)) {
                    exportNotice = nil
                }
            }
        }
    }
}

// MARK: - Archive Entry Card

private struct DiaryArchiveRowCard: View {
    let entry: DiaryEntry
    let isToday: Bool
    let isCurrentlySelected: Bool
    let onSelect: () -> Void
    let onCopyMarkdown: () -> Void
    let onDelete: () -> Void

    @State private var isHovered: Bool = false

    private var weekdayText: String {
        guard let d = DiaryDateHelper.date(from: entry.dateKey) else { return "" }
        return DiaryDateHelper.chineseWeekdayShort(for: d)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // Date leaf badge
            VStack(spacing: 1) {
                Text(DiaryDateHelper.dayNumber(for: entry.dateKey))
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundColor(isToday ? TerminalColors.amber : .white.opacity(0.90))
                Text(isToday ? "今天" : weekdayText)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(isToday ? TerminalColors.amber.opacity(0.85) : .white.opacity(0.45))
            }
            .frame(width: 36, height: 38)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isToday ? TerminalColors.amber.opacity(0.14) : Color.white.opacity(0.055))
            )

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 5) {
                    let cleanTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(cleanTitle.isEmpty ? entry.dateKey : cleanTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)

                    if let mood = entry.mood {
                        Text("\(mood.emoji) \(mood.label)")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(mood.tintColor)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(mood.tintColor.opacity(0.14))
                            .clipShape(Capsule())
                    }

                    Spacer(minLength: 4)

                    if isHovered {
                        HStack(spacing: 4) {
                            Button(action: onCopyMarkdown) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.68))
                                    .frame(width: 20, height: 18)
                                    .background(Color.white.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                            .buttonStyle(.plain)
                            .help("复制 Markdown")

                            Button(action: onDelete) {
                                Image(systemName: "trash")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(TerminalColors.red.opacity(0.85))
                                    .frame(width: 20, height: 18)
                                    .background(TerminalColors.red.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                            .buttonStyle(.plain)
                            .help("删除这篇日记")
                        }
                    } else {
                        Text("\(entry.characterCount)字")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(.white.opacity(0.36))
                    }
                }

                let preview = entry.previewSnippet
                if !preview.isEmpty {
                    Text(preview)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.62))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                if !entry.tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(entry.tags.prefix(5), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(.white.opacity(0.50))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.white.opacity(0.055))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isHovered ? TerminalColors.catCardHover : TerminalColors.catCardGlass)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isCurrentlySelected
                        ? TerminalColors.catLavender.opacity(0.55)
                        : (isHovered ? TerminalColors.catLavender.opacity(0.32) : TerminalColors.catCardBorder),
                    lineWidth: 0.75
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
